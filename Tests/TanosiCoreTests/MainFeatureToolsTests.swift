import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainFeatureToolsTests: XCTestCase {
    private func input(_ text: String = "카메라 화면 열어줘", id: String = "u") -> OmniToolInput { .init(itemID:id,transcript:text) }
    private func call(_ feature: String = "camera", id: String = "c") -> OmniToolCall { .init(responseID:"r",callID:id,name:"open_feature",arguments:"{\"feature\":\"\(feature)\"}") }
    private func object(_ output: OmniToolOutput) throws -> [String:Any] { try JSONSerialization.jsonObject(with:Data(output.json.utf8)) as! [String:Any] }
    private func event(_ type: String, _ body: [String:Any] = [:]) throws -> Data { var value=body;value["type"]=type;return try JSONSerialization.data(withJSONObject:value) }
    private func machine(status: String = "completed", final: String? = "카메라 화면 열어줘", tools: Bool = false, answer: String = "카메라 준비 화면을 열게요.") throws -> OmniProtocol {
        let executor = try MainFeatureTools(canOpen:{true},open:{_ in})
        var machine = OmniProtocol(tools:executor.configuration)
        _ = try machine.receive(event("session.created")); _ = try machine.receive(event("session.updated"))
        _ = try machine.receive(event("input_audio_buffer.speech_started",["item_id":"u"]))
        if let final { _ = try machine.receive(event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":final])) }
        _ = try machine.receive(event("response.created",["response":["id":"r"]]))
        _ = try machine.receive(event("response.audio_transcript.done",["response_id":"r","transcript":answer]))
        let output: [[String:Any]] = tools ? [["type":"function_call","call_id":"c","name":"open_feature","arguments":#"{"feature":"camera"}"#]] : []
        _ = try machine.receive(event("response.done",["response":["id":"r","status":status,"output":output]]))
        return machine
    }
    func testFeatureToolAdmitsThreePreparationScreensWithoutOpening() async throws {
        var opened:[AppFeature]=[]
        let tools=try MainFeatureTools(canOpen:{true},open:{opened.append($0)})
        XCTAssertEqual(tools.configuration.names,["open_feature"])
        for (feature,text) in [("camera","카메라 열어줘"),("translation","통역 켜줘"),("navigation","네비 메뉴 열어줘")] {
            tools.reset()
            let result=try await tools.execute(calls:[call(feature)],input:input(text))
            XCTAssertEqual(try object(result[0])["status"] as? String,"requested")
            XCTAssertTrue(tools.hasPending); XCTAssertTrue(opened.isEmpty)
        }
    }
    func testFeatureToolDoesNotSubstituteScreensForDeviceActions() async throws {
        let tools=try MainFeatureTools(canOpen:{true},open:{_ in XCTFail()})
        for text in ["사진 찍어줘","영상 촬영해줘","알람 맞춰줘","5분 타이머 설정해줘"] {
            let result=try await tools.execute(calls:[call()],input:input(text))
            XCTAssertEqual(try object(result[0])["error"] as? String,"device_action_required"); XCTAssertFalse(tools.hasPending)
        }
    }
    func testFeatureToolRejectsNegativeWrongTargetAndRouteStartWithoutMenu() async throws {
        let tools=try MainFeatureTools(canOpen:{true},open:{_ in XCTFail()})
        for (feature,text) in [("camera","카메라 열지 말고 기다려"),("camera","카메라 열어줘 아니 취소"),("translation","카메라 열어줘"),("navigation","서울역 길 안내해줘"),("live","라이브 열어줘")] {
            let result=try await tools.execute(calls:[call(feature)],input:input(text))
            XCTAssertEqual(try object(result[0])["ok"] as? Bool,false); XCTAssertFalse(tools.hasPending)
        }
    }
    func testFeatureToolRejectsDuplicateUnknownNonStringAndOversizedArguments() async throws {
        let tools=try MainFeatureTools(canOpen:{true},open:{_ in XCTFail()})
        for args in [#"{"feature":"camera","feature":"camera"}"#,#"{"feature":"camera","extra":"x"}"#,#"{"feature":true}"#,"[]","{}",String(repeating:" ",count:2001)+#"{"feature":"camera"}"#] {
            let result=try await tools.execute(calls:[.init(responseID:"r",callID:"c",name:"open_feature",arguments:args)],input:input())
            XCTAssertEqual(try object(result[0])["ok"] as? Bool,false); XCTAssertFalse(tools.hasPending)
        }
    }
    func testFeatureToolRejectsUnavailableHostAndDoesNotReserveFailedAttempt() async throws {
        var available=false
        let tools=try MainFeatureTools(canOpen:{available},open:{_ in})
        let first=try await tools.execute(calls:[call()],input:input())
        XCTAssertEqual(try object(first[0])["error"] as? String,"screen_unavailable")
        available=true
        let second=try await tools.execute(calls:[call(id:"c2")],input:input())
        XCTAssertEqual(try object(second[0])["ok"] as? Bool,true)
    }
    func testFeatureToolOnePendingAndOneRequestPerUtterance() async throws {
        let tools=try MainFeatureTools(canOpen:{true},open:{_ in})
        _ = try await tools.execute(calls:[call()],input:input())
        let duplicate=try await tools.execute(calls:[call(id:"c2")],input:input())
        XCTAssertEqual(try object(duplicate[0])["error"] as? String,"duplicate")
        let other=try await tools.execute(calls:[call("translation",id:"c3")],input:input("통역 열어줘",id:"u2"))
        XCTAssertEqual(try object(other[0])["error"] as? String,"screen_unavailable")
        tools.cancelPending()
        let replay=try await tools.execute(calls:[call(id:"c4")],input:input())
        XCTAssertEqual(try object(replay[0])["error"] as? String,"duplicate")
    }
    func testFeatureHandoffWaitsForAnswerAndPhysicalDrainThenConsumesOnce() async throws {
        var opened:[AppFeature]=[]
        let tools=try MainFeatureTools(canOpen:{true},open:{opened.append($0)})
        _ = try await tools.execute(calls:[call()],input:input())
        XCTAssertNil(tools.takeReady(input:input(),now:1,playing:false,turnBusy:false))
        tools.answerEnded(input:input(),now:2)
        XCTAssertNil(tools.takeReady(input:input(),now:3,playing:true,turnBusy:false))
        XCTAssertNil(tools.takeReady(input:input(),now:3,playing:false,turnBusy:true))
        let feature=try XCTUnwrap(tools.takeReady(input:input(),now:4,playing:false,turnBusy:false))
        XCTAssertEqual(feature,.camera); XCTAssertTrue(opened.isEmpty)
        XCTAssertNil(tools.takeReady(input:input(),now:4,playing:false,turnBusy:false))
        XCTAssertTrue(tools.openPrepared(feature)); XCTAssertEqual(opened,[.camera])
    }
    func testFeatureHandoffDropsDifferentFinalInputAndCancelledAnswer() async throws {
        let tools=try MainFeatureTools(canOpen:{true},open:{_ in XCTFail()})
        for final in [nil,input("카메라 열지 마"),input(id:"other")] as [OmniToolInput?] {
            tools.reset(); _ = try await tools.execute(calls:[call()],input:input())
            tools.answerEnded(input:final,now:2)
            XCTAssertFalse(tools.hasPending)
        }
    }
    func testFeatureHandoffLateTranscriptConflictRevokesAfterAnswer() async throws {
        let tools=try MainFeatureTools(canOpen:{true},open:{_ in XCTFail()})
        _ = try await tools.execute(calls:[call()],input:input()); tools.answerEnded(input:input(),now:2)
        XCTAssertNil(tools.takeReady(input:input("카메라 열지 마"),now:3,playing:false,turnBusy:false)); XCTAssertFalse(tools.hasPending)
    }
    func testFeatureHandoffForegroundChangeAndDeadlineDiscardPendingScreen() async throws {
        var available=true
        let tools=try MainFeatureTools(canOpen:{available},open:{_ in XCTFail()})
        _ = try await tools.execute(calls:[call()],input:input()); tools.answerEnded(input:input(),now:2)
        available=false
        XCTAssertNil(tools.takeReady(input:input(),now:3,playing:false,turnBusy:false)); XCTAssertFalse(tools.hasPending)
        available=true;tools.reset();_ = try await tools.execute(calls:[call()],input:input()); tools.answerEnded(input:input(),now:2)
        tools.answerEnded(input:input(),now:10) // Duplicate completion cannot extend the deadline.
        // #377: a long answer still being spoken keeps the request; the window starts when it has finished.
        XCTAssertNil(tools.takeReady(input:input(),now:12,playing:true,turnBusy:false)); XCTAssertTrue(tools.hasPending)
        XCTAssertNotNil(tools.takeReady(input:input(),now:15,playing:false,turnBusy:false))
        _ = try await tools.execute(calls:[call()],input:input(id:"other")); tools.answerEnded(input:input(id:"other"),now:20)
        XCTAssertNil(tools.takeReady(input:input(id:"other"),now:85,playing:true,turnBusy:false)); XCTAssertFalse(tools.hasPending)
    }
    func testFeatureHandoffResetAndManualScreenChangePreventOpening() async throws {
        var available=true
        let tools=try MainFeatureTools(canOpen:{available},open:{_ in XCTFail()})
        _ = try await tools.execute(calls:[call()],input:input());tools.answerEnded(input:input(),now:1);tools.reset()
        XCTAssertNil(tools.takeReady(input:input(),now:2,playing:false,turnBusy:false))
        available=false;XCTAssertFalse(tools.openPrepared(.camera)); available=true;XCTAssertFalse(tools.openPrepared(.home))
    }
    func testFeatureProtocolOnlySuccessfulNonToolAnswerReleasesFinalInput() async throws {
        XCTAssertEqual(try machine().completedTurnInput,input())
        XCTAssertNil(try machine(status:"cancelled").completedTurnInput)
        XCTAssertNil(try machine(status:"incomplete").completedTurnInput)
        XCTAssertNil(try machine(final:nil).completedTurnInput)
        XCTAssertNil(try machine(tools:true).completedTurnInput)
    }
    func testFeatureProtocolToolContinuationKeepsUtteranceAndCompletesOnlyAfterAnswer() async throws {
        var value=try machine(tools:true)
        _ = try value.submitToolOutputs(responseID:"r",outputs:[.init(callID:"c",json:#"{"ok":true,"status":"requested"}"#)])
        XCTAssertNil(value.completedTurnInput)
        _ = try value.receive(event("response.created",["response":["id":"answer"]]))
        _ = try value.receive(event("response.audio_transcript.done",["response_id":"answer","transcript":"카메라 준비 화면을 열게요."]))
        _ = try value.receive(event("response.done",["response":["id":"answer","status":"completed","output":[]]]))
        XCTAssertEqual(value.completedTurnInput,input())
    }
    func testFeatureProtocolNewSpeechFailedOrConflictingTranscriptRevokesCompletedInput() async throws {
        for invalidation in [try event("input_audio_buffer.speech_started",["item_id":"u2"]),try event("conversation.item.input_audio_transcription.failed",["item_id":"u"]),try event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":"카메라 열지 마"])] {
            var value=try machine();_ = try value.receive(invalidation);XCTAssertNil(value.completedTurnInput)
        }
    }
    func testFeatureProtocolEmptyAnswerCannotReleaseDeferredScreen() async throws {
        XCTAssertNil(try machine(answer: "").completedTurnInput)
        XCTAssertNil(try machine(answer: "  \n").completedTurnInput)
    }
}
