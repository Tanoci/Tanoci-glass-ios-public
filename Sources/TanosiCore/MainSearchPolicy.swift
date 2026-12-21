import Foundation

/// Android routing hints. A route is neither permission to transmit a query nor
/// evidence that a provider ran. Apply PublicSearchQueryPolicy at every boundary.
public enum MainSearchPolicy {
    public enum Route: String, Sendable { case direct, local, weather, web }

    public static func requiresGroundedLookup(_ text: String) -> Bool {
        let sports = SearchPattern.has(text, SearchPattern.sports) && SearchPattern.has(text, #"순위|랭킹|성적|경기\s*결과|스코어|몇\s*대\s*몇|우승|일정|득점|승패|이겼|어떻게\s*(?:됐|끝났)|standings|league table"#)
        let facet = "방법|채비|찌맞춤|미끼|어종|포인트|조황|시즌|준비물|규정|안전|장비|코스|추천"
        let hobby = SearchPattern.has(text, "낚시|캠핑|등산|서핑|스쿠버|자전거|원예") && SearchPattern.has(text, facet)
            && (SearchPattern.has(text, "알려|어떻게|어디|무엇|뭐|추천|찾아|검색|확인|가르쳐|[?？]") || SearchPattern.has(text, "(?:" + facet + #")[은는이가]?\s*[?？.!。]*$"#))
        let repository = SearchPattern.has(text, SearchPattern.github) && SearchPattern.has(text, "검색|찾아|알려|추천|프로젝트|저장소|리포지토리|repository|repo|접근|액세스|엑세스|공개|[?？]")
        let music = SearchPattern.has(text, SearchPattern.music) && SearchPattern.has(text, "AI|인공지능|모델|서비스|프로젝트") && SearchPattern.has(text, "있어|있나|추천|알려|찾아|검색|[?？]")
        return sports || hobby || repository || music || MainMarketSearchPolicy.requiresLookup(text) || MainSearchGoalPlan.pricingContract(text) != nil
    }

    public static func airportFacility(_ text: String) -> Bool {
        SearchPattern.has(text, "공항|터미널|탑승동") && SearchPattern.has(text, "흡연|라운지|수유|환전|샤워|충전|보관|약국|식당|카페|편의시설")
    }

    public static func definitelyDirect(_ text: String) -> Bool {
        if MainCommunicationTools.intent(text) != nil || MainDeviceIntentPolicy.resolve(text) != nil { return true }
        if (1...4_000).contains(text.utf16.count),SearchPattern.has(text,"일정|캘린더|스케줄"),SearchPattern.has(text,"등록|추가|저장"),
           !SearchPattern.has(text,#"[\"'“”‘’`]|번역|예문|방법|어떻게|만약|라고\s*(?:말|했|하면)|하지\s*마|등록하지|저장하지|추가하지|취소|말고|(?:^|\s)안\s*(?:등록|추가|저장)"#),
           SearchPattern.has(text,#"(?:해\s*(?:줘|주세요)|해주세요|해|줘|주세요|알려\s*(?:줘|주세요))[.!?\s]*$"#) {return true}
        let q = SearchPattern.trimEnd(text.trimmingCharacters(in: .whitespacesAndNewlines), ".?!。？！")
        if SearchPattern.has(q, SearchPattern.explicit) { return false }
        if MainMarketSearchPolicy.educational(q) { return true }
        if SearchPattern.has(q, #"(번역해\s*(줘|주세요)|번역해|메모해\s*(줘|주세요)|메모해|기록해\s*(줘|주세요)|저장해\s*(줘|주세요))$"#) { return true }
        return SearchPattern.full(q, #"안녕|안녕하세요|고마워|고마워요|감사합니다|오늘\s*기분\s*(어때|어때요)|지금\s*내\s*말\s*들려"#)
    }

    public static func route(_ text: String) -> Route {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if SearchPattern.has(q, #"근처|주변|인근|가까운"#) &&
            !SearchPattern.has(q, #"뉴스|정보|음악|노래|곡|사진|이미지|파일|문서|자료|영상|동영상|영화|책"#) &&
            SearchPattern.has(q, #"찾아|검색해|추천해|안내\s*해|길\s*안내|길\s*찾기"#) &&
            ConversationPlaceContext.plan(q).scope != nil {
            return .local
        }
        if q.isEmpty || definitelyDirect(q) { return .direct }
        if airportFacility(q) { return .web }
        let nearbyHobby = SearchPattern.has(q, "근처|주변|인근|가까운|여기|이곳") && SearchPattern.has(q, #"낚시|캠핑|등산|서핑|스쿠버|복권방|복권\s*판매점"#) && SearchPattern.has(q, #"장소|어디|곳|포인트|추천|찾아|할\s*만|있어|있나"#)
        if nearbyHobby || SearchPattern.has(q, #"맛집|치킨집|식당|음식점|일식점|중식점|한식당|양식당|일식집|초밥집|스시집|한식집|중식집|카페|근처.{0,12}(가게|약국|병원)|길\s*안내|네비|내비"#) { return .local }
        if SearchPattern.has(q, "날씨|기온|강수|미세먼지|습도|풍속|풍향|돌풍|기압|구름량|운량|자외선|이슬점|체감온도") { return .weather }
        if requiresGroundedLookup(q) || SearchPattern.has(q, "(비트코인|이더리움|코인).{0,12}(얼마|시세|가격)") { return .web }
        if SearchPattern.has(q, SearchPattern.explicit) || SearchPattern.has(q, #"오늘|지금|현재|최신|최근|뉴스|가격|요금|얼마|공식|스펙|사양|회사|기업|일정|주가|환율|법률|규정|인증|입국|비자|영업|출시|이겼|경기\s*결과|\b(?:pricing|prices?|costs?|how\s+much)\b"#) { return .web }
        return .direct
    }
}

/// Only the classification/subject portion of Android MainMarketNewsPolicy.
/// News fetching, country/index evidence coverage and quote receipts are separate.
public enum MainMarketSearchPolicy {
    private static let market = #"주식|주가|증시|증권|시황|장세|코스피|코스닥|나스닥|다우|S&P|뉴욕증시|니케이|닛케이|항셍|상하이|미장|국장|stock|nasdaq|dow jones|KOSPI|KOSDAQ|NIKKEI"#
    private static let current = #"시황|장세|뉴스|동향|상황|전망|현재가|시세|주가|실시간|얼마|가격|어때|어떤\s*(?:상황|장세)|어떻게\s*(?:됐|되었|움직|변|끝|마감)|올랐|내렸|상승|하락|급등|급락|시장.*(?:지금|현재|오늘)|지금.*시장|\b(?:price|quote|current|latest|today|news|outlook)\b"#
    private static let shortSession = #"(?:오늘|지금|현재)\s*(?:(?:국내|한국|미국|해외)\s*)?장(?:은|이|도)?\s*(?:어때(?:요)?|(?:상황|흐름|동향)(?:은|는|이|가)?)(?=$|[^\p{L}\p{N}])"#
    private static let datedIndex = #"(?:오늘|지금|현재).{0,12}(?:증시|코스피|코스닥|나스닥|다우|닛케이|니케이|항셍|미장|국장|S&P\s*500|KOSPI|KOSDAQ|NASDAQ|DOW(?:\s*JONES)?|NIKKEI|상하이\s*(?:종합(?:\s*지수)?|지수|증시))(?:은|는|이|가)?\s*[?？.!。]*$"#
    private static let concepts = #"(?:주식|주가|증시|증권|시황|코스피|코스닥).{0,5}(?:뭐야|무엇|뜻|의미|이란|정의)|시황.{0,8}(?:읽는|보는).{0,5}방법"#
    private static let education = #"개념|원리|작동|정의|의미|뜻|이란|뭔지|무엇인지|어떻게\s*결정|(?:사는|매수하는|읽는|보는|투자(?:하는)?)\s*(?:방법|법)|주식에\s*대해\s*알려"#
    public static func educational(_ query: String) -> Bool {
        SearchPattern.has(query, market) && (SearchPattern.has(query, education) || SearchPattern.has(query, concepts) && subject(query) == nil)
    }
    public static func requiresLookup(_ query: String) -> Bool {
        !educational(query) && (SearchPattern.has(query, shortSession) || SearchPattern.has(query, datedIndex)
            || MainStockTickerPolicy.resolve(query) != nil
            || SearchPattern.has(query, market) && SearchPattern.has(query, current)
            || SearchPattern.has(query,#"코스피|코스닥|나스닥|다우|S&P|에스앤피|닛케이|니케이|항셍|상하이|KOSPI|KOSDAQ|NASDAQ|DOW|NIKKEI|HANG SENG"#) && SearchPattern.has(query,#"지수|\bindex\b"#)
            || SearchPattern.has(query, "(?:주식|증시|증권).{0,12}(?:검색|찾아|알려|확인)"))
    }
    public static func subject(_ query: String) -> String? {
        guard let value = SearchPattern.first(SearchPattern.replace(query,#"삼성\s+전자"#,"삼성전자"), #"([가-힣A-Za-z][가-힣A-Za-z0-9.]{1,25})\s*(?:의\s*)?(?:주가|현재가|시세|주식(?:은|는|이|가|의)?\s*(?=(?:가격|얼마|현재가|시세)))"#, group: 1) else { return nil }
        let excluded = Set("실시간 현재 오늘 최신 최근 지금 국내 한국 미국 해외 전체 실제 이 그 요즘 이번 회사 기업 종목 주식 시장 우리 저희 나의 보유 일본 중국 홍콩 유럽 영국 독일 프랑스 코스피 코스닥 나스닥 다우 그럼 그러면 그래서".split(separator: " ").map(String.init))
        return excluded.contains(value.lowercased()) ? nil : value
    }
}

/// Shared expressions match Android's case-insensitive public-search grammar.
enum SearchPattern {
    static let github = #"깃\s*허브|기트\s*허브|GitHub"#
    static let music = #"음악.{0,12}(만드|만들|생성)|작곡|music.{0,12}(generat|creat)"#
    static let sports = #"축구|야구|농구|배구|테니스|골프|월드컵|K\s*리그|KBO|MLB|NBA|NFL|NHL|EPL|프리미어\s*리그|챔피언스\s*리그|Premier\s+League|La\s+Liga|Bundesliga|Serie\s+A|Ligue\s*1|라\s*리가|분데스\s*리가|세리에\s*A|리그\s*앙"#
    static let explicit = #"검색|찾아\s*봐|찾아\s*줘|알아\s*봐|확인해\s*줘"#
    static func has(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    static func full(_ text: String, _ pattern: String) -> Bool { has(text, "\\A(?:" + pattern + ")\\z") }
    static func replace(_ text: String, _ pattern: String, _ replacement: String = "") -> String {
        text.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
    }
    static func matches(_ text: String, _ pattern: String, group: Int = 0) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard group < match.numberOfRanges, let range = Range(match.range(at: group), in: text) else { return nil }
            return String(text[range])
        }
    }
    static func first(_ text: String, _ pattern: String, group: Int = 0) -> String? { matches(text, pattern, group: group).first }
    static func trimEnd(_ text: String, _ characters: String) -> String {
        var value = text
        while let last = value.last, characters.contains(last) { value.removeLast() }
        return value
    }
}

/// League identity/expected row count is a coverage hint, never fact verification.
public enum PublicSearchLeaguePolicy {
    public static func footballRanking(_ query: String) -> Bool {
        SearchPattern.has(query, #"축구|EPL|프리미어\s*리그|Premier League|K\s*리그|라\s*리가|La Liga|분데스\s*리가|Bundesliga|세리에|Serie A|리그\s*앙|Ligue 1"#) && SearchPattern.has(query, "순위|랭킹|standings|league table")
    }
    public static func footballLeague(_ query: String) -> (pattern: String, teams: Int)? {
        let leagues: [(String, Int)] = [(#"EPL|프리미어\s*리그|Premier League"#, 20), (#"K\s*리그\s*1|K League\s*1"#, 12), (#"라\s*리가|La Liga"#, 20), (#"분데스\s*리가|Bundesliga"#, 18), (#"세리에\s*A|Serie A"#, 20), (#"리그\s*앙|Ligue 1"#, 18)]
        return leagues.first { SearchPattern.has(query, $0.0) }
    }
}
