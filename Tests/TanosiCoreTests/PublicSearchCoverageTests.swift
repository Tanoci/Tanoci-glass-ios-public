import Foundation
import XCTest
@testable import TanosiCore

final class PublicSearchCoverageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_791_328_800) // Fixed; tests use explicit calendar day below.
    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    private let day = "2026-10-07"
    private var fixedNow: Date { calendar.date(from: DateComponents(year: 2026, month: 10, day: 7, hour: 12))! }
    private func input(_ evidence: String, url: String = "https://example.org/info", pages: Int = 0, ok: Bool = true, checks: [String] = []) -> PublicSearchCoverageInput {
        .init(ok: ok, evidence: evidence, sources: [.init(title: "공개 자료", url: url)], pageReadCount: pages, additionalChecks: checks)
    }
    private func review(_ query: String, _ input: PublicSearchCoverageInput) -> PublicSearchCoverageReview.Result {
        PublicSearchCoverageReview.evaluate(query: query, input: input, now: fixedNow, calendar: calendar)
    }
    private func table(label: String = "EPL Premier League", rows: Int = 20, date: String = "2026-10-07") -> String {
        label + " standings 승점 points 기준 " + date + "\n" + (1...rows).map { "\($0) | Public Club \($0) | 10" }.joined(separator: "\n")
    }
    func testGeneralCleanerRemovesAgeQuestionAndParticles() {
        XCTAssertEqual(PublicSearchQueryCleaner.clean("고두심이 몇 살이지?"), "고두심 나이")
        XCTAssertEqual(PublicSearchQueryCleaner.clean("일본에서 도쿄로 알려줘"), "일본 도쿄")
        XCTAssertEqual(PublicSearchQueryCleaner.clean("오늘 삼성전자 주가 알려줘"), "오늘 삼성전자 주가")
    }
    func testCleanerPreservesLexicalEndingsAndLiteralFallback() {
        for word in ["떡볶이", "구이", "어린이", "고양이", "놀이", "하와이", "상하이", "도로", "요가"] { XCTAssertEqual(PublicSearchQueryCleaner.clean(word), word) }
        XCTAssertEqual(PublicSearchQueryCleaner.clean("떡볶이가"), "떡볶이")
        XCTAssertEqual(PublicSearchQueryCleaner.clean("네"), "네")
        XCTAssertEqual(PublicSearchQueryCleaner.clean("빨리 찾아줘"), "빨리 찾아줘")
    }
    func testAnchorsAreOrderedDistinctAndBounded() {
        XCTAssertEqual(PublicSearchCoverageReview.anchors("오늘 삼성전자 가격 삼성전자 최신 알려줘"), ["삼성전자", "가격"])
        XCTAssertEqual(PublicSearchCoverageReview.anchors((1...30).map { "제품\($0)" }.joined(separator: " ")).count, 12)
    }
    func testFailedOrEmptyEvidenceAndMissingSourcesRemainGaps() {
        let result = review("공개 자료", .init(ok: false, evidence: "", sources: []))
        XCTAssertTrue(result.missing.contains("검색 근거 부족")); XCTAssertTrue(result.missing.contains("출처 없음")); XCTAssertFalse(result.semanticVerification)
        XCTAssertTrue(review("자료", input("자료", url: "http://localhost/data")).missing.contains("출처 없음"))
    }
    func testMetadataCannotSupplySubjectPriceOrDate() {
        let result = review("오늘 삼성전자 가격", input("다른 자료 [검색 메타데이터: 삼성전자 2026-10-07 100원]"))
        XCTAssertTrue(result.missing.contains("질문 대상 확인")); XCTAssertTrue(result.missing.contains("가격과 단위 확인")); XCTAssertTrue(result.missing.contains("사실의 기준 날짜 확인"))
    }
    func testPriceNeedsNumericUnitAndQuestionSubject() {
        XCTAssertTrue(review("삼성전자 가격", input("다른 회사 가격 100원")).missing.contains("질문 대상 확인"))
        XCTAssertTrue(review("삼성전자 가격", input("삼성전자 100")).missing.contains("가격과 단위 확인"))
        for unit in ["100원", "$100", "100 USD", "100엔", "€100"] { XCTAssertFalse(review("삼성전자 가격", input("삼성전자 " + unit)).missing.contains("가격과 단위 확인"), unit) }
    }
    func testComparisonAndAirportRequirePageReceipt() {
        XCTAssertTrue(review("제품 비교", input("제품 비교")).missing.contains("원문 확인 필요"))
        XCTAssertFalse(review("제품 비교", input("제품 비교", pages: 1)).missing.contains("원문 확인 필요"))
        XCTAssertTrue(review("인천공항 라운지", input("인천공항 라운지 공식 지도")).missing.contains("공항 공식 시설 안내 원문 확인 필요"))
        XCTAssertFalse(review("인천공항 라운지", input("인천공항 라운지", pages: 1)).missing.contains("공항 공식 시설 안내 원문 확인 필요"))
    }
    func testGithubMustHaveActualRepositoryPathOnCorrectHost() {
        for url in ["https://example.org/github/music", "https://github.com/example", "https://github.com.evil.org/example/music", "https://github.com/"] {
            XCTAssertTrue(review("GitHub 음악 생성 AI", input("music generation AI", url: url)).missing.contains("공개 GitHub 저장소 근거 확인"), url)
        }
        XCTAssertFalse(review("GitHub 음악 생성 AI", input("music generation AI", url: "https://github.com/example/music")).missing.contains("공개 GitHub 저장소 근거 확인"))
    }
    func testReadmeMentionIsNotPageReadReceipt() {
        let url = "https://github.com/example/music"
        XCTAssertTrue(review("GitHub 음악 생성 AI", input("README checked: music generation AI", url: url)).missing.contains("공개 GitHub README 본문 확인 필요"))
        XCTAssertTrue(review("GitHub 음악 생성 AI", input("music generation AI", url: url, pages: 1)).missing.isEmpty)
    }
    func testReadmeAndMITDoNotCertifyCommercialModelOrDataTerms() {
        let result = review("GitHub 음악 생성 AI 상업적 사용", input("MusicGen README says MIT license", url: "https://github.com/example/music", pages: 1))
        XCTAssertTrue(result.missing.contains(where: { $0.contains("LICENSE 전문") && $0.contains("가중치·데이터") })); XCTAssertFalse(result.semanticVerification)
    }
    func testMusicPersonalizationIsNotGeneration() {
        XCTAssertTrue(review("음악 만드는 AI 찾아줘", input("음악 Spotify AI 개인화와 추천 기능")).missing.contains("요청한 음악 생성 기능 확인"))
        XCTAssertFalse(review("음악 만드는 AI", input("음악 생성: text-to-music music generation 모델")).missing.contains("요청한 음악 생성 기능 확인"))
    }
    func testKBORequiresAllTeamsAndTableColumns() {
        XCTAssertTrue(review("현재 KBO 야구 순위", input("KBO 삼성 경기 일정 2026-10-07")).missing.contains(where: { $0.hasPrefix("KBO 전체 팀") }))
        let all = "KBO 2026-10-07 순위 승률 KIA 삼성 LG 두산 KT SSG 롯데 한화 키움 NC"
        XCTAssertFalse(review("현재 KBO 야구 순위", input(all)).missing.contains(where: { $0.hasPrefix("KBO 전체 팀") }))
        XCTAssertTrue(review("KBO 순위", input(all.replacingOccurrences(of: "LG", with: "XLGA"))).missing.contains(where: { $0.hasPrefix("KBO 전체 팀") }))
    }
    func testMatchArticlesCannotAnswerFullFootballStandings() {
        let result = review("EPL 축구 순위", input("EPL 축구 경기 일정과 한 팀 기사"))
        XCTAssertTrue(result.missing.contains(where: { $0.contains("전체 팀 순위표") })); XCTAssertTrue(result.blocksFootballAnswer)
    }
    func testCompleteDatedTableShapeNeverClaimsSemanticVerification() {
        let result = review("EPL 축구 순위", input(table()))
        XCTAssertTrue(result.missing.isEmpty, "\(result.missing)"); XCTAssertFalse(result.blocksFootballAnswer); XCTAssertFalse(result.semanticVerification)
    }
    func testPartialWrongLeagueAndOldTablesBlockAnswer() {
        for body in [table(rows: 4), table(label: "La Liga"), table(date: "2026-09-30")] {
            XCTAssertTrue(review("EPL 축구 순위", input(body)).blocksFootballAnswer, body)
        }
    }
    func testRepeatedPositionsDoNotReplaceMissingTeams() {
        let body = table(rows: 19) + "\n19 | Another Club | 10"
        XCTAssertTrue(review("EPL 순위", input(body)).missing.contains(where: { $0.contains("전체 팀 순위표") }))
    }
    func testSeasonMustMatchAndDoesNotRequireTodaysDate() {
        let query = "EPL 2025/26 축구 순위"
        XCTAssertTrue(review(query, input(table(date: "2025-10-01") + " season 2024/25")).missing.contains("요청한 축구 시즌 확인 필요"))
        let result = review(query, input(table(date: "2025-10-01") + " season 2025/26"))
        XCTAssertFalse(result.blocksFootballAnswer); XCTAssertFalse(result.missing.contains(where: { $0.contains("기준 시점") }))
        XCTAssertFalse(review("EPL 2025-2026 순위", input(table() + " season 2025/26")).blocksFootballAnswer)
    }
    func testFullCivilDateCannotBeMistakenForSeasonPrefix() {
        let result = review("2026-10-01 EPL 순위", input(table(date: "2026-10-01")))
        XCTAssertFalse(result.blocksFootballAnswer, "\(result.missing)")
        XCTAssertTrue(review("2026-10-01 EPL 순위", input(table())).blocksFootballAnswer)
        XCTAssertFalse(review("2026/10/1 EPL 순위", input(table(date: "2026-10-01"))).blocksFootballAnswer)
    }
    func testImpossibleDateDoesNotRollToAnotherCalendarDay() {
        XCTAssertTrue(review("2026-02-30 EPL 순위", input(table(date: "2026-03-02"))).blocksFootballAnswer)
    }
    func testYesterdayUsesInjectedLocalCalendar() {
        XCTAssertFalse(review("어제 EPL 순위", input(table(date: "2026-10-06"))).blocksFootballAnswer)
        XCTAssertTrue(review("어제 EPL 순위", input(table())).blocksFootballAnswer)
        var seoul = calendar; seoul.timeZone = TimeZone(secondsFromGMT: 9 * 3_600)!
        let utcEvening = calendar.date(from: DateComponents(year: 2026, month: 10, day: 6, hour: 17))!
        XCTAssertFalse(PublicSearchCoverageReview.evaluate(query: "EPL 순위", input: input(table()), now: utcEvening, calendar: seoul).blocksFootballAnswer)
    }
    func testPublicationDateAloneDoesNotProveTableAsOfDate() {
        let body = "게시일 2026-10-07\n" + table(date: "2026-09-01")
        XCTAssertTrue(review("EPL 순위", input(body)).blocksFootballAnswer)
    }
    func testUnspecifiedLeagueCannotBeInferredFromEvidence() {
        let result = review("축구 순위", input(table()))
        XCTAssertTrue(result.blocksFootballAnswer); XCTAssertTrue(result.missing.contains("축구 리그·대회 확인 필요"))
    }
    func testKLeagueRequiresTwelveRowsAndPoints() {
        XCTAssertFalse(review("K 리그 1 순위", input(table(label: "K 리그 1", rows: 12))).blocksFootballAnswer)
        XCTAssertTrue(review("K 리그 1 순위", input(table(label: "K 리그 1", rows: 11))).blocksFootballAnswer)
        XCTAssertTrue(review("K 리그 1 순위", input(table(label: "K 리그 1", rows: 12).replacingOccurrences(of: "승점 points", with: "경기 일정"))).blocksFootballAnswer)
    }
    func testSuppliedGapsRemainBoundedOrderedAndDistinct() {
        let checks = ["", "확인 필요", "확인 필요", String(repeating: "😀", count: 100)] + (1...20).map { "추가 \($0)" }
        let result = review("자료", input("자료", checks: checks))
        XCTAssertEqual(result.missing.first, "확인 필요"); XCTAssertEqual(result.missing[1].utf16.count, 80)
        XCTAssertEqual(result.missing.count, 10); XCTAssertFalse(result.semanticVerification)
    }
    func testConflictingEvidenceRemainsExplicit() {
        XCTAssertTrue(review("자료", input("자료가 상충하여 확인할 수 없어요")).missing.contains("상충 또는 불확실한 근거"))
    }
    func testNativeSearchReceiptDoesNotInventPageReading() throws {
        let native = try PublicResearchResult(evidence: "music generation AI README checked", sources: [.init(title: "공개 저장소", url: "https://github.com/example/music")], searchCount: 1, returnedAt: fixedNow)
        let typed = PublicSearchCoverageInput(native: native)
        XCTAssertEqual(typed.pageReadCount, 0)
        XCTAssertTrue(review("GitHub 음악 생성 AI", typed).missing.contains("공개 GitHub README 본문 확인 필요"))
    }
}
