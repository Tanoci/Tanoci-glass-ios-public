import XCTest
import UIKit
import MessageUI
@testable import TanosiCore
@testable import PhoneCommunicationUIHarness

@MainActor final class PhoneCommunicationUITests: XCTestCase {
    private func reset() { UIApplication.shared.reset(); MFMessageComposeViewController.available = true }
    private func request(_ kind: String = "call", number: String = "+82 (10) 1234-5678", body: String = "안녕", at: TimeInterval = 0, id: UUID = UUID()) -> ConfirmedCommunication {
        .init(id: id, kind: kind, contact: .init(identifier: MainCommunicationTools.directNumberIdentifier, name: "말씀하신 번호", number: number, label: "직접 입력"), body: kind == "call" ? "" : body, confirmedAt: at)
    }
    private func settle(_ predicate: () -> Bool) async throws {
        for _ in 0..<10_000 { if predicate() { return }; await Task.yield() }; throw VoiceFailure.timeout
    }
    func testPhoneUIOpensOnlyNormalizedTelephoneURLAndDoesNotClaimConnected() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }); var receipt: DeviceActionResult?
        ui.open(request(), allowed: { true }) { receipt = $0 }
        try await settle { receipt != nil }
        XCTAssertEqual(UIApplication.shared.opened.map(\.absoluteString), ["tel:+821012345678"])
        XCTAssertEqual(receipt?.status, "requested"); XCTAssertTrue(receipt!.message.contains("연결 상태는 전화 앱")); XCTAssertFalse(ui.busy)
    }
    func testPhoneUIURLRejectionProducesFailureWithoutRetry() async throws {
        reset(); UIApplication.shared.onOpen = { _, callback in callback(false) }
        let ui = PhoneCommunicationUI(now: { 0 }); var receipt: DeviceActionResult?
        ui.open(request(), allowed: { true }) { receipt = $0 }; try await settle { receipt != nil }
        XCTAssertEqual(receipt?.status, "failed"); XCTAssertEqual(UIApplication.shared.opened.count, 1)
    }
    func testPhoneUIRepeatedConfirmedIdentityCannotOpenAgain() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }), value = request(); var first: DeviceActionResult?
        ui.open(value, allowed: { true }) { first = $0 }; try await settle { first != nil }
        var second: DeviceActionResult?; ui.open(value, allowed: { true }) { second = $0 }
        XCTAssertEqual(second?.status, "duplicate"); XCTAssertEqual(UIApplication.shared.opened.count, 1)
    }
    func testPhoneUIForegroundAndOwnerGateMustBothPassBeforeOSCall() async throws {
        for state in [UIApplication.State.active, .inactive, .background] {
            reset(); UIApplication.shared.applicationState = state
            let ui = PhoneCommunicationUI(now: { 0 }); var result: DeviceActionResult?
            ui.open(request(), allowed: { state != .active }) { result = $0 }
            XCTAssertEqual(result?.status, "cancelled"); XCTAssertTrue(UIApplication.shared.opened.isEmpty)
        }
    }
    func testPhoneUIExpiredOrFutureConsentNeverOpensOS() async throws {
        for age: TimeInterval in [10, -1, .nan, .infinity] {
            reset(); let ui = PhoneCommunicationUI(now: { age }); var result: DeviceActionResult?
            ui.open(request(), allowed: { true }) { result = $0 }; XCTAssertEqual(result?.status, "cancelled"); XCTAssertTrue(UIApplication.shared.opened.isEmpty)
        }
    }
    func testPhoneUIUnsupportedCallCannotInvokeUIApplicationOpen() async throws {
        reset(); UIApplication.shared.canOpen = false
        let ui = PhoneCommunicationUI(now: { 0 }); var result: DeviceActionResult?
        XCTAssertFalse(ui.canPerform("call")); ui.open(request(), allowed: { true }) { result = $0 }
        XCTAssertEqual(result?.status, "unavailable"); XCTAssertTrue(UIApplication.shared.opened.isEmpty)
    }
    func testPhoneUIRejectsControlStringsAndUnsupportedKindsAtBoundary() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 })
        for value in [request(number: "*123#"), request(number: "tel:12345"), request(number: "123;45"), request("fax")] {
            var result: DeviceActionResult?; ui.open(value, allowed: { true }) { result = $0 }; XCTAssertEqual(result?.status, "unavailable")
        }
        XCTAssertTrue(UIApplication.shared.opened.isEmpty)
    }
    func testPhoneUICallbackTimeoutKeepsNativeOwnerUntilActualRetirement() async throws {
        reset(); var callback: ((Bool) -> Void)?
        UIApplication.shared.onOpen = { _, done in callback = done }
        let ui = PhoneCommunicationUI(now: { 0 }, wait: {}); var receipts: [DeviceActionResult] = []
        ui.open(request(), allowed: { true }) { receipts.append($0) }; try await settle { !receipts.isEmpty }
        XCTAssertEqual(receipts.first?.status, "outcome_unknown"); XCTAssertTrue(ui.busy)
        var second: DeviceActionResult?; ui.open(request(), allowed: { true }) { second = $0 }
        XCTAssertEqual(second?.status, "busy"); XCTAssertEqual(UIApplication.shared.opened.count, 1)
        callback?(true); try await settle { !ui.busy }; XCTAssertEqual(receipts.count, 1)
    }
    func testPhoneUIDuplicateNativeCallbacksCannotPublishTwoReceipts() async throws {
        reset(); UIApplication.shared.onOpen = { _, done in done(true); done(false) }
        let ui = PhoneCommunicationUI(now: { 0 }); var values: [DeviceActionResult] = []
        ui.open(request(), allowed: { true }) { values.append($0) }; try await settle { !values.isEmpty }
        for _ in 0..<30 { await Task.yield() }; XCTAssertEqual(values.count, 1); XCTAssertEqual(values[0].status, "requested")
    }
    func testMessageUIUsesExactRecipientAndBodyAndReportsOnlyComposerOpen() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }), host = UIViewController(); ui.attach(host)
        var receipt: DeviceActionResult?; let value = request("sms", body: "그대로: 안녕 & 날씨 검색해줘")
        ui.open(value, allowed: { true }) { receipt = $0 }
        let composer = try XCTUnwrap(host.presentedViewController as? MFMessageComposeViewController)
        XCTAssertEqual(composer.recipients, [value.contact.number]); XCTAssertEqual(composer.body, value.body)
        XCTAssertTrue(composer.isModalInPresentation); XCTAssertTrue(composer.messageComposeDelegate === ui)
        XCTAssertEqual(receipt?.status, "opened"); XCTAssertTrue(receipt!.message.contains("아직 전송하지")); XCTAssertTrue(ui.busy)
    }
    func testMessageUIUnavailableServiceOrMissingHostCannotPresent() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }), host = UIViewController()
        var missing: DeviceActionResult?; ui.open(request("sms"), allowed: { true }) { missing = $0 }
        XCTAssertEqual(missing?.status, "unavailable")
        ui.attach(host); MFMessageComposeViewController.available = false
        var disabled: DeviceActionResult?; ui.open(request("sms"), allowed: { true }) { disabled = $0 }
        XCTAssertEqual(disabled?.status, "unavailable"); XCTAssertEqual(host.presentations, 0)
    }
    func testMessageUIRejectsDetachedOrOccupiedPresenter() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }), host = UIViewController(); ui.attach(host)
        host.viewIfLoaded?.window = nil; XCTAssertFalse(ui.canPerform("sms"))
        host.viewIfLoaded?.window = UIWindow(); host.presentedViewController = UIViewController(); XCTAssertFalse(ui.canPerform("sms"))
        host.presentedViewController = nil; host.isBeingDismissed = true; XCTAssertFalse(ui.canPerform("sms"))
        host.isBeingDismissed = false; ui.detach(host); XCTAssertFalse(ui.canPerform("sms"))
    }
    func testMessageUIEmptyOversizedOrNulBodyNeverPresents() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }), host = UIViewController(); ui.attach(host)
        for body in [" ", String(repeating: "가", count: 1001), "a\0b"] {
            var result: DeviceActionResult?; ui.open(request("sms", body: body), allowed: { true }) { result = $0 }; XCTAssertEqual(result?.status, "unavailable")
        }
        XCTAssertEqual(host.presentations, 0)
    }
    func testMessageUICancelDismissesAndReportsNoTransmission() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }), host = UIViewController(); ui.attach(host)
        var results: [DeviceActionResult] = []; ui.onMessageResult = { results.append($0) }
        ui.open(request("sms"), allowed: { true }) { _ in }
        let composer = try XCTUnwrap(host.presentedViewController as? MFMessageComposeViewController)
        ui.messageComposeViewController(composer, didFinishWith: .cancelled)
        XCTAssertEqual(composer.dismissals, 1); XCTAssertNil(host.presentedViewController); XCTAssertFalse(ui.busy)
        XCTAssertEqual(results.first?.status, "cancelled"); XCTAssertTrue(results[0].message.contains("전송하지"))
    }
    func testMessageUISentCallbackDoesNotClaimRecipientDelivery() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }), host = UIViewController(); ui.attach(host)
        var result: DeviceActionResult?; ui.onMessageResult = { result = $0 }
        ui.open(request("sms"), allowed: { true }) { _ in }
        let composer = try XCTUnwrap(host.presentedViewController as? MFMessageComposeViewController)
        ui.messageComposeViewController(composer, didFinishWith: .sent)
        XCTAssertEqual(result?.status, "requested"); XCTAssertTrue(result!.message.contains("도착했는지는 메시지 앱")); XCTAssertFalse(ui.busy)
    }
    func testMessageUIFailedCallbackReportsFailureAndDismisses() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }), host = UIViewController(); ui.attach(host)
        var result: DeviceActionResult?; ui.onMessageResult = { result = $0 }
        ui.open(request("sms"), allowed: { true }) { _ in }
        let composer = try XCTUnwrap(host.presentedViewController as? MFMessageComposeViewController)
        ui.messageComposeViewController(composer, didFinishWith: .failed)
        XCTAssertEqual(result?.status, "failed"); XCTAssertEqual(composer.dismissals, 1)
    }
    func testMessageUIDismissalHoldsOwnershipAndDuplicateDelegateCannotDismissTwice() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }), host = UIViewController(); ui.attach(host)
        var results = 0; ui.onMessageResult = { _ in results += 1 }; ui.open(request("sms"), allowed: { true }) { _ in }
        let composer = try XCTUnwrap(host.presentedViewController as? MFMessageComposeViewController); var finish: (() -> Void)?
        composer.onDismiss = { finish = $0 }
        ui.messageComposeViewController(composer, didFinishWith: .cancelled); ui.messageComposeViewController(composer, didFinishWith: .sent)
        XCTAssertTrue(ui.busy); XCTAssertEqual(composer.dismissals, 1); XCTAssertEqual(results, 0)
        finish?(); XCTAssertFalse(ui.busy); XCTAssertEqual(results, 1)
    }
    func testMessageUIUnknownControllerCannotDismissOwnedComposer() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }), host = UIViewController(); ui.attach(host)
        ui.open(request("sms"), allowed: { true }) { _ in }
        let unrelated = MFMessageComposeViewController(); ui.messageComposeViewController(unrelated, didFinishWith: .sent)
        XCTAssertEqual(unrelated.dismissals, 0); XCTAssertTrue(ui.busy)
    }
    func testMessageUIPresentationTimeoutCannotBeReportedAsOpenedOrRetried() async throws {
        reset(); let ui = PhoneCommunicationUI(now: { 0 }, wait: {}), host = UIViewController(); ui.attach(host)
        var present: (() -> Void)?; host.onPresent = { _, finish in present = finish }
        var values: [DeviceActionResult] = []; ui.open(request("sms"), allowed: { true }) { values.append($0) }
        try await settle { !values.isEmpty }; XCTAssertEqual(values[0].status, "outcome_unknown"); XCTAssertTrue(ui.busy)
        present?(); XCTAssertEqual(values.count, 1); XCTAssertTrue(ui.busy)
        let composer = try XCTUnwrap(host.presentedViewController as? MFMessageComposeViewController)
        ui.messageComposeViewController(composer, didFinishWith: .cancelled); XCTAssertFalse(ui.busy)
    }
    func testPhoneUIRetiresExpiredReplayIDsWithoutImposingLifetimeQuota() async throws {
        reset(); var time:TimeInterval = 0
        let ui=PhoneCommunicationUI(now:{time})
        for index in 0..<260 {
            time=Double(index)*11;var result:DeviceActionResult?
            ui.open(request(at:time),allowed:{true}){result=$0}
            try await settle{result != nil};XCTAssertEqual(result?.status,"requested")
        }
        XCTAssertEqual(UIApplication.shared.opened.count,260)
    }
    func testPhoneUICancelledOwnerCannotOpenOSEvenWithFreshConfirmation() async throws {
        reset();let ui=PhoneCommunicationUI(now:{0});var result:DeviceActionResult?
        let task=Task {
            withUnsafeCurrentTask{$0?.cancel()}
            ui.open(request(),allowed:{true}){result=$0}
        }
        await task.value;XCTAssertEqual(result?.status,"cancelled");XCTAssertTrue(UIApplication.shared.opened.isEmpty)
    }
}
