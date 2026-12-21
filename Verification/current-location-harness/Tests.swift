import Foundation
import XCTest
import CoreLocation
import UIKit
import TanosiCore
@testable import CurrentLocationHarness

final class CurrentLocationTests: XCTestCase {
    @MainActor private func setup(_ status: CLAuthorizationStatus = .authorizedWhenInUse, accuracy: CLAccuracyAuthorization = .fullAccuracy) {
        CLLocationManager.enabled = true; CLLocationManager.status = status; CLLocationManager.accuracy = accuracy; CLLocationManager.serviceProbe = nil
        CLLocationManager.instances = []; CLGeocoder.instances = []; UIApplication.shared.applicationState = .active
    }
    @MainActor private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<2000 { if predicate() { return }; try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("callback setup timed out"); throw CLError(.network)
    }
    @MainActor private func cancelled(_ work: Task<CurrentLocationSnapshot, Error>) async {
        do { _ = try await work.value; XCTFail("cancelled query returned") } catch is CancellationError {} catch { XCTFail("wrong error") }
    }
    @MainActor func testFreshRegionUsesKoreanGeocoderAndStopsLocation() async throws {
        setup(); let reader = PhoneCurrentLocation(); let work = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
        manager.send([.init()]); let coder = CLGeocoder.instances.last!
        XCTAssertEqual(manager.stops, 1); XCTAssertEqual(coder.locale?.identifier, "ko_KR")
        coder.callback?([CLPlacemark()], nil); let result = try await work.value
        XCTAssertEqual(result.region?.region, "대한민국 서울특별시 강남구 역삼동"); XCTAssertEqual(result.region?.neighbourhood, "테헤란로")
        XCTAssertNil(manager.delegate); XCTAssertEqual(coder.cancels, 1); XCTAssertEqual(manager.prompts, 0)
    }
    @MainActor func testReducedAccuracyAllowedButBadFixesWaitForValidOne() async throws {
        setup(accuracy: .reducedAccuracy); let reader = PhoneCurrentLocation(); let work = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
        manager.send([.init(accuracy: 5000), .init(age: 121), .init(latitude: 0, longitude: 0), .init(age: -5)])
        XCTAssertTrue(CLGeocoder.instances.isEmpty)
        let older = CLLocation(age: 20), newer = CLLocation(accuracy: 249, age: 1)
        manager.send([newer, older]); let coder = CLGeocoder.instances.last!; XCTAssertTrue(coder.location === newer)
        coder.callback?([CLPlacemark()], nil); let result = try await work.value; XCTAssertEqual(result.state.permission, .approximate)
    }
    @MainActor func testPermissionRequestedOnlyWhenUndetermined() async throws {
        setup(.notDetermined); let reader = PhoneCurrentLocation(); let work = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.prompts == 1 }; let manager = CLLocationManager.instances.last!
        XCTAssertEqual(manager.starts, 0); manager.authorize(.authorizedWhenInUse); XCTAssertEqual(manager.starts, 1)
        reader.cancel(); await cancelled(work)
    }
    @MainActor func testDeniedAndDisabledNeverPromptOrStart() async throws {
        for enabled in [true, false] {
            setup(.denied); CLLocationManager.enabled = enabled
            let result = try await PhoneCurrentLocation().read(); let manager = CLLocationManager.instances.last!
            XCTAssertEqual(manager.prompts, 0); XCTAssertEqual(manager.starts, 0); XCTAssertNil(manager.delegate)
            XCTAssertEqual(result.state.accessIssue, enabled ? "permission_missing" : "services_disabled")
        }
    }
    @MainActor func testPermissionSheetDismissalWaitsForActive() async throws {
        setup(.notDetermined); let reader = PhoneCurrentLocation(); let work = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.prompts == 1 }; let manager = CLLocationManager.instances.last!
        UIApplication.shared.applicationState = .inactive; manager.authorize(.authorizedWhenInUse); XCTAssertEqual(manager.starts, 0)
        UIApplication.shared.applicationState = .active; try await wait { manager.starts == 1 }
        reader.cancel(); await cancelled(work)
    }
    @MainActor func testGeocodeFailureKeepsValidatedFixEvidence() async throws {
        setup(); let reader = PhoneCurrentLocation(); let work = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; CLLocationManager.instances.last!.send([.init()])
        CLGeocoder.instances.last!.callback?(nil, CLError(.network)); let result = try await work.value
        XCTAssertEqual(result.failure, .placeNameUnavailable); XCTAssertNil(result.state.accessIssue); XCTAssertTrue(try result.json().contains("validated_recent"))
    }
    @MainActor func testPermissionTimeoutHasNoCoordinates() async throws {
        setup(.notDetermined); let reader = PhoneCurrentLocation(sleep: { _ in try await Task.sleep(nanoseconds: 10_000_000) })
        let result = try await reader.read(); XCTAssertEqual(result.failure, .permissionCancelled)
        XCTAssertEqual(CLLocationManager.instances.last?.starts, 0); XCTAssertTrue(CLGeocoder.instances.isEmpty)
    }
    @MainActor func testFixTimeoutStopsUpdating() async throws {
        setup(); let reader = PhoneCurrentLocation(sleep: { _ in try await Task.sleep(nanoseconds: 10_000_000) })
        let result = try await reader.read(); XCTAssertEqual(result.failure, .locationFixUnavailable)
        XCTAssertNil(CLLocationManager.instances.last!.delegate); XCTAssertEqual(CLLocationManager.instances.last?.stops, 1)
    }
    @MainActor func testGeocodeTimeoutDoesNotWaitForLateCallback() async throws {
        setup(); let reader = PhoneCurrentLocation(sleep: { nanos in try await Task.sleep(nanoseconds: nanos == 3_000_000_000 ? 10_000_000 : nanos) })
        let work = Task { try await reader.read() }; try await wait { CLLocationManager.instances.last?.starts == 1 }
        CLLocationManager.instances.last!.send([.init()]); let coder = CLGeocoder.instances.last!
        let result = try await work.value; XCTAssertEqual(result.failure, .placeNameUnavailable)
        coder.callback?([CLPlacemark()], nil); await Task.yield(); XCTAssertEqual(coder.cancels, 1)
    }
    @MainActor func testTaskCancellationBeforeQueuedGeocodeCallbackDiscardsResult() async throws {
        setup(); let reader = PhoneCurrentLocation(); let work = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; CLLocationManager.instances.last!.send([.init()])
        let coder = CLGeocoder.instances.last!; coder.callback?([CLPlacemark()], nil); work.cancel()
        await cancelled(work); XCTAssertEqual(coder.cancels, 1); XCTAssertNil(CLLocationManager.instances.last!.delegate)
    }
    @MainActor func testOldCallbackCannotCompleteNewRequest() async throws {
        setup(); let reader = PhoneCurrentLocation(); let old = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let first = CLLocationManager.instances.last!
        first.send([.init()]); let coder = CLGeocoder.instances.last!; reader.cancel(); await cancelled(old)
        let new = Task { try await reader.read() }; try await wait { CLLocationManager.instances.last !== first && CLLocationManager.instances.last?.starts == 1 }
        coder.callback?([CLPlacemark()], nil); await Task.yield()
        XCTAssertNotNil(CLLocationManager.instances.last!.delegate); reader.cancel(); await cancelled(new)
    }
    @MainActor func testBackgroundAndRevocationDiscardGeocodedPlace() async throws {
        for revoke in [false, true] {
            setup(); let reader = PhoneCurrentLocation(); let work = Task { try await reader.read() }
            try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
            manager.send([.init()]); let coder = CLGeocoder.instances.last!
            if revoke { manager.authorize(.denied) } else { UIApplication.shared.applicationState = .background }
            coder.callback?([CLPlacemark()], nil); let result = try await work.value
            XCTAssertNil(result.region); XCTAssertEqual(coder.cancels, 1)
        }
    }
    @MainActor func testTransientLocationUnknownContinuesButTerminalFailureStops() async throws {
        setup(); let reader = PhoneCurrentLocation(); let work = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
        manager.delegate?.locationManager(manager, didFailWithError: CLError(.locationUnknown)); XCTAssertNotNil(manager.delegate)
        manager.delegate?.locationManager(manager, didFailWithError: CLError(.network)); let result = try await work.value
        XCTAssertEqual(result.failure, .locationFixUnavailable); XCTAssertNil(manager.delegate)
    }
    @MainActor func testOverlappingReadCannotReplaceActiveManager() async throws {
        setup(); let reader = PhoneCurrentLocation(); let work = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
        do { _ = try await reader.read(); XCTFail("overlap") } catch {}
        XCTAssertTrue(CLLocationManager.instances.last === manager); XCTAssertNotNil(manager.delegate)
        reader.cancel(); await cancelled(work)
    }
    @MainActor func testCancelDuringServiceProbeCannotLaterPromptOrStartGPS() async throws {
        setup(.notDetermined)
        let entered = expectation(description: "service probe"), gate = DispatchSemaphore(value: 0)
        CLLocationManager.serviceProbe = { entered.fulfill(); gate.wait() }
        let reader = PhoneCurrentLocation(), work = Task { try await reader.read() }
        await fulfillment(of: [entered], timeout: 2)
        reader.cancel(); gate.signal(); await cancelled(work)
        XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    @MainActor func testServiceProbeIsPartOfExclusiveQueryOwnership() async throws {
        setup()
        let entered = expectation(description: "service probe"), gate = DispatchSemaphore(value: 0)
        CLLocationManager.serviceProbe = { entered.fulfill(); gate.wait() }
        let reader = PhoneCurrentLocation(), work = Task { try await reader.read() }
        await fulfillment(of: [entered], timeout: 2)
        do { _ = try await reader.read(); XCTFail("overlap during probe") } catch {}
        reader.cancel(); gate.signal(); await cancelled(work)
        XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
}
