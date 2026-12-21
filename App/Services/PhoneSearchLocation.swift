@preconcurrency import CoreLocation
import Foundation
import UIKit
import TanosiCore

private final class SearchLocationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

/// One bounded nearby-search fix. Coordinates remain in the local request;
/// the caller must separately hold a relay grant before sending them to Kakao.
/// Background requires the original voice owner and existing Always access.
/// Permission is requested only for an explicit nearby place search.
/// No continuous watch, persistence or location log.
/// #377: while the AI conversation or its wake-word standby is on, a background location session (iOS 17)
/// lets "내 주변 …" and weather read the current position with the phone locked, without Always permission.
/// A light watch keeps the latest fix fresh; a read that still cannot get a new fix uses one up to 10 minutes old.
/// Positions stay in memory only.
@MainActor final class ConversationBackgroundLocation: NSObject, CLLocationManagerDelegate {
    static let shared = ConversationBackgroundLocation()
    private var session: CLBackgroundActivitySession?
    private var watch: CLLocationManager?
    private var owners = Set<ObjectIdentifier>()
    private var latest: CLLocation?
    var isActive: Bool { session != nil }
    /// #366: 대화·호출어 대기가 켠 백그라운드 위치 세션이 있거나 '항상' 권한이면, 잠금·백그라운드에서도
    /// 길 안내용 위치 읽기를 새로 시작할 수 있다. 백그라운드에서 "길 안내 해줘"가 위치 오류로 끝났다.
    var allowsBackgroundLocationStart: Bool {
        session != nil || CLLocationManager().authorizationStatus == .authorizedAlways
    }

    private var stopWork: Task<Void, Never>?
    private var seeder: CLLocationManager?
    /// #377: each time TANOCI comes to the front, one fix is kept, so a conversation started later with the phone
    /// locked (where no location session can begin) still knows where the user is.
    func seed() {
        guard watch == nil, seeder == nil, UIApplication.shared.applicationState == .active else { return }
        let source = CLLocationManager()
        guard source.authorizationStatus == .authorizedWhenInUse || source.authorizationStatus == .authorizedAlways else { return }
        source.delegate = self; source.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        seeder = source; source.requestLocation()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            self?.seeder?.delegate = nil; self?.seeder = nil
        }
    }
    func update(owner: AnyObject, active: Bool) {
        let id = ObjectIdentifier(owner)
        if active { owners.insert(id) } else { owners.remove(id) }
        if owners.isEmpty {
            // Standby → conversation (and back) passes through a moment with neither on. Closing the session then
            // lost it for good with the phone locked (it can only be opened in front), so it closes 15 s later.
            guard stopWork == nil else { return }
            stopWork = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.stopWork = nil
                if self.owners.isEmpty { self.stop() }
            }
        } else { stopWork?.cancel(); stopWork = nil; start() }
    }
    private func start() {
        let status = CLLocationManager().authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }
        if session == nil {
            // It has to begin while TANOCI is in front; once begun it carries on in the background.
            guard UIApplication.shared.applicationState != .background else {
                #if DEBUG
                NSLog("[TanosiLocation] session not started: TANOCI is in the background")
                #endif
                return
            }
            session = CLBackgroundActivitySession()
        }
        guard watch == nil else { return }
        let source = CLLocationManager(); source.delegate = self
        source.desiredAccuracy = kCLLocationAccuracyNearestTenMeters; source.distanceFilter = 25
        source.pausesLocationUpdatesAutomatically = false
        source.allowsBackgroundLocationUpdates = true
        source.showsBackgroundLocationIndicator = true
        watch = source; source.startUpdatingLocation()
    }
    private func stop() {
        watch?.stopUpdatingLocation(); watch?.allowsBackgroundLocationUpdates = false; watch?.delegate = nil; watch = nil
        session?.invalidate(); session = nil
    }
    func locationManager(_ source: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if seeder === source { seeder?.delegate = nil; seeder = nil }
        guard watch === source || seeder == nil, let fix = locations.filter({ $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 200 })
            .max(by: { $0.timestamp < $1.timestamp }) else { return }
        latest = fix
        PhoneWeatherLastLocation.record(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude,
                                        accuracy: fix.horizontalAccuracy, timestamp: fix.timestamp)
    }
    func locationManager(_ source: CLLocationManager, didFailWithError error: Error) {
        if seeder === source { seeder?.delegate = nil; seeder = nil }
        #if DEBUG
        NSLog("[TanosiLocation] fix failed: %@", String(describing: error))
        #endif
    }
    /// The newest fix up to `maxAge` seconds old: this watch, the system's last fix, or one the app's other
    /// location reads (navigation, weather) kept.
    func recentFix(maxAge: TimeInterval = 600, now: Date = Date()) -> CLLocation? {
        var candidates: [CLLocation] = []
        // #377: while the watch runs it reports every 25 m moved; no new fix means the user has not moved,
        // so its last fix is still where they are, however old (a user standing still lost it after 10 minutes).
        if watch != nil, let latest { return latest }
        if let latest { candidates.append(latest) }
        if let system = CLLocationManager().location { candidates.append(system) }
        if let kept = PhoneWeatherLastLocation.shared.latest(now: now) {
            let coordinate = CLLocationCoordinate2D(latitude: kept.point.latitude, longitude: kept.point.longitude)
            candidates.append(CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: 100,
                                         verticalAccuracy: -1, timestamp: kept.timestamp))
        }
        var fix: CLLocation?
        for candidate in candidates {
            let age: TimeInterval = now.timeIntervalSince(candidate.timestamp)
            let accuracy: CLLocationAccuracy = candidate.horizontalAccuracy
            guard accuracy >= 0, accuracy <= 1_000, age >= 0, age <= maxAge else { continue }
            if let current = fix, current.timestamp >= candidate.timestamp { continue }
            fix = candidate
        }
        #if DEBUG
        let latestAge: Double = latest.map { now.timeIntervalSince($0.timestamp) } ?? -1
        NSLog("[TanosiLocation] recent fix session=%d watch=%d latestAge=%.0f found=%d",
              session != nil ? 1 : 0, watch != nil ? 1 : 0, latestAge, fix != nil ? 1 : 0)
        #endif
        return fix
    }
}

