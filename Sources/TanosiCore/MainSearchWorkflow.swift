import Foundation

/// Local routing metadata. Plans and source roles are never retrieval evidence.
public enum MainSearchWorkflow {
    public struct Plan: Equatable, Sendable {
        public let id: String, topic: String, roles: [String], metadataOrigin: String
        public let hermesExecuted: Bool
        public init(id: String, topic: String, roles: [String], metadataOrigin: String = "local_authored", hermesExecuted: Bool = false) {
            self.id = id; self.topic = topic; self.roles = roles; self.metadataOrigin = metadataOrigin; self.hermesExecuted = hermesExecuted
        }
        public var json: [String: Any] {
            ["workflow_id": id, "topic": topic, "source_roles": roles, "metadata_origin": metadataOrigin,
             "metadata_not_evidence": true, "semantic_verification": false, "search_executed": false, "hermes_executed": hermesExecuted]
        }
    }
    public static func plan(_ query: String) -> Plan? {
        guard PublicSearchQueryPolicy.allowed(query), !MainSearchPolicy.definitelyDirect(query) else { return nil }
        func has(_ pattern: String) -> Bool { SearchPattern.has(query, pattern) }
        func pick(_ id: String, _ topic: String, _ roles: String...) -> Plan { .init(id: id, topic: topic, roles: roles) }
        if has("낚시|어종|조황|미끼|물때") {
            if has("물때|조수|만조|간조") { return pick("fishing-tide-and-time-window", "fishing", "tide", "weather", "search") }
            if has("어종|조황|미끼|채비|방법") { return pick("fishing-species-and-method", "fishing", "species", "search") }
            if has("입장|금지|허가|규칙|규정|안전|시설") { return pick("fishing-access-and-facility-rules", "fishing", "facility", "search") }
            return pick("fishing-location-and-conditions", "fishing", "place", "weather", "search")
        }
        if has(#"축구|야구|KBO|MLB|NBA|EPL|K\s*리그|프리미어\s*리그|농구|배구"#) {
            if has("순위|결과|이겼|스코어|성적") { return pick("sports-results-and-standings", "sports", "standings", "search") }
            if has("규칙|룰|뜻|의미") { return pick("sports-rule-and-stat-explanation", "sports", "documentation", "search") }
            if has("경기장|직관|입장|주차") { return pick("sports-venue-visit-plan", "sports", "place", "facility", "search") }
            return pick("sports-match-schedule", "sports", "schedule", "search")
        }
        if MainMarketSearchPolicy.requiresLookup(query) {
            if has("공시|배당|발표") { return pick("finance-company-disclosure", "finance", "disclosure", "news", "search") }
            if has("재무|실적|매출|영업이익") { return pick("finance-financial-statement-comparison", "finance", "disclosure", "search") }
            return pick("finance-stock-price-reference", "finance", "news", "search")
        }
        if has(#"GitHub|깃\s*허브|기트\s*허브|라이브러리|Node\.js|API|SDK|개발|오류|에러"#) {
            if has("라이선스|상업|상용|license|비교|추천") { return pick("tech-library-selection-and-license", "tech", "repository", "license", "documentation", "search") }
            if has("인증|설치|설정|키|연결") { return pick("tech-setup-and-api-authentication", "tech", "documentation", "search") }
            if has(#"오류|에러|error|실패|안\s*돼"#) { return pick("tech-error-troubleshooting", "tech", "documentation", "repository", "search") }
            return pick("tech-repository-reuse-review", "tech", "repository", "license", "search")
        }
        if has("맛집|식당|카페|치킨집|음식점") {
            if has("알레르기|채식|비건|할랄") { return pick("restaurant-dietary-constraints", "local", "place", "search") }
            if has(#"영업|예약|열었|문\s*닫"#) { return pick("restaurant-hours-and-reservation-options", "local", "place", "search") }
            if has("예산|단체|회식|인원|가격|비교") { return pick("restaurant-group-and-budget-comparison", "local", "place", "search") }
            return pick("restaurant-nearby-recommendation", "local", "place", "search")
        }
        return nil
    }
    public static let answerGuidance = "질문을 반복하거나 직접 사이트를 보라는 말만 하지 말고 필요한 답을 해결하세요. 검색 계획·사이트 목록은 사실 근거가 아닙니다. 실제 결과의 대상·지역·날짜·조건이 맞는 확인된 부분을 구체적으로 답하고 미확인 부분을 구분하세요. 후속 질문은 같은 장소·리그·저장소를 유지하세요. 이미 말한 조건은 묻지 말고 결과를 바꾸는 필수 조건만 하나씩 물으세요. 여러 후보 중 대상이 불명확하면 확인하세요. 사용자만 가능한 예약·로그인·결제 단계에만 직접 행동을 안내하세요. 사실을 꾸미거나 검색·통화·알람·길 안내가 실행되지 않았는데 성공했다고 말하지 마세요."
}
