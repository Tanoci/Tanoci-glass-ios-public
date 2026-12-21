import XCTest
import CoreLocation
import UIKit
import TanosiCore
@testable import PhoneLocationStateHarness

final class PhoneLocationStateTests: XCTestCase {
    @MainActor func testAlwaysPreciseReportsPermissionWithoutCoordinateClaim() async throws {
        CLLocationManager.configure(true, .authorizedAlways); UIApplication.shared.applicationState = .active
        let value = try await PhoneLocationState.read { false }
        XCTAssertEqual(value.permission, .precise); XCTAssertTrue(value.backgroundGranted)
        XCTAssertTrue(value.foreground); XCTAssertFalse(value.sessionReady); XCTAssertNil(value.accessIssue)
        XCTAssertTrue(try value.json().contains("not_checked")); XCTAssertEqual(CLLocationManager.reads.0, 1)
        XCTAssertEqual(CLLocationManager.reads.1, 1)
    }
    @MainActor func testReducedWhenInUseDoesNotClaimPreciseOrBackground() async throws {
        CLLocationManager.configure(true, .authorizedWhenInUse, .reducedAccuracy); UIApplication.shared.applicationState = .active
        let value = try await PhoneLocationState.read { false }
        XCTAssertEqual(value.permission, .approximate); XCTAssertFalse(value.backgroundGranted)
        XCTAssertFalse(value.canRequestPermission)
    }
    @MainActor func testUndeterminedReportsPromptAvailabilityWithoutPrompting() async throws {
        CLLocationManager.configure(true, .notDetermined); UIApplication.shared.applicationState = .active
        let value = try await PhoneLocationState.read { false }
        XCTAssertEqual(value.permission, .notGranted); XCTAssertTrue(value.canRequestPermission)
        XCTAssertEqual(value.accessIssue, "permission_missing")
    }
    @MainActor func testDeniedWithServicesEnabledDoesNotOfferAnotherPrompt() async throws {
        CLLocationManager.configure(true, .denied); UIApplication.shared.applicationState = .active
        let value = try await PhoneLocationState.read { false }
        XCTAssertEqual(value.permission, .notGranted); XCTAssertFalse(value.canRequestPermission)
        XCTAssertEqual(value.accessIssue, "permission_missing")
    }
    @MainActor func testGloballyDisabledCannotBeReadAsAppPermissionDenial() async throws {
        CLLocationManager.configure(false, .denied); UIApplication.shared.applicationState = .active
        let value = try await PhoneLocationState.read { false }
        XCTAssertEqual(value.permission, .unknown); XCTAssertFalse(value.canRequestPermission)
        XCTAssertEqual(value.accessIssue, "services_disabled")
    }
    @MainActor func testRestrictedHasNoPromptAvailability() async throws {
        CLLocationManager.configure(true, .restricted); UIApplication.shared.applicationState = .active
        let value = try await PhoneLocationState.read { false }
        XCTAssertEqual(value.permission, .notGranted); XCTAssertFalse(value.canRequestPermission)
    }
    @MainActor func testForegroundAndCurrentSessionAreReadForEachRequest() async throws {
        CLLocationManager.configure(true, .authorizedWhenInUse); UIApplication.shared.applicationState = .background
        let first = try await PhoneLocationState.read { false }
        XCTAssertFalse(first.foreground); XCTAssertEqual(first.accessIssue, "background_access_required")
        let second = try await PhoneLocationState.read { true }
        XCTAssertTrue(second.sessionReady); XCTAssertNil(second.accessIssue)
        UIApplication.shared.applicationState = .inactive
        let third = try await PhoneLocationState.read { false }
        XCTAssertFalse(third.foreground); XCTAssertEqual(third.accessIssue, "background_access_required")
    }
    @MainActor func testAlreadyCancelledRequestDoesNotReadSystemOrInvokeOwner() async throws {
        CLLocationManager.configure(true, .authorizedAlways); UIApplication.shared.applicationState = .active
        let task = Task { @MainActor in try await PhoneLocationState.read { XCTFail("owner read after cancellation"); return true } }
        task.cancel()
        do { _ = try await task.value; XCTFail("accepted cancelled read") } catch is CancellationError { }
        XCTAssertEqual(CLLocationManager.reads.0, 0); XCTAssertEqual(CLLocationManager.reads.1, 0)
    }
}
