import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainClockManageTests: XCTestCase {
    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Seoul")!; return c }
    // 2026-11-19 12:00 KST
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 19, hour: 12, minute: 0))! }
    private func date(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(byAdding: .day, value: dayOffset, to: calendar.date(from: DateComponents(year: 2026, month: 11, day: 19, hour: hour, minute: minute))!)!
    }
    private func entry(_ label: String, kind: ClockRequest.Kind = .alarm, _ fire: Date?, created: Double = 0) -> ClockEntrySummary {
        .init(id: UUID(), label: label, kind: kind, fireDate: fire, createdAt: Date(timeIntervalSince1970: created))
    }
    private func args(_ action: String, _ target: String, _ value: String = "", _ kind: String = "alarm") -> String {
        (try? OmniProtocol.json(["action": action, "target": target, "value": value, "kind": kind])) ?? ""
    }
    private func call(_ a: String, id: String = "c") -> OmniToolCall { .init(responseID: "r", callID: id, name: "manage_clock", arguments: a) }
    private func input(_ text: String, id: String = "u") -> OmniToolInput { .init(itemID: id, transcript: text) }
    private func json(_ outputs: [OmniToolOutput]) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(outputs.first).json.utf8)) as? [String: Any])
    }
    private func make(_ confirmation: DeviceActionConfirmation, entries: [ClockEntrySummary],
                      remove: @escaping @MainActor ([UUID]) async throws -> Set<UUID> = { Set($0) }) throws -> MainClockManageTools {
        let when = now
        return try .init(confirmation: confirmation, available: { true }, entries: { entries }, remove: remove, now: { when })
    }
    private func approve(_ confirmation: DeviceActionConfirmation) async throws {
        for _ in 0..<100 { if confirmation.state != nil { break }; await Task.yield() }
        confirmation.confirm(id: try XCTUnwrap(confirmation.state?.id))
    }
    private func request(_ a: String) throws -> ClockManageRequest { try XCTUnwrap(ClockManageRequest(arguments: a)) }

    func testRequestAcceptsOnlyCoherentFourKeyArguments() {
        XCTAssertNotNil(ClockManageRequest(arguments: args("list", "day", "+0"))); XCTAssertNotNil(ClockManageRequest(arguments: args("list", "all", "", "any")))
        XCTAssertNotNil(ClockManageRequest(arguments: args("cancel", "time", "+1 07:30"))); XCTAssertNotNil(ClockManageRequest(arguments: args("cancel", "name", "약먹기 알람")))
        XCTAssertNotNil(ClockManageRequest(arguments: args("cancel", "all", "", "timer")))
        // #377: a missing kind or value gets a default; "any" for deletion means alarms only.
        XCTAssertEqual(ClockManageRequest(arguments: #"{"action":"list","target":"all","value":""}"#)?.kind, .any)
        XCTAssertEqual(ClockManageRequest(arguments: #"{"action":"list","target":"all"}"#)?.value, "")
        XCTAssertEqual(ClockManageRequest(arguments: args("cancel", "all", "", "any"))?.kind, .alarm)
        for raw in [args("cancel", "time", "07:30", "timer"), args("list", "time", "07:30"), args("cancel", "day", "+3"), args("cancel", "time", "7:30"),
                    args("cancel", "name", ""), args("cancel", "all", "x"), args("remove", "all"), #"{"action":"list","target":"all","value":"","kind":"every"}"#,
                    #"{"action":"list","target":"all","value":"","kind":"alarm","extra":"1"}"#, "{}"] { XCTAssertNil(ClockManageRequest(arguments: raw), raw) }
    }
    func testSelectionByDayTimeNameLatestAndKind() throws {
        let a = entry("타노시 알람", date(0, 13), created: 1), b = entry("약 먹기 알람", date(0, 15), created: 3), c = entry("타노시 알람", date(1, 7), created: 2)
        let t = entry("타노시 타이머", kind: .timer, date(0, 12, 30), created: 4), unknown = entry("타노시 알람", nil)
        let all = [c, a, t, unknown, b]
        func ids(_ raw: String) throws -> [UUID] { MainClockManageTools.select(all, request: try request(raw), now: now, calendar: calendar).map(\.id) }
        XCTAssertEqual(try ids(args("list", "day", "+0")), [a.id, b.id]); XCTAssertEqual(try ids(args("list", "day", "+1")), [c.id])
        XCTAssertEqual(try ids(args("list", "day", "+0", "timer")), [t.id]); XCTAssertEqual(try ids(args("list", "all", "", "any")).count, 5)
        XCTAssertEqual(try ids(args("list", "all")), [a.id, b.id, c.id, unknown.id])
        XCTAssertEqual(try ids(args("cancel", "time", "13:00")), [a.id]); XCTAssertEqual(try ids(args("cancel", "time", "+1 07:00")), [c.id])
        XCTAssertEqual(try ids(args("cancel", "time", "+0 07:00")), [])
        XCTAssertEqual(try ids(args("cancel", "name", "약먹기 알람")), [b.id]); XCTAssertEqual(try ids(args("cancel", "name", "타노시 알람")).count, 3)
        XCTAssertEqual(try ids(args("cancel", "latest")), [b.id]); XCTAssertEqual(try ids(args("cancel", "all", "", "timer")), [t.id])
    }
    func testListWordingNamesDayTimeAndFooter() throws {
        let items = [entry("타노시 알람", date(0, 13)), entry("약 먹기 알람", date(1, 7, 30)), entry("타노시 알람", date(2, 0, 5))]
        let message = MainClockManageTools.listMessage(items, request: try request(args("list", "all")), now: now)
        XCTAssertTrue(message.contains("오후 1:00 타노시 알람")); XCTAssertTrue(message.contains("내일 오전 7:30 약 먹기 알람")); XCTAssertTrue(message.contains("모레 오전 12:05 타노시 알람"))
        XCTAssertTrue(message.contains("시계 앱에서 직접 만든 알람은 여기에 나오지 않아요"))
        XCTAssertTrue(MainClockManageTools.listMessage([], request: try request(args("list", "day", "+0")), now: now).hasPrefix("오늘 타노시가 예약한 알람이 없어요."))
    }
    func testListNeedsNoConfirmationAndAnswersFromTheTodayAlarms() async throws {
        let c = DeviceActionConfirmation(available: { true })
        let t = try make(c, entries: [entry("타노시 알람", date(0, 13)), entry("타노시 알람", date(1, 7))], remove: { _ in XCTFail("list must not delete"); return [] })
        let result = try json(await t.execute(calls: [call(args("list", "day", "+0"))], input: input("오늘 알람 보여줘")))
        XCTAssertNil(c.state); XCTAssertEqual(result["status"] as? String, "completed")
        let message = try XCTUnwrap(result["message"] as? String)
        XCTAssertTrue(message.contains("오늘 타노시가 예약한 알람 1개")); XCTAssertFalse(message.contains("내일"))
    }
    func testDeleteConfirmsNamedTargetsThenRemovesExactlyThoseIDs() async throws {
        let c = DeviceActionConfirmation(available: { true }); var removed: [UUID] = []
        let a = entry("타노시 알람", date(0, 13)), b = entry("타노시 알람", date(0, 15))
        let t = try make(c, entries: [a, b], remove: { removed = $0; return Set($0) })
        let task = Task { try await t.execute(calls: [call(args("cancel", "time", "13:00"))], input: input("오후 1시 알람 삭제해줘")) }
        for _ in 0..<100 { if c.state != nil { break }; await Task.yield() }
        XCTAssertTrue(c.state?.details.contains(where: { $0.label == "삭제 대상" && $0.value.contains("오후 1:00") }) == true); XCTAssertTrue(removed.isEmpty)
        try await approve(c); let result = try json(await task.value)
        XCTAssertEqual(removed, [a.id]); XCTAssertEqual(result["status"] as? String, "completed")
    }
    func testDeleteCancelledByUserRemovesNothing() async throws {
        let c = DeviceActionConfirmation(available: { true })
        let t = try make(c, entries: [entry("타노시 알람", date(0, 13))], remove: { _ in XCTFail("deleted without approval"); return [] })
        let task = Task { try await t.execute(calls: [call(args("cancel", "all"))], input: input("알람 전부 삭제해줘")) }
        for _ in 0..<100 { if c.state != nil { break }; await Task.yield() }; c.cancel(id: try XCTUnwrap(c.state?.id))
        let result = try json(await task.value)
        XCTAssertEqual(result["status"] as? String, "cancelled")
    }
    func testDeleteWithNoMatchNeverAsksOrRemoves() async throws {
        let c = DeviceActionConfirmation(available: { true })
        let t = try make(c, entries: [entry("타노시 알람", date(0, 15))], remove: { _ in XCTFail("nothing to delete"); return [] })
        let result = try json(await t.execute(calls: [call(args("cancel", "time", "13:00"))], input: input("오후 1시 알람 삭제해줘")))
        XCTAssertNil(c.state); XCTAssertEqual(result["status"] as? String, "not_found")
    }
    func testDeleteReportsUnconfirmedRemovalWithoutRetrying() async throws {
        let c = DeviceActionConfirmation(available: { true }); var calls = 0
        let a = entry("타노시 알람", date(0, 13)), b = entry("타노시 알람", date(0, 14))
        let t = try make(c, entries: [a, b], remove: { ids in calls += 1; return [ids[0]] })
        let task = Task { try await t.execute(calls: [call(args("cancel", "all"))], input: input("알람 전부 삭제해줘")) }
        try await approve(c); let result = try json(await task.value)
        XCTAssertEqual(calls, 1); XCTAssertEqual(result["status"] as? String, "outcome_unknown")
    }
    func testModelCannotWidenDeletionBeyondWhatWasSaid() async throws {
        let c = DeviceActionConfirmation(available: { true })
        let t = try make(c, entries: [entry("타노시 알람", date(0, 13))], remove: { _ in XCTFail("widened deletion ran"); return [] })
        for (index, (raw, text)) in [(args("cancel", "all"), "오후 1시 알람 삭제해줘"), (args("cancel", "time", "13:00"), "알람 삭제 방법 알려줘"), (args("list", "all"), "오후 1시 알람 삭제해줘")].enumerated() {
            let result = try json(await t.execute(calls: [call(raw, id: "call\(index)")], input: input(text, id: "item\(index)")))
            XCTAssertEqual(result["status"] as? String, "explicit_action_required"); XCTAssertNil(c.state)
        }
    }
    func testSameUtteranceIsHandledOnlyOnce() async throws {
        let c = DeviceActionConfirmation(available: { true })
        let t = try make(c, entries: [])
        _ = try await t.execute(calls: [call(args("list", "all"), id: "a")], input: input("알람 목록 보여줘", id: "same"))
        let again = try json(await t.execute(calls: [call(args("list", "all"), id: "b")], input: input("알람 목록 보여줘", id: "same")))
        XCTAssertEqual(again["status"] as? String, "duplicate")
    }
}
