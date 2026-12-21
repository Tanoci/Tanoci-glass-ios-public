import Foundation
import XCTest
import TanosiCore
import AlarmKit
import UIKit
@testable import ClockHarness

@MainActor final class ClockTests:XCTestCase {
    private func request(_ timer:Bool=true)->ClockRequest {ClockRequest(kind:timer ? "timer":"alarm",value:timer ? "300":"07:30",label:timer ? "타노시 타이머":"타노시 알람")!}
    private func setup()->(PhoneClockScheduler,AlarmManager) {
        let os=AlarmManager.shared;os.reset();UIApplication.shared.applicationState = .active
        return (.init(port:PhoneAlarmKitPort(),available:{UIApplication.shared.applicationState == .active}),os)
    }
    func testNativeTimerUsesDurationAndCountdownPresentations() async throws {
        let (s,os)=setup();try await s.prepareAccess();let result=try await s.schedule(request())
        XCTAssertEqual(result,.scheduled);XCTAssertEqual(os.scheduleCalls,1);XCTAssertEqual(os.permissionCalls,0)
        XCTAssertEqual(os.lastTitle,"타노시 타이머");XCTAssertTrue(os.hadCountdown);XCTAssertTrue(os.hadPaused)
    }
    func testNativeAlarmUsesOnceOnlyRelativeLocalTimeWithoutCountdown() async throws {
        let (s,os)=setup();let result=try await s.schedule(request(false));XCTAssertEqual(result,.scheduled)
        XCTAssertFalse(os.hadCountdown);XCTAssertFalse(os.hadPaused);XCTAssertEqual(os.lastTitle,"타노시 알람")
    }
    func testPermissionPromptGrantsBeforeAnyScheduling() async throws {
        let (s,os)=setup();os.authorizationState = .notDetermined;os.authorize={os.authorizationState = .authorized}
        try await s.prepareAccess();XCTAssertEqual(os.permissionCalls,1);XCTAssertEqual(os.scheduleCalls,0)
        _ = try await s.schedule(request());XCTAssertEqual(os.scheduleCalls,1)
    }
    func testDeniedAndUndecidedAuthorizationCannotCommit() async {
        for state in [AlarmManager.AuthorizationState.denied,.notDetermined] {
            let (s,os)=setup();os.authorizationState=state
            do {_ = try await s.schedule(request());XCTFail()}catch{XCTAssertEqual(error as? ClockFailure,.permissionDenied)}
            XCTAssertEqual(os.scheduleCalls,0);XCTAssertEqual(os.permissionCalls,0)
        }
    }
    func testDeniedPermissionResultNeverCommits() async {
        let (s,os)=setup();os.authorizationState = .notDetermined;os.authorize={os.authorizationState = .denied}
        do {try await s.prepareAccess();XCTFail()}catch{XCTAssertEqual(error as? ClockFailure,.permissionDenied)}
        XCTAssertEqual(os.scheduleCalls,0)
    }
    func testBackgroundDuringPermissionDiscardsLateGrant() async {
        let (s,os)=setup();os.authorizationState = .notDetermined
        os.authorize={os.authorizationState = .authorized;UIApplication.shared.applicationState = .background}
        do {try await s.prepareAccess();XCTFail()}catch is CancellationError {}catch{XCTFail("wrong error")};XCTAssertEqual(os.scheduleCalls,0)
    }
    func testNativeAdapterRechecksForegroundAndAuthorizationBeforeWrite() async {
        let (_,os)=setup(),port=PhoneAlarmKitPort();UIApplication.shared.applicationState = .background
        do {_ = try await port.schedule(id:UUID(),request:request());XCTFail()}catch{XCTAssertEqual(error as? ClockFailure,.unavailable)}
        UIApplication.shared.applicationState = .active;os.authorizationState = .denied
        do {_ = try await port.schedule(id:UUID(),request:request());XCTFail()}catch{XCTAssertEqual(error as? ClockFailure,.permissionDenied)}
        XCTAssertEqual(os.scheduleCalls,0)
    }
    func testOSCommitErrorBecomesUnknownWithoutRetry() async throws {
        let (s,os)=setup();os.rewrite={_ in throw URLError(.cannotConnectToHost)}
        let outcome=try await s.schedule(request());XCTAssertEqual(outcome,.unknown);XCTAssertEqual(os.scheduleCalls,1)
    }
    func testWrongReturnedIdentifierNeverBecomesSuccess() async throws {
        let (s,os)=setup();os.rewrite={value in var changed=value;changed.id=UUID();return changed}
        let outcome=try await s.schedule(request());XCTAssertEqual(outcome,.unknown)
    }
    func testDifferentTimerLengthPostAlertOrAddedScheduleRejectsReceipt() async throws {
        for option in 0...2 {
            let (s,os)=setup();os.rewrite={value in var changed=value
                if option==0 {changed.countdownDuration = .init(preAlert:301,postAlert:nil)}
                if option==1 {changed.countdownDuration = .init(preAlert:300,postAlert:60)}
                if option==2 {changed.schedule = .fixed(Date())};return changed}
            let result=try await s.schedule(request());XCTAssertEqual(result,.unknown)
        }
    }
    func testChangedAlarmTimeRecurrenceOrCountdownRejectsReceipt() async throws {
        for option in 0...2 {
            let (s,os)=setup();os.rewrite={value in var changed=value
                if option==0 {changed.schedule = .relative(.init(time:.init(hour:8,minute:30),repeats:.never))}
                if option==1 {changed.schedule = .relative(.init(time:.init(hour:7,minute:30),repeats:.weekly))}
                if option==2 {changed.countdownDuration = .init(preAlert:300,postAlert:nil)};return changed}
            let result=try await s.schedule(request(false));XCTAssertEqual(result,.unknown)
        }
    }
    func testPausedReadbackAndRevokedPermissionAreUnknown() async throws {
        for pause in [true,false] {
            let (s,os)=setup();os.rewrite={value in var changed=value;if pause {changed.state = .paused}else{os.authorizationState = .denied};return changed}
            let result=try await s.schedule(request());XCTAssertEqual(result,.unknown)
        }
    }
    func testOneSecondTimerAlreadyAlertingCanStillBeAccepted() async throws {
        let (s,os)=setup();os.rewrite={value in var changed=value;changed.state = .alerting;return changed}
        let result=try await s.schedule(ClockRequest(kind:"timer",value:"1",label:"타노시 타이머")!);XCTAssertEqual(result,.scheduled)
    }
    func testResetKeepsPendingCommitOwnedAndRejectsLateReceipt() async throws {
        let (s,os)=setup();var wait:CheckedContinuation<Alarm,Never>?,pending:Alarm?
        os.rewrite={value in pending=value;return await withCheckedContinuation{wait=$0}}
        let task=Task{try await s.schedule(request())};while wait==nil {await Task.yield()};s.cancel();XCTAssertTrue(s.isBusy)
        do {_ = try await s.schedule(request());XCTFail()}catch{XCTAssertEqual(error as? ClockFailure,.busy)}
        wait?.resume(returning:try XCTUnwrap(pending));do {_ = try await task.value;XCTFail()}catch is CancellationError {}catch{XCTFail("wrong error")}
        XCTAssertFalse(s.isBusy);XCTAssertEqual(os.scheduleCalls,1)
    }
    func testCallerCancellationRetiresPhysicalCommitBeforeNextOwner() async throws {
        let (s,os)=setup();var started=false,retired=false
        os.rewrite={value in started=true;defer{retired=true};try await Task.sleep(nanoseconds:5_000_000_000);return value}
        let task=Task{try await s.schedule(request())};while !started {await Task.yield()};task.cancel()
        do {_ = try await task.value;XCTFail()}catch is CancellationError {}catch{XCTFail("wrong error")};XCTAssertTrue(retired);XCTAssertFalse(s.isBusy)
    }
    func testBackgroundAfterCommitCannotAnnounceSuccessToOldConversation() async {
        let (s,os)=setup();os.rewrite={value in UIApplication.shared.applicationState = .background;return value}
        do {_ = try await s.schedule(request());XCTFail()}catch is CancellationError {}catch{XCTFail("wrong error")};XCTAssertEqual(os.scheduleCalls,1)
    }
    func testManagedListReturnsActualOwnedReservationsWithoutPermissionPrompt() async throws {
        let (s,os)=setup();_ = try await s.schedule(request());_ = try await s.schedule(request(false))
        let rows=try PhoneAlarmKitPort().entries();XCTAssertEqual(rows.count,2);XCTAssertEqual(os.permissionCalls,0)
        XCTAssertEqual(Set(rows.map(\.title)),["300초 타노시 타이머","07:30 타노시 알람"])
    }
    func testManagedReadErrorDoesNotMasqueradeAsAnEmptyList() async throws {
        let (s,os)=setup();_ = try await s.schedule(request());os.readFails=true
        XCTAssertThrowsError(try PhoneAlarmKitPort().entries());XCTAssertEqual(os.records.count,1)
    }
    func testManagedCancellationTargetsOnlySelectedCurrentIDAndChecksAbsence() async throws {
        let (s,os)=setup();_ = try await s.schedule(request());_ = try await s.schedule(request(false))
        let id=os.records[0].id,remaining=os.records[1].id,port=PhoneAlarmKitPort()
        XCTAssertTrue(try port.cancelOwned(id:id));XCTAssertEqual(os.cancelled,[id]);XCTAssertEqual(try port.entries().map(\.id),[remaining])
    }
    func testManagedStaleIDNeverSendsAnotherCancellation() async throws {
        let (_,os)=setup();XCTAssertTrue(try PhoneAlarmKitPort().cancelOwned(id:UUID()));XCTAssertTrue(os.cancelled.isEmpty)
    }
    func testManagedPendingRemovalOrDeniedPermissionDoesNotClaimDeletion() async throws {
        let (s,os)=setup();_ = try await s.schedule(request());let id=os.records[0].id,port=PhoneAlarmKitPort()
        os.keepOnCancel=true;XCTAssertFalse(try port.cancelOwned(id:id));XCTAssertEqual(os.records.count,1)
        os.authorizationState = .denied;XCTAssertThrowsError(try port.cancelOwned(id:id));XCTAssertThrowsError(try port.entries());XCTAssertEqual(os.cancelled,[id])
    }
}
