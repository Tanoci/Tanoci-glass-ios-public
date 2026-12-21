import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class DeviceActionConfirmationTests: XCTestCase {
    private func ready(_ controller: DeviceActionConfirmation) async throws -> UUID {
        for _ in 0..<10_000 { if let id=controller.state?.id { return id }; await Task.yield() }
        XCTFail("confirmation never appeared"); throw VoiceFailure.timeout
    }
    private func request(_ controller:DeviceActionConfirmation,execute:@escaping @MainActor () async throws -> DeviceActionResult = { .init("completed","저장했어요.") }) -> Task<DeviceActionResult,Error> {
        Task { try await controller.run(title:"메모 저장",spoken:"테스트 메모 저장",sharesPrivateData:false,details:[.init("내용","테스트",sensitive:true)],execute:execute) }
    }
    private func input(_ text:String = "설정 화면 열어줘",id:String = "u") -> OmniToolInput { .init(itemID:id,transcript:text) }
    private func call(_ screen:String = "settings",id:String = "c") -> OmniToolCall { .init(responseID:"r",callID:id,name:"open_app_screen",arguments:"{\"screen\":\"\(screen)\"}") }
    func testConfirmationExecutesOnlyAfterMatchingExplicitDecision() async throws {
        var calls=0
        let c=DeviceActionConfirmation(available:{true});let task=request(c){calls+=1;return .init("completed","완료")}
        let id=try await ready(c);XCTAssertEqual(calls,0)
        c.confirm(id:UUID());XCTAssertEqual(calls,0);XCTAssertEqual(c.state?.phase,.awaiting)
        c.confirm(id:id);c.confirm(id:id)
        let result=try await task.value;XCTAssertEqual(calls,1);XCTAssertEqual(result.status,"completed");XCTAssertNil(c.state)
    }
    func testConfirmationCancelAndModifyDoNotExecute() async throws {
        let c=DeviceActionConfirmation(available:{true});let task=request(c){XCTFail();return .init("completed","")}
        let id=try await ready(c);c.cancel(id:id)
        let result=try await task.value;XCTAssertEqual(result.status,"cancelled");XCTAssertNil(c.state)
    }
    func testConfirmationDeadlineCheckedEvenBeforeTimerCallback() async throws {
        var now=10.0,calls=0
        let c=DeviceActionConfirmation(available:{true},now:{now});let task=request(c){calls+=1;return .init("completed","")}
        let id=try await ready(c);now=30;c.confirm(id:id)
        let result=try await task.value;XCTAssertEqual(result.status,"confirmation_timeout");XCTAssertEqual(calls,0)
    }
    func testConfirmationScheduledTimeoutReturnsWithoutExecution() async throws {
        let c=DeviceActionConfirmation(available:{true},wait:{})
        let result=try await c.run(title:"조회",spoken:"조회해줘",sharesPrivateData:true,details:[]){XCTFail();return .init("completed","")}
        XCTAssertEqual(result.status,"confirmation_timeout");XCTAssertNil(c.state)
    }
    func testConfirmationUnavailableHostDoesNotPublishRequest() async throws {
        var changes=0
        let c=DeviceActionConfirmation(available:{false});c.onChange={_ in changes+=1}
        let result=try await request(c).value
        XCTAssertEqual(result.status,"foreground_required");XCTAssertEqual(changes,0)
    }
    func testConfirmationForegroundIsRecheckedAtButtonAndExecution() async throws {
        var available=true
        let c=DeviceActionConfirmation(available:{available});let task=request(c){XCTFail();return .init("completed","")}
        let id=try await ready(c);c.confirm(id:id);available=false
        let result=try await task.value;XCTAssertEqual(result.status,"foreground_required")
        available=true;let second=request(c){XCTFail();return .init("completed","")};let other=try await ready(c)
        available=false;c.confirm(id:other);let cancelled=try await second.value;XCTAssertEqual(cancelled.status,"cancelled")
    }
    func testConfirmationTaskCancellationRemovesButtonAndPreventsLateConfirm() async throws {
        let c=DeviceActionConfirmation(available:{true});let task=request(c){XCTFail();return .init("completed","")}
        let id=try await ready(c);task.cancel()
        do {_=try await task.value;XCTFail()} catch is CancellationError {} catch {XCTFail("\(error)")}
        c.confirm(id:id);XCTAssertNil(c.state)
    }
    func testConfirmationSessionResetDuringWaitCannotExecute() async throws {
        let c=DeviceActionConfirmation(available:{true});let task=request(c){XCTFail();return .init("completed","")}
        let id=try await ready(c);c.cancelSession();c.confirm(id:id)
        do {_=try await task.value;XCTFail()} catch is CancellationError {} catch {XCTFail("\(error)")}
        XCTAssertNil(c.state)
    }
    func testConfirmationBusyCannotReplaceCurrentPrivateRequest() async throws {
        let c=DeviceActionConfirmation(available:{true});let task=request(c);let id=try await ready(c)
        let other=try await request(c).value;XCTAssertEqual(other.status,"busy");XCTAssertEqual(c.state?.id,id)
        c.cancel(id:id);_=try await task.value
    }
    func testConfirmationExecutingOwnerSurvivesResetUntilActualCompletion() async throws {
        var held:CheckedContinuation<DeviceActionResult,Never>?
        let c=DeviceActionConfirmation(available:{true})
        let task=request(c){await withCheckedContinuation{held=$0}};let id=try await ready(c);c.confirm(id:id)
        for _ in 0..<10_000 { if held != nil {break};await Task.yield() }
        XCTAssertNotNil(held);c.cancel(id:id);XCTAssertEqual(c.state?.phase,.executing)
        c.cancelSession();let busy=try await request(c).value;XCTAssertEqual(busy.status,"busy")
        held?.resume(returning:.init("completed","늦은 결과"))
        do {_=try await task.value;XCTFail()} catch is CancellationError {} catch {XCTFail("\(error)")}
        XCTAssertNil(c.state)
    }
    func testConfirmationSanitizesExecutionError() async throws {
        let c=DeviceActionConfirmation(available:{true});let task=request(c){throw NSError(domain:"PRIVATE CONTACT",code:1)}
        c.confirm(id:try await ready(c));let result=try await task.value
        XCTAssertEqual(result.status,"failed");XCTAssertFalse(result.message.contains("PRIVATE"))
    }
    func testConfirmationDisclosureAndSpokenBoundMatchAndroid() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let task=Task{try await c.run(title:"오늘 일정 조회",spoken:String(repeating:"😀",count:300),sharesPrivateData:true,details:[]){.init("completed","")}}
        let id=try await ready(c);let state=try XCTUnwrap(c.state)
        XCTAssertEqual(state.title,"오늘 일정 조회 내용을 확인해 주세요");XCTAssertTrue(state.description.contains("AI 답변"));XCTAssertFalse(state.description.contains("20초"))
        XCTAssertEqual(state.details[0].value.utf16.count,500);XCTAssertTrue(state.details[0].sensitive)
        c.cancel(id:id);_=try await task.value
    }
    func testAppScreenToolConfirmsBeforeStagingAndReportsRequestedOnly() async throws {
        var staged:[AppFeature]=[]
        let c=DeviceActionConfirmation(available:{true});let tools=try MainAppScreenTools(confirmation:c,stage:{f,_ in staged.append(f);return true})
        let task=Task{try await tools.execute(calls:[call()],input:input())};let id=try await ready(c)
        XCTAssertTrue(staged.isEmpty);c.confirm(id:id)
        let result=try await task.value;XCTAssertEqual(staged,[.settings]);XCTAssertTrue(result[0].json.contains("requested"));XCTAssertTrue(result[0].json.contains("아직 열리지"))
        let receipt = try JSONSerialization.jsonObject(with:Data(result[0].json.utf8)) as! [String:Any]
        XCTAssertEqual(receipt["result"] as? [String:Bool],["opened_confirmed":false,"feature_started":false])
    }
    func testAppScreenCancelledRequestCannotReplayWithAnotherCallID() async throws {
        let c=DeviceActionConfirmation(available:{true});let tools=try MainAppScreenTools(confirmation:c,stage:{_,_ in XCTFail();return true})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.cancel(id:try await ready(c));_=try await task.value
        let result=try await tools.execute(calls:[call(id:"c2")],input:input());XCTAssertTrue(result[0].json.contains("duplicate"));XCTAssertNil(c.state)
    }
    func testAppScreenInvalidArgumentsOrDeviceCommandNeverPresentConfirmation() async throws {
        let c=DeviceActionConfirmation(available:{true});let tools=try MainAppScreenTools(confirmation:c,stage:{_,_ in XCTFail();return true})
        for raw in [#"{"screen":"settings","screen":"camera"}"#,#"{"screen":"home"}"#,#"{"screen":"settings","x":"y"}"#,#"{"screen":1}"#] {
            let result=try await tools.execute(calls:[.init(responseID:"r",callID:"c",name:"open_app_screen",arguments:raw)],input:input())
            XCTAssertTrue(result[0].json.contains("invalid_request"));XCTAssertNil(c.state)
        }
        let result=try await tools.execute(calls:[call("camera")],input:input("사진 찍어줘"));XCTAssertTrue(result[0].json.contains("invalid_request"));XCTAssertNil(c.state)
    }
    func testAppScreenStagesAllSevenExistingPreparationScreens() async throws {
        let c=DeviceActionConfirmation(available:{true});var staged:[AppFeature]=[]
        let tools=try MainAppScreenTools(confirmation:c,stage:{f,_ in staged.append(f);return true})
        for (index,screen) in ["camera","gallery","records","settings","navigation","live_stream","translation"].enumerated() {
            let task=Task{try await tools.execute(calls:[call(screen,id:"c\(index)")],input:input(id:"u\(index)"))}
            let id = try await ready(c)
            XCTAssertEqual(c.state?.details[1].value,["카메라","앨범","기록","설정","국내 길 안내","라이브 방송","통역"][index])
            c.confirm(id:id);_=try await task.value
        }
        XCTAssertEqual(staged,[.camera,.gallery,.records,.settings,.navigation,.live,.translation])
    }
    func testAppScreenRouterRejectsMixedBatchBeforeAnyConfirmation() async throws {
        let c=DeviceActionConfirmation(available:{true});let tools=try MainAppScreenTools(confirmation:c,stage:{_,_ in XCTFail();return true})
        let features=try MainFeatureTools(canOpen:{true},open:{_ in XCTFail()})
        let router=try ConversationToolRouter(executors:[tools,features],instructions:"화면",singleCallToolNames:["open_app_screen"])
        let result=try await router.execute(calls:[call(),.init(responseID:"r",callID:"c2",name:"open_feature",arguments:#"{"feature":"camera"}"#)],input:input())
        XCTAssertEqual(result.count,2);XCTAssertTrue(result.allSatisfy{$0.json.contains("single_device_call_required")});XCTAssertNil(c.state);XCTAssertFalse(features.hasPending)
    }
    func testAppScreenSharedHandoffCannotOverwriteOrOpenBeforeAnswer() async throws {
        var opened:[AppFeature]=[]
        let features=try MainFeatureTools(canOpen:{true},open:{opened.append($0)})
        XCTAssertTrue(features.requestScreen(.gallery,input:input()));XCTAssertFalse(features.requestScreen(.live,input:input(id:"u2")))
        XCTAssertNil(features.takeReady(input:input(),now:0,playing:false,turnBusy:false));features.answerEnded(input:input(),now:1)
        let feature=try XCTUnwrap(features.takeReady(input:input(),now:2,playing:false,turnBusy:false))
        XCTAssertEqual(feature,.gallery);XCTAssertTrue(opened.isEmpty);XCTAssertTrue(features.openPrepared(feature));XCTAssertEqual(opened,[.gallery])
    }
}
