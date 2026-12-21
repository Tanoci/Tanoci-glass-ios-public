import XCTest
@testable import TanosiCore

final class MeetingRecordPolicyTests: XCTestCase {
    func testDisplaySummaryOmitsEmptyFieldsAndUsesMinuteLabels() {
        let summary = """
        # 핵심 내용
        - [450초] 설비 점검을 논의함
        # 결정 사항
        - 없음.
        # 할 일
        - 점검표 확인 (담당자 미정) (기한 미정)
        # 미결 사항
        - 담당자를 나중에 정함
        """
        XCTAssertEqual(MeetingRecordPolicy.displaySummary(summary), "# 핵심 내용\n- [7분] 설비 점검을 논의함\n# 할 일\n- 점검표 확인")
        XCTAssertEqual(MeetingRecordPolicy.minuteLabel(60), "[1분]")
        XCTAssertEqual(MeetingRecordPolicy.minuteLabel(1_080), "[18분]")
    }
    func testLegacyAssignedActionsAppearWithoutTaskHeadingAndChecklistSeparatorsAreRemoved() {
        let legacy = """
        [0초] 핵심 내용: 점검 내용을 논의함
        - 병건이들: 대부분 확인 담당 (기한 미정)
        - 유건이: 확인 및 체크 담당
        - 발화자 또는 관련 담당자: 13번 순회/확인 (담당자 및 기한 미정)
        할 일·담당자·기한:
        """
        XCTAssertEqual(MeetingRecordPolicy.taskCandidates(from: legacy), [
            "병건이들: 대부분 확인 담당", "유건이: 확인 및 체크 담당", "발화자 또는 관련 담당자: 13번 순회/확인"
        ])
        XCTAssertEqual(MeetingRecordPolicy.displaySummary("여행 로그 범위 명확화 //"), "여행 로그 범위 명확화")
        XCTAssertEqual(MeetingRecordPolicy.taskCandidates(from: "# 할 일\n- 여행 로그 범위 명확화 //"), ["여행 로그 범위 명확화"])
    }
    private let seoul = TimeZone(identifier: "Asia/Seoul")!
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private func title(_ summary: String, transcript: String = "", manual: String = "") -> String {
        MeetingRecordPolicy.title(manual: manual, summary: summary, transcript: transcript, createdAt: date("2026-08-19T22:05:00Z"), timeZone: seoul)
    }
    func testMeetingTitleManualPriorityNormalizationAndUnicodeScalarLimit() {
        XCTAssertEqual(title("제목: 모델이 만든 제목", manual: "  분기   계획 직접 지정  "), "분기 계획 직접 지정")
        let value = title("", manual: String(repeating: "가", count: 31) + "😀뒤")
        XCTAssertEqual(value.unicodeScalars.count, 32); XCTAssertTrue(value.hasSuffix("😀"))
        XCTAssertEqual(title("", manual: "ＡＩ  출시"), "AI 출시")
    }
    func testMeetingExplicitTitleAndKeywordsMatchAndroidGoldenCases() {
        XCTAssertEqual(title("## 제목: \"신제품 출시 일정\"\n요약: 출시 시점을 논의했습니다."), "신제품 출시 일정")
        XCTAssertEqual(title("핵심 키워드: Gemma 4B, 번역 정확도, 9월 출시\n할 일: 성능표 공유"), "Gemma 4B · 번역 정확도 · 9월 출시")
        XCTAssertEqual(title("제목: 신제품 출시 요약: 다음 주 준비"), "신제품 출시")
    }
    func testMeetingNaturalKoreanSummaryExcludesTasksAndSuffixes() {
        XCTAssertEqual(title("신제품 출시 일정은 9월로 확정됐습니다. 마케팅 자료는 김 대리가 준비합니다.\n할 일: 고객사에 전화하기"), "신제품 · 출시 · 일정 · 9월")
    }
    func testMeetingFailedSummaryFallsBackToMeaningfulText() {
        XCTAssertEqual(title("임시 AI 요약을 만들지 못했습니다.\n요약: 냉장고 재고와 유통기한 알림을 검토했습니다.", transcript: "다른 전사 내용"), "냉장고 · 재고 · 유통기한 · 알림")
        XCTAssertEqual(title("요약할 기록 내용이 없습니다.\n할 일: 실패 문구를 제목으로 쓰기", transcript: "냉장고 유통기한 알림 기능을 다음 주에 출시하기로 했습니다."), "냉장고 · 유통기한 · 알림 · 기능")
    }
    func testMeetingGenericSummaryFallbackAndZoneBoundary() {
        XCTAssertEqual(title("요청하신 결과를 준비했습니다."), "회의 기록 · 8월 20일 07:05")
        let instant = date("2026-08-20T15:30:00Z")
        XCTAssertEqual(MeetingRecordPolicy.title(summary: "", transcript: "", createdAt: instant, timeZone: seoul), "회의 기록 · 8월 21일 00:30")
        XCTAssertEqual(MeetingRecordPolicy.title(summary: "", transcript: "", createdAt: instant, timeZone: TimeZone(secondsFromGMT: 0)!), "회의 기록 · 8월 20일 15:30")
    }
    func testMeetingNumericProductTermsAndStableRepeatedRanking() {
        XCTAssertEqual(title("Project Atlas v2.1 launch is scheduled for Q4."), "Project · Atlas · v2.1 · Q4")
        let values = (0..<10).map { _ in title("서비스 출시 일정과 예산을 확정했습니다. 예산은 다음 달 집행합니다.") }
        XCTAssertEqual(Set(values).count, 1)
    }
    func testMeetingFallbackSummaryKeepsThreeSentencesAndHonestEmptyMessage() {
        XCTAssertEqual(MeetingRecordPolicy.fallbackSummary("  첫 문장입니다.   둘째 문장입니다!\n셋째 문장입니다?   넷째 문장입니다.  "), "첫 문장입니다. 둘째 문장입니다! 셋째 문장입니다?")
        XCTAssertEqual(MeetingRecordPolicy.fallbackSummary(" \n\t "), "음성 인식 내용이 없어 요약을 만들 수 없습니다.")
    }
    func testMeetingFallbackSummaryIsBoundedAtWordBoundary() {
        let result = MeetingRecordPolicy.fallbackSummary((1...150).map { "회의내용\($0)" }.joined(separator: " "))
        XCTAssertLessThanOrEqual(result.unicodeScalars.count, 360); XCTAssertTrue(result.hasSuffix("…"))
    }
    func testMeetingDayGroupsFilterSortAndUseKoreanLabels() {
        let records = [
            MeetingRecordStamp(id: "yesterday", createdAt: date("2026-08-19T14:59:00Z"), kind: .meeting),
            .init(id: "early", createdAt: date("2026-08-19T23:00:00Z"), kind: .meeting),
            .init(id: "memo", createdAt: date("2026-08-20T14:00:00Z"), kind: .voiceMemo),
            .init(id: "older", createdAt: date("2026-08-18T03:00:00Z"), kind: .meeting),
            .init(id: "late", createdAt: date("2026-08-20T12:00:00Z"), kind: .meeting),
            .init(id: "lastYear", createdAt: date("2025-12-31T00:00:00Z"), kind: .meeting)
        ]
        let sections = MeetingRecordPolicy.group(records, now: date("2026-08-20T05:00:00Z"), timeZone: seoul)
        XCTAssertEqual(sections.map(\.label), ["오늘 · 8월 20일 목요일", "어제 · 8월 19일 수요일", "8월 18일 화요일", "2025년 12월 31일 수요일"])
        XCTAssertEqual(sections[0].recordIDs, ["late", "early"])
        XCTAssertFalse(sections.flatMap(\.recordIDs).contains("memo"))
    }
    func testMeetingDayUsesSuppliedZoneForSameInstant() {
        let instant = date("2026-08-20T15:30:00Z")
        let records = [MeetingRecordStamp(id: "midnight", createdAt: instant, kind: .meeting)]
        let first = MeetingRecordPolicy.group(records, now: instant, timeZone: seoul)[0]
        let second = MeetingRecordPolicy.group(records, now: instant, timeZone: TimeZone(secondsFromGMT: 0)!)[0]
        XCTAssertEqual(first.label, "오늘 · 8월 21일 금요일"); XCTAssertEqual(second.label, "오늘 · 8월 20일 목요일")
        XCTAssertNotEqual(first.id, second.id)
    }
    func testMeetingDaylightSavingRepeatedHourKeepsNewestFirst() {
        let first = date("2026-11-01T05:30:00Z"), second = date("2026-11-01T06:30:00Z")
        let sections = MeetingRecordPolicy.group([.init(id: "first", createdAt: first, kind: .meeting), .init(id: "second", createdAt: second, kind: .meeting)], now: second, timeZone: TimeZone(identifier: "America/New_York")!)
        XCTAssertEqual(sections.count, 1); XCTAssertEqual(sections[0].recordIDs, ["second", "first"])
    }
    func testMeetingEqualTimestampUsesDescendingIDTieBreak() {
        let time = date("2026-08-20T01:00:00Z")
        let sections = MeetingRecordPolicy.group(["a", "c", "b"].map { .init(id: $0, createdAt: time, kind: .meeting) }, now: time, timeZone: seoul)
        XCTAssertEqual(sections[0].recordIDs, ["c", "b", "a"])
    }
}
