import XCTest
@testable import TanosiCore

final class LibraryModelsTests: XCTestCase {
    private func record(duration: Int64? = nil, tasks: [String] = []) -> LibraryRecord {
        .init(kind: .meeting, title: "출시 회의", transcript: "출시 일정을 확인했습니다.", summary: "할 일: 김 담당이 검토", durationMillis: duration, taskCandidates: tasks)
    }
    func testLegacyLibraryRecordDecodesWithoutNewMeetingFields() throws {
        let json = "{\"id\":\"D8556C67-56B6-4FE3-943B-F190B633D911\",\"createdAt\":0,\"kind\":\"meeting\",\"title\":\"기존 회의\",\"transcript\":\"원문 보존\",\"summary\":\"기존 요약\"}"
        let result = try JSONDecoder().decode(LibraryRecord.self, from: Data(json.utf8))
        XCTAssertNil(result.durationMillis); XCTAssertEqual(result.taskCandidates, [])
        XCTAssertNil(result.conversationSessionID); XCTAssertNil(result.conversationMode)
        XCTAssertEqual(result.transcript, "원문 보존"); XCTAssertEqual(result.summary, "기존 요약")
        XCTAssertTrue(result.isValidForStorage)
    }
    func testConversationModeAndSessionIDRoundTrip() throws {
        let sessionID = UUID()
        let value = LibraryRecord(kind: .aiConversation, title: "음성 질문", transcript: "질문", summary: "답변",
                                  conversationSessionID: sessionID, conversationMode: .voice)
        let decoded = try JSONDecoder().decode(LibraryRecord.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded.conversationSessionID, sessionID)
        XCTAssertEqual(decoded.conversationMode, .voice)
        XCTAssertTrue(decoded.isValidForStorage)
    }
    func testLibraryRecordDurationAndExplicitCandidatesRoundTrip() throws {
        let value = record(duration: 60_321, tasks: ["담당자 미정: 견적 검토"])
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(LibraryRecord.self, from: data), value)
        XCTAssertTrue(value.isValidForStorage)
    }
    func testLibraryRecordRejectsWrongMetadataTypesWithoutCoercion() throws {
        let source = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record())) as! [String: Any]
        for (field, value) in [("durationMillis", "60000" as Any), ("taskCandidates", [17] as Any)] {
            var changed = source; changed[field] = value
            let data = try JSONSerialization.data(withJSONObject: changed)
            XCTAssertThrowsError(try JSONDecoder().decode(LibraryRecord.self, from: data))
        }
    }
    func testLibraryRecordStorageRejectsInvalidTimeAndExcessCandidates() {
        XCTAssertFalse(record(duration: -1).isValidForStorage)
        XCTAssertFalse(record(duration: 7_200_001).isValidForStorage)
        XCTAssertTrue(record(duration: 7_200_000).isValidForStorage)
        XCTAssertFalse(record(tasks: [" \n"]).isValidForStorage)
        XCTAssertFalse(record(tasks: [String(repeating: "가", count: 1_001)]).isValidForStorage)
        XCTAssertFalse(record(tasks: Array(repeating: "검토", count: 101)).isValidForStorage)
        let invalidDate = LibraryRecord(createdAt: Date(timeIntervalSince1970: .infinity), kind: .meeting, title: "회의", transcript: "원문", summary: "")
        XCTAssertFalse(invalidDate.isValidForStorage)
    }
    func testMeetingSummaryDoesNotImplicitlyCreateTaskCandidates() {
        let value = record()
        XCTAssertTrue(value.summary.contains("할 일")); XCTAssertTrue(value.taskCandidates.isEmpty)
        XCTAssertTrue(value.isValidForStorage)
    }
    func testMeetingDurationMatchesAndroidMinuteAndHourFormat() {
        let zone = TimeZone(identifier: "Asia/Seoul")!
        let time = ISO8601DateFormatter().date(from: "2026-08-19T22:05:00Z")!
        XCTAssertEqual(MeetingRecordPolicy.savedDate(time, timeZone: zone), "2026년 8월 20일 07:05")
        XCTAssertEqual(MeetingRecordPolicy.time(time, timeZone: zone), "오전 7:05")
        XCTAssertEqual(MeetingRecordPolicy.duration(-1), "00:00")
        XCTAssertEqual(MeetingRecordPolicy.duration(59_999), "00:59")
        XCTAssertEqual(MeetingRecordPolicy.duration(60_000), "01:00")
        XCTAssertEqual(MeetingRecordPolicy.duration(3_600_000), "01:00:00")
        XCTAssertEqual(MeetingRecordPolicy.duration(7_200_000), "02:00:00")
        XCTAssertFalse(MeetingRecordPolicy.duration(.max).isEmpty)
    }
}
