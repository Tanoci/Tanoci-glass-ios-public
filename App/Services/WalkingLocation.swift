@preconcurrency import CoreLocation
import UIKit
import TanosiCore

/// Explicit foreground start, continuing that walk with iOS's background location
/// indicator. No relaunch or persisted coordinates. Existing permitted fixes
/// update the passive weather observation without another GPS request.
@MainActor final class WalkingLocation: NSObject, WalkingLocationTracking, CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var onFix: (@MainActor (WalkingFix) -> Void)?
    private var onFailure: (@MainActor (NavigationFailure) -> Void)?
    func start(onFix: @escaping @MainActor (WalkingFix) -> Void,
               onFailure: @escaping @MainActor (NavigationFailure) -> Void) throws {
        stop()
        // #366: 대화 중 백그라운드·잠금에서 시작한 길 안내도 위치 세션이 있으면 시작한다.
        guard UIApplication.shared.applicationState == .active
                || ConversationBackgroundLocation.shared.allowsBackgroundLocationStart else { throw NavigationFailure.locationUnavailable }
        let next = CLLocationManager(); manager = next
        do { try validate() } catch { manager = nil; throw error }
        self.onFix = onFix; self.onFailure = onFailure
        next.delegate = self; next.desiredAccuracy = kCLLocationAccuracyBest
        next.distanceFilter = kCLDistanceFilterNone; next.activityType = .fitness
        next.pausesLocationUpdatesAutomatically = false
        next.allowsBackgroundLocationUpdates = true
        next.showsBackgroundLocationIndicator = true
        next.startUpdatingLocation()
        // 길 안내 동안 백그라운드 위치 세션을 유지한다. 대화가 끝나도 세션이 닫혀 안내가 멈추지 않게 한다 (#366).
        ConversationBackgroundLocation.shared.update(owner: self, active: true)
    }
    func validate() throws {
        guard let manager else { throw NavigationFailure.locationUnavailable }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: break
        default: throw NavigationFailure.locationDenied
        }
        guard manager.accuracyAuthorization == .fullAccuracy else { throw NavigationFailure.locationImprecise }
    }
    func stop() {
        if manager != nil { ConversationBackgroundLocation.shared.update(owner: self, active: false) }
        manager?.delegate = nil; manager?.stopUpdatingLocation()
        manager?.allowsBackgroundLocationUpdates = false; manager = nil
        onFix = nil; onFailure = nil
    }
    func locationManagerDidChangeAuthorization(_ source: CLLocationManager) {
        guard manager === source else { return }
        do { try validate() } catch { fail(error as? NavigationFailure ?? .locationUnavailable) }
    }
    func locationManager(_ source: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === source else { return }
        do { try validate() } catch { fail(error as? NavigationFailure ?? .locationUnavailable); return }
        let uptime = WalkingClock.seconds
        // Timestamp identity remains fixed for duplicate CLLocation objects. A wall
        // clock jump must not turn old cached samples into fresh navigation evidence.
        let receivedAt = Date()
        for fix in locations.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard manager === source,
                  let point = try? NavigationPoint(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude),
                  point.latitude != 0 || point.longitude != 0 else { continue }
            let age = receivedAt.timeIntervalSince(fix.timestamp)
            guard age.isFinite, age >= -2, age <= 10 else { continue }
            let seconds = uptime - max(0, age)
            guard seconds.isFinite, seconds >= 0 else { continue }
            PhoneWeatherLastLocation.record(latitude: point.latitude, longitude: point.longitude, accuracy: fix.horizontalAccuracy, timestamp: fix.timestamp)
            onFix?(WalkingFix(point: point, accuracyMeters: fix.horizontalAccuracy, elapsedMilliseconds: Int64(seconds * 1_000)))
        }
    }
    func locationManager(_ source: CLLocationManager, didFailWithError error: Error) {
        guard manager === source else { return }
        if (error as? CLError)?.code == .locationUnknown { return }
        fail((error as? CLError)?.code == .denied ? .locationDenied : .locationUnavailable)
    }
    private func fail(_ failure: NavigationFailure) { let callback = onFailure; stop(); callback?(failure) }
}

/// ContinuousClock includes device sleep. All navigation fixes, freshness checks
/// and speech deadlines share this one app-local time domain; never persist it.
@MainActor enum WalkingClock {
    private static let origin = ContinuousClock.now
    static var seconds: Double {
        let value = origin.duration(to: ContinuousClock.now).components
        return Double(value.seconds) + Double(value.attoseconds) / 1_000_000_000_000_000_000
    }
    static var milliseconds: Int64 { Int64(seconds * 1_000) }
}
