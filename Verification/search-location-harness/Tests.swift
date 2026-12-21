import Foundation
import XCTest
import CoreLocation
import UIKit
import TanosiCore
@testable import SearchLocationHarness

@MainActor final class SearchLocationTests: XCTestCase {
    private func access() -> ConversationReadAccess {
        let access = ConversationReadAccess(foreground:{UIApplication.shared.applicationState == .active},background:{UIApplication.shared.applicationState == .background})
        access.bind(UUID()); return access
    }
    func testOwnedBackgroundAlwaysSearchReturnsRegionAndRetiresUpdates() async throws {
        setup(.authorizedAlways); let access = access(); UIApplication.shared.applicationState = .background
        let reader = PhoneSearchLocation(access:access), task = Task {try await reader.read()}
        try await wait {CLLocationManager.instances.last?.starts == 1}; let manager = CLLocationManager.instances.last!
        XCTAssertTrue(manager.allowsBackgroundLocationUpdates); manager.send([.init()]); CLGeocoder.instances.last!.callback?([CLPlacemark()],nil)
        let result = try await task.value
        XCTAssertNotNil(result.origin); XCTAssertEqual(result.location.region?.countryCode,"KR")
        XCTAssertFalse(result.location.state.foreground); XCTAssertFalse(result.location.state.sessionReady)
        XCTAssertFalse(manager.allowsBackgroundLocationUpdates); XCTAssertNil(manager.delegate); XCTAssertEqual(manager.prompts,0)
    }
    func testBackgroundWhenInUseNeverStartsSearchGPSOrPrompts() async throws {
        setup(); let access = access(); UIApplication.shared.applicationState = .background
        let result = try await PhoneSearchLocation(access:access).read()
        XCTAssertNil(result.origin); XCTAssertNil(result.location.region)
        XCTAssertEqual(result.location.state.accessIssue,"background_access_required")
        XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.starts == 0 && $0.prompts == 0})
    }
    func testExplicitNearbySearchRequestsPermissionThenWaitsForForeground() async throws {
        setup(.notDetermined)
        let reader = PhoneSearchLocation(requestPermissionIfNeeded: true)
        let task = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.prompts == 1 }
        let manager = CLLocationManager.instances.last!
        UIApplication.shared.applicationState = .inactive
        manager.authorize(.authorizedWhenInUse)
        XCTAssertEqual(manager.starts, 0)
        UIApplication.shared.applicationState = .active
        try await wait { manager.starts == 1 }
        manager.send([.init()])
        CLGeocoder.instances.last!.callback?([CLPlacemark()], nil)
        let result = try await task.value
        XCTAssertNotNil(result.origin)
        XCTAssertEqual(result.location.region?.countryCode, "KR")
    }
    func testExplicitNearbySearchRespectsPermissionDenial() async throws {
        setup(.notDetermined)
        let reader = PhoneSearchLocation(requestPermissionIfNeeded: true)
        let task = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.prompts == 1 }
        let manager = CLLocationManager.instances.last!
        manager.authorize(.denied)
        let result = try await task.value
        XCTAssertNil(result.origin)
        XCTAssertEqual(manager.starts, 0)
        XCTAssertEqual(result.location.state.accessIssue, "permission_missing")
    }
    func testStoppedVoiceCannotReturnPendingSearchFixEvenAfterForeground() async throws {
        setup(.authorizedAlways); let access = access(); UIApplication.shared.applicationState = .background
        let reader = PhoneSearchLocation(access:access), task = Task {try await reader.read()}
        try await wait {CLLocationManager.instances.last?.starts == 1}; let manager = CLLocationManager.instances.last!
        access.bind(nil); UIApplication.shared.applicationState = .active; manager.send([.init()])
        let result = try await task.value; XCTAssertNil(result.origin); XCTAssertNil(result.location.region)
        XCTAssertTrue(CLGeocoder.instances.isEmpty); XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
    }
    func testReplacementVoiceCannotAdoptPendingSearchGeocoder() async throws {
        setup(.authorizedAlways); let access = access(), reader = PhoneSearchLocation(access:access), task = Task {try await reader.read()}
        try await wait {CLLocationManager.instances.last?.starts == 1}; CLLocationManager.instances.last!.send([.init()])
        access.bind(UUID()); CLGeocoder.instances.last!.callback?([CLPlacemark()],nil)
        let result = try await task.value; XCTAssertNil(result.origin); XCTAssertNil(result.location.region)
    }
    func testLockDuringOwnedAlwaysFixKeepsOriginalRequest() async throws {
        setup(.authorizedAlways); let access = access(), reader = PhoneSearchLocation(access:access), task = Task {try await reader.read()}
        try await wait {CLLocationManager.instances.last?.starts == 1}; UIApplication.shared.applicationState = .background
        CLLocationManager.instances.last!.send([.init()]); CLGeocoder.instances.last!.callback?([CLPlacemark()],nil)
        let result = try await task.value; XCTAssertNotNil(result.origin); XCTAssertNotNil(result.location.region)
    }
    func testPermissionDowngradeDuringBackgroundSearchRetiresListener() async throws {
        setup(.authorizedAlways); let access = access(); UIApplication.shared.applicationState = .background
        let reader = PhoneSearchLocation(access:access), task = Task {try await reader.read()}
        try await wait {CLLocationManager.instances.last?.starts == 1}; let manager = CLLocationManager.instances.last!
        manager.authorize(.authorizedWhenInUse); let result = try await task.value
        XCTAssertNil(result.origin); XCTAssertNil(manager.delegate); XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
    }
    private func setup(_ status: CLAuthorizationStatus = .authorizedWhenInUse, accuracy: CLAccuracyAuthorization = .fullAccuracy) {
        CLLocationManager.enabled = true; CLLocationManager.status = status; CLLocationManager.accuracy = accuracy; CLLocationManager.serviceProbe = nil
        CLLocationManager.instances = []; CLGeocoder.instances = []; UIApplication.shared.applicationState = .active
    }
    private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<2000 { if predicate() { return }; try await Task.sleep(nanoseconds:1_000_000) }
        XCTFail("missing callback setup"); throw CLError(.network)
    }
    private func cancelled(_ task: Task<PhoneSearchLocation.Snapshot,Error>) async {
        do { _ = try await task.value; XCTFail("cancelled lookup returned") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
    }
    func testSearchFreshFixAndPublicRegionRemainSeparate() async throws {
        setup(); let reader = PhoneSearchLocation(), task = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
        manager.send([.init(latitude:37.5,longitude:127)]); let coder = CLGeocoder.instances.last!
        coder.callback?([CLPlacemark()],nil); let result = try await task.value
        XCTAssertEqual(result.origin,try KakaoSearchOrigin(latitude:37.5,longitude:127)); XCTAssertEqual(result.location.region?.countryCode,"KR")
        XCTAssertEqual(result.hints,["대한민국 서울특별시 강남구 역삼동","테헤란로"])
        let json = try result.location.json(); XCTAssertFalse(json.contains("37.5")); XCTAssertFalse(json.contains("127"))
        XCTAssertEqual(coder.locale?.identifier,"ko_KR"); XCTAssertEqual(manager.prompts,0); XCTAssertNil(manager.delegate); XCTAssertEqual(coder.cancels,1)
    }
    func testSearchReducedAccuracyStillRequiresFreshMeasuredFix() async throws {
        setup(accuracy:.reducedAccuracy); let reader = PhoneSearchLocation(), task = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
        manager.send([.init(accuracy:251),.init(age:121),.init(age:-5),.init(latitude:0,longitude:0)])
        XCTAssertTrue(CLGeocoder.instances.isEmpty)
        let newer = CLLocation(latitude:37.6,longitude:127.1,accuracy:249,age:1)
        manager.send([newer,.init(latitude:37,longitude:126,age:20)])
        let coder = CLGeocoder.instances.last!; XCTAssertTrue(coder.location === newer)
        coder.callback?([CLPlacemark()],nil); let result = try await task.value
        XCTAssertEqual(result.origin?.latitude,37.6); XCTAssertEqual(result.location.state.permission,.approximate)
    }
    func testSearchDeniedUndeterminedDisabledAndBackgroundNeverPromptOrStart() async throws {
        for mode in 0..<4 {
            setup(mode == 0 ? .denied : mode == 1 ? .notDetermined : .authorizedWhenInUse)
            if mode == 2 { CLLocationManager.enabled = false }; if mode == 3 { UIApplication.shared.applicationState = .background }
            let result = try await PhoneSearchLocation().read(), manager = CLLocationManager.instances.last!
            XCTAssertNil(result.origin); XCTAssertNil(result.location.region); XCTAssertEqual(manager.starts,0); XCTAssertEqual(manager.prompts,0); XCTAssertNil(manager.delegate)
        }
    }
    func testSearchGeocodingFailureRetainsActualFixWithoutInventingRegion() async throws {
        setup(); let reader = PhoneSearchLocation(), task = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; CLLocationManager.instances.last!.send([.init()])
        CLGeocoder.instances.last!.callback?(nil,CLError(.network)); let result = try await task.value
        XCTAssertEqual(result.location.failure,.placeNameUnavailable); XCTAssertNil(result.location.region); XCTAssertTrue(result.hints.isEmpty)
        XCTAssertEqual(result.origin,try KakaoSearchOrigin(latitude:37,longitude:127))
    }
    func testSearchGeocodeTimeoutRetainsFixAndIgnoresLateCallback() async throws {
        setup(); let reader = PhoneSearchLocation(sleep:{ try await Task.sleep(nanoseconds:$0 == 3_000_000_000 ? 20_000_000 : $0) })
        let task = Task { try await reader.read() }; try await wait { CLLocationManager.instances.last?.starts == 1 }
        CLLocationManager.instances.last!.send([.init()]); let coder = CLGeocoder.instances.last!, callback = coder.callback
        let result = try await task.value; XCTAssertNotNil(result.origin); XCTAssertEqual(result.location.failure,.placeNameUnavailable)
        callback?([CLPlacemark()],nil); await Task.yield(); XCTAssertEqual(coder.cancels,1)
    }
    func testSearchFixTimeoutAndNetworkFailureNeverReturnCoordinates() async throws {
        for network in [false,true] {
            setup(); let reader = PhoneSearchLocation(sleep:{ try await Task.sleep(nanoseconds:network ? $0 : 20_000_000) })
            let task = Task { try await reader.read() }; try await wait { CLLocationManager.instances.last?.starts == 1 }
            let manager = CLLocationManager.instances.last!
            if network { manager.delegate?.locationManager(manager,didFailWithError:CLError(.network)) }
            let result = try await task.value; XCTAssertNil(result.origin); XCTAssertEqual(result.location.failure,.locationFixUnavailable)
            XCTAssertNil(manager.delegate); XCTAssertEqual(manager.stops,1)
        }
    }
    func testSearchCancellationRetiresNativeCallbacksAndDoesNotClearNewRequest() async throws {
        setup(); let reader = PhoneSearchLocation(), task = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
        manager.send([.init()]); let old = CLGeocoder.instances.last!, callback = old.callback
        task.cancel(); await cancelled(task); XCTAssertNil(manager.delegate)
        let next = Task { try await reader.read() }; try await wait { CLLocationManager.instances.last !== manager && CLLocationManager.instances.last?.starts == 1 }
        callback?([CLPlacemark()],nil); await Task.yield(); XCTAssertEqual(CLLocationManager.instances.last?.starts,1)
        CLLocationManager.instances.last!.send([.init(latitude:38,longitude:128)])
        CLGeocoder.instances.last!.callback?([CLPlacemark()],nil); let result = try await next.value; XCTAssertEqual(result.origin?.latitude,38)
    }
    func testSearchPermissionRevocationAndBackgroundDuringGeocodeDiscardFix() async throws {
        for background in [false,true] {
            setup(); let reader = PhoneSearchLocation(), task = Task { try await reader.read() }
            try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
            manager.send([.init()]); let callback = CLGeocoder.instances.last!.callback
            if background { UIApplication.shared.applicationState = .background } else { manager.authorize(.denied) }
            callback?([CLPlacemark()],nil); let result = try await task.value
            XCTAssertNil(result.origin); XCTAssertNil(result.location.region)
            if background { XCTAssertEqual(result.location.failure,.foregroundRequired) } else { XCTAssertEqual(result.location.state.accessIssue,"permission_missing") }
        }
    }
    func testSearchBusyRequestCannotCancelExistingNativeOwner() async throws {
        setup(); let reader = PhoneSearchLocation(), task = Task { try await reader.read() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
        do { _ = try await reader.read(); XCTFail("overlapping query admitted") } catch { XCTAssertEqual(error as? VoiceFailure,.busy) }
        XCTAssertEqual(CLLocationManager.instances.count,1); XCTAssertNotNil(manager.delegate)
        reader.cancel(); await cancelled(task)
    }
    func testSearchAlreadyCancelledTaskMakesNoNativeRequest() async throws {
        setup(); let reader = PhoneSearchLocation()
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await reader.read() }
        await cancelled(task); XCTAssertTrue(CLLocationManager.instances.isEmpty); XCTAssertTrue(CLGeocoder.instances.isEmpty)
    }
}
