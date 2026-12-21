import XCTest
@testable import TanosiCore

final class PermissionPromptPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let version = "1.4.0 (120)"

    private func states(_ value: AppPermissionState,
                        _ overrides: [AppPermissionKind: AppPermissionState] = [:]) -> [AppPermissionKind: AppPermissionState] {
        var result = Dictionary(uniqueKeysWithValues: AppPermissionKind.allCases.map { ($0, value) })
        result.merge(overrides) { _, new in new }
        return result
    }

    func testNewInstallShowsRequestScreenAndAsksEverythingInOrder() {
        let all = states(.notDetermined)
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: all, record: .init(), appVersion: version, now: now), .request)
        XCTAssertEqual(PermissionPromptPolicy.pendingRequests(states: all), AppPermissionKind.allCases.filter(\.isRequestable))
        XCTAssertEqual(PermissionPromptPolicy.pendingRequests(states: all).prefix(4),
                       [.notifications, .location, .bluetooth, .microphone])
    }

    func testExistingUserWithEverythingGrantedSeesNothing() {
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: states(.granted), record: .init(), appVersion: version, now: now), .skip)
    }

    func testExistingUserIsAskedOnlyTheUndecidedPermissions() {
        let mixed = states(.granted, [.contacts: .notDetermined, .camera: .denied, .alarms: .notDetermined])
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: mixed, record: .init(), appVersion: version, now: now), .request)
        XCTAssertEqual(PermissionPromptPolicy.pendingRequests(states: mixed), [.contacts, .alarms])
    }

    func testOnlyDeniedLeftShowsNoticeOnce() {
        let denied = states(.granted, [.location: .denied])
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: denied, record: .init(), appVersion: version, now: now), .deniedNotice)
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: denied, record: .init(shown: true), appVersion: version, now: now), .skip)
    }

    func testClosedScreenWaitsSevenDaysOrNextVersion() {
        let pending = states(.granted, [.photos: .notDetermined])
        let closed = PermissionPromptRecord(dismissedAt: now, dismissedVersion: version, shown: true)
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: pending, record: closed, appVersion: version,
                                                           now: now.addingTimeInterval(6 * 86_400)), .skip)
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: pending, record: closed, appVersion: version,
                                                           now: now.addingTimeInterval(7 * 86_400)), .request)
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: pending, record: closed, appVersion: "1.4.1 (121)",
                                                           now: now.addingTimeInterval(60)), .request)
    }

    func testClockMovedBackDoesNotHideTheScreenForever() {
        let pending = states(.granted, [.photos: .notDetermined])
        let closed = PermissionPromptRecord(dismissedAt: now, dismissedVersion: version, shown: true)
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: pending, record: closed, appVersion: version,
                                                           now: now.addingTimeInterval(-60)), .request)
    }

    func testSignUpAlwaysShowsTheScreenEvenWhenTheDeviceDecidedEverything() {
        let closed = PermissionPromptRecord(dismissedAt: now, dismissedVersion: version, shown: true)
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: states(.granted), record: closed, appVersion: version,
                                                           now: now, firstEntry: true), .request)
        XCTAssertEqual(PermissionPromptPolicy.pendingRequests(states: states(.granted)), [])
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: states(.granted, [.contacts: .denied]), record: closed,
                                                           appVersion: version, now: now, firstEntry: true), .deniedNotice)
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: states(.granted, [.camera: .notDetermined]), record: closed,
                                                           appVersion: version, now: now, firstEntry: true), .request)
    }

    func testSettingsOnlyPermissionsAreListedButNeverAsked() {
        let all = states(.notDetermined)
        XCTAssertTrue(PermissionPromptPolicy.listed(states: all).contains(.liveActivities))
        XCTAssertFalse(PermissionPromptPolicy.pendingRequests(states: all).contains(.liveActivities))
        XCTAssertFalse(PermissionPromptPolicy.pendingRequests(states: all).contains(.backgroundRefresh))
        // Turned off in Settings: the denied notice, like any other denied permission.
        let off = states(.granted, [.backgroundRefresh: .denied])
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: off, record: .init(), appVersion: version, now: now), .deniedNotice)
    }

    func testUnavailablePermissionsAreNeitherListedNorAsked() {
        let old = states(.notDetermined, [.alarms: .unavailable])
        XCTAssertFalse(PermissionPromptPolicy.listed(states: old).contains(.alarms))
        XCTAssertFalse(PermissionPromptPolicy.pendingRequests(states: old).contains(.alarms))
        let restrictedOnly = states(.granted, [.camera: .unavailable])
        XCTAssertEqual(PermissionPromptPolicy.presentation(states: restrictedOnly, record: .init(), appVersion: version, now: now), .skip)
    }
}
