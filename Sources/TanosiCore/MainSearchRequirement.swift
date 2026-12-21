import Foundation

/// Narrow Android playback-repair classification. This does not start a search,
/// transmit the utterance, grant private-data access or verify a factual answer.
public enum MainSearchRequirement {
    public static func required(_ text: String, priorUserTurns: [String] = []) -> Bool {
        let resolved: String
        if priorUserTurns.isEmpty { resolved = text }
        else {
            guard let query = MainSearchContext.resolveForGuard(text, priorUserTurns: priorUserTurns).query else { return false }
            resolved = query
        }
        if MainDeviceIntentPolicy.resolve(resolved) != nil || MainSearchPolicy.definitelyDirect(resolved) || PublicSearchQueryPolicy.privateContent(resolved) { return false }
        if SearchPattern.has(resolved, #"내\s*(일정|약속|회의|메모|기록)|우리\s*(일정|회의)|알람|타이머|연락처|전화해|문자|번역해|메모해|저장해"#) { return false }
        if MainSearchPolicy.requiresGroundedLookup(resolved) || MainSearchPolicy.airportFacility(resolved) { return true }
        switch MainSearchPolicy.route(resolved) {
    case .local: return SearchPattern.has(resolved, "맛집|치킨집|식당|음식점|일식점|중식점|한식당|양식당|일식집|초밥집|스시집|한식집|중식집|카페|가게|약국|병원|낚시|캠핑|등산|서핑|스쿠버|복권")
        case .weather: return true
        case .web: return SearchPattern.has(resolved, #"검색|찾아\s*봐|찾아\s*줘|알아\s*봐|뉴스|주가|환율|가격|시세|(비트코인|이더리움|코인).{0,12}얼마|스펙|사양|출시|입국|비자|법률|규정|인증|경기\s*결과|최신.{0,12}모델"#)
        case .direct: return false
        }
    }
    public static let retry = "방금 사용자의 최신 정보 질문에 검색 근거가 아직 없습니다. 직전 답변을 근거로 삼지 마세요. public_search 또는 날씨 질문이면 current_weather로 먼저 확인하세요. 검색어는 앞선 대화의 공개 대상과 날짜만 포함하고 개인정보는 제외하세요. 이 단계에서는 기기 조작이나 개인정보 조회 도구를 호출하지 마세요. 검색 실패나 근거 부족은 확인하지 못했다고 알리고 추측하지 마세요."
    public static let unverified = "최신 정보를 검색으로 확인하지 못했어요. 확인되지 않은 내용은 추측하지 않을게요. 잠시 후 다시 요청해 주세요."
}
