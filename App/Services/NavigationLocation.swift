import Foundation
@preconcurrency import CoreLocation
import UIKit
import TanosiCore
import Combine

/// A fresh manager per explicit request fences late authorization/location events.
/// No background mode or persisted coordinate. An accepted fix also updates
/// the process-local weather observation, without another GPS request.
@MainActor final class NavigationLocation: NSObject, NavigationLocating, CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var pending: CheckedContinuation<NavigationPoint, Error>?
    private var deadline: Task<Void, Never>?
    private var activation: Task<Void, Never>?
    private var revision = UUID()
    private var locating = false
    private let requestsPermission: Bool
    private let maximumAccuracyMeters: CLLocationAccuracy

    init(requestsPermission: Bool = true, maximumAccuracyMeters: CLLocationAccuracy = 100) {
        self.requestsPermission = requestsPermission
        self.maximumAccuracyMeters = maximumAccuracyMeters
        super.init()
    }
    func currentPoint() async throws -> NavigationPoint {
        cancel(); try Task.checkCancellation()
        guard Self.locationReadAllowed else { throw NavigationFailure.locationUnavailable }
        let ticket = UUID(); revision = ticket
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { pending = $0
                let next = CLLocationManager(); manager = next; next.delegate = self
                next.desiredAccuracy = kCLLocationAccuracyBest; next.distanceFilter = kCLDistanceFilterNone
                armDeadline(seconds: 60, ticket: ticket)
                checkAuthorization(next, requestIfNeeded: requestsPermission)
            }
        }, onCancel: { [weak self] in Task { @MainActor in
            guard let self, revision == ticket else { return }; cancel()
        } })
    }
    func cancel() { finish(.failure(CancellationError())) }
    /// 앱이 화면에 있거나, 백그라운드·잠금이어도 대화가 켠 위치 세션(또는 '항상' 권한)이 있으면 위치를 읽는다 (#366).
    /// 대화로 백그라운드에서 요청한 길 안내가 "현재 위치를 정확하게 확인하지 못했어요"로 끝났다.
    private static var locationReadAllowed: Bool {
        UIApplication.shared.applicationState == .active || ConversationBackgroundLocation.shared.allowsBackgroundLocationStart
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        checkAuthorization(manager, requestIfNeeded: false)
    }
    private func checkAuthorization(_ source: CLLocationManager, requestIfNeeded: Bool) {
        guard manager === source, pending != nil else { return }
        switch source.authorizationStatus {
        case .notDetermined:
            if requestIfNeeded { source.requestWhenInUseAuthorization() }
            else if !requestsPermission { finish(.failure(NavigationFailure.locationDenied)) }
        case .denied, .restricted: finish(.failure(NavigationFailure.locationDenied))
        case .authorizedAlways, .authorizedWhenInUse:
            if maximumAccuracyMeters <= 100, source.accuracyAuthorization != .fullAccuracy {
                finish(.failure(NavigationFailure.locationImprecise)); return
            }
            let applicationState = UIApplication.shared.applicationState
            guard applicationState == .active || (applicationState == .background && Self.locationReadAllowed) else {
                guard applicationState == .inactive else { finish(.failure(NavigationFailure.locationUnavailable)); return }
                guard activation == nil else { return }
                let id = revision
                activation = Task { [weak self, weak source] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                        guard let self, let source, revision == id, manager === source, pending != nil else { return }
                        if UIApplication.shared.applicationState != .inactive {
                            activation = nil
                            checkAuthorization(source, requestIfNeeded: false)
                            return
                        }
                    }
                }
                return
            }
            guard !locating else { return }; locating = true
            armDeadline(seconds: 12, ticket: revision)
            // Continue through coarse first fixes until the bounded precise-fix window closes.
            source.startUpdatingLocation()
        @unknown default: finish(.failure(NavigationFailure.locationDenied))
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard self.manager === manager, locating else { return }
        guard Self.locationReadAllowed else { finish(.failure(NavigationFailure.locationUnavailable)); return }
        guard manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse else { finish(.failure(NavigationFailure.locationDenied)); return }
        if maximumAccuracyMeters <= 100, manager.accuracyAuthorization != .fullAccuracy {
            finish(.failure(NavigationFailure.locationImprecise)); return
        }
        let now = Date()
        let candidates: [(CLLocation, NavigationPoint)] = locations.compactMap { fix in
            guard let point = try? NavigationPoint(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude),
                  point.latitude != 0 || point.longitude != 0 else { return nil }
            let age = now.timeIntervalSince(fix.timestamp)
            let accuracy = fix.horizontalAccuracy
            guard age.isFinite, (0...120).contains(age), accuracy.isFinite,
                  accuracy > 0, accuracy <= maximumAccuracyMeters else { return nil }
            if maximumAccuracyMeters <= 100,
               !NavigationLocationPolicy.accepts(point: point, ageSeconds: age, accuracyMeters: accuracy) { return nil }
            return (fix, point)
        }
        guard let latest = candidates.max(by: { $0.0.timestamp < $1.0.timestamp }) else { return }
        if maximumAccuracyMeters <= 100 {
            PhoneWeatherLastLocation.record(latitude: latest.1.latitude, longitude: latest.1.longitude, accuracy: latest.0.horizontalAccuracy, timestamp: latest.0.timestamp)
        }
        finish(.success(latest.1))
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard self.manager === manager else { return }
        if (error as? CLError)?.code == .locationUnknown { return }
        finish(.failure((error as? CLError)?.code == .denied ? NavigationFailure.locationDenied : .locationUnavailable))
    }
    private func armDeadline(seconds: UInt64, ticket: UUID) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            guard let self, revision == ticket else { return }; finish(.failure(NavigationFailure.locationUnavailable))
        }
    }
    private func finish(_ result: Result<NavigationPoint, Error>) {
        revision = UUID(); deadline?.cancel(); deadline = nil; activation?.cancel(); activation = nil
        manager?.delegate = nil; manager?.stopUpdatingLocation(); manager = nil; locating = false
        let callback = pending; pending = nil; callback?.resume(with: result)
    }
}

