@preconcurrency import CoreLocation
import Foundation
import UIKit
import TanosiCore

/// Weather never opens a permission sheet: Android's main weather tool checks
/// existing access. No reverse geocoder or continuous watch. An accepted fix is
/// shared in memory for prefetch; no precise location is written to disk.
@MainActor final class PhoneWeatherLocation: NSObject, CLLocationManagerDelegate {
    private var manager: CLLocationManager?, pending: CheckedContinuation<WeatherCoordinate, Error>?
    private var deadline: Task<Void, Never>?
    private var ticket = UUID()
    private let sleep: @Sendable (UInt64) async throws -> Void
    private let access: ConversationReadAccess?
    private let defaults: UserDefaults
    private var readOwner: UUID?
    init(access: ConversationReadAccess? = nil, defaults: UserDefaults = .standard, sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
        self.access = access; self.defaults = defaults; self.sleep = sleep; super.init()
    }
    func read() async throws -> WeatherCoordinate {
        try Task.checkCancellation(); guard pending == nil else { throw WeatherFailure.failed }
        let owner = access?.owner
        guard access?.permits(owner) ?? (UIApplication.shared.applicationState == .active) else { throw WeatherFailure.locationUnavailable }
        readOwner = owner
        let id = UUID(); ticket = id
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { callback in
                pending = callback
                let source = CLLocationManager(); manager = source; source.delegate = self
                guard allowed(source) else { finish(.failure(WeatherFailure.permissionMissing)); return }
                guard readAllowed(source) else { finish(.failure(WeatherFailure.locationUnavailable)); return }
                // #377: in the background a fresh fix from the conversation's location watch answers at once.
                if UIApplication.shared.applicationState != .active, let fix = ConversationBackgroundLocation.shared.recentFix(maxAge: 120),
                   let point = try? WeatherCoordinate(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude) {
                    finish(.success(point)); return
                }
                source.desiredAccuracy = kCLLocationAccuracyHundredMeters; source.distanceFilter = kCLDistanceFilterNone
                source.allowsBackgroundLocationUpdates = readOwner != nil &&
                    (source.authorizationStatus == .authorizedAlways || ConversationBackgroundLocation.shared.isActive)
                deadline = Task { [weak self, sleep] in
                    // #377: 3 s was often too short for a first fix after the app opened.
                    do { try await sleep(8_000_000_000); try Task.checkCancellation() } catch { return }
                    guard let self, ticket == id else { return }; finish(.failure(WeatherFailure.locationUnavailable))
                }
                source.startUpdatingLocation()
            }
        } onCancel: { [weak self] in Task { @MainActor in guard let self, ticket == id else { return }; cancel() } }
        try Task.checkCancellation(); return result
    }
    func cancel() { finish(.failure(CancellationError())) }
    private func allowed(_ source: CLLocationManager) -> Bool { source.authorizationStatus == .authorizedWhenInUse || source.authorizationStatus == .authorizedAlways }
    private func readAllowed(_ source: CLLocationManager) -> Bool {
        guard access?.permits(readOwner) ?? (UIApplication.shared.applicationState == .active) else { return false }
        return UIApplication.shared.applicationState == .active || source.authorizationStatus == .authorizedAlways
            || ConversationBackgroundLocation.shared.isActive
    }
    func locationManagerDidChangeAuthorization(_ source: CLLocationManager) {
        guard manager === source, pending != nil else { return }
        source.allowsBackgroundLocationUpdates = readOwner != nil && source.authorizationStatus == .authorizedAlways
        if !allowed(source) { finish(.failure(WeatherFailure.permissionMissing)) }
        else if !readAllowed(source) { finish(.failure(WeatherFailure.locationUnavailable)) }
    }
    func locationManager(_ source: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === source, pending != nil else { return }
        guard allowed(source) else { finish(.failure(WeatherFailure.permissionMissing)); return }
        guard readAllowed(source) else { finish(.failure(WeatherFailure.locationUnavailable)); return }
        let now = Date()
        // #377: weather needs the town, not the street: a fix within 3 km (approximate location too) and 5 minutes is enough.
        guard let fix = locations.filter({ CLLocationCoordinate2DIsValid($0.coordinate) && $0.horizontalAccuracy > 0 &&
            $0.horizontalAccuracy <= 3_000 && now.timeIntervalSince($0.timestamp) <= 300 }).max(by: { $0.timestamp < $1.timestamp }),
              let point = try? WeatherCoordinate(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude) else { return }
        PhoneWeatherLastLocation.record(latitude: point.latitude, longitude: point.longitude,
                                        accuracy: fix.horizontalAccuracy, timestamp: fix.timestamp, persist: true, defaults: defaults)
        finish(.success(point))
    }
    func locationManager(_ source: CLLocationManager, didFailWithError error: Error) {
        guard manager === source, pending != nil else { return }
        if (error as? CLError)?.code == .locationUnknown { return }
        finish(.failure(WeatherFailure.locationUnavailable))
    }
    private func finish(_ result: Result<WeatherCoordinate, Error>) {
        // #377: no new fix in the background: the weather of where the phone was up to 10 minutes ago.
        var result = result
        if case .failure(WeatherFailure.locationUnavailable) = result, UIApplication.shared.applicationState != .active,
           access?.permits(readOwner) ?? false, let fix = ConversationBackgroundLocation.shared.recentFix(),
           let point = try? WeatherCoordinate(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude) {
            result = .success(point)
        }
        ticket = UUID(); deadline?.cancel(); deadline = nil
        manager?.delegate = nil; manager?.allowsBackgroundLocationUpdates = false; manager?.stopUpdatingLocation(); manager = nil; readOwner = nil
        let callback = pending; pending = nil; callback?.resume(with: result)
    }
}
