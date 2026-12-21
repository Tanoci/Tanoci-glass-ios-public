import XCTest
import Contacts
import UIKit
@testable import ContactPermissionHarness

@MainActor final class ContactPermissionTests: XCTestCase {
    func reset(_ status: CNAuthorizationStatus = .notDetermined) {
        CNContactStore.status = status; CNContactStore.instances = []
        UIApplication.shared.applicationState = .active
    }
    func settle(_ model: PhoneContactPermissionSettings) async {
        for _ in 0..<1000 {
            if !model.busy { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Permission operation did not settle")
    }
    func testRefreshMapsAllStatesWithoutInstantiatingStoreOrPrompting() async {
        reset(); let model = PhoneContactPermissionSettings()
        let cases: [(CNAuthorizationStatus, PhoneContactPermissionSettings.State)] = [(.notDetermined, .undecided), (.authorized, .allowed), (.limited, .limited), (.denied, .denied), (.restricted, .restricted), (.future, .unknown)]
        for (raw, expected) in cases { CNContactStore.status = raw; model.refresh(); XCTAssertEqual(model.state, expected) }
        XCTAssertTrue(CNContactStore.instances.isEmpty)
    }
    func testOnlyExplicitUndecidedRequestPrompts() async {
        reset(); let model = PhoneContactPermissionSettings(); model.refresh()
        XCTAssertTrue(CNContactStore.instances.isEmpty)
        model.request(); XCTAssertEqual(CNContactStore.instances.count, 1)
        XCTAssertEqual(CNContactStore.instances[0].prompts, 1); XCTAssertTrue(model.busy); model.cancel()
    }
    func testAlreadyDecidedDoesNotPromptAgain() async {
        for raw in [CNAuthorizationStatus.authorized, .limited, .denied, .restricted, .future] {
            reset(raw); let model = PhoneContactPermissionSettings(); model.request()
            XCTAssertTrue(CNContactStore.instances.isEmpty); XCTAssertFalse(model.busy)
        }
    }
    func testBoolTrueCannotOverrideDeniedOSState() async {
        reset(); let model = PhoneContactPermissionSettings(); model.request()
        CNContactStore.status = .denied; CNContactStore.instances[0].completion?(true, nil)
        await settle(model); XCTAssertEqual(model.state, .denied); XCTAssertFalse(model.state.permitted)
    }
    func testLimitedResultRemainsLimited() async {
        reset(); let model = PhoneContactPermissionSettings(); model.request()
        CNContactStore.status = .limited; CNContactStore.instances[0].completion?(true, nil)
        await settle(model); XCTAssertEqual(model.state, .limited); XCTAssertTrue(model.state.permitted)
    }
    func testPermissionPromptInactiveStillAcceptsActualGrant() async {
        reset(); let model = PhoneContactPermissionSettings(); model.request()
        UIApplication.shared.applicationState = .inactive; CNContactStore.status = .authorized
        CNContactStore.instances[0].completion?(true, nil)
        await settle(model); XCTAssertEqual(model.state, .allowed)
    }
    func testBackgroundCannotStartOrPublishPermission() async {
        reset(); let model = PhoneContactPermissionSettings()
        UIApplication.shared.applicationState = .background; model.request(); XCTAssertTrue(CNContactStore.instances.isEmpty)
        UIApplication.shared.applicationState = .active; model.request()
        UIApplication.shared.applicationState = .background; CNContactStore.status = .authorized
        CNContactStore.instances[0].completion?(true, nil)
        await settle(model); XCTAssertEqual(model.state, .undecided)
    }
    func testInactiveCannotStartPermissionRequest() async {
        reset(); let model = PhoneContactPermissionSettings(); UIApplication.shared.applicationState = .inactive
        model.request(); XCTAssertTrue(CNContactStore.instances.isEmpty)
    }
    func testErrorDisplaysFailureWithoutGuessingGrant() async {
        reset(); let model = PhoneContactPermissionSettings(); model.request()
        CNContactStore.instances[0].completion?(false, NSError(domain: "private error", code: 99))
        await settle(model); XCTAssertEqual(model.state, .undecided); XCTAssertNotNil(model.message)
        XCTAssertFalse(model.message!.contains("private error"))
    }
    func testDoubleTapAndRefreshCannotReplacePendingOwner() async {
        reset(); let model = PhoneContactPermissionSettings(); model.request(); model.request(); model.refresh()
        XCTAssertEqual(CNContactStore.instances.count, 1); model.cancel()
    }
    func testCancelledOldCallbackCannotFinishNewRequest() async {
        reset(); let model = PhoneContactPermissionSettings(); model.request()
        let first = CNContactStore.instances[0]; model.cancel(); model.request()
        first.completion?(true, nil); try? await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertTrue(model.busy); XCTAssertEqual(model.state, .undecided)
        CNContactStore.status = .limited; CNContactStore.instances[1].completion?(true, nil)
        await settle(model); XCTAssertEqual(model.state, .limited)
    }
    func testUnansweredRequestTimesOutAndLateCallbackIsIgnored() async {
        reset(); let model = PhoneContactPermissionSettings(timeoutNanoseconds: 50_000_000); model.request()
        await settle(model); XCTAssertTrue(model.message?.contains("시간") == true)
        CNContactStore.status = .authorized; CNContactStore.instances[0].completion?(true, nil)
        try? await Task.sleep(nanoseconds: 10_000_000); XCTAssertEqual(model.state, .undecided)
        model.refresh(); XCTAssertEqual(model.state, .allowed); XCTAssertNil(model.message)
    }
    func testReturningFromSettingsReadsRevocation() async {
        reset(.authorized); let model = PhoneContactPermissionSettings(); model.refresh()
        CNContactStore.status = .denied; model.refresh(); XCTAssertEqual(model.state, .denied)
    }
    func testCallbackOnWorkerQueueMarshalsToMainActor() async {
        reset(); let model = PhoneContactPermissionSettings(); model.request()
        let callback = CNContactStore.instances[0].completion!; CNContactStore.status = .limited
        await Task.detached { callback(true, nil) }.value
        await settle(model); XCTAssertEqual(model.state, .limited)
    }
}
