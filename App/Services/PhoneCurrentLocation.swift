@preconcurrency import CoreLocation
import Foundation
import UIKit
import TanosiCore

private final class RegionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func cancel() { lock.lock(); value = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// One explicit foreground query. Apple receives the fix for reverse geocoding;
/// the AI receives only CurrentRegion. No coordinate logging or persistence.
@MainActor final class PhoneCurrentLocation: NSObject, CLLocationManagerDelegate {
    private var manager: CLLocationManager?, geocoder: CLGeocoder?
    private var pending: CheckedContinuation<CurrentLocationSnapshot, Error>?
    private var deadline: Task<Void, Never>?
    private var activation: Task<Void, Never>?
    private var ticket = UUID(), phase = Phase.idle
    private var cancellation: RegionCancellation?
    private var servicesEnabled: Bool?
    private let persistLastLocation: Bool
    private let sleep: @Sendable (UInt64) async throws -> Void
    private enum Phase { case idle, permission, location, geocoding }
    init(persistLastLocation: Bool = true, sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
        self.persistLastLocation = persistLastLocation; self.sleep = sleep; super.init()
    }
    func read() async throws -> CurrentLocationSnapshot {
        guard phase == .idle else { throw VoiceFailure.interrupted }
        try Task.checkCancellation()
        let id = UUID(); ticket = id; phase = .permission
        let enabled = await Task.detached { CLLocationManager.locationServicesEnabled() }.value
        do {
            try Task.checkCancellation()
            guard ticket == id else { throw CancellationError() }
        } catch {
            if ticket == id { finish(.failure(error)) }
            throw error
        }
        servicesEnabled = enabled
        guard UIApplication.shared.applicationState == .active else {
            // #377: in the background, the position the AI conversation keeps (its location watch, or a fix up
            // to 10 minutes old) answers "여기 어디야" and nearby questions instead of "앱을 열어 주세요".
            // A neighbourhood name: a fix up to 30 minutes old is still right.
            if enabled, let fix = ConversationBackgroundLocation.shared.recentFix(maxAge: 1_800) {
                let placemark = try? await CLGeocoder().reverseGeocodeLocation(fix, preferredLocale: Locale(identifier: "ko_KR")).first
                try Task.checkCancellation()
                let state = facts(CLLocationManager(), backgroundFix: true)
                var result = CurrentLocationSnapshot(state: state, failure: .placeNameUnavailable)
                if let place = placemark {
                    let country: String? = place.isoCountryCode == "KR" ? nil : place.country
                    let areas: [String?] = [country, place.administrativeArea, place.subAdministrativeArea, place.locality, place.subLocality]
                    let region = CurrentRegion(countryCode: place.isoCountryCode, areas: areas,
                                               subLocality: place.subLocality, street: place.thoroughfare)
                    result = CurrentLocationSnapshot(state: state, region: region)
                }
                finish(.success(result)); return result
            }
            let result = CurrentLocationSnapshot(state: facts(CLLocationManager()), failure: .foregroundRequired)
            finish(.success(result)); return result
        }
        let flag = RegionCancellation(); cancellation = flag
        let result = try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                guard !flag.cancelled else { finish(.failure(CancellationError())); return }
                let source = CLLocationManager(); manager = source; source.delegate = self
                phase = .permission
                guard enabled else { finish(.success(.init(state: facts(source), failure: .locationFixUnavailable))); return }
                // Fits inside Android's 55-second tool budget: permission 30s + fix 9s + geocode 3s.
                arm(seconds: 30, ticket: id)
                authorize(source, mayRequest: true)
            }
        }, onCancel: { [weak self] in
            flag.cancel()
            Task { @MainActor in guard let self, ticket == id else { return }; cancel() }
        })
        try Task.checkCancellation()
        return result
    }
    static func read(at point: NavigationPoint) async throws -> CurrentLocationSnapshot {
        let state = try await PhoneLocationState.read { false }
        guard state.accessIssue == nil else { return .init(state: state, failure: .locationFixUnavailable) }
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        let placemark = try? await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "ko_KR")).first
        guard let placemark else { return .init(state: state, failure: .placeNameUnavailable) }
        let region = CurrentRegion(countryCode: placemark.isoCountryCode,
            // #377: in Korea the country name made answers say "대한민국" instead of the city.
            areas: [placemark.isoCountryCode == "KR" ? nil : placemark.country, placemark.administrativeArea, placemark.subAdministrativeArea,
                    placemark.locality, placemark.subLocality],
            subLocality: placemark.subLocality, street: placemark.thoroughfare)
        return .init(state: state, region: region)
    }
    func cancel() { cancellation?.cancel(); finish(.failure(CancellationError())) }
    private func facts(_ source: CLLocationManager, backgroundFix: Bool = false) -> MainLocationState {
        let permission: MainLocationState.Permission
        switch source.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: permission = source.accuracyAuthorization == .fullAccuracy ? .precise : .approximate
        case .denied: permission = servicesEnabled == false ? .unknown : .notGranted
        case .restricted, .notDetermined: permission = .notGranted
        @unknown default: permission = .unknown
        }
        return .init(permission: permission, servicesEnabled: servicesEnabled,
            foreground: UIApplication.shared.applicationState == .active, backgroundGranted: source.authorizationStatus == .authorizedAlways,
            sessionReady: backgroundFix, canRequestPermission: servicesEnabled == true && source.authorizationStatus == .notDetermined)
    }
    private func live(_ source: CLLocationManager) -> Bool {
        guard manager === source, pending != nil else { return false }
        if cancellation?.cancelled == true { finish(.failure(CancellationError())); return false }
        return true
    }
    func locationManagerDidChangeAuthorization(_ source: CLLocationManager) { authorize(source, mayRequest: false) }
    private func authorize(_ source: CLLocationManager, mayRequest: Bool) {
        guard live(source) else { return }
        switch source.authorizationStatus {
        case .notDetermined:
            if mayRequest { source.requestWhenInUseAuthorization() }
        case .denied, .restricted:
            finish(.success(.init(state: facts(source), failure: .locationFixUnavailable)))
        case .authorizedAlways, .authorizedWhenInUse:
            guard phase == .permission else { return }
            if UIApplication.shared.applicationState == .inactive {
                // Authorization can arrive while the system permission sheet is
                // dismissing. Keep the original permission deadline; don't start
                // GPS until foreground activity has actually resumed.
                guard activation == nil else { return }
                let id = ticket
                activation = Task { [weak self, weak source] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                        guard let self, let source, ticket == id, live(source) else { return }
                        if UIApplication.shared.applicationState != .inactive {
                            activation = nil; authorize(source, mayRequest: false); return
                        }
                    }
                }
                return
            }
            guard UIApplication.shared.applicationState == .active else { finish(.success(.init(state: facts(source), failure: .foregroundRequired))); return }
            phase = .location; arm(seconds: 9, ticket: ticket)
            source.desiredAccuracy = kCLLocationAccuracyHundredMeters
            source.distanceFilter = kCLDistanceFilterNone
            // Reduced-accuracy authorization is allowed; its actual fix must still
            // satisfy Android's 250m/120s nearby policy. Never request temporary precision.
            source.startUpdatingLocation()
        @unknown default: finish(.success(.init(state: facts(source), failure: .locationFixUnavailable)))
        }
    }
    func locationManager(_ source: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard live(source), phase == .location else { return }
        guard facts(source).accessIssue == nil, UIApplication.shared.applicationState == .active else {
            finish(.success(.init(state: facts(source), failure: .foregroundRequired))); return
        }
        let now = Date()
        guard let fix = locations.filter({ CurrentRegionFixPolicy.accepts(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude,
            accuracy: $0.horizontalAccuracy, age: now.timeIntervalSince($0.timestamp)) }).max(by: { $0.timestamp < $1.timestamp }) else { return }
        if persistLastLocation { PhoneWeatherLastLocation.record(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude, accuracy: fix.horizontalAccuracy, timestamp: fix.timestamp) }
        source.stopUpdatingLocation(); phase = .geocoding
        let id = ticket, coder = CLGeocoder(); geocoder = coder; arm(seconds: 3, ticket: id)
        coder.reverseGeocodeLocation(fix, preferredLocale: Locale(identifier: "ko_KR")) { [weak self, weak source] places, _ in
            Task { @MainActor in
                guard let self, let source, self.ticket == id, self.live(source), self.phase == .geocoding else { return }
                guard self.facts(source).accessIssue == nil, UIApplication.shared.applicationState == .active else {
                    self.finish(.success(.init(state: self.facts(source), failure: .foregroundRequired))); return
                }
                guard let place = places?.first else { self.finish(.success(.init(state: self.facts(source), failure: .placeNameUnavailable))); return }
                let region = CurrentRegion(countryCode: place.isoCountryCode,
                    areas: [place.isoCountryCode == "KR" ? nil : place.country, place.administrativeArea, place.subAdministrativeArea, place.locality, place.subLocality],
                    subLocality: place.subLocality, street: place.thoroughfare)
                self.finish(.success(.init(state: self.facts(source), region: region)))
            }
        }
    }
    func locationManager(_ source: CLLocationManager, didFailWithError error: Error) {
        guard live(source), phase == .location else { return }
        if (error as? CLError)?.code == .locationUnknown { return }
        finish(.success(.init(state: facts(source), failure: .locationFixUnavailable)))
    }
    private func arm(seconds: UInt64, ticket id: UUID) {
        deadline?.cancel()
        deadline = Task { [weak self, sleep] in
            do { try await sleep(seconds * 1_000_000_000); try Task.checkCancellation() } catch { return }
            guard let self, ticket == id, let source = manager, live(source) else { return }
            let failure: CurrentLocationSnapshot.Failure = phase == .geocoding ? .placeNameUnavailable : phase == .permission ? .permissionCancelled : .locationFixUnavailable
            finish(.success(.init(state: facts(source), failure: failure)))
        }
    }
    private func finish(_ result: Result<CurrentLocationSnapshot, Error>) {
        ticket = UUID(); deadline?.cancel(); deadline = nil
        activation?.cancel(); activation = nil
        manager?.delegate = nil; manager?.stopUpdatingLocation(); manager = nil
        geocoder?.cancelGeocode(); geocoder = nil; phase = .idle; cancellation = nil
        let callback = pending; pending = nil; callback?.resume(with: result)
    }
}
