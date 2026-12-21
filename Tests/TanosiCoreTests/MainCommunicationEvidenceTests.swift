import Foundation
import XCTest
@testable import TanosiCore

final class MainCommunicationEvidenceTests: XCTestCase {
    private let pcm = Data([1,0,2,0])
    private func event(_ type: String, _ values: [String: Any] = [:]) throws -> Data { var value=values;value["type"]=type;return try JSONSerialization.data(withJSONObject:value) }
    private func ready(phone: Bool = true, pending: Bool = false, text: String? = "엄마 전화 걸어줘") throws -> OmniProtocol {
        let names=phone ? ["phone_action","other_tool"] : ["other_tool"]
        let config=try OmniToolConfiguration(declarations:JSONSerialization.data(withJSONObject:names.map{["type":"function","function":["name":$0,"parameters":["type":"object"]]]}),instructions:"test",receiptToolNames:phone ? ["phone_action"] : [],verifyFailedReceipts:true)
        var value=OmniProtocol(tools:config);value.communicationPending=pending
        _=try value.receive(event("session.created"));_=try value.receive(event("session.updated"))
        _=try value.receive(event("input_audio_buffer.speech_started",["item_id":"u"]))
        if let text {_=try value.receive(event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":text]))}
        return value
    }
    private func start(_ id: String = "r") throws -> Data { try event("response.created",["response":["id":id]]) }
    private func audio(_ id: String = "r") throws -> Data { try event("response.audio.delta",["response_id":id,"delta":pcm.base64EncodedString()]) }
    private func caption(_ id: String = "r", text: String = "전화 걸었어요.") throws -> Data { try event("response.audio_transcript.done",["response_id":id,"item_id":"spoken","transcript":text]) }
    private func done(_ id: String = "r", status: String = "completed", tool: String? = nil) throws -> Data {
        let output:[[String:Any]]=tool.map{[["type":"function_call","call_id":"c-"+id,"name":$0,"arguments":"{}"]]} ?? []
        return try event("response.done",["response":["id":id,"status":status,"output":output]])
    }
    private func sent(_ actions: [OmniAction]) -> [String] { actions.compactMap{if case .send(let text)=$0{return text};return nil} }
    private func spoken(_ actions: [OmniAction]) -> Bool { actions.contains{if case .audio=$0{return true};if case .verifiedReceiptAudio=$0{return true};return false} }
    func testPhoneEvidenceFabricatedCompletionIsNeitherSpokenNorRetained() throws {
        var value=try ready();_=try value.receive(start())
        XCTAssertEqual(try value.receive(audio()),[.responseProgress("r")]);XCTAssertEqual(try value.receive(caption()),[.responseProgress("r")])
        let actions=try value.receive(done());XCTAssertFalse(spoken(actions));XCTAssertTrue(actions.contains(.outputText(id:"r",text:"")))
        XCTAssertNil(value.completedTurnInput);XCTAssertTrue(value.turnInProgress);XCTAssertEqual(sent(actions).count,2)
    }
    func testPhoneEvidenceRepairUsesAndroidWireShapeAndDoesNotReplaceUserAuthority() throws {
        var value=try ready();_=try value.receive(start());let repair=sent(try value.receive(done()))
        let item=try JSONSerialization.jsonObject(with:Data(repair[0].utf8)) as! [String:Any]
        XCTAssertEqual(item["type"] as? String,"conversation.item.create");XCTAssertEqual((item["item"] as! [String:Any])["role"] as? String,"user")
        XCTAssertTrue(repair[0].contains("phone_action"));XCTAssertFalse(repair[0].contains("엄마"))
        _=try value.receive(start("fixed"));_=try value.receive(done("fixed",tool:"phone_action"))
        XCTAssertEqual(value.confirmedToolInput(responseID:"fixed"),.init(itemID:"u",transcript:"엄마 전화 걸어줘"))
    }
    func testPhoneEvidenceOnlyOneMissingToolRetryThenHonestFailure() throws {
        var value=try ready();_=try value.receive(start());_=try value.receive(done())
        _=try value.receive(start("retry"));_=try value.receive(audio("retry"));_=try value.receive(caption("retry"))
        let actions=try value.receive(done("retry"));XCTAssertTrue(sent(actions).isEmpty);XCTAssertFalse(spoken(actions));XCTAssertFalse(value.turnInProgress)
        XCTAssertNil(value.completedTurnInput);XCTAssertTrue(value.ready)
        XCTAssertTrue(actions.contains(.receiptRejected("필요한 기능의 실행 결과를 확인하지 못했어요. 다시 요청해 주세요.")))
    }
    func testPhoneEvidencePendingSmsBodyCannotBecomeUngroundedWeatherAnswer() throws {
        var value=try ready(pending:true,text:"날씨 검색해줘");_=try value.receive(start())
        XCTAssertFalse(spoken(try value.receive(audio())));let actions=try value.receive(done());XCTAssertEqual(sent(actions).count,2)
    }
    func testPhoneEvidencePendingUnknownRecipientBlocksBeforeFinalTranscript() throws {
        var value=try ready(pending:true,text:nil);_=try value.receive(start());XCTAssertFalse(spoken(try value.receive(audio())))
        let actions=try value.receive(done());XCTAssertTrue(sent(actions).isEmpty);XCTAssertFalse(value.turnInProgress)
        XCTAssertTrue(actions.contains(.receiptRejected("요청한 말씀을 확인하지 못해 실행하지 않았어요. 다시 말씀해 주세요.")))
    }
    func testPhoneEvidenceActualToolReceiptReleasesOnlyMatchingAppSpeech() throws {
        var value=try ready();_=try value.receive(start());_=try value.receive(done(tool:"phone_action"))
        _=try value.submitToolOutputs(responseID:"r",outputs:[.init(callID:"c-r",json:try DeviceActionResult("completed","누구에게 전화할까요?").json())])
        _=try value.receive(start("answer"));XCTAssertFalse(spoken(try value.receive(audio("answer"))))
        _=try value.receive(caption("answer",text:"누구에게 전화할까요?"));let actions=try value.receive(done("answer"))
        XCTAssertTrue(spoken(actions));XCTAssertTrue(sent(actions).isEmpty);XCTAssertNotNil(value.completedTurnInput)
    }
    func testPhoneEvidenceCancelledToolIsEvidenceAndMustNeverAutoRetryAction() throws {
        var value=try ready();_=try value.receive(start());_=try value.receive(done(tool:"phone_action"))
        _=try value.submitToolOutputs(responseID:"r",outputs:[.init(callID:"c-r",json:try DeviceActionResult("cancelled","사용자가 취소해 실행하지 않았어요.").json())])
        _=try value.receive(start("answer"));_=try value.receive(audio("answer"));_=try value.receive(caption("answer",text:"사용자가 취소해 실행하지 않았어요."))
        let actions=try value.receive(done("answer"));XCTAssertTrue(spoken(actions));XCTAssertTrue(sent(actions).isEmpty)
    }
    func testPhoneEvidenceWrongToolFailureCannotSatisfyPhoneRequirement() throws {
        var value=try ready();_=try value.receive(start());let rejected=try value.receive(done(tool:"other_tool"))
        XCTAssertEqual(sent(rejected).count,2);XCTAssertTrue(sent(rejected)[0].contains("communication_requires_phone_action"))
        _=try value.receive(start("answer"));XCTAssertFalse(spoken(try value.receive(audio("answer"))));_=try value.receive(caption("answer",text:"다른 도구는 실행하지 않았어요."))
        let actions=try value.receive(done("answer"));XCTAssertFalse(spoken(actions));XCTAssertEqual(sent(actions).count,2)
    }
    func testPhoneEvidenceReceiptMismatchDoesNotRetryAlreadyAttemptedAction() throws {
        var value=try ready();_=try value.receive(start());_=try value.receive(done(tool:"phone_action"))
        _=try value.submitToolOutputs(responseID:"r",outputs:[.init(callID:"c-r",json:try DeviceActionResult("cancelled","취소했어요.").json())])
        _=try value.receive(start("answer"));_=try value.receive(audio("answer"));_=try value.receive(caption("answer"))
        let actions=try value.receive(done("answer"));XCTAssertFalse(spoken(actions));XCTAssertTrue(sent(actions).isEmpty);XCTAssertNil(value.completedTurnInput)
    }
    func testPhoneEvidenceAbsentDeclarationDoesNotInventUnavailableTool() throws {
        var value=try ready(phone:false);_=try value.receive(start());XCTAssertTrue(spoken(try value.receive(audio())))
        XCTAssertTrue(sent(try value.receive(done())).isEmpty)
    }
    func testPhoneEvidenceOrdinaryAndTranslationRequestsKeepStreaming() throws {
        for text in ["오늘도 힘내자", "전화 걸어줘를 영어로 번역해줘", "전화 거는 방법 알려줘"] {
            var value=try ready(text:text);_=try value.receive(start());XCTAssertTrue(spoken(try value.receive(audio())))
            XCTAssertTrue(sent(try value.receive(done())).isEmpty)
        }
    }
    func testPhoneEvidenceLateFinalInterruptsCurrentUnverifiedAudioAndClearsCaption() throws {
        var value=try ready(text:nil);_=try value.receive(start());XCTAssertTrue(spoken(try value.receive(audio())))
        _=try value.receive(caption())
        let actions=try value.receive(event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":"엄마 전화 걸어줘"]))
        XCTAssertTrue(actions.contains(.interruptOutput));XCTAssertTrue(actions.contains(.outputText(id:"r",text:"")))
        XCTAssertFalse(spoken(try value.receive(audio())));XCTAssertEqual(sent(try value.receive(done())).count,2)
    }
    func testPhoneEvidenceLateFinalAfterAnswerCannotKeepCompletedHandoffAuthority() throws {
        var value=try ready(text:nil);_=try value.receive(start());_=try value.receive(caption());_=try value.receive(done())
        let actions=try value.receive(event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":"엄마 전화 걸어줘"]))
        XCTAssertEqual(sent(actions).count,2);XCTAssertNil(value.completedTurnInput);XCTAssertTrue(value.turnInProgress)
        let repeated=try value.receive(event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":"엄마 전화 걸어줘"]))
        XCTAssertTrue(sent(repeated).isEmpty)
    }
    func testPhoneEvidenceConflictingFinalCannotAuthorizeRepair() throws {
        var value=try ready();_=try value.receive(start())
        _=try value.receive(event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":"아빠 전화 걸어줘"]))
        let actions=try value.receive(done());XCTAssertTrue(sent(actions).isEmpty);XCTAssertNil(value.completedTurnInput)
    }
    func testPhoneEvidenceOtherUtteranceFinalCannotChangeCurrentRequirement() throws {
        var value=try ready(text:"일반 대화");_=try value.receive(start())
        _=try value.receive(event("conversation.item.input_audio_transcription.completed",["item_id":"old","transcript":"엄마 전화 걸어줘"]))
        XCTAssertTrue(spoken(try value.receive(audio())));XCTAssertTrue(sent(try value.receive(done())).isEmpty)
    }
    func testPhoneEvidenceCancelledOrIncompleteModelResponseDoesNotRetry() throws {
        for status in ["cancelled","incomplete"] {
            var value=try ready();_=try value.receive(start());let actions=try value.receive(done(status:status))
            XCTAssertTrue(sent(actions).isEmpty);XCTAssertFalse(value.turnInProgress);XCTAssertNil(value.completedTurnInput)
        }
    }
    func testPhoneEvidenceNewUtteranceResetsRetryAndDoesNotInheritToolEvidence() throws {
        var value=try ready();_=try value.receive(start());_=try value.receive(done())
        _=try value.receive(event("input_audio_buffer.speech_started",["item_id":"next"]))
        _=try value.receive(event("conversation.item.input_audio_transcription.completed",["item_id":"next","transcript":"아빠 전화 걸어줘"]))
        _=try value.receive(start("next"));XCTAssertEqual(sent(try value.receive(done("next"))).count,2)
    }
    func testPhoneEvidenceLivenessAllowsBothConfirmationStagesButRemainsBounded() throws {
        var value=ConversationLiveness()
        value.observe(.toolCalls(responseID:"r",calls:[.init(responseID:"r",callID:"c",name:"phone_action",arguments:"{}")]),now:0)
        XCTAssertNil(value.poll(now:35_000));XCTAssertNil(value.poll(now:109_999));XCTAssertEqual(value.poll(now:110_000),.responseIdle)
    }
    func testPhoneEvidenceOrdinaryToolDeadlineAndRetryAwaitingDeadlineStayThirtyFiveSeconds() throws {
        var value=ConversationLiveness()
        value.observe(.toolCalls(responseID:"r",calls:[.init(responseID:"r",callID:"c",name:"other_tool",arguments:"{}")]),now:0)
        XCTAssertEqual(value.poll(now:35_000),.responseIdle)
        var protocolValue=try ready();_=try protocolValue.receive(start());let actions=try protocolValue.receive(done())
        value=ConversationLiveness();value.observe(.responseStarted("r"),now:0)
        for action in actions {value.observe(action,now:1_000)}
        XCTAssertFalse(value.expectsMicrophoneFrames);XCTAssertNil(value.poll(now:35_999));XCTAssertEqual(value.poll(now:36_000),.responseIdle)
    }
    func testPhoneEvidenceLatchedFollowupCannotDispatchWrongToolAfterSlotsExpire() throws {
        var value=try ready(pending:true,text:"사진 찍어줘");_=try value.receive(start())
        value.communicationPending=false
        let actions=try value.receive(done(tool:"other_tool"))
        XCTAssertFalse(actions.contains{if case .toolCalls=$0{return true};return false})
        XCTAssertEqual(sent(actions).count,2);XCTAssertTrue(sent(actions)[0].contains("communication_requires_phone_action"));XCTAssertTrue(value.turnInProgress)
        XCTAssertNil(value.confirmedToolInput(responseID:"r"))
    }
    func testPhoneEvidenceMixedBatchReturnsEveryFailureWithoutDispatchingPhoneOrOtherTool() throws {
        var value=try ready();_=try value.receive(start())
        let calls:[[String:Any]]=[["type":"function_call","call_id":"one","name":"phone_action","arguments":"{}"],["type":"function_call","call_id":"two","name":"other_tool","arguments":"{}"]]
        let actions=try value.receive(event("response.done",["response":["id":"r","status":"completed","output":calls]]))
        XCTAssertFalse(actions.contains{if case .toolCalls=$0{return true};return false});XCTAssertEqual(sent(actions).count,3)
        for output in sent(actions).prefix(2) {XCTAssertTrue(output.contains("communication_requires_phone_action"))}
    }
    func testPhoneEvidenceFinalASRBeforeToolBatchCompletionAlsoBlocksWrongDispatch() throws {
        var value=try ready(text:nil);_=try value.receive(start())
        _=try value.receive(event("response.function_call_arguments.done",["response_id":"r","call_id":"c-r","name":"other_tool","arguments":"{}"]))
        _=try value.receive(event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":"엄마 전화 걸어줘"]))
        let actions=try value.receive(done())
        XCTAssertFalse(actions.contains{if case .toolCalls=$0{return true};return false});XCTAssertEqual(sent(actions).count,2)
    }
    func testPhoneEvidenceOrdinaryRequestStillDispatchesDeclaredOtherTool() throws {
        var value=try ready(text:"오늘 일정 알려줘");_=try value.receive(start())
        let actions=try value.receive(done(tool:"other_tool"))
        XCTAssertTrue(actions.contains{if case .toolCalls=$0{return true};return false});XCTAssertTrue(sent(actions).isEmpty)
    }
}