/// WalkOn's ambient 5 m location stream translated for the map screen.
/// It starts only after both app route consent and iOS location authorization.
@MainActor final class WalkOnAmbientLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var point: NavigationPoint?
    @Published private(set) var headingDegrees: Double?
    private var manager: CLLocationManager?
    private var lastFix: WalkingFix?

    func start() {
        guard manager == nil else { return }
        let next = CLLocationManager()
        guard next.authorizationStatus == .authorizedAlways || next.authorizationStatus == .authorizedWhenInUse,
              next.accuracyAuthorization == .fullAccuracy else { return }
        manager = next
        next.delegate = self
        next.desiredAccuracy = kCLLocationAccuracyBest
        next.distanceFilter = 5
        next.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { next.startUpdatingHeading() }
    }

    func stop() {
        manager?.stopUpdatingLocation()
        manager?.stopUpdatingHeading()
        manager?.delegate = nil
        manager = nil
        point = nil
        headingDegrees = nil
        lastFix = nil
    }

    func locationManagerDidChangeAuthorization(_ source: CLLocationManager) {
        guard manager === source else { return }
        guard source.authorizationStatus == .authorizedAlways || source.authorizationStatus == .authorizedWhenInUse,
              source.accuracyAuthorization == .fullAccuracy else { stop(); return }
    }

    func locationManager(_ source: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === source, UIApplication.shared.applicationState == .active else { return }
        let now = Date()
        for fix in locations.sorted(by: { $0.timestamp > $1.timestamp }) {
            guard let point = try? NavigationPoint(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude),
                  NavigationLocationPolicy.accepts(point: point,
                      ageSeconds: now.timeIntervalSince(fix.timestamp), accuracyMeters: fix.horizontalAccuracy)
            else { continue }
            let elapsed = WalkingClock.milliseconds - Int64(now.timeIntervalSince(fix.timestamp) * 1_000)
            let candidate = WalkingFix(point: point, accuracyMeters: fix.horizontalAccuracy, elapsedMilliseconds: elapsed)
            guard WalkingFixFreshness.shouldDisplay(lastFix, candidate: candidate,
                                                   nowMilliseconds: WalkingClock.milliseconds) else { continue }
            lastFix = candidate
            self.point = point
            break
        }
    }

    func locationManager(_ source: CLLocationManager, didUpdateHeading heading: CLHeading) {
        guard manager === source, heading.headingAccuracy >= 0 else { return }
        let next = heading.trueHeading >= 0 ? heading.trueHeading : heading.magneticHeading
        if next.isFinite { headingDegrees = next }
    }
}
