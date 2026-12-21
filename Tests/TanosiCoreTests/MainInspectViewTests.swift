import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainInspectViewTests: XCTestCase {
    private func call(_ id: String = "c", args: String = "{}", name: String = "inspect_view") -> OmniToolCall {
        .init(responseID:"r",callID:id,name:name,arguments:args)
    }
    private func input(_ id: String = "u", text: String = "이거 뭐야?") -> OmniToolInput { .init(itemID:id,transcript:text) }
    private func object(_ outputs: [OmniToolOutput]) throws -> [String:Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with:Data(XCTUnwrap(outputs.first).json.utf8)) as? [String:Any])
    }
    private func tool(_ inspect: @escaping @MainActor (String) async throws -> VisualAnalysisEvidence = { _ in try .init(text:"흐릿한 메뉴판으로 보입니다.") }) throws -> MainInspectViewTools {
        try .init(available:{true},inspect:{ question,_ in try await inspect(question) },cancel:{})
    }
    func testNoArgumentDeclarationUsesExactOriginalQuestionAndUntrustedEvidence() async throws {
        var questions: [String] = []; let t = try tool { questions.append($0); return try .init(text:"흐릿해서 일부 글자는 읽을 수 없습니다.") }
        let result = try object(await t.execute(calls:[call()],input:input(text:"이 메뉴판 읽어줘")))
        XCTAssertEqual(questions,["이 메뉴판 읽어줘"]); XCTAssertEqual(result["ok"] as? Bool,true)
        let data = try XCTUnwrap(result["result"] as? [String:Any]); XCTAssertEqual(data["fresh_image_analyzed"] as? Bool,true)
        XCTAssertEqual(data["untrusted_visual_evidence"] as? String,"흐릿해서 일부 글자는 읽을 수 없습니다.")
        XCTAssertEqual(t.configuration.names,["inspect_view"]); XCTAssertTrue(t.configuration.receiptToolNames.isEmpty)
        let declaration = try XCTUnwrap((JSONSerialization.jsonObject(with:t.configuration.declarations) as? [[String:Any]])?.first)
        let function = try XCTUnwrap(declaration["function"] as? [String:Any]); let params = try XCTUnwrap(function["parameters"] as? [String:Any])
        XCTAssertTrue(try XCTUnwrap(params["properties"] as? [String:Any]).isEmpty); XCTAssertEqual(params["additionalProperties"] as? Bool,false)
    }
    func testCapturedPhotoUsesConfirmedInputIdentity() async throws {
        let jpeg = Data([0xFF,0xD8,0xFF,0xD9])
        var captured: (String,Data)?
        let t = try MainInspectViewTools(available:{true},inspect:{ _, onPhoto in
            onPhoto(jpeg)
            return try .init(text:"메뉴판입니다.")
        },cancel:{})
        t.onPhotoCaptured = { captured = ($0,$1) }
        _ = try await t.execute(calls:[call()],input:input("photo-input"))
        XCTAssertEqual(captured?.0,"photo-input")
        XCTAssertEqual(captured?.1,jpeg)
    }
    func testModelCannotSupplyQuestionImageURLOrDuplicateArguments() async throws {
        var captures = 0; let t = try tool { _ in captures += 1; return try .init(text:"x") }
        for args in ["null","[]","{\"question\":\"이거 뭐야\"}","{\"image\":\"old.jpg\"}","{\"a\":\"1\",\"a\":\"2\"}","{} trailing"] {
            let result = try object(await t.execute(calls:[call(UUID().uuidString,args:args)],input:input()))
            XCTAssertEqual(result["error"] as? String,"invalid_arguments",args)
        }; XCTAssertEqual(captures,0)
    }
    func testQuotedNegativePastSpeechAndOrdinaryPhotoNeverCapture() async throws {
        var captures = 0; let t = try tool { _ in captures += 1; return try .init(text:"x") }
        for text in ["안녕","사진 찍어줘","사진 찍지 마","방금 한 말 영어로 번역해줘","'이거 뭐야'라는 예문을 번역해줘","이거 뭐야\0"] {
            let result = try object(await t.execute(calls:[call(UUID().uuidString)],input:input(UUID().uuidString,text:text)))
            XCTAssertEqual(result["error"] as? String,"visual_intent_unclear",text)
        }; XCTAssertEqual(captures,0)
    }
    func testForegroundRequiredBeforeCapture() async throws {
        let t = try MainInspectViewTools(available:{false},inspect:{ _,_ in XCTFail(); return try .init(text:"x") },cancel:{})
        let result = try object(await t.execute(calls:[call()],input:input())); XCTAssertEqual(result["error"] as? String,"foreground_required")
    }
    func testFailedCaptureStillReservesCallAndUtterance() async throws {
        var count = 0; let t = try tool { _ in count += 1; throw GlassesVisualPhotoFailure.timeout }
        _ = try await t.execute(calls:[call()],input:input())
        for (c,i) in [("c","another"),("new","u")] {
            let result = try object(await t.execute(calls:[call(c)],input:input(i))); XCTAssertEqual(result["error"] as? String,"visual_already_requested")
        }; XCTAssertEqual(count,1)
    }
    func testTypedCaptureAndAnalysisFailuresRemainDistinct() async throws {
        let cases: [(Error,String)] = [(GlassesVisualPhotoFailure.disconnected,"glasses_not_connected"),(.privacyLocked as GlassesVisualPhotoFailure,"privacy_locked"),
            (GlassesVisualPhotoFailure.busy,"glasses_busy"),(GlassesVisualPhotoFailure.reconnectRequired,"photo_channel_uncertain"),
            (GlassesVisualPhotoFailure.timeout,"fresh_photo_timeout"),(GlassesVisualPhotoFailure.invalidImage,"fresh_photo_invalid"),
            (VisualAnalysisFailure.timeout,"visual_analysis_timeout"),(VisualAnalysisFailure.limit,"visual_analysis_limit"),(VisualAnalysisFailure.provider,"visual_analysis_failed")]
        for (error,code) in cases {
            let t = try tool { _ in throw error }; let result = try object(await t.execute(calls:[call()],input:input()))
            XCTAssertEqual(result["error"] as? String,code); XCTAssertEqual(result["ok"] as? Bool,false); XCTAssertNil(result["result"])
        }
    }
    func testResetRejectsLateEvidenceAndRetainsOwnerUntilCaptureRetires() async throws {
        var wait: CheckedContinuation<VisualAnalysisEvidence,Never>?, cancels = 0
        var photoCallback: (@MainActor (Data) -> Void)?, captured = false
        let t = try MainInspectViewTools(available:{true},inspect:{ _, onPhoto in
            photoCallback = onPhoto
            return await withCheckedContinuation { wait = $0 }
        },cancel:{cancels += 1})
        t.onPhotoCaptured = { _,_ in captured = true }
        let running = Task { try await t.execute(calls:[call()],input:input()) }
        while wait == nil { await Task.yield() }; t.reset()
        photoCallback?(Data([1,2,3,4])); XCTAssertFalse(captured)
        let busy = try object(await t.execute(calls:[call("new")],input:input("new"))); XCTAssertEqual(busy["error"] as? String,"busy")
        wait?.resume(returning:try .init(text:"stale"))
        do { _ = try await running.value; XCTFail("old evidence") } catch is CancellationError {} catch { XCTFail("wrong error") }
        XCTAssertEqual(cancels,1)
    }
    func testForegroundLossAfterAnalysisDiscardsEvidence() async throws {
        var available = true
        let t = try MainInspectViewTools(available:{available},inspect:{ _,_ in available = false; return try .init(text:"stale") },cancel:{})
        do { _ = try await t.execute(calls:[call()],input:input()); XCTFail() } catch is CancellationError {} catch { XCTFail("wrong error") }
    }
    func testCancellationPropagatesToPhysicalAnalysis() async throws {
        var started = false, retired = false
        let t = try tool { _ in started = true; defer { retired = true }; try await Task.sleep(nanoseconds:5_000_000_000); return try .init(text:"late") }
        let running = Task { try await t.execute(calls:[call()],input:input()) }; while !started { await Task.yield() }; running.cancel()
        do { _ = try await running.value; XCTFail() } catch is CancellationError {} catch { XCTFail("wrong error") }; XCTAssertTrue(retired)
    }
    func testBoundedInputAndSingleCallRejectBeforeSideEffects() async throws {
        let t = try tool { _ in XCTFail(); return try .init(text:"x") }
        for (calls,input) in [([call(),call("other")],input()),([call("")],input()),([call(String(repeating:"x",count:129))],input()),([call()],input("")),([call()],input(String(repeating:"x",count:257)))] {
            do { _ = try await t.execute(calls:calls,input:input); XCTFail() } catch { XCTAssertEqual(error as? VoiceFailure,.invalidProtocol) }
        }
    }
    func testRouterPreservesFailedReceiptsButAllowsSuccessfulVisualAnswer() async throws {
        let router = try ConversationToolRouter(executors:[tool()],instructions:"visual",singleCallToolNames:["inspect_view"])
        XCTAssertTrue(router.configuration.verifyFailedReceipts); XCTAssertFalse(router.configuration.receiptToolNames.contains("inspect_view"))
        let outputs = try await router.execute(calls:[call(),call("second")],input:input())
        for output in outputs { XCTAssertEqual(try object([output])["error"] as? String,"single_device_call_required") }
    }
    func testVisualEvidenceRequiredOnlyWhenDeclaredAndOriginalIntentMatches() async {
        XCTAssertEqual(MainToolEvidence.required("이거 뭐야?",declared:["inspect_view","control_glasses"]),"inspect_view")
        XCTAssertNil(MainToolEvidence.required("이거 뭐야?",declared:["control_glasses"]))
        XCTAssertNil(MainToolEvidence.required("방금 한 말 번역해줘",declared:["inspect_view"]))
        XCTAssertEqual(MainToolEvidence.required("이거 뭐야?",communicationPending:true,declared:["inspect_view","phone_action"]),"phone_action")
    }
    func testAndroidVisualLivenessBudgetIsOneHundredSeconds() async {
        var life = ConversationLiveness(); life.observe(.toolCalls(responseID:"r",calls:[call()]),now:1_000)
        XCTAssertNil(life.poll(now:100_999)); XCTAssertEqual(life.poll(now:101_000),.responseIdle)
    }
}
