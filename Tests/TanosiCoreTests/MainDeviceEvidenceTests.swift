import Foundation
import XCTest
@testable import TanosiCore

final class MainDeviceEvidenceTests: XCTestCase {
    private let all: Set<String> = ["phone_action", "inspect_view", "control_glasses", "clarify_device_request", "set_clock", "current_location"]
    private let pcm = Data([1, 0, 2, 0])
    private func event(_ type: String, _ fields: [String: Any] = [:]) throws -> Data {
        var value = fields; value["type"] = type; return try JSONSerialization.data(withJSONObject: value)
    }
    private func ready(_ text: String? = "사진 찍어줘", names: [String] = ["control_glasses", "clarify_device_request", "phone_action", "other_tool"]) throws -> OmniProtocol {
        let declarations = names.map { ["type": "function", "function": ["name": $0, "parameters": ["type": "object"]]] as [String: Any] }
        let config = try OmniToolConfiguration(declarations: JSONSerialization.data(withJSONObject: declarations), instructions: "test",
            receiptToolNames: Set(names.filter { $0 != "other_tool" }), verifyFailedReceipts: true)
        var p = OmniProtocol(tools: config)
        _ = try p.receive(event("session.created")); _ = try p.receive(event("session.updated"))
        _ = try p.receive(event("input_audio_buffer.speech_started", ["item_id": "u"]))
        if let text { _ = try p.receive(asr(text)) }; return p
    }
    private func asr(_ text: String, id: String = "u") throws -> Data { try event("conversation.item.input_audio_transcription.completed", ["item_id": id, "transcript": text]) }
    private func start(_ id: String = "r") throws -> Data { try event("response.created", ["response": ["id": id]]) }
    private func audio(_ id: String = "r") throws -> Data { try event("response.audio.delta", ["response_id": id, "delta": pcm.base64EncodedString()]) }
    private func caption(_ text: String, id: String = "r") throws -> Data { try event("response.audio_transcript.done", ["response_id": id, "item_id": "spoken", "transcript": text]) }
    private func done(_ id: String = "r", tools: [String] = [], status: String = "completed") throws -> Data {
        let output: [[String: Any]] = tools.enumerated().map { ["type": "function_call", "call_id": id + "-\($0.offset)", "name": $0.element, "arguments": "{}"] }
        return try event("response.done", ["response": ["id": id, "status": status, "output": output]])
    }
    private func sent(_ actions: [OmniAction]) -> [String] { actions.compactMap { if case .send(let value) = $0 { return value }; return nil } }
    private func spoken(_ actions: [OmniAction]) -> Bool { actions.contains { if case .audio = $0 { return true }; if case .verifiedReceiptAudio = $0 { return true }; return false } }
    private func dispatched(_ actions: [OmniAction]) -> Bool { actions.contains { if case .toolCalls = $0 { return true }; return false } }
    func testEvidencePriorityKeepsCommunicationAndVisualRequestsSeparateFromStoredPhoto() {
        XCTAssertEqual(MainToolEvidence.required("엄마에게 사진 찍어줘라고 문자 보내줘", declared: all), "phone_action")
        XCTAssertEqual(MainToolEvidence.required("사진 찍어줘", communicationPending: true, declared: all), "phone_action")
        XCTAssertEqual(MainToolEvidence.required("눈앞에 보이는 물건 설명해줘", declared: all), "inspect_view")
        XCTAssertNil(MainToolEvidence.required("사진 찍어줘", communicationPending: true, declared: ["control_glasses"]))
    }
    func testEvidenceUsesDeviceGrammarAndOnlyDeclaredAdapters() {
        for text in ["사진 찍어줘", "영상 촬영해줘", "녹화 종료해줘"] { XCTAssertEqual(MainToolEvidence.required(text, declared: all), "control_glasses") }
        XCTAssertEqual(MainToolEvidence.required("사진 3장 찍어줘", declared: all), "clarify_device_request")
        XCTAssertEqual(MainToolEvidence.required("오전 7시 알람 맞춰줘", declared: all), "set_clock")
        XCTAssertNil(MainToolEvidence.required("오전 7시 알람 맞춰줘", declared: ["control_glasses", "clarify_device_request"]))
        XCTAssertNil(MainToolEvidence.required("사진 찍어줘", declared: []))
    }
    func testEvidenceOrdinaryNegatedAndExplainedRequestsDoNotNeedDeviceExecution() {
        for text in ["사진 찍지 마", "사진 찍는 방법 알려줘", "'사진 찍어줘'를 영어로 번역해줘", "오늘 기분이 좋아", "여기 풍경이 좋네"] {
            XCTAssertNil(MainToolEvidence.required(text, declared: all), text)
        }
    }
    func testEvidenceLocationRequiresNarrowIntentAndADeclaredLocationAdapter() {
        XCTAssertEqual(MainToolEvidence.required("여기가 어디야?", declared: all), "current_location")
        XCTAssertNil(MainToolEvidence.required("여기가 어디야?", declared: ["device_location_state"]))
        XCTAssertNil(MainToolEvidence.required("여기가 어디야를 번역해줘", declared: all))
    }
    func testDeviceEvidenceSuppressesInventedPhotoAndVideoCompletion() throws {
        for text in ["사진 찍어줘", "영상 촬영해줘", "녹화 종료해줘"] {
            var p = try ready(text); _ = try p.receive(start())
            XCTAssertFalse(spoken(try p.receive(audio())))
            XCTAssertEqual(try p.receive(caption("저장 완료했어요.")), [.responseProgress("r")])
            let actions = try p.receive(done()); XCTAssertEqual(sent(actions).count, 2)
            XCTAssertTrue(sent(actions)[0].contains("control_glasses")); XCTAssertNil(p.completedTurnInput)
        }
    }
    func testDeviceEvidenceRepairRetainsOriginalUtteranceAndAndroidMessageShape() throws {
        var p = try ready(); _ = try p.receive(start()); let repair = sent(try p.receive(done()))
        let outer = try JSONSerialization.jsonObject(with: Data(repair[0].utf8)) as! [String: Any]
        let item = outer["item"] as! [String: Any], content = (item["content"] as! [[String: Any]])[0]
        XCTAssertEqual(item["role"] as? String, "user"); XCTAssertEqual(content["type"] as? String, "input_text")
        XCTAssertEqual(content["text"] as? String, MainToolEvidence.retry("control_glasses"))
        _ = try p.receive(start("fixed")); XCTAssertTrue(dispatched(try p.receive(done("fixed", tools: ["control_glasses"]))))
        XCTAssertEqual(p.confirmedToolInput(responseID: "fixed"), .init(itemID: "u", transcript: "사진 찍어줘"))
    }
    func testDeviceEvidenceOnlyOneRepairThenHonestFailureWithoutAction() throws {
        var p = try ready(); _ = try p.receive(start()); _ = try p.receive(done())
        _ = try p.receive(start("retry")); _ = try p.receive(audio("retry"))
        let actions = try p.receive(done("retry")); XCTAssertTrue(sent(actions).isEmpty); XCTAssertFalse(spoken(actions)); XCTAssertFalse(dispatched(actions))
        XCTAssertFalse(p.turnInProgress); XCTAssertNil(p.completedTurnInput)
        XCTAssertTrue(actions.contains(.receiptRejected("필요한 기능의 실행 결과를 확인하지 못했어요. 다시 요청해 주세요.")))
    }
    func testDeviceEvidenceAmbiguousRequestNeedsAppClarificationNotHardwareTool() throws {
        var p = try ready("사진 3장 찍어줘"); _ = try p.receive(start())
        let wrong = try p.receive(done(tools: ["control_glasses"]))
        XCTAssertFalse(dispatched(wrong)); XCTAssertTrue(sent(wrong)[0].contains("clarify_device_request"))
        _ = try p.receive(start("answer")); let repair = sent(try p.receive(done("answer")))
        XCTAssertEqual(repair.count, 2); XCTAssertTrue(repair[0].contains("clarify_device_request"))
    }
    func testDeviceEvidenceWrongToolCannotExecuteOrSatisfyTheRequiredTool() throws {
        var p = try ready(); _ = try p.receive(start()); let wrong = try p.receive(done(tools: ["other_tool"]))
        XCTAssertFalse(dispatched(wrong)); XCTAssertEqual(sent(wrong).count, 2)
        XCTAssertTrue(sent(wrong)[0].contains("device_requires_requested_tool"))
        _ = try p.receive(start("answer")); XCTAssertFalse(spoken(try p.receive(audio("answer"))))
        XCTAssertEqual(sent(try p.receive(done("answer"))).count, 2)
    }
    func testNavigationAllowsPlaceLookupBeforeConfirmation() throws {
        var p = try ready("일산 호수공원으로 안내해줘", names: ["map_place", "start_map_navigation", "public_search"])
        _ = try p.receive(start())
        let actions = try p.receive(done(tools: ["map_place"]))
        XCTAssertTrue(dispatched(actions))
        XCTAssertEqual(p.confirmedToolInput(responseID: "r")?.transcript, "일산 호수공원으로 안내해줘")
    }
    func testDeviceEvidenceMixedBatchIsRejectedAndMustNotAutomaticallyExecuteAgain() throws {
        var p = try ready(); _ = try p.receive(start()); let wrong = try p.receive(done(tools: ["control_glasses", "other_tool"]))
        XCTAssertFalse(dispatched(wrong)); XCTAssertEqual(sent(wrong).count, 3)
        _ = try p.receive(start("answer")); let actions = try p.receive(done("answer"))
        XCTAssertTrue(sent(actions).isEmpty); XCTAssertFalse(dispatched(actions)); XCTAssertNil(p.completedTurnInput)
    }
    func testDeviceEvidenceActualRequestedReceiptOnlyReleasesAppMessage() throws {
        var p = try ready(); _ = try p.receive(start()); _ = try p.receive(done(tools: ["control_glasses"]))
        let message = GlassesControlAction.photo.requestedMessage
        _ = try p.submitToolOutputs(responseID: "r", outputs: [.init(callID: "r-0", json: try DeviceActionResult("requested", message).json())])
        _ = try p.receive(start("answer")); XCTAssertFalse(spoken(try p.receive(audio("answer"))))
        _ = try p.receive(caption(message, id: "answer")); let actions = try p.receive(done("answer"))
        XCTAssertTrue(spoken(actions)); XCTAssertTrue(sent(actions).isEmpty)
    }
    func testDeviceEvidenceCancelledOrUnknownHardwareOutcomeNeverTriggersRetry() throws {
        for status in ["cancelled", "outcome_unknown", "failed"] {
            var p = try ready(); _ = try p.receive(start()); _ = try p.receive(done(tools: ["control_glasses"]))
            _ = try p.submitToolOutputs(responseID: "r", outputs: [.init(callID: "r-0", json: try DeviceActionResult(status, "안경에서 상태를 확인해 주세요.").json())])
            _ = try p.receive(start("answer")); _ = try p.receive(audio("answer")); _ = try p.receive(caption("저장 완료했어요.", id: "answer"))
            let actions = try p.receive(done("answer")); XCTAssertFalse(spoken(actions)); XCTAssertTrue(sent(actions).isEmpty)
        }
    }
    func testDeviceEvidenceOrdinaryAndUnavailableToolsStillStreamNormally() throws {
        for (text, names) in [("오늘도 힘내자", ["control_glasses"]), ("사진 찍어줘를 번역해줘", ["control_glasses"]), ("사진 찍어줘", ["other_tool"]), ("오전 7시 알람 맞춰줘", ["control_glasses", "clarify_device_request"])] {
            var p = try ready(text, names: names); _ = try p.receive(start())
            XCTAssertTrue(spoken(try p.receive(audio()))); XCTAssertTrue(sent(try p.receive(done())).isEmpty)
        }
    }
    func testDeviceEvidenceLateASRStopsRemainingUnverifiedOutput() throws {
        var p = try ready(nil); _ = try p.receive(start()); XCTAssertTrue(spoken(try p.receive(audio())))
        _ = try p.receive(caption("찍었어요.")); let actions = try p.receive(asr("사진 찍어줘"))
        XCTAssertTrue(actions.contains(.interruptOutput)); XCTAssertTrue(actions.contains(.outputText(id: "r", text: "")))
        XCTAssertFalse(spoken(try p.receive(audio()))); XCTAssertEqual(sent(try p.receive(done())).count, 2)
    }
    func testDeviceEvidenceLateASRAfterAnswerClearsCompletedAuthorityAndRetriesOnce() throws {
        var p = try ready(nil); _ = try p.receive(start()); _ = try p.receive(caption("찍었어요.")); _ = try p.receive(done())
        XCTAssertEqual(sent(try p.receive(asr("사진 찍어줘"))).count, 2); XCTAssertNil(p.completedTurnInput)
        XCTAssertTrue(sent(try p.receive(asr("사진 찍어줘"))).isEmpty)
    }
    func testDeviceEvidenceLateASRAfterToolBatchCannotAuthorizeWrongWaitingExecutor() throws {
        for tool in ["other_tool", "control_glasses"] {
            var p = try ready(nil); _ = try p.receive(start())
            XCTAssertTrue(dispatched(try p.receive(done(tools: [tool])))); _ = try p.receive(asr("사진 찍어줘"))
            if tool == "control_glasses" { XCTAssertEqual(p.confirmedToolInput(responseID: "r"), .init(itemID: "u", transcript: "사진 찍어줘")) }
            else { XCTAssertNil(p.confirmedToolInput(responseID: "r")) }
        }
    }
    func testDeviceEvidencePhoneBodyPrioritySurvivesPrivateSlotExpiry() throws {
        var p = try ready(nil); p.communicationPending = true; _ = try p.receive(asr("사진 찍어줘")); p.communicationPending = false
        _ = try p.receive(start()); let actions = try p.receive(done(tools: ["control_glasses"]))
        XCTAssertFalse(dispatched(actions)); XCTAssertTrue(sent(actions)[0].contains("communication_requires_phone_action"))
    }
    func testDeviceEvidenceConflictingASROrCancelledResponseCannotAuthorizeRepair() throws {
        var p = try ready(); _ = try p.receive(asr("영상 촬영해줘")); _ = try p.receive(start())
        XCTAssertTrue(sent(try p.receive(done())).isEmpty); XCTAssertNil(p.completedTurnInput)
        for status in ["cancelled", "incomplete"] {
            p = try ready(); _ = try p.receive(start()); XCTAssertTrue(sent(try p.receive(done(status: status))).isEmpty)
        }
    }
    func testDeviceEvidenceNewUtteranceDoesNotInheritPreviousToolResult() throws {
        var p = try ready(); _ = try p.receive(start()); _ = try p.receive(done(tools: ["control_glasses"]))
        _ = try p.submitToolOutputs(responseID: "r", outputs: [.init(callID: "r-0", json: try DeviceActionResult("requested", "요청했어요.").json())])
        _ = try p.receive(event("input_audio_buffer.speech_started", ["item_id": "next"]))
        _ = try p.receive(asr("녹화 종료해줘", id: "next")); _ = try p.receive(start("next"))
        XCTAssertFalse(spoken(try p.receive(audio("next")))); XCTAssertEqual(sent(try p.receive(done("next"))).count, 2)
    }
}
