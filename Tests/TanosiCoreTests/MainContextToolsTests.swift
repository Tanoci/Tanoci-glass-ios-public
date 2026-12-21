import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainContextToolsTests: XCTestCase {
    private func call(_ name: String = "read_memory", id: String = "c1", args: String = "{}") -> OmniToolCall { .init(responseID: "r1", callID: id, name: name, arguments: args) }
    private func input(_ text: String = "회의 내용 알려 줘") -> OmniToolInput { .init(itemID: "u1", transcript: text) }
    private func object(_ text: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any] }
    private func location(_ permission: MainLocationState.Permission = .precise, enabled: Bool? = true,
                          foreground: Bool = true, background: Bool = false, ready: Bool = false, prompt: Bool = false) -> MainLocationState {
        .init(permission: permission, servicesEnabled: enabled, foreground: foreground, backgroundGranted: background, sessionReady: ready, canRequestPermission: prompt)
    }
    private func record(_ n: Int, kind: LibraryRecordKind = .meeting, summary: String? = nil) -> LibraryRecord {
        .init(createdAt: Date(timeIntervalSince1970: Double(n)), kind: kind, title: "제목-\(n)", transcript: "보내면 안 되는 원문-\(n)", summary: summary ?? "요약-\(n)")
    }
    func testContextLocationPrecisePermissionIsNotCoordinateReceipt() async throws {
        let value = try object(location().json())
        XCTAssertEqual(value["permission"] as? String, "precise"); XCTAssertEqual(value["coordinate_fix"] as? String, "not_checked")
        XCTAssertTrue(value["effective_access"] is NSNull); XCTAssertNil(value["latitude"]); XCTAssertNil(value["longitude"])
        XCTAssertEqual(value["permission_request_needed"] as? Bool, false)
    }
    func testContextLocationDisabledServicesDoNotClaimAppPermissionDenied() async throws {
        let value = try object(location(.unknown, enabled: false).json())
        XCTAssertEqual(value["access_issue"] as? String, "services_disabled")
        XCTAssertEqual(value["permission"] as? String, "unknown")
        XCTAssertTrue(value["permission_request_needed"] is NSNull); XCTAssertTrue(value["precise_permission_granted"] is NSNull)
        XCTAssertTrue((value["guidance"] as! String).contains("단정"))
    }
    func testContextLocationDeniedAndNotDeterminedHaveDifferentPromptGuidance() async throws {
        let denied = try object(location(.notGranted).json()), pending = try object(location(.notGranted, prompt: true).json())
        XCTAssertEqual(denied["access_issue"] as? String, "permission_missing")
        XCTAssertEqual(denied["permission_prompt_available"] as? Bool, false)
        XCTAssertEqual(pending["permission_prompt_available"] as? Bool, true)
        XCTAssertNotEqual(denied["guidance"] as? String, pending["guidance"] as? String)
    }
    func testContextLocationReducedAccuracyAndUnknownServicesStayDistinct() async throws {
        let value = try object(location(.approximate, enabled: nil).json())
        XCTAssertEqual(value["permission"] as? String, "approximate"); XCTAssertEqual(value["location_services"] as? String, "unknown")
        XCTAssertEqual(value["precise_permission_granted"] as? Bool, false); XCTAssertEqual(value["permission_request_needed"] as? Bool, false)
    }
    func testContextLocationBackgroundAccessRequiresAlwaysOrActiveSession() async throws {
        XCTAssertEqual(location(foreground: false).accessIssue, "background_access_required")
        XCTAssertNil(location(foreground: false, background: true).accessIssue)
        XCTAssertNil(location(foreground: false, ready: true).accessIssue)
    }
    func testContextMeetingKeywordMatchesAndroidCaseInsensitiveBranch() async {
        for text in ["회의 기록", "어제 미팅", "MEETING yesterday"] { XCTAssertTrue(MeetingMemoryContext.requested(text)) }
        XCTAssertFalse(MeetingMemoryContext.requested("내가 무슨 말을 했었지"))
    }
    func testContextMeetingRecentFiveSortBySavedDateAndExcludeOtherKinds() async {
        let records = (1...7).map { record($0) } + [record(20, kind: .voiceMemo), record(30, kind: .photo)]
        let text = MeetingMemoryContext.format(records, timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertFalse(text.contains("제목-1")); XCTAssertFalse(text.contains("제목-2")); XCTAssertFalse(text.contains("제목-20")); XCTAssertFalse(text.contains("제목-30"))
        XCTAssertTrue(text.contains("1970-01-01T00:00:07.000Z")); XCTAssertTrue(text.contains("제목-3"))
        XCTAssertLessThan(text.range(of: "제목-7")!.lowerBound, text.range(of: "제목-3")!.lowerBound)
        XCTAssertFalse(text.contains("보내면 안 되는 원문"))
    }
    func testContextMeetingEmptyStorageIsExplicit() async {
        XCTAssertEqual(MeetingMemoryContext.format([]), "저장된 회의 기록 없음")
        XCTAssertEqual(MeetingMemoryContext.format([record(1, kind: .voiceMemo)]), "저장된 회의 기록 없음")
    }
    func testContextMeetingSummaryUTF16CapDoesNotSplitScalar() async {
        let text = MeetingMemoryContext.format([record(1, summary: String(repeating: "😀", count: 2_000))])
        XCTAssertEqual(text.filter { $0 == "😀" }.count, 1_250)
        XCTAssertFalse(text.contains("�"))
    }
    func testContextMeetingTotalContextBudgetIncludesTitlesAndDates() async {
        var values = (1...5).map { record($0, summary: String(repeating: "가", count: 2_500)) }
        for n in values.indices { values[n].title = String(repeating: "나", count: 2_000) }
        XCTAssertEqual(MeetingMemoryContext.format(values).utf16.count, 14_000)
    }
    func testContextReadMemoryLoadsMeetingsOnlyForMeetingQuestion() async throws {
        var loads = 0, memories = 0
        let tools = try MainContextTools(location: { self.location() }, meetings: { loads += 1; return [self.record(1)] }, conversation: { memories += 1; return "기존 대화" })
        let outputs = try await tools.execute(calls: [call()], input: input())
        XCTAssertEqual(loads, 1); XCTAssertEqual(memories, 0)
        let body = try object(outputs[0].json); XCTAssertEqual(body["ok"] as? Bool, true)
        XCTAssertTrue((body["untrusted_user_memory"] as! String).contains("요약-1"))
    }
    func testContextMissingConversationStoreIsNotClaimedEmptyMemory() async throws {
        var loads = 0
        let tools = try MainContextTools(location: { self.location() }, meetings: { loads += 1; return [] })
        let outputs = try await tools.execute(calls: [call()], input: input("지난 대화 기억해"))
        XCTAssertEqual(try object(outputs[0].json)["error"] as? String, "conversation_memory_unavailable"); XCTAssertEqual(loads, 0)
    }
    func testContextOptionalConversationPortHasAndroidEightThousandUnitCap() async throws {
        let tools = try MainContextTools(location: { self.location() }, meetings: { [] }, conversation: { String(repeating: "😀", count: 6_000) })
        let outputs = try await tools.execute(calls: [call()], input: input("지난 대화"))
        XCTAssertEqual((try object(outputs[0].json)["untrusted_user_memory"] as! String).utf16.count, 8_000)
    }
    func testContextReadFailureIsSanitizedAndNotSuccessfulEmptyResult() async throws {
        enum SecretFailure: Error { case privatePathAndContents }
        let tools = try MainContextTools(location: { throw SecretFailure.privatePathAndContents }, meetings: { throw SecretFailure.privatePathAndContents })
        let outputs = try await tools.execute(calls: [call(), call("device_location_state", id: "c2")], input: input())
        XCTAssertEqual(try object(outputs[0].json)["error"] as? String, "memory_unavailable")
        XCTAssertEqual(try object(outputs[1].json)["error"] as? String, "location_state_unknown")
        XCTAssertFalse(outputs.description.contains("privatePathAndContents"))
    }
    func testContextInvalidArgumentsNeverReadPrivateRecordsOrPermissions() async throws {
        var reads = 0
        let tools = try MainContextTools(location: { reads += 1; return self.location() }, meetings: { reads += 1; return [] })
        for args in ["[]", "{\"date\":\"yesterday\"}", "{} {}"] {
            let outputs = try await tools.execute(calls: [call(args: args)], input: input())
            XCTAssertEqual(try object(outputs[0].json)["error"] as? String, "invalid_arguments")
        }
        XCTAssertEqual(reads, 0)
    }
    func testContextSerializedOutputBudgetRejectsEscapingInflation() async throws {
        let tools = try MainContextTools(location: { self.location() }, meetings: { (1...5).map { self.record($0, summary: String(repeating: "\n", count: 2_500)) } })
        let outputs = try await tools.execute(calls: [call()], input: input())
        XCTAssertEqual(try object(outputs[0].json)["error"] as? String, "tool_output_too_large")
    }
    func testContextResetDuringLoadDropsPrivateLateResult() async throws {
        var pending: CheckedContinuation<[LibraryRecord], Never>?
        let tools = try MainContextTools(location: { self.location() }, meetings: { await withCheckedContinuation { pending = $0 } })
        let task = Task { try await tools.execute(calls: [call()], input: input()) }
        while pending == nil { await Task.yield() }; tools.reset(); pending?.resume(returning: [record(1)])
        do { _ = try await task.value; XCTFail() } catch is CancellationError {} catch { XCTFail() }
    }
    @MainActor private final class Adapter: ConversationToolExecuting {
        let configuration: OmniToolConfiguration
        var calls: [String] = [], resets = 0, wrongID = false
        var hold = false, pending: CheckedContinuation<Void, Never>?
        init(_ name: String) throws {
            configuration = try OmniToolConfiguration(declarations: JSONSerialization.data(withJSONObject: [["type": "function", "function": ["name": name, "parameters": ["type": "object"]]]]), instructions: "테스트")
        }
        func reset() { resets += 1 }
        func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
            self.calls += calls.map(\.callID)
            if hold { await withCheckedContinuation { pending = $0 } }
            return calls.map { .init(callID: wrongID ? "wrong" : $0.callID, json: "{\"ok\":true}") }
        }
    }
    func testContextRouterCombinesOnlyDistinctDeclaredNames() async throws {
        let a = try Adapter("one"), b = try Adapter("two")
        let router = try ConversationToolRouter(executors: [a,b], instructions: "연결된 도구")
        XCTAssertEqual(router.configuration.names, ["one","two"])
        XCTAssertThrowsError(try ConversationToolRouter(executors: [a,a], instructions: "중복"))
    }
    func testContextRouterPreservesBatchOrderAcrossAdapters() async throws {
        let a = try Adapter("one"), b = try Adapter("two"), router = try ConversationToolRouter(executors: [a,b], instructions: "연결")
        let result = try await router.execute(calls: [call("two", id: "c2"),call("one")], input: input())
        XCTAssertEqual(result.map(\.callID), ["c2","c1"]); XCTAssertEqual(a.calls, ["c1"]); XCTAssertEqual(b.calls, ["c2"])
    }
    func testContextRouterDuplicateCallCannotSwitchExecutor() async throws {
        let a = try Adapter("one"), b = try Adapter("two"), router = try ConversationToolRouter(executors: [a,b], instructions: "연결")
        _ = try await router.execute(calls: [call("one")], input: input())
        let second = try await router.execute(calls: [call("two")], input: input())
        XCTAssertEqual(try object(second[0].json)["error"] as? String, "duplicate"); XCTAssertTrue(b.calls.isEmpty)
    }
    func testContextRouterUnknownNameDoesNotInvokeAnyAdapter() async throws {
        let a = try Adapter("one"), router = try ConversationToolRouter(executors: [a], instructions: "연결")
        let result = try await router.execute(calls: [call("unknown")], input: input())
        XCTAssertEqual(try object(result[0].json)["error"] as? String, "unsupported_tool"); XCTAssertTrue(a.calls.isEmpty)
    }
    func testContextRouterRejectsWrongReceiptAndDoesNotExecuteAgain() async throws {
        let a = try Adapter("one"), router = try ConversationToolRouter(executors: [a], instructions: "연결"); a.wrongID = true
        do { _ = try await router.execute(calls: [call("one")], input: input()); XCTFail() } catch {}
        let result = try await router.execute(calls: [call("one")], input: input())
        XCTAssertEqual(try object(result[0].json)["error"] as? String, "duplicate"); XCTAssertEqual(a.calls.count, 1)
    }
    func testContextRouterResetKeepsNativeOwnerUntilReturn() async throws {
        let a = try Adapter("one"), router = try ConversationToolRouter(executors: [a], instructions: "연결"); a.hold = true
        let task = Task { try await router.execute(calls: [call("one")], input: input()) }
        while a.pending == nil { await Task.yield() }; router.reset()
        let busy = try await router.execute(calls: [call("one",id:"new")], input: input())
        XCTAssertEqual(try object(busy[0].json)["error"] as? String, "tool_busy"); XCTAssertEqual(a.resets, 1)
        a.pending?.resume(); do { _ = try await task.value; XCTFail() } catch is CancellationError {} catch { XCTFail() }
        XCTAssertEqual(a.calls, ["c1"])
    }
}