@MainActor final class PhoneSearchLocation: NSObject, CLLocationManagerDelegate {
    struct Snapshot: Sendable {
        let location: CurrentLocationSnapshot, origin: KakaoSearchOrigin?
        var hints: [String] {
            guard let region = location.region else { return [] }
            return [region.region,region.neighbourhood].compactMap { $0 }.filter { !$0.isEmpty }
        }
    }
    private var manager: CLLocationManager?, geocoder: CLGeocoder?
    private var pending: CheckedContinuation<Snapshot,Error>?
    private var timer: Task<Void,Never>?, activation: Task<Void,Never>?, cancellation: SearchLocationCancellation?
    private var generation = UUID(), phase = Phase.idle, origin: KakaoSearchOrigin?, enabled: Bool?
    private let sleep: @Sendable (UInt64) async throws -> Void
    private let access: ConversationReadAccess?
    private let requestPermissionIfNeeded: Bool
    private var readOwner: UUID?
    /// #377: a background read that is using a fix from the last 10 minutes.
    private var recentFallback = false
    private enum Phase { case idle, probing, permission, location, geocoding }
    init(access: ConversationReadAccess? = nil, requestPermissionIfNeeded: Bool = false,
         sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds:$0) }) {
        self.access = access; self.requestPermissionIfNeeded = requestPermissionIfNeeded; self.sleep = sleep; super.init()
    }
    func read() async throws -> Snapshot {
        guard phase == .idle else { throw VoiceFailure.busy }
        try Task.checkCancellation()
        let id = UUID(); generation = id; phase = .probing; origin = nil
        readOwner = access?.owner
        let services = await Task.detached { CLLocationManager.locationServicesEnabled() }.value
        do {
            try Task.checkCancellation(); guard generation == id else { throw CancellationError() }
        } catch { if generation == id { finish(.failure(error)) }; throw error }
        enabled = services
        let flag = SearchLocationCancellation(); cancellation = flag
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { callback in
                pending = callback
                guard !flag.cancelled else { finish(.failure(CancellationError())); return }
                let source = CLLocationManager(); manager = source; source.delegate = self
                guard live(source) else { return }
                guard readAllowed(source) else { if !useRecentFix(source) { complete(.foregroundRequired) }; return }
                if requestPermissionIfNeeded && source.authorizationStatus == .notDetermined && UIApplication.shared.applicationState == .active {
                    phase = .permission; arm(seconds:30,id:id)
                    source.requestWhenInUseAuthorization()
                } else { beginLocation(source) }
            }
        } onCancel: { [weak self] in
            flag.cancel()
            Task { @MainActor in guard let self, generation == id else { return }; cancel() }
        }
        try Task.checkCancellation(); return result
    }
    func cancel() { cancellation?.cancel(); finish(.failure(CancellationError())) }
    private func readAllowed(_ source: CLLocationManager) -> Bool {
        guard access?.permits(readOwner) ?? (UIApplication.shared.applicationState == .active) else { return false }
        return UIApplication.shared.applicationState == .active || source.authorizationStatus == .authorizedAlways
            || ConversationBackgroundLocation.shared.isActive || recentFallback
    }
    /// #377: in the background, a fresh fix from the conversation's watch is used at once; when no new fix
    /// can be read, one up to 10 minutes old is used instead of failing.
    private func useRecentFix(_ source: CLLocationManager, maxAge: TimeInterval = 600) -> Bool {
        // In front too: indoors a new fix can miss the 9-second limit, and a recent one is better than "위치를 못 찾았어요".
        guard access?.permits(readOwner) ?? (UIApplication.shared.applicationState == .active),
              let fix = ConversationBackgroundLocation.shared.recentFix(maxAge: maxAge),
              let point = try? KakaoSearchOrigin(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude) else { return false }
        recentFallback = true
        guard facts(source).accessIssue == nil else { recentFallback = false; return false }
        source.stopUpdatingLocation()
        origin = point; geocode(fix, source: source)
        return true
    }
    private func facts(_ source: CLLocationManager) -> MainLocationState {
        let permission: MainLocationState.Permission
        switch source.authorizationStatus {
        case .authorizedAlways,.authorizedWhenInUse: permission = source.accuracyAuthorization == .fullAccuracy ? .precise : .approximate
        case .denied: permission = enabled == false ? .unknown : .notGranted
        case .restricted,.notDetermined: permission = .notGranted
        @unknown default: permission = .unknown
        }
        return .init(permission:permission,servicesEnabled:enabled,foreground:UIApplication.shared.applicationState == .active,
                     backgroundGranted:source.authorizationStatus == .authorizedAlways,
                     sessionReady:ConversationBackgroundLocation.shared.isActive || recentFallback,
                     canRequestPermission:enabled == true && source.authorizationStatus == .notDetermined)
    }
    private func live(_ source: CLLocationManager) -> Bool {
        guard manager === source, pending != nil else { return false }
        if cancellation?.cancelled == true { finish(.failure(CancellationError())); return false }
        return true
    }
    func locationManagerDidChangeAuthorization(_ source: CLLocationManager) {
        guard live(source) else { return }
        guard phase == .permission || phase == .location else { return }
        source.allowsBackgroundLocationUpdates = readOwner != nil && source.authorizationStatus == .authorizedAlways
        if phase == .permission {
            guard source.authorizationStatus != .notDetermined else { return }
            if source.authorizationStatus == .denied || source.authorizationStatus == .restricted {
                complete(.locationFixUnavailable); return
            }
            if source.authorizationStatus == .authorizedWhenInUse || source.authorizationStatus == .authorizedAlways,
               UIApplication.shared.applicationState == .inactive {
                guard activation == nil else { return }
                let id = generation
                activation = Task { [weak self, weak source] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                        guard let self, let source, generation == id, live(source) else { return }
                        if UIApplication.shared.applicationState != .inactive {
                            activation = nil; locationManagerDidChangeAuthorization(source); return
                        }
                    }
                }
                return
            }
            beginLocation(source)
        } else {
            guard readAllowed(source) else { if !useRecentFix(source) { complete(.foregroundRequired) }; return }
            if facts(source).accessIssue != nil { complete(.locationFixUnavailable) }
        }
    }
    private func beginLocation(_ source: CLLocationManager) {
        guard live(source) else { return }
        if useRecentFix(source, maxAge: 60) { return }
        guard readAllowed(source) else { if !useRecentFix(source) { complete(.foregroundRequired) }; return }
        guard facts(source).accessIssue == nil else { complete(.locationFixUnavailable); return }
        phase = .location; arm(seconds:9,id:generation)
        source.desiredAccuracy = kCLLocationAccuracyHundredMeters; source.distanceFilter = kCLDistanceFilterNone
        source.allowsBackgroundLocationUpdates = readOwner != nil &&
            (source.authorizationStatus == .authorizedAlways || ConversationBackgroundLocation.shared.isActive)
        source.startUpdatingLocation()
    }
    func locationManager(_ source: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard live(source), phase == .location else { return }
        guard readAllowed(source) else { if !useRecentFix(source) { complete(.foregroundRequired) }; return }
        guard facts(source).accessIssue == nil else { complete(.locationFixUnavailable); return }
        let now = Date()
        guard let fix = locations.filter({ CurrentRegionFixPolicy.accepts(latitude:$0.coordinate.latitude,longitude:$0.coordinate.longitude,
            accuracy:$0.horizontalAccuracy,age:now.timeIntervalSince($0.timestamp)) }).max(by:{ $0.timestamp < $1.timestamp }),
              let point = try? KakaoSearchOrigin(latitude:fix.coordinate.latitude,longitude:fix.coordinate.longitude) else { return }
        PhoneWeatherLastLocation.record(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude, accuracy: fix.horizontalAccuracy, timestamp: fix.timestamp)
        origin = point; source.stopUpdatingLocation(); geocode(fix, source: source)
    }
    private func geocode(_ fix: CLLocation, source: CLLocationManager) {
        phase = .geocoding
        let id = generation, coder = CLGeocoder(); geocoder = coder; arm(seconds:3,id:id)
        coder.reverseGeocodeLocation(fix,preferredLocale:Locale(identifier:"ko_KR")) { [weak self,weak source] places,_ in
            Task { @MainActor in
                guard let self,let source,self.generation == id,self.live(source),self.phase == .geocoding else { return }
                guard self.readAllowed(source) else { self.complete(.foregroundRequired); return }
                guard self.facts(source).accessIssue == nil else { self.complete(.locationFixUnavailable); return }
                guard let place = places?.first else { self.complete(.placeNameUnavailable); return }
                self.complete(nil,region:.init(countryCode:place.isoCountryCode,
                    areas:[place.country,place.administrativeArea,place.subAdministrativeArea,place.locality,place.subLocality],
                    subLocality:place.subLocality,street:place.thoroughfare))
            }
        }
    }
    func locationManager(_ source: CLLocationManager, didFailWithError error: Error) {
        guard live(source), phase == .location else { return }
        if (error as? CLError)?.code == .locationUnknown { return }
        if !useRecentFix(source) { complete(.locationFixUnavailable) }
    }
    private func arm(seconds: UInt64,id: UUID) {
        timer?.cancel()
        timer = Task { [weak self,sleep] in
            do { try await sleep(seconds*1_000_000_000); try Task.checkCancellation() } catch { return }
            guard let self,generation == id,let source = manager,live(source) else { return }
            if phase != .geocoding, useRecentFix(source) { return }
            complete(phase == .geocoding ? .placeNameUnavailable : .locationFixUnavailable)
        }
    }
    private func complete(_ failure: CurrentLocationSnapshot.Failure?,region: CurrentRegion? = nil) {
        guard let source = manager else { return }
        let state = facts(source)
        let usable = state.accessIssue == nil && readAllowed(source) && (failure == nil || failure == .placeNameUnavailable)
        finish(.success(.init(location:.init(state:state,region:usable ? region : nil,failure:failure),origin:usable ? origin : nil)))
    }
    private func finish(_ result: Result<Snapshot,Error>) {
        generation = UUID(); timer?.cancel(); timer = nil; activation?.cancel(); activation = nil
        manager?.delegate = nil; manager?.allowsBackgroundLocationUpdates = false; manager?.stopUpdatingLocation(); manager = nil; readOwner = nil
        geocoder?.cancelGeocode(); geocoder = nil; origin = nil; phase = .idle; cancellation = nil; recentFallback = false
        let callback = pending; pending = nil; callback?.resume(with:result)
    }
}
