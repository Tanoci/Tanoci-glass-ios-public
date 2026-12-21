import XCTest
@testable import TanosiCore

final class MainSearchWorkflowTests: XCTestCase {
    func testFishingWorkflowPrecedenceAndRoles() {
        for (q, id) in [("낚시 물때 미끼 검색", "fishing-tide-and-time-window"), ("낚시 채비 방법 검색", "fishing-species-and-method"), ("낚시 입장 규정 검색", "fishing-access-and-facility-rules"), ("낚시 장소 검색", "fishing-location-and-conditions")] { XCTAssertEqual(MainSearchWorkflow.plan(q)?.id, id) }
        XCTAssertEqual(MainSearchWorkflow.plan("낚시 물때 검색")?.roles, ["tide", "weather", "search"])
    }
    func testSportsWorkflowVariants() {
        for (q, id) in [("야구 순위", "sports-results-and-standings"), ("축구 규칙 검색", "sports-rule-and-stat-explanation"), ("야구 경기장 주차 검색", "sports-venue-visit-plan"), ("NBA 일정 검색", "sports-match-schedule")] { XCTAssertEqual(MainSearchWorkflow.plan(q)?.id, id) }
    }
    func testFinanceAndTechVariants() {
        for (q, id) in [("오늘 삼성전자 주가 공시", "finance-company-disclosure"), ("오늘 삼성전자 주가 실적", "finance-financial-statement-comparison"), ("오늘 삼성전자 주가", "finance-stock-price-reference"), ("GitHub 라이선스 검색", "tech-library-selection-and-license"), ("SDK 설치 검색", "tech-setup-and-api-authentication"), ("Node.js 오류 검색", "tech-error-troubleshooting"), ("GitHub 저장소 검색", "tech-repository-reuse-review")] { XCTAssertEqual(MainSearchWorkflow.plan(q)?.id, id, q) }
    }
    func testRestaurantVariants() {
        for (q, id) in [("식당 비건 검색", "restaurant-dietary-constraints"), ("식당 영업 검색", "restaurant-hours-and-reservation-options"), ("식당 단체 검색", "restaurant-group-and-budget-comparison"), ("근처 맛집 검색", "restaurant-nearby-recommendation")] { XCTAssertEqual(MainSearchWorkflow.plan(q)?.id, id) }
    }
    func testPlansAreMetadataNotExecutionEvidenceAndPrivateQueriesAreRejected() {
        for q in ["내 주소 검색해줘", "오늘 기분 어때?", "수학 이론 검색"] { XCTAssertNil(MainSearchWorkflow.plan(q)) }
        let plan = MainSearchWorkflow.plan("낚시 채비 검색")!
        XCTAssertEqual(plan.json["search_executed"] as? Bool, false); XCTAssertEqual(plan.json["hermes_executed"] as? Bool, false)
        XCTAssertEqual(plan.json["metadata_not_evidence"] as? Bool, true); XCTAssertEqual(plan.json["semantic_verification"] as? Bool, false)
    }
}
