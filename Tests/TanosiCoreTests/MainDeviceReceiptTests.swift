import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainDeviceReceiptTests: XCTestCase {
    private let message="아직 열리지 않았고 기능은 시작하지 않았어요."
    private let pcm=Data([1,0,2,0])
    private func json(_ message:String) throws -> String { try OmniProtocol.json(["ok":true,"message":message,"status":"requested"]) }
    private func event(_ name:String,_ values:[String:Any] = [:]) throws -> Data { var value=values;value["type"]=name;return try JSONSerialization.data(withJSONObject:value) }
    private func configuration(protected:Bool = true, failures:Bool = true) throws -> OmniToolConfiguration {
        try .init(declarations:JSONSerialization.data(withJSONObject:[["type":"function","function":["name":"test_tool","parameters":["type":"object","properties":[:]]]]]),instructions:"테스트",receiptToolNames:protected ? ["test_tool"] : [],verifyFailedReceipts:failures)
    }
    private func prepared(protected:Bool = true,output:String? = nil,failures:Bool = true) throws -> OmniProtocol {
        var value=OmniProtocol(tools:try configuration(protected:protected,failures:failures))
        _=try value.receive(event("session.created"));_=try value.receive(event("session.updated"))
        _=try value.receive(event("input_audio_buffer.speech_started",["item_id":"u"]))
        _=try value.receive(event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":"설정 화면 열어줘"]))
        _=try value.receive(event("response.created",["response":["id":"r"]]))
        _=try value.receive(event("response.done",["response":["id":"r","status":"completed","output":[["type":"function_call","call_id":"c","name":"test_tool","arguments":"{}"]]]]))
        _=try value.submitToolOutputs(responseID:"r",outputs:[.init(callID:"c",json:try output ?? json(message))])
        return value
    }
    private func audio(_ id:String = "answer") throws -> Data { try event("response.audio.delta",["response_id":id,"delta":pcm.base64EncodedString()]) }
    private func final(_ text:String,item:String = "spoken") throws -> Data { try event("response.audio_transcript.done",["response_id":"answer","item_id":item,"transcript":text]) }
    private func done(_ status:String = "completed") throws -> Data { try event("response.done",["response":["id":"answer","status":status,"output":[]]]) }
    func testReceiptMatchesOnlyAppTextIgnoringPunctuationAndSpace() async throws {
        var value=MainDeviceReceipt();try value.expect(json(message));try value.audio(pcm)
        try value.transcript(itemID:"one",text:"아직 열리지 않았고, ");try value.transcript(itemID:"two",text:"기능은 시작하지 않았어요!")
        XCTAssertEqual(value.finish(),[pcm]);XCTAssertNil(value.message);XCTAssertNil(value.finish())
    }
    func testReceiptRequiresBothAudioAndSpokenFinal() async throws {
        var value=MainDeviceReceipt();try value.expect(json(message));try value.audio(pcm);XCTAssertNil(value.finish())
        try value.expect(json(message));try value.transcript(itemID:"x",text:message);XCTAssertNil(value.finish())
        try value.expect(json(message));try value.audio(pcm);try value.transcript(itemID:"x",text:"설정 화면을 열었어요.");XCTAssertNil(value.finish())
    }
    func testReceiptDoesNotIgnoreSymbolsOrInventedCompletion() async throws {
        var value=MainDeviceReceipt();try value.expect(json("+1 요청"));try value.audio(pcm);try value.transcript(itemID:"x",text:"1 요청");XCTAssertNil(value.finish())
        XCTAssertThrowsError(try value.expect(json(" ... ")))
        XCTAssertThrowsError(try value.expect(#"{"ok":true}"#))
    }
    func testReceiptDuplicateFinalIsIdempotentButConflictingFinalRejects() async throws {
        var value=MainDeviceReceipt();try value.expect(json(message));try value.audio(pcm)
        try value.transcript(itemID:"x",text:message);try value.transcript(itemID:"x",text:message);XCTAssertEqual(value.finish(),[pcm])
        try value.expect(json(message));try value.audio(pcm);try value.transcript(itemID:"x",text:"열었어요");try value.transcript(itemID:"x",text:message);XCTAssertNil(value.finish())
    }
    func testReceiptByteAndPacketBudgetsAreBounded() async throws {
        var value=MainDeviceReceipt();try value.expect(json(message))
        for _ in 0..<60 {try value.audio(Data(repeating:0,count:48_000))}
        XCTAssertThrowsError(try value.audio(Data([0,0])))
        value.clear();try value.expect(json(message))
        for _ in 0..<8_192 {try value.audio(Data([0,0]))}
        XCTAssertThrowsError(try value.audio(Data([0,0])))
    }
    func testReceiptNewExpectationClearsOldVoiceAndTranscript() async throws {
        var value=MainDeviceReceipt();try value.expect(json(message));try value.audio(pcm);try value.transcript(itemID:"x",text:message)
        try value.expect(json("새 결과"));XCTAssertNil(value.finish())
    }
    func testReceiptProtocolDisplaysRealResultAndHoldsAllAudioUntilVerified() async throws {
        var value=try prepared()
        XCTAssertEqual(try value.receive(event("response.created",["response":["id":"answer"]])),[.responseStarted("answer"),.outputText(id:"answer",text:message)])
        XCTAssertEqual(try value.receive(audio()),[.responseProgress("answer")])
        XCTAssertEqual(try value.receive(event("response.text.delta",["response_id":"answer","delta":"거짓 완료"])),[.responseProgress("answer")])
        XCTAssertEqual(try value.receive(final(message)),[.responseProgress("answer")])
        XCTAssertEqual(try value.receive(done()),[.verifiedReceiptAudio(responseID:"answer",packets:[pcm]),.responseEnded("answer")])
        XCTAssertNotNil(value.completedTurnInput)
        XCTAssertEqual(try value.receive(done()),[])
    }
func testReceiptProtocolTextFinalAuthenticatesAppResultWithoutProviderAudio() async throws {
var value=try prepared();_=try value.receive(event("response.created",["response":["id":"answer"]]))
        _=try value.receive(event("response.text.done",["response_id":"answer","item_id":"t","text":message]))
let actions=try value.receive(done());XCTAssertEqual(actions,[.verifiedReceiptText(responseID:"answer",text:message),.responseEnded("answer")]);XCTAssertNotNil(value.completedTurnInput);XCTAssertFalse(value.turnInProgress)
    }
    func testReceiptProtocolRejectsParaphraseWithoutRetryOrSessionFailure() async throws {
        var value=try prepared();_=try value.receive(event("response.created",["response":["id":"answer"]]));_=try value.receive(audio());_=try value.receive(final("설정 화면을 열었어요."))
        let actions=try value.receive(done());XCTAssertEqual(actions.count,2);XCTAssertFalse(actions.contains{if case .send = $0{return true};return false})
        XCTAssertNil(value.completedTurnInput);XCTAssertTrue(value.ready)
        XCTAssertEqual(value.rejectedReceiptMessage, message)
        _=try value.receive(event("input_audio_buffer.speech_started",["item_id":"new"]));_=try value.receive(event("response.created",["response":["id":"new-answer"]]))
        XCTAssertNil(value.rejectedReceiptMessage)
        XCTAssertEqual(try value.receive(audio("new-answer")),[.audio(responseID:"new-answer",pcm:pcm)])
    }
    func testReceiptProtocolCancelledOrIncompleteAnswerCannotReleaseSound() async throws {
        for status in ["cancelled","incomplete"] {
            var value=try prepared();_=try value.receive(event("response.created",["response":["id":"answer"]]));_=try value.receive(audio());_=try value.receive(final(message))
            let actions=try value.receive(done(status));XCTAssertFalse(actions.contains{if case .verifiedReceiptAudio = $0{return true};return false});XCTAssertNil(value.completedTurnInput)
            XCTAssertNil(value.rejectedReceiptMessage)
        }
    }
    func testReceiptProtocolNewSpeechDiscardsPreviouslyBufferedOutput() async throws {
        var value=try prepared();_=try value.receive(event("response.created",["response":["id":"answer"]]));_=try value.receive(audio());_=try value.receive(final(message))
        _=try value.receive(event("input_audio_buffer.speech_started",["item_id":"new"]));XCTAssertEqual(try value.receive(done()),[]);XCTAssertNil(value.completedTurnInput)
    }
    func testReceiptProtocolCannotIssueAnotherDeviceActionWhileReadingReceipt() async throws {
        var value=try prepared();_=try value.receive(event("response.created",["response":["id":"answer"]]))
        XCTAssertThrowsError(try value.receive(event("response.function_call_arguments.done",["response_id":"answer","call_id":"again","name":"test_tool","arguments":"{}"])))
        value=try prepared();_=try value.receive(event("response.created",["response":["id":"answer"]]))
        XCTAssertThrowsError(try value.receive(event("response.done",["response":["id":"answer","status":"completed","output":[["type":"function_call","call_id":"again","name":"test_tool","arguments":"{}"]]]])))
    }
    func testReceiptProtocolRequiresValidSpokenItemIdentity() async throws {
        var value=try prepared();_=try value.receive(event("response.created",["response":["id":"answer"]]))
        XCTAssertThrowsError(try value.receive(event("response.audio_transcript.done",["response_id":"answer","transcript":message])))
    }
    func testReceiptProtocolSingleFailureGetsAppMessageAndVerification() async throws {
        var value=try prepared(protected:false,output:#"{"ok":false,"error":"invalid_arguments"}"#)
        let expected="요청 내용을 정확히 확인하지 못했어요. 원하는 기능을 다시 말씀해 주세요."
        XCTAssertEqual(try value.receive(event("response.created",["response":["id":"answer"]])),[.responseStarted("answer"),.outputText(id:"answer",text:expected)])
        _=try value.receive(audio());_=try value.receive(final(expected))
        XCTAssertEqual(try value.receive(done()),[.verifiedReceiptAudio(responseID:"answer",packets:[pcm]),.responseEnded("answer")])
    }
    func testReceiptProtocolOrdinarySuccessfulToolResponseStillStreams() async throws {
        var value=try prepared(protected:false)
        var liveness=ConversationLiveness()
        let started=try value.receive(event("response.created",["response":["id":"answer"]]))
        XCTAssertEqual(started,[.responseStarted("answer")])
        started.forEach { liveness.observe($0,now:0) }
        XCTAssertEqual(try value.receive(audio()),[.audio(responseID:"answer",pcm:pcm)])
        XCTAssertEqual(try value.receive(final("실제로 들리는 답변")),
            [.outputText(id:"answer",text:"실제로 들리는 답변")])
        let ended=try value.receive(done())
        XCTAssertEqual(ended,[.responseEnded("answer")])
        ended.forEach { liveness.observe($0,now:1_000) }
        XCTAssertTrue(liveness.expectsMicrophoneFrames)
        XCTAssertFalse(value.turnInProgress)
    }
    func testReceiptProgressExtendsIdleWithoutRemovingHardDeadline() async {
        var value=ConversationLiveness();value.observe(.responseStarted("r"),now:0)
        value.observe(.responseProgress("r"),now:30_000);XCTAssertNil(value.poll(now:35_000))
        value.observe(.responseProgress("wrong"),now:60_000);XCTAssertEqual(value.poll(now:65_000),.responseIdle)
        value=ConversationLiveness();value.observe(.responseStarted("r"),now:0)
        for tick in stride(from:30_000,through:150_000,by:30_000){value.observe(.responseProgress("r"),now:Int64(tick))}
        value.observe(.responseProgress("r"),now:179_999);XCTAssertEqual(value.poll(now:180_000),.turnTooLong)
    }
    func testReceiptPlaybackBackpressureKeepsPacketOrderAndWaitsForFinalDrain() async throws {
        var capacity=0,playing=false,appended:[Data]=[],waits=0,time=0.0
        let packets=[Data([1,0]),Data([2,0])]
        try await DeviceReceiptPlayback.play(packets,current:{true},capacity:{capacity},playing:{playing},append:{appended.append($0);capacity=0;playing=true},now:{time},wait:{waits+=1;time+=0.1;capacity=48_000;playing=false})
        XCTAssertEqual(appended,packets);XCTAssertEqual(waits,3);XCTAssertFalse(playing)
    }
    func testReceiptPlaybackStaleOwnerNeverEnqueuesNextPacket() async throws {
        var active=true,appended=0
        do {try await DeviceReceiptPlayback.play([pcm],current:{active},capacity:{0},playing:{false},append:{_ in appended+=1},wait:{active=false});XCTFail()}
        catch is CancellationError {} catch {XCTFail("\(error)")}
        XCTAssertEqual(appended,0)
    }
    func testReceiptPlaybackDeadlineBoundsStalledPlatformQueue() async throws {
        var time=0.0
        do {try await DeviceReceiptPlayback.play([pcm],current:{true},capacity:{0},playing:{true},append:{_ in XCTFail()},now:{time},wait:{time=55});XCTFail()}
        catch let failure as VoiceFailure {XCTAssertEqual(failure,.timeout)}
    }
    func testReceiptPlaybackAllowsCompleteSixtySecondAnswer() async throws {
        var time=0.0,appended=0
        let packets=Array(repeating:Data(repeating:0,count:48_000),count:60)
        try await DeviceReceiptPlayback.play(packets,current:{true},capacity:{48_000},playing:{false},append:{_ in appended+=1;time+=1},now:{time})
        XCTAssertEqual(appended,60)
    }
    func testReceiptPlaybackPlatformFailureIsNotRetried() async throws {
        var calls=0
        do {try await DeviceReceiptPlayback.play([pcm,pcm],current:{true},capacity:{48_000},playing:{false},append:{_ in calls+=1;throw VoiceFailure.audioUnavailable});XCTFail()}
        catch let failure as VoiceFailure {XCTAssertEqual(failure,.audioUnavailable)}
        XCTAssertEqual(calls,1)
    }
    func testReceiptFailureMessagePreservesActualMessageAndErrorCode() async throws {
        let existing = #"{"ok":false,"error":"memory_unavailable","message":"저장소를 읽지 못했어요."}"#
        XCTAssertEqual(try MainToolFailureMessage.complete(existing,tool:"read_memory"),existing)
        let generic=try MainToolFailureMessage.complete(#"{"ok":false,"error":"private_unknown_error"}"#,tool:"read_memory")
        let object=try JSONSerialization.jsonObject(with:Data(generic.utf8)) as! [String:Any]
        XCTAssertEqual(object["error"] as? String,"private_unknown_error");XCTAssertFalse((object["message"] as! String).contains("권한"))
    }
}
