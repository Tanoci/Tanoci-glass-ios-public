import Foundation

/// Android MainToolEvidence priority. A required tool must also be declared by
/// this actual session; the repair path never invents an unavailable adapter.
public enum MainToolEvidence {
    public static func required(_ text: String, communicationPending: Bool = false, declared: Set<String>, priorUserTurns: [String] = []) -> String? {
        let tool: String?
        if communicationPending || MainCommunicationTools.intent(text) != nil { tool = "phone_action" }
        else if MainDeviceIntentPolicy.visualRequest(text) { tool = "inspect_view" }
        else if declared.contains("start_map_navigation"), MainNavigatePlaceTools.explicitNavigation(text) { tool = "start_map_navigation" }
        else if declared.contains("navigate_place"), MainNavigatePlaceTools.explicitNavigation(text) { tool = "navigate_place" }
        else if let intent = MainDeviceIntentPolicy.resolve(text) { tool = intent.tool }
        else if text.range(of: #"번역|뜻|예문|지\s*마|취소"#, options: .regularExpression) != nil { tool = nil }
        else if text.range(of: #"(내|나의|현재|지금)\s*위치.*(어디|알려|확인)|나\s*(지금\s*)?어디|여기(가|는)?\s*어디"#, options: .regularExpression) != nil { tool = "current_location" }
        else { tool = nil }
        if let tool { return declared.contains(tool) ? tool : nil }
        if declared.contains("start_map_navigation"), MainNavigatePlaceTools.explicitNavigation(text) {
            return "start_map_navigation"
        }
        if declared.contains("navigate_place"), MainNavigatePlaceTools.explicitNavigation(text) {
            return "navigate_place"
        }
        if declared.contains("map_nearby"),
           (ConversationPlaceContext.searchTarget(text) != nil || ConversationPlaceContext.isDistanceExpansionConsent(text)),
           (text.range(of: #"찾|검색|알려|추천|보여|괜찮|넓혀"#, options: .regularExpression) != nil
                || text.range(of: #"(?:점|집|식당|카페)(?:으로|로)?[.!?\s]*$"#, options: .regularExpression) != nil) {
            return "map_nearby"
        }
        if declared.contains("map_nearby"),
           text.range(of: #"다시\s*찾|더\s*찾|검색\s*해|다른\s*곳|멀어도\s*괜찮"#, options: .regularExpression) != nil,
           priorUserTurns.reversed().contains(where: { ConversationPlaceContext.searchTarget($0) != nil }) {
            return "map_nearby"
        }
        if declared.contains("map_nearby"),
           text.range(of: #"더\s*멀리|조금\s*더\s*멀리|찾아\s*줘|찾아\s*봐"#, options: .regularExpression) != nil,
           priorUserTurns.suffix(4).contains(where: {
               ConversationPlaceContext.plan($0).currentLocation &&
               $0.range(of: #"찾|검색|추천"#, options: .regularExpression) != nil
           }) {
            return "map_nearby"
        }
        if declared.contains("map_nearby"),
           (text.range(of: #"찾|검색"#, options: .regularExpression) != nil ||
            priorUserTurns.reversed().contains(where: { ConversationNavigationRequest.destinationQuery($0) == text.trimmingCharacters(in: .whitespacesAndNewlines) })),
           priorUserTurns.reversed().contains(where: { ConversationNavigationRequest.destinationQuery($0) != nil }) {
            return "map_nearby"
        }
        if declared.contains("map_nearby"),
           text.range(of: #"주변|근처|가까운|인근|여기\s*주위"#, options: .regularExpression) != nil,
           text.range(of: #"찾|검색|알려|어디|추천|보여"#, options: .regularExpression) != nil {
            return "map_nearby"
        }
        if declared.contains("map_place"),
           text.range(of: #"주변|근처|가까운|인근|내\s*위치"#, options: .regularExpression) == nil,
           text.range(of: #"장소|가게|매장|맛집|식당|음식점|카페|백화점|아울렛|쇼핑몰|복합몰|대형마트|약국|병원|영화관|서점"#, options: .regularExpression) != nil,
           text.range(of: #"찾|검색|표시|안내|가자"#, options: .regularExpression) != nil {
            return "map_place"
        }
        let placeHistory = priorUserTurns.map { PlaceConversationTurn(.user, $0) }
        if declared.contains("map_place"), ConversationPlaceContext.plan(text, history: placeHistory).inherited {
            return "map_place"
        }
        let alternativePlaceFollowUp = text.range(of: #"^(?:(?:그럼|그러면)\s*)?다른\s*(?:곳|데|가게|매장|식당)(?:은|도)?\s*(?:찾|검색|추천|없|있)"#, options: .regularExpression) != nil
        let followsNearbyPlaceSearch = priorUserTurns.suffix(4).contains { previous in
            let plan = ConversationPlaceContext.plan(previous)
            return plan.currentLocation
                && plan.query.range(of: #"맛집|식당|음식점|가게|매장|카페|치킨집|햄버거|약국|병원"#, options: .regularExpression) != nil
                && previous.range(of: #"찾|검색|추천"#, options: .regularExpression) != nil
        }
        if alternativePlaceFollowUp, followsNearbyPlaceSearch {
            if declared.contains("map_nearby") { return "map_nearby" }
            if declared.contains("public_search") { return "public_search" }
        }
        let weatherText = WeatherRequestPolicy.normalized(text)
        guard MainSearchRequirement.required(weatherText,priorUserTurns:priorUserTurns),
              let query = MainSearchContext.resolveForGuard(weatherText,priorUserTurns:priorUserTurns).query else { return nil }
        if MainSearchPolicy.route(query) == .weather, declared.contains("current_weather") { return "current_weather" }
        return declared.contains("public_search") ? "public_search" : nil
    }
    public static func retry(_ tool: String) -> String {
        if tool == "inspect_view" {
            return "직전 사용자 질문은 눈앞 대상을 가리키는 사진 확인 요청입니다. 방금 말한 '이거 뭐야?' 같은 원문을 다시 해석하거나 대상을 되묻지 말고, 지금 inspect_view를 인수 없는 {}로 한 번 호출하세요. 사진 촬영과 분석은 앱이 실행합니다. 도구 결과가 오기 전에는 답변하지 마세요."
        }
        if tool == "public_search" || tool == "current_weather" {
            return MainSearchRequirement.retry + " 이번 요청에는 \(tool)을 한 번 호출하세요."
        }
        return "직전 사용자 요청에는 \(tool) 도구 결과가 필요합니다. 해당 도구를 한 번 호출하세요. 권한과 사용자 확인 절차를 그대로 따르고, 기능이 없다고 하거나 실행 결과를 추측하지 마세요. 다른 작업은 실행하지 마세요."
    }
}
