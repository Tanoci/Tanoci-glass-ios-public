import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainCommunicationToolsTests: XCTestCase {
    private let mom = ContactPhone(identifier: "mother", name: "엄마", number: "010-1234-5678", label: "휴대전화")
    @MainActor private final class Harness {
        var time: TimeInterval = 0, lookups = 0, executions = 0
        var selected: ContactPhone?, body = "", contacts: [ContactPhone]
        var result = DeviceActionResult("requested", "준비했어요.")
        lazy var tools = try! MainCommunicationTools(lookup: { [unowned self] _, _ in self.lookups += 1; return self.contacts },
            perform: { [unowned self] _, contact, text, _ in self.executions += 1; self.selected = contact; self.body = text; return self.result }, now: { [unowned self] in self.time })
        init(_ contacts: [ContactPhone]) { self.contacts = contacts }
    }
    private func args(_ kind: String = "call", _ recipient: String = "", _ text: String = "", _ choice: String = "") throws -> String {
        try OmniProtocol.json(["kind": kind, "recipient": recipient, "text": text, "choice": choice])
    }
    private func run(_ tools: MainCommunicationTools, _ raw: String, _ spoken: String, turn: String? = nil) async throws -> [String: Any] {
        try await run(tools, "c", raw, spoken, turn: turn)
    }
    private func run(_ tools: MainCommunicationTools, _ id: String, _ raw: String, _ spoken: String, turn: String? = nil) async throws -> [String: Any] {
        let result = try await tools.execute(calls: [.init(responseID: "r", callID: id, name: "phone_action", arguments: raw)], input: .init(itemID: turn ?? id, transcript: spoken))
        return try JSONSerialization.jsonObject(with: Data(result[0].json.utf8)) as! [String: Any]
    }
    func testCommunicationExplicitIntentExcludesExplanationsAndQuotedHypotheticals() async throws {
        for text in ["전화 걸어줘", "엄마에게 전화해줘", "문자 보내줘", "아빠한테 문자 전송해줘"] { XCTAssertNotNil(MainCommunicationTools.intent(text), text) }
        for text in ["전화 걸어줘를 영어로 번역해줘", "문자 보내는 방법", "전화 걸어줘라고 말하면?", "전화 걸지 마", "문자 보내지 마", "전화 걸 수 있어?", "만약 엄마한테 전화 걸어줘"] { XCTAssertNil(MainCommunicationTools.intent(text), text) }
    }
    func testCommunicationNamedCallRequiresSpokenRecipientAndOnlyReturnsAdapterReceipt() async throws {
        let h = Harness([mom])
        let wrong = try await run(h.tools, "wrong", args("call", "아빠"), "엄마한테 전화걸어줘")
        XCTAssertEqual(wrong["status"] as? String, "invalid_request"); XCTAssertEqual(h.lookups, 0)
        let right = try await run(h.tools, "right", args("call", "엄마"), "엄마한테 전화걸어줘")
        XCTAssertEqual(right["status"] as? String, "requested"); XCTAssertEqual(h.selected, mom); XCTAssertEqual(h.executions, 1)
    }
    func testCommunicationMissingRecipientCollectsFollowupWithoutPrematureContactAccess() async throws {
        let h = Harness([mom]); let result = try await run(h.tools, args(), "전화 걸어줘")
        XCTAssertTrue((result["message"] as! String).contains("누구")); XCTAssertEqual(h.lookups, 0)
        XCTAssertEqual(h.tools.requiredTool(for: "엄마"), "phone_action")
        _ = try await run(h.tools, "next", args("call", "엄마"), "엄마"); XCTAssertEqual(h.selected, mom)
    }
    func testCommunicationUnknownContactDoesNotFallThroughToAnotherTarget() async throws {
        let h = Harness([]); let result = try await run(h.tools, args("call", "없는사람"), "없는사람한테 전화걸어줘")
        XCTAssertEqual(result["status"] as? String, "completed"); XCTAssertTrue((result["message"] as! String).contains("일치하는 연락처"))
        XCTAssertEqual(h.executions, 0); XCTAssertFalse(h.tools.hasPending)
    }
    func testCommunicationSmsCollectsRecipientAndBodyAcrossThreeTurns() async throws {
        let h = Harness([mom]); h.result = .init("opened", "문자 작성 화면을 열었어요. 아직 전송하지 않았어요.")
        _ = try await run(h.tools, "first", args("sms"), "문자 보내줘")
        let second = try await run(h.tools, "second", args("sms", "엄마"), "엄마")
        XCTAssertTrue((second["message"] as! String).contains("내용")); XCTAssertEqual(h.lookups, 0)
        let last = try await run(h.tools, "third", args("sms", "", "곧 도착해"), "곧 도착해")
        XCTAssertEqual(h.body, "곧 도착해"); XCTAssertEqual(last["status"] as? String, "opened"); XCTAssertEqual(h.executions, 1)
    }
    func testCommunicationAmbiguityRequiresActualSpokenSelection() async throws {
        let other = ContactPhone(identifier: "work", name: "엄마", number: "01099998888", label: "직장")
        let h = Harness([mom, other]); let first = try await run(h.tools, args("call", "엄마"), "엄마 전화 걸어줘")
        let message = first["message"] as! String
        XCTAssertTrue(message.contains("끝자리 5678")); XCTAssertTrue(message.contains("몇 번")); XCTAssertFalse(message.contains(mom.number))
        _ = try await run(h.tools, "wrong", args("call", "", "", "2번"), "음"); XCTAssertEqual(h.executions, 0)
        _ = try await run(h.tools, "right", args("call", "", "", "2번"), "2번"); XCTAssertEqual(h.selected, other)
    }
    func testCommunicationKoreanOrdinalSelectsSecondCandidate() async throws {
        let other = ContactPhone(identifier: "other", name: "엄마", number: "01099998888", label: "직장"), h = Harness([])
        h.contacts = [mom, other]; _ = try await run(h.tools, args("call", "엄마"), "엄마 전화 걸어줘")
        _ = try await run(h.tools, "next", args("call", "", "", "두 번째"), "두 번째"); XCTAssertEqual(h.selected, other)
    }
    func testCommunicationUniqueNameChoiceDoesNotUseModelChoiceWithoutSpokenEvidence() async throws {
        let other = ContactPhone(identifier: "other", name: "엄마회사", number: "01099998888", label: "직장"), h = Harness([])
        h.contacts = [mom, other]; _ = try await run(h.tools, args("call", "엄마"), "엄마 전화 걸어줘")
        _ = try await run(h.tools, "ambiguous", args(), "엄마회사"); XCTAssertEqual(h.executions, 0)
        _ = try await run(h.tools, "unique", args(), "엄마"); XCTAssertEqual(h.selected, mom)
    }
    func testCommunicationSingleMatchStillCrossesFinalConsentAndConsumesDraft() async throws {
        let h = Harness([mom]); h.result = .init("cancelled", "취소했어요.")
        let result = try await run(h.tools, args("call", "엄마"), "엄마 전화 걸어줘")
        XCTAssertEqual(result["status"] as? String, "cancelled"); XCTAssertFalse(h.tools.hasPending)
        let later = try await run(h.tools, "later", args(), "응"); XCTAssertEqual(later["status"] as? String, "invalid_request"); XCTAssertEqual(h.executions, 1)
    }
    func testCommunicationUnspokenBodyAndRecipientCannotExecute() async throws {
        let h = Harness([mom])
        for (index, raw) in [try args("call", "엄마"), try args("sms", "엄마", "돈 보내")].enumerated() {
            let result = try await run(h.tools, "c\(index)", raw, index == 0 ? "전화 걸어줘" : "엄마에게 안녕 문자 보내줘")
            XCTAssertEqual(result["status"] as? String, "invalid_request")
        }
        XCTAssertEqual(h.lookups, 0); XCTAssertEqual(h.executions, 0)
    }
    func testCommunicationCallAndUtteranceIdentifiersCannotRepeatExecution() async throws {
        let h = Harness([mom]), raw = try args("call", "엄마"), spoken = "엄마 전화 걸어줘"
        _ = try await run(h.tools, raw, spoken)
        let a = try await run(h.tools, raw, spoken, turn: "new"), b = try await run(h.tools, "new", raw, spoken, turn: "c")
        XCTAssertEqual(a["status"] as? String, "duplicate"); XCTAssertEqual(b["status"] as? String, "duplicate"); XCTAssertEqual(h.executions, 1)
    }
    func testCommunicationExpiryAndClockRollbackRejectStalePrivateSlots() async throws {
        for time: TimeInterval in [120, 121, -1, .nan] {
            let h = Harness([mom]); _ = try await run(h.tools, args(), "전화 걸어줘"); h.time = time
            XCTAssertFalse(h.tools.hasPending)
            let result = try await run(h.tools, "next", args("call", "엄마"), "엄마")
            XCTAssertEqual(result["status"] as? String, "invalid_request"); XCTAssertEqual(h.executions, 0)
        }
    }
    func testCommunicationResetForgetsSlotsAndAllowsNewSessionIdentifiers() async throws {
        let h = Harness([mom]); _ = try await run(h.tools, args(), "전화 걸어줘"); h.tools.reset()
        let result = try await run(h.tools, args("call", "엄마"), "엄마")
        XCTAssertEqual(result["status"] as? String, "invalid_request"); XCTAssertFalse(h.tools.hasPending)
    }
    func testCommunicationCancellationWinsOverMalformedModelArguments() async throws {
        let h = Harness([mom]); _ = try await run(h.tools, args(), "전화 걸어줘")
        let result = try await run(h.tools, "next", "{}", "취소해")
        XCTAssertTrue((result["message"] as! String).contains("취소")); XCTAssertFalse(h.tools.hasPending); XCTAssertEqual(h.executions, 0)
    }
    func testCommunicationStrictJsonAndFieldBoundsRejectBeforeLookup() async throws {
        let h = Harness([mom]), valid = try args()
        let malformed = ["{}", String(valid.dropLast()) + ",\"kind\":\"sms\"}", valid + "{}",
            #"{"kind":"call","recipient":123,"text":"","choice":""}"#,
            String(valid.dropLast()) + ",\"extra\":\"x\"}", try args("call", String(repeating: "가", count: 101)),
            try args("sms", "엄마", String(repeating: "가", count: 1001)), try args("call", "엄마\0"), try args("fax")]
        for (index, raw) in malformed.enumerated() {
            let result = try await run(h.tools, "c\(index)", raw, "전화 걸어줘"); XCTAssertEqual(result["status"] as? String, "invalid_request")
        }
        XCTAssertEqual(h.lookups, 0)
    }
    func testCommunicationDirectNumberSkipsLookupButStillRequiresPerform() async throws {
        let h = Harness([]); _ = try await run(h.tools, args("call", "+82 10-1234-5678"), "+82 10-1234-5678로 전화 걸어줘")
        XCTAssertEqual(h.lookups, 0); XCTAssertEqual(h.executions, 1); XCTAssertEqual(h.selected?.identifier, MainCommunicationTools.directNumberIdentifier)
    }
    func testCommunicationDialControlAndSchemeStringsNeverReachLookup() async throws {
        let h = Harness([mom])
        for (index, number) in ["*123#", "0101234;123", "tel:0101234", "1", "010,1234", "010%201234", "０１０１２３４", "1234567890123456"].enumerated() {
            XCTAssertFalse(MainCommunicationTools.safeNumber(number))
            let result = try await run(h.tools, "c\(index)", args("call", number), "\(number) 전화 걸어줘")
            XCTAssertEqual(result["status"] as? String, "invalid_request")
        }
        XCTAssertEqual(h.lookups, 0); XCTAssertEqual(h.executions, 0)
    }
    func testCommunicationDeniedLookupAndPrivateRepositoryErrorCannotClaimSuccess() async throws {
        let denied = try MainCommunicationTools(lookup: { _, _ in nil }, perform: { _, _, _, _ in XCTFail(); return .init("failed", "") })
        let first = try await run(denied, args("call", "엄마"), "엄마 전화 걸어줘"); XCTAssertEqual(first["status"] as? String, "cancelled")
        let failed = try MainCommunicationTools(lookup: { _, _ in throw NSError(domain: "private 01012345678", code: 1) }, perform: { _, _, _, _ in XCTFail(); return .init("failed", "") })
        let second = try await run(failed, args("call", "엄마"), "엄마 전화 걸어줘")
        XCTAssertEqual(second["status"] as? String, "failed"); XCTAssertFalse((second["message"] as! String).contains("01012345678"))
    }
    func testCommunicationResetDuringLookupDropsLateResultAndHoldsOwner() async throws {
        var resume: CheckedContinuation<[ContactPhone]?, Never>?
        let tool = try MainCommunicationTools(lookup: { _, _ in await withCheckedContinuation { resume = $0 } }, perform: { _, _, _, _ in XCTFail(); return .init("failed", "") })
        let task = Task { try await run(tool, args("call", "엄마"), "엄마 전화 걸어줘") }
        for _ in 0..<10_000 { if resume != nil { break }; await Task.yield() }; XCTAssertNotNil(resume)
        tool.reset(); let second = try await run(tool, "next", args(), "전화 걸어줘"); XCTAssertEqual(second["status"] as? String, "busy")
        resume?.resume(returning: [mom]); do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        XCTAssertFalse(tool.hasPending)
    }
    func testCommunicationResetDuringPerformCannotPublishLateReceiptOrExecuteAgain() async throws {
        var resume: CheckedContinuation<DeviceActionResult, Never>?, count = 0
        let tool = try MainCommunicationTools(lookup: { _, _ in [] }, perform: { _, _, _, _ in count += 1; return await withCheckedContinuation { resume = $0 } })
        let task = Task { try await run(tool, args("call", "12345"), "12345 전화 걸어줘") }
        for _ in 0..<10_000 { if resume != nil { break }; await Task.yield() }; XCTAssertNotNil(resume)
        tool.reset(); let result = try await run(tool, "new", args("call", "12345"), "12345 전화 걸어줘")
        XCTAssertEqual(result["status"] as? String, "busy"); resume?.resume(returning: .init("requested", "전화 앱 요청"))
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}; XCTAssertEqual(count, 1)
    }
    func testCommunicationChangingRecipientClearsPreviousSmsBodyAndSelection() async throws {
        let h = Harness([mom, .init(identifier: "other", name: "엄마", number: "01099998888", label: "직장")])
        _ = try await run(h.tools, args("sms", "엄마", "안녕"), "엄마에게 안녕 문자 보내줘")
        let result = try await run(h.tools, "next", args("sms", "아빠"), "아빠한테 문자 보내줘")
        XCTAssertTrue((result["message"] as! String).contains("내용")); XCTAssertEqual(h.executions, 0)
    }
    func testCommunicationQuotedSmsContentCannotTriggerOtherActionsOrCancellation() async throws {
        let h = Harness([mom])
        for (index, text) in ["예약 취소됐어", "날씨 검색해줘", "전화 걸어줘", "영어로 번역해줘", "전화 걸지 마"].enumerated() {
            let spoken = "엄마에게 '\(text)'라고 문자 보내줘"
            XCTAssertEqual(MainCommunicationTools.intent(spoken), "sms"); XCTAssertFalse(MainCommunicationTools.cancelled(spoken))
            _ = try await run(h.tools, "c\(index)", args("sms", "엄마", text), spoken); XCTAssertEqual(h.body, text)
        }
        XCTAssertEqual(h.executions, 5)
    }
    func testCommunicationSmsBodyFollowupKeepsSearchWordsAsBody() async throws {
        let h = Harness([mom]); _ = try await run(h.tools, args("sms", "엄마"), "엄마에게 문자 보내줘")
        XCTAssertEqual(h.tools.requiredTool(for: "날씨 검색해줘"), "phone_action")
        _ = try await run(h.tools, "next", args("sms", "", "날씨 검색해줘"), "날씨 검색해줘"); XCTAssertEqual(h.body, "날씨 검색해줘")
    }
    func testCommunicationCandidatesDeduplicateNumbersFilterUnsafeAndLimitEight() async throws {
        let rows = (0..<12).map { ContactPhone(identifier: "c\($0)", name: "엄마\($0)", number: "010123400\($0)", label: "휴대전화") }
        let h = Harness([.init(identifier: "unsafe", name: "엄마", number: "*123#", label: "")] + rows + rows)
        let result = try await run(h.tools, args("call", "엄마"), "엄마 전화 걸어줘"), message = result["message"] as! String
        XCTAssertTrue(message.contains("8번")); XCTAssertFalse(message.contains("9번")); XCTAssertFalse(message.contains("*123#")); XCTAssertEqual(h.executions, 0)
    }
    func testCommunicationInvalidContactBatchDoesNotPublishPartialChoices() async throws {
        let h = Harness([mom, .init(identifier: "bad", name: "", number: "12345", label: "")])
        let result = try await run(h.tools, args("call", "엄마"), "엄마 전화 걸어줘")
        XCTAssertEqual(result["status"] as? String, "failed"); XCTAssertFalse(h.tools.hasPending); XCTAssertEqual(h.executions, 0)
    }
    func testCommunicationWrongKindAndInitialUnrelatedUtteranceCannotStartAction() async throws {
        let h = Harness([mom])
        let a = try await run(h.tools, args("call", "엄마"), "엄마 생일이 언제야")
        let b = try await run(h.tools, "b", args("sms", "엄마", "안녕"), "엄마에게 안녕 전화 걸어줘")
        XCTAssertEqual(a["status"] as? String, "invalid_request"); XCTAssertEqual(b["status"] as? String, "invalid_request"); XCTAssertEqual(h.lookups, 0)
    }
    func testCommunicationMixedBatchIsRejectedBeforePrivateLookup() async throws {
        let h = Harness([mom]), router = try ConversationToolRouter(executors: [h.tools], instructions: "test", singleCallToolNames: ["phone_action"])
        let calls = try ["a", "b"].map { OmniToolCall(responseID: "r", callID: $0, name: "phone_action", arguments: try args("call", "엄마")) }
        let outputs = try await router.execute(calls: calls, input: .init(itemID: "turn", transcript: "엄마 전화 걸어줘"))
        XCTAssertEqual(outputs.count, 2); XCTAssertEqual(h.lookups, 0); XCTAssertEqual(h.executions, 0); XCTAssertEqual(router.configuration.receiptToolNames, ["phone_action"])
    }
    func testCommunicationOutOfRangeAndPartialNumericSelectionNeverPicksSuffix() async throws {
        let h = Harness([mom, .init(identifier: "other", name: "엄마회사", number: "01099998888", label: "직장")])
        _ = try await run(h.tools, args("call", "엄마"), "엄마 전화 걸어줘")
        for (index, choice) in ["12번", "-2번", "0번", "9번", "1.2번", "12번 엄마"].enumerated() {
            let result = try await run(h.tools, "choice\(index)", args("call", "", "", choice), choice)
            XCTAssertTrue((result["message"] as! String).contains("몇 번")); XCTAssertEqual(h.executions, 0)
        }
        _ = try await run(h.tools, "valid", args("call", "", "", "2번"), "2번"); XCTAssertEqual(h.selected?.identifier, "other")
    }
    func testCommunicationConflictingSpokenSelectionsRequireAnotherAnswer() async throws {
        let h = Harness([mom, .init(identifier: "other", name: "엄마", number: "01099998888", label: "직장")])
        _ = try await run(h.tools, args("call", "엄마"), "엄마 전화 걸어줘")
        for (index, choice) in ["1번 아니고 2번", "첫 번째랑 두 번째", "1번 두 번째"].enumerated() {
            let result = try await run(h.tools, "choice\(index)", args("call", "", "", choice), choice)
            XCTAssertTrue((result["message"] as! String).contains("몇 번")); XCTAssertEqual(h.executions, 0)
        }
    }
}
