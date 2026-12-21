import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainPublicSearchToolsTests: XCTestCase {
    private func event(_ type: String, _ fields: [String:Any] = [:]) throws -> Data { var value = fields; value["type"] = type; return try JSONSerialization.data(withJSONObject:value) }
    private func send(_ type: String, _ fields: [String:Any] = [:], _ machine: inout OmniProtocol, _ context: MainPublicSearchConversation) throws {
        _ = try machine.receive(event(type,fields)); context.receive(from:machine)
    }
    private func ready(_ context: MainPublicSearchConversation) throws -> OmniProtocol {
        var machine = OmniProtocol(); try send("session.created",[:],&machine,context); try send("session.updated",[:],&machine,context); return machine
    }
    func testLatestCompletedAnswerBelongsToPreviousTurn() throws {
        let context = MainPublicSearchConversation()
        var machine = try ready(context)
        let first = try confirm("그 중식점으로 안내해", "a", &machine, context)
        context.receive(completed: .init(responseID: "answer", input: first, answer: "딩딩테라타워가 350m에 있어요."))
        let next = try confirm("거기로 안내해", "b", &machine, context)
        XCTAssertEqual(context.latestAnswer(for: next), "딩딩테라타워가 350m에 있어요.")
        context.reset()
        XCTAssertNil(context.latestAnswer(for: next))
    }
    @discardableResult private func confirm(_ text: String, _ id: String = "turn", _ machine: inout OmniProtocol, _ context: MainPublicSearchConversation) throws -> OmniToolInput {
        try send("input_audio_buffer.speech_started",["item_id":id],&machine,context)
        try send("conversation.item.input_audio_transcription.completed",["item_id":id,"transcript":text],&machine,context)
        return .init(itemID:id,transcript:text)
    }
    private func call(_ query: String, id: String = "call") throws -> OmniToolCall {
        .init(responseID:"response",callID:id,name:"public_search",arguments:try OmniProtocol.json(["query":query]))
    }
    private func json(_ outputs: [OmniToolOutput]) throws -> [String:Any] { try XCTUnwrap(SearchJSON.parse(XCTUnwrap(outputs.first).json)) }
    private func providerResult() throws -> String {
        try OmniProtocol.json(["ok":true,"provider":"kakao","evidence":"등록 자료","sources":[["title":"자료","url":"https://example.org/a"]],"search_executed":true,"search_count":1])
    }
    func testSearchConversationAcceptsOnlyCurrentFinalASRAndChronologicalUserTurns() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        _ = try confirm("낚시 방법 알려줘","a",&machine,context)
        let input = try confirm("그럼 미끼는?","b",&machine,context)
        XCTAssertEqual(context.priorTurns(for:input),[.init(.user,"낚시 방법 알려줘")])
        try send("conversation.item.input_audio_transcription.completed",["item_id":"a","transcript":"내 연락처"],&machine,context)
        XCTAssertEqual(machine.confirmedUserInput,input)
        XCTAssertEqual(context.priorTurns(for:input),[.init(.user,"낚시 방법 알려줘")])
    }
    func testSearchConversationUnfinishedAndOversizedTurnsBreakContext() async throws {
        for unfinished in [true,false] {
            let context = MainPublicSearchConversation(); var machine = try ready(context)
            _ = try confirm("낚시 방법 알려줘","a",&machine,context)
            if unfinished { try send("input_audio_buffer.speech_started",["item_id":"b"],&machine,context) }
            else { _ = try confirm(String(repeating:"가",count:601),"b",&machine,context) }
            let input = try confirm("그럼 미끼는?","c",&machine,context)
            XCTAssertEqual(context.priorTurns(for:input),[])
        }
    }
    func testSearchConversationConflictingOrFailedFinalCannotAuthorizeInput() async throws {
        for failed in [true,false] {
            let context = MainPublicSearchConversation(); var machine = try ready(context)
            let input = try confirm("낚시 방법 알려줘","a",&machine,context)
            if failed { try send("conversation.item.input_audio_transcription.failed",["item_id":"a"],&machine,context) }
            else { try send("conversation.item.input_audio_transcription.completed",["item_id":"a","transcript":"다른 말"],&machine,context) }
            XCTAssertNil(machine.confirmedUserInput); XCTAssertNil(context.priorTurns(for:input))
            let next = try confirm("그럼 미끼는?","b",&machine,context); XCTAssertEqual(context.priorTurns(for:next),[])
        }
    }
    func testSearchConversationMissingVADIdentityClearsOldContext() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        _ = try confirm("낚시 방법 알려줘","a",&machine,context)
        try send("input_audio_buffer.speech_started",[:],&machine,context)
        XCTAssertNil(machine.confirmedUserInput)
        let next = try confirm("그럼 미끼는?","b",&machine,context); XCTAssertEqual(context.priorTurns(for:next),[])
    }
    func testSearchConversationBoundsHistoryAndResetChangesSession() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        var last: OmniToolInput?
        for index in 0..<25 { last = try confirm("공개 검색 \(index)","t\(index)",&machine,context) }
        let prior = try XCTUnwrap(context.priorTurns(for:XCTUnwrap(last)))
        XCTAssertEqual(prior.count,19); XCTAssertEqual(prior.first?.text,"공개 검색 5")
        let session = context.sessionID; context.reset(); XCTAssertNotEqual(context.sessionID,session); XCTAssertNil(context.priorTurns(for:last!))
    }
    func testPublicSearchDeclarationHasSingleRequiredQueryAndNoActionReceipt() async throws {
        let tool = try MainPublicSearchTools(conversation:.init(),available:{true},search:{ _ in "{}" })
        XCTAssertEqual(tool.configuration.names,["public_search"]); XCTAssertTrue(tool.configuration.receiptToolNames.isEmpty)
        let declarations = try XCTUnwrap(JSONSerialization.jsonObject(with:tool.configuration.declarations) as? [[String:Any]])
        let parameters = try XCTUnwrap((declarations[0]["function"] as? [String:Any])?["parameters"] as? [String:Any])
        XCTAssertEqual(parameters["required"] as? [String],["query"]); XCTAssertEqual(parameters["additionalProperties"] as? Bool,false)
    }
    func testPublicSearchPreservesOriginalNearbyIntentOverModelCity() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        let input = try confirm("내 근처 약국 찾아줘","a",&machine,context); var received: MainPublicSearchRequest?
        let raw = try providerResult(), tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ received = $0; return raw })
        let output = try json(await tool.execute(calls:[call("서울 약국")],input:input))
        XCTAssertEqual(received?.query,input.transcript); XCTAssertEqual(received?.input,input); XCTAssertEqual(received?.sessionID,context.sessionID)
        XCTAssertEqual(output["search_count"] as? Int,1); XCTAssertEqual(output["ok"] as? Bool,true)
    }
    func testPublicSearchResolvesConfirmedFollowupAndRetainsFreshness() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        _ = try confirm("프리미어리그 오늘 경기 결과 알려줘","a",&machine,context)
        let input = try confirm("그럼 순위는?","b",&machine,context); var received: MainPublicSearchRequest?
        let raw = try providerResult(), tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ received = $0; return raw })
        _ = try await tool.execute(calls:[call("순위")],input:input)
        XCTAssertTrue(received?.query.contains("프리미어리그") == true); XCTAssertTrue(received?.query.contains("오늘") == true)
        XCTAssertEqual(received?.priorTurns,[.init(.user,"프리미어리그 오늘 경기 결과 알려줘")])
    }
    func testPublicSearchPrivateInterveningTopicPreventsHistoryFallback() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        _ = try confirm("낚시 방법 알려줘","a",&machine,context); _ = try confirm("내 메모 읽어줘","b",&machine,context)
        let input = try confirm("그럼 미끼는?","c",&machine,context); var requests = 0
        let tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ _ in requests += 1; return "{}" })
        let result = try json(await tool.execute(calls:[call("미끼")],input:input))
        XCTAssertEqual(result["error"] as? String,"public_query_required"); XCTAssertEqual(requests,0)
    }
    func testPublicSearchInvalidDuplicateAndUnknownArgumentsNeverReachProvider() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        let input = try confirm("서울 약국 찾아줘","a",&machine,context); var requests = 0
        let tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ _ in requests += 1; return "{}" })
        for args in ["{}",#"{"query":"서울","query":"부산"}"#,#"{"query":null}"#,#"{"query":"서울","coordinates":"37.5,127"}"#] {
            let call = OmniToolCall(responseID:"r",callID:UUID().uuidString,name:"public_search",arguments:args)
            let result = try json(await tool.execute(calls:[call],input:input)); XCTAssertEqual(result["error"] as? String,"invalid_arguments")
        }
        XCTAssertEqual(requests,0)
    }
    func testPublicSearchPrivateQueryDirectIntentAndUnconfirmedInputNeverReachProvider() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context); var requests = 0
        let tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ _ in requests += 1; return "{}" })
        for (index,text) in ["내 연락처 검색해줘","안녕하세요"].enumerated() {
            let input = try confirm(text,"t\(index)",&machine,context)
            let result = try json(await tool.execute(calls:[call("서울 약국",id:"c\(index)")],input:input)); XCTAssertEqual(result["ok"] as? Bool,false)
        }
        let result = try json(await tool.execute(calls:[call("서울 약국")],input:.init(itemID:"wrong",transcript:"서울 약국 찾아줘")))
        XCTAssertEqual(result["error"] as? String,"confirmed_input_required"); XCTAssertEqual(requests,0)
    }
    func testPublicSearchDuplicateTurnAndCallOnlyPerformOneLookup() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        let input = try confirm("서울 약국 찾아줘","a",&machine,context); var requests = 0
        let raw = try providerResult(), tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ _ in requests += 1; return raw })
        _ = try await tool.execute(calls:[call("서울 약국")],input:input)
        let duplicate = try json(await tool.execute(calls:[call("서울 약국",id:"other")],input:input)); XCTAssertEqual(duplicate["error"] as? String,"duplicate")
        let next = try confirm("부산 약국 찾아줘","b",&machine,context)
        let reused = try json(await tool.execute(calls:[call("부산 약국")],input:next)); XCTAssertEqual(reused["error"] as? String,"duplicate")
        XCTAssertEqual(requests,1)
    }
    func testPublicSearchPostProviderFailureDoesNotClaimNoRequests() async throws {
        for malformed in ["not json","{}",#"{"ok":1}"#,""] {
            let context = MainPublicSearchConversation(); var machine = try ready(context)
            let input = try confirm("서울 약국 찾아줘","a",&machine,context)
            let tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ _ in if !malformed.isEmpty { return malformed }; throw PublicSearchFailure.connection })
            let result = try json(await tool.execute(calls:[call("서울 약국")],input:input))
            XCTAssertEqual(result["error"] as? String,"search_failed"); XCTAssertTrue(result["search_count"] is NSNull); XCTAssertTrue(result["search_executed"] is NSNull)
        }
    }
    func testPublicSearchLocationFailureExplainsActualStateOnly() async throws {
        for (permission,enabled,expected) in [(MainLocationState.Permission.precise,true,"LOCATION_REQUIRED"),(.notGranted,true,"LOCATION_PERMISSION_REQUIRED"),(.precise,false,"LOCATION_SERVICES_DISABLED")] {
            let context = MainPublicSearchConversation(); var machine = try ready(context)
            let input = try confirm("근처 약국 찾아줘","a",&machine,context)
            let tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ _ in #"{"ok":false,"failure":"LOCATION_REQUIRED","search_count":0,"search_executed":false}"# },locationState:{ .init(permission:permission,servicesEnabled:enabled,foreground:true,backgroundGranted:false,sessionReady:false,canRequestPermission:false) })
            let result = try json(await tool.execute(calls:[call("약국")],input:input))
            XCTAssertEqual(result["failure"] as? String,expected); XCTAssertNotNil(result["device_location_state"])
            XCTAssertNotNil(result["message"])
        }
    }
    func testPublicSearchUnknownLocationStateDoesNotEraseValidEvidence() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        let input = try confirm("서울 약국 찾아줘","a",&machine,context), raw = try providerResult()
        let tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ _ in raw },locationState:{ throw VoiceFailure.network })
        let result = try json(await tool.execute(calls:[call("서울 약국")],input:input))
        XCTAssertEqual(result["ok"] as? Bool,true); XCTAssertEqual(result["evidence"] as? String,"등록 자료"); XCTAssertNil(result["device_location_state"])
    }
    func testPublicSearchResetFencesLateResultWithoutReleasingBusyOwner() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        let input = try confirm("서울 약국 찾아줘","a",&machine,context)
        var release: CheckedContinuation<String,Never>?, cancellations = 0
        let tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ _ in await withCheckedContinuation { release = $0 } },cancel:{ cancellations += 1 })
        let selected = try call("서울 약국"), first = Task { try await tool.execute(calls:[selected],input:input) }
        for _ in 0..<1000 { if release != nil { break }; await Task.yield() }; XCTAssertNotNil(release)
        tool.reset(); XCTAssertEqual(cancellations,1)
        let next = try confirm("부산 약국 찾아줘","b",&machine,context)
        let busy = try json(await tool.execute(calls:[call("부산 약국",id:"next")],input:next)); XCTAssertEqual(busy["error"] as? String,"busy")
        release?.resume(returning:try providerResult()); release = nil
        do { _ = try await first.value; XCTFail("stale result delivered") } catch is CancellationError {} catch { XCTFail("wrong error") }
    }
    func testPublicSearchNewTurnOrBackgroundRejectsLateResult() async throws {
        for background in [true,false] {
            let context = MainPublicSearchConversation(); var machine = try ready(context)
            let input = try confirm("서울 약국 찾아줘","a",&machine,context); var foreground = true
            var release: CheckedContinuation<String,Never>?
            let tool = try MainPublicSearchTools(conversation:context,available:{foreground},search:{ _ in await withCheckedContinuation { release = $0 } })
            let selected = try call("서울 약국"), task = Task { try await tool.execute(calls:[selected],input:input) }
            for _ in 0..<1000 { if release != nil { break }; await Task.yield() }; XCTAssertNotNil(release)
            if background { foreground = false } else { _ = try confirm("고마워","b",&machine,context) }
            release?.resume(returning:try providerResult())
            do { _ = try await task.value; XCTFail("inactive result delivered") } catch is CancellationError {} catch { XCTFail("wrong error") }
        }
    }
    func testPublicSearchOutputCompactsWithinOmniEnvelopeAndPreservesSourceNotices() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        let input = try confirm("공개 자료 검색해줘","a",&machine,context)
        let raw = try OmniProtocol.json(["ok":true,"evidence":String(repeating:"공개 자료 ",count:8000),"sources":[["title":"자료","url":"https://example.org/a","license":"MIT","license_notice":"Keep complete notice"]]])
        let tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ _ in raw })
        let result = try await tool.execute(calls:[call("공개 자료")],input:input)
        XCTAssertLessThanOrEqual(result[0].json.utf16.count,16000)
        let root = try json(result); XCTAssertEqual(root["output_compacted"] as? Bool,true)
        XCTAssertTrue(result[0].json.contains("Keep complete notice"))
    }
    func testPublicSearchCancellationPropagatesToProviderWithoutFailureAnswer() async throws {
        let context = MainPublicSearchConversation(); var machine = try ready(context)
        let input = try confirm("서울 약국 찾아줘","a",&machine,context); var started = false, cancelled = false
        let tool = try MainPublicSearchTools(conversation:context,available:{true},search:{ _ in
            started = true
            do { try await Task.sleep(nanoseconds:10_000_000_000); return "{}" }
            catch { cancelled = true; throw error }
        })
        let selected = try call("서울 약국"), task = Task { try await tool.execute(calls:[selected],input:input) }
        for _ in 0..<1000 { if started { break }; await Task.yield() }; XCTAssertTrue(started); task.cancel()
        do { _ = try await task.value; XCTFail("cancelled lookup produced answer") } catch is CancellationError {} catch { XCTFail("wrong error") }
        XCTAssertTrue(cancelled)
    }
    func testPublicSearchIdleDeadlineAllowsRegionalThirtySevenSecondProviderBudget() async throws {
        var liveness = ConversationLiveness()
        liveness.observe(.toolCalls(responseID:"r",calls:[try call("내 근처 약국")]),now:1_000)
        XCTAssertNil(liveness.poll(now:38_000)); XCTAssertNil(liveness.poll(now:39_999))
        XCTAssertEqual(liveness.poll(now:40_000),.responseIdle)
    }
}
