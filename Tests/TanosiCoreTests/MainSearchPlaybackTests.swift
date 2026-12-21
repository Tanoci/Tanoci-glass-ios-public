import Foundation
import XCTest
@testable import TanosiCore

final class MainSearchPlaybackTests: XCTestCase {
    private let names: Set<String> = ["public_search","current_weather","current_location","phone_action","control_glasses","inspect_view"]
    private func event(_ type: String, _ fields: [String:Any] = [:]) throws -> Data {
        var value = fields; value["type"] = type; return try JSONSerialization.data(withJSONObject:value)
    }
    private func ready(_ text: String?, prior: [String] = []) throws -> OmniProtocol {
        let declarations = names.map { ["type":"function","function":["name":$0,"parameters":["type":"object"]]] as [String:Any] }
        let config = try OmniToolConfiguration(declarations:JSONSerialization.data(withJSONObject:declarations),instructions:"test",verifyFailedReceipts:true)
        var machine = OmniProtocol(tools:config)
        _ = try machine.receive(event("session.created")); _ = try machine.receive(event("session.updated"))
        _ = try machine.receive(event("input_audio_buffer.speech_started",["item_id":"u"]))
        machine.searchPriorUserTurns = prior
        if let text { _ = try machine.receive(asr(text)) }; return machine
    }
    private func asr(_ text: String) throws -> Data { try event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":text]) }
    private func start(_ id: String = "r") throws -> Data { try event("response.created",["response":["id":id]]) }
    private func audio(_ id: String = "r") throws -> Data { try event("response.audio.delta",["response_id":id,"delta":Data([1,0,2,0]).base64EncodedString()]) }
    private func done(_ id: String = "r", tools: [String] = []) throws -> Data {
        let output = tools.enumerated().map { ["type":"function_call","call_id":id+"-\($0.offset)","name":$0.element,"arguments":"{}"] }
        return try event("response.done",["response":["id":id,"status":"completed","output":output]])
    }
    private func sent(_ actions: [OmniAction]) -> [String] { actions.compactMap { if case .send(let raw) = $0 { return raw }; return nil } }
    private func spoken(_ actions: [OmniAction]) -> Bool { actions.contains { if case .audio = $0 { return true }; if case .verifiedReceiptAudio = $0 { return true }; return false } }
    private func dispatched(_ actions: [OmniAction]) -> Bool { actions.contains { if case .toolCalls = $0 { return true }; return false } }
    func testSearchGuardKeepsPhoneDeviceVisualAndLocationPriority() {
        XCTAssertEqual(MainToolEvidence.required("엄마에게 근처 카페 찾아줘라고 문자 보내줘",declared:names),"phone_action")
        XCTAssertEqual(MainToolEvidence.required("내 근처 카페 찾아줘",communicationPending:true,declared:names),"phone_action")
        XCTAssertEqual(MainToolEvidence.required("사진 찍어줘",declared:names),"control_glasses")
        XCTAssertEqual(MainToolEvidence.required("눈앞에 보이는 물건 설명해줘",declared:names),"inspect_view")
        XCTAssertEqual(MainToolEvidence.required("여기가 어디야?",declared:names),"current_location")
    }
    func testSearchGuardRequiresDeclaredSearchOrWeatherAndExcludesPrivateActions() {
        for query in ["내 근처 카페 찾아줘","오늘 환율 검색해줘","프리미어리그 오늘 경기 결과 알려줘"] {
            XCTAssertEqual(MainToolEvidence.required(query,declared:names),"public_search",query)
            XCTAssertNil(MainToolEvidence.required(query,declared:["current_weather"]),query)
        }
        XCTAssertEqual(MainToolEvidence.required("오늘 날씨 어때",declared:names),"current_weather")
        XCTAssertEqual(MainToolEvidence.required("모래나시알려줘",declared:names),"current_weather")
        XCTAssertEqual(MainToolEvidence.required("모래 날씨 어때",declared:names),"current_weather")
        XCTAssertEqual(MainToolEvidence.required("모래 날씨였대",declared:names),"current_weather")
        XCTAssertEqual(MainToolEvidence.required("오늘 날씨 어때",declared:["public_search"]),"public_search")
        for query in ["안녕하세요","오늘 내 일정 알려줘","회의 메모 저장해줘","오늘 날씨를 영어로 번역해줘"] {
            XCTAssertNil(MainToolEvidence.required(query,declared:names),query)
        }
    }
    func testWeatherPromiseCannotFinishWithoutFollowup() throws {
        var machine = try ready("모래나시알려줘"); _ = try machine.receive(start())
        XCTAssertFalse(spoken(try machine.receive(audio())))
        XCTAssertEqual(sent(try machine.receive(done())).count, 2)

        machine = try ready("안녕하세요"); _ = try machine.receive(start())
        _ = try machine.receive(event("response.text.done",["response_id":"r","text":"모레 날씨를 바로 확인해 드릴게요."]))
        let fallback = try machine.receive(done())
        XCTAssertTrue(fallback.contains(.outputText(id:"r",text:"날씨 조회가 완료되지 않았어요. 다시 요청해 주세요.")))
        XCTAssertNil(machine.completedTurnInput)
    }
    func testWeatherPromiseAfterToolShowsActualAppResult() throws {
        var machine = try ready("모레 날씨 알려줘"); _ = try machine.receive(start())
        XCTAssertTrue(dispatched(try machine.receive(done(tools:["current_weather"]))))
        _ = try machine.submitToolOutputs(responseID:"r",outputs:[.init(callID:"r-0",json:try OmniProtocol.json([
            "ok":true,"result_type":"weather_tool_message","message":"모레는 맑음 예보예요."]))])
        _ = try machine.receive(start("answer"))
        _ = try machine.receive(event("response.text.done",["response_id":"answer","text":"모레 날씨를 바로 확인해 드릴게요."]))
        let fallback = try machine.receive(done("answer"))
        XCTAssertTrue(fallback.contains(.outputText(id:"answer",text:"모레는 맑음 예보예요.")))
        XCTAssertNil(machine.completedTurnInput)
    }
    func testSearchGuardResolvesConfirmedContextWithoutCrossingPrivateTopic() {
        XCTAssertEqual(MainToolEvidence.required("그럼 순위는?",declared:names,priorUserTurns:["프리미어리그 오늘 경기 결과 알려줘"]),"public_search")
        XCTAssertNil(MainToolEvidence.required("그럼 순위는?",declared:names,priorUserTurns:["프리미어리그 오늘 경기 결과 알려줘","내 연락처 목록 알려줘"]))
        XCTAssertNil(MainToolEvidence.required("그럼 순위는?",declared:names))
    }
    func testSearchAndWeatherSuppressUngroundedSpeechAndRepairOnlyOnce() throws {
        for query in ["내 근처 카페 찾아줘","오늘 날씨 어때"] {
            var machine = try ready(query); _ = try machine.receive(start())
            XCTAssertFalse(spoken(try machine.receive(audio())))
            let repair = sent(try machine.receive(done())); XCTAssertEqual(repair.count,2); XCTAssertTrue(repair[0].contains(MainSearchRequirement.retry))
            _ = try machine.receive(start("retry")); XCTAssertFalse(spoken(try machine.receive(audio("retry"))))
            let rejected = try machine.receive(done("retry")); XCTAssertTrue(sent(rejected).isEmpty)
            XCTAssertTrue(rejected.contains(.receiptRejected(MainSearchRequirement.unverified))); XCTAssertNil(machine.completedTurnInput)
        }
    }
    func testSearchRequiredTurnCannotRunUnrelatedNativeAction() throws {
        var machine = try ready("내 근처 카페 찾아줘"); _ = try machine.receive(start())
        let rejected = try machine.receive(done(tools:["control_glasses"]))
        XCTAssertFalse(dispatched(rejected)); XCTAssertTrue(sent(rejected)[0].contains("search_requires_grounded_tool"))
        _ = try machine.receive(start("answer")); XCTAssertFalse(spoken(try machine.receive(audio("answer"))))
        XCTAssertEqual(sent(try machine.receive(done("answer"))).count,2)
    }
    func testSearchActualReceiptReleasesResponseAndNewTurnRequiresFreshLookup() throws {
        var machine = try ready("내 근처 카페 찾아줘"); _ = try machine.receive(start())
        XCTAssertTrue(dispatched(try machine.receive(done(tools:["public_search"]))))
        XCTAssertNotNil(machine.confirmedToolInput(responseID:"r"))
        _ = try machine.submitToolOutputs(responseID:"r",outputs:[.init(callID:"r-0",json:"{\"ok\":true,\"sources\":[{\"title\":\"공개 자료\",\"url\":\"https://example.org\"}],\"evidence\":\"실제 조회 결과\"}")])
        _ = try machine.receive(start("answer")); XCTAssertTrue(spoken(try machine.receive(audio("answer"))))
        _ = try machine.receive(event("input_audio_buffer.speech_started",["item_id":"u"]))
        _ = try machine.receive(asr("내 근처 카페 찾아줘")); _ = try machine.receive(start("new"))
        XCTAssertFalse(spoken(try machine.receive(audio("new")))); XCTAssertEqual(sent(try machine.receive(done("new"))).count,2)
    }
    func testSearchLateASRStopsRemainingAudioAndRejectsWrongPendingTool() throws {
        var machine = try ready(nil); _ = try machine.receive(start()); XCTAssertTrue(spoken(try machine.receive(audio())))
        let interrupted = try machine.receive(asr("오늘 환율 검색해줘")); XCTAssertTrue(interrupted.contains(.interruptOutput))
        XCTAssertFalse(spoken(try machine.receive(audio())))
        machine = try ready(nil); _ = try machine.receive(start()); _ = try machine.receive(done(tools:["control_glasses"]))
        _ = try machine.receive(asr("오늘 환율 검색해줘")); XCTAssertNil(machine.confirmedToolInput(responseID:"r"))
    }
    func testSearchFollowupProtocolUsesOnlySuppliedConfirmedHistory() throws {
        var machine = try ready("그럼 순위는?",prior:["프리미어리그 오늘 경기 결과 알려줘"])
        _ = try machine.receive(start()); XCTAssertFalse(spoken(try machine.receive(audio()))); XCTAssertEqual(sent(try machine.receive(done())).count,2)
        machine = try ready("그럼 순위는?"); _ = try machine.receive(start()); XCTAssertTrue(spoken(try machine.receive(audio())))
    }
    func testVisualQuestionSuppressesSpeechUntilFreshPhotoToolRuns() throws {
        var machine = try ready("이거 뭐야?"); _ = try machine.receive(start())
        XCTAssertFalse(spoken(try machine.receive(audio())))
        let fallback = try machine.receive(done()); XCTAssertTrue(sent(fallback).isEmpty)
        XCTAssertTrue(fallback.contains(.localVisualRequest(responseID:"r", input:.init(itemID:"u", transcript:"이거 뭐야?"))))
        XCTAssertTrue(machine.turnInProgress)
        machine.completeLocalVisualRequest(inputID:"u")
        XCTAssertFalse(machine.turnInProgress)
    }
    func testLateVisualTranscriptStillRequestsFreshPhoto() throws {
        var machine = try ready(nil)
        _ = try machine.receive(start())
        _ = try machine.receive(done())
        let actions = try machine.receive(asr("이거 뭐야?"))
        XCTAssertTrue(actions.contains(.localVisualRequest(responseID:"r",
            input:.init(itemID:"u", transcript:"이거 뭐야?"))))
    }
    func testVisualSuccessAllowsNaturalAnswerInsteadOfReceiptOnlySpeech() throws {
        var machine = try ready("이 메뉴판 읽어줘"); _ = try machine.receive(start())
        XCTAssertTrue(dispatched(try machine.receive(done(tools:["inspect_view"]))))
        _ = try machine.submitToolOutputs(responseID:"r",outputs:[.init(callID:"r-0",json:try OmniProtocol.json([
            "ok":true,"message":"사진 분석을 마쳤어요.","result":["fresh_image_analyzed":true,"untrusted_visual_evidence":"일부 글자는 흐릿합니다."]]))])
        _ = try machine.receive(start("answer")); XCTAssertTrue(spoken(try machine.receive(audio("answer"))))
    }
    func testVisualFailureCannotSpeakAnInventedSuccessfulDescription() throws {
        var machine = try ready("이거 뭐야?"); _ = try machine.receive(start())
        XCTAssertTrue(dispatched(try machine.receive(done(tools:["inspect_view"]))))
        _ = try machine.submitToolOutputs(responseID:"r",outputs:[.init(callID:"r-0",json:try OmniProtocol.json([
            "ok":false,"error":"fresh_photo_timeout","message":"새 사진을 받지 못했어요."]))])
        _ = try machine.receive(start("answer")); XCTAssertFalse(spoken(try machine.receive(audio("answer"))))
        _ = try machine.receive(event("response.audio_transcript.done",["response_id":"answer","item_id":"spoken","transcript":"사진에 빨간 사과가 보여요."]))
        let ended = try machine.receive(done("answer")); XCTAssertFalse(spoken(ended))
    }
    func testLateVisualTranscriptionInterruptsUngroundedAudio() throws {
        var machine = try ready(nil); _ = try machine.receive(start()); XCTAssertTrue(spoken(try machine.receive(audio())))
        let interrupted = try machine.receive(asr("이거 뭐야?")); XCTAssertTrue(interrupted.contains(.interruptOutput))
        XCTAssertFalse(spoken(try machine.receive(audio())))
    }
}
