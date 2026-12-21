import Foundation

/// Android SearchQueryCleaner's general query formatter. Place formatting shares
/// these tokens in PlaceSearchQuery.swift; dedicated person identity rules differ.
public enum PublicSearchQueryCleaner {
    public static func clean(_ question: String) -> String {
        let tokens = meaningfulTokens(question)
        return tokens.isEmpty ? question : tokens.joined(separator: " ")
    }
    static func meaningfulTokens(_ question: String) -> [String] {
        let text = SearchPattern.trimEnd(SearchPattern.replace(question, #"몇\s*살(?:이(?:지|야|에요|죠|니|냐|세요)|인가요|입니까|일까)?"#, "나이").trimmingCharacters(in: .whitespacesAndNewlines), "?.!…")
        return SearchPattern.replace(text, #"\s+"#, " ").split(separator: " ").map(String.init)
            .filter { !questionTokens.contains($0) }.map(stripParticle).filter { !$0.isEmpty }
    }
    private static func stripParticle(_ token: String) -> String {
        guard token.utf16.count >= 3 else { return token }
        for suffix in ["에서는", "으로는", "에서", "에는", "에선", "으로", "로"] where token.hasSuffix(suffix) && token.utf16.count - suffix.utf16.count >= 2 { return String(token.dropLast(suffix.count)) }
        if ["떡볶이", "구이", "어린이", "고양이", "놀이", "하와이", "상하이"].contains(where: token.hasSuffix) { return token }
        return token.last.map { "이가은는을를의에도".contains($0) } == true ? String(token.dropLast()) : token
    }
    private static let questionTokens = Set("""
    뭐야 뭐예요 뭔가요 뭐지 뭐게 무엇인가요 몇이야 몇살이야 몇이에요 몇살이에요 몇살 몇
    살이지 살이야 살이에요 살인가요 살이죠 살입니까 누구야 누구예요 누구지 누군데
    어디야 어디예요 어디지 어디에 어디가 어딜 어디 뭘 무얼 갈까 가볼까 먹을까 언제야 언제예요 언제지 언제
    왜 어때 어때요 어떤가요 어떄 얼마야 얼마예요 얼마지 얼마나 얼마
    알려줘 알려줘요 알려주세요 알려주라 가르쳐줘 가르쳐주세요 말해줘 말해봐 말해주세요 추천해줘 추천해주세요 추천해
    줘 주세요 주라 줄래 주시겠어요 찾아줘 찾아봐 검색해줘 검색해봐 찾아 찾아봐줘 궁금해 궁금해요 궁금한데
    알아 알아요 알아? 알어 알어? 아니 갈만한 괜찮은 좋은 추천할만한 해줘 좀 혹시 그럼
    있어 있어요 있나 있나요 있냐 있을까 있을까요 없어 없어요 없나 없냐 없을까 없냐고 없나요 없을까요 있냐고 있는지 없는지
    빨리 다시 알아봐 알아봐줘 해봐 찾았어 찾아봤어 응 네 그래 어 맞아 됐어 알았어 알겠어 고마워 감사합니다 좋아 오케이
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init))
}

/// Typed input from a search adapter, not from model-authored JSON. A page count
/// must come from the app's page-reader receipt; mentioning README is insufficient.
public struct PublicSearchCoverageInput: Sendable {
    public let ok: Bool, evidence: String, sources: [PublicSearchSource], pageReadCount: Int, additionalChecks: [String]
    public init(ok: Bool, evidence: String, sources: [PublicSearchSource], pageReadCount: Int = 0, additionalChecks: [String] = []) {
        self.ok = ok; self.evidence = evidence; self.sources = sources; self.pageReadCount = max(0, pageReadCount); self.additionalChecks = additionalChecks
    }
    public init(native result: PublicResearchResult) {
        self.init(ok: true, evidence: result.evidence, sources: result.sources)
    }
}

/// Coverage hints matching Android MainSearchReview. Neither matching words nor
/// a complete table shape verifies factual truth. Licensed-source merge and
/// source-aware output budgeting are separate from this pure review stage.
public enum PublicSearchCoverageReview {
    public struct Result: Equatable, Sendable {
        public let missing: [String]
        public let blocksFootballAnswer: Bool
        public var semanticVerification: Bool { false }
    }
    public static func anchors(_ query: String) -> [String] {
        let fillers = Set("오늘 어제 내일 지금 현재 최신 최근 검색 검색해줘 찾아줘 알려줘 확인해줘 뭐야 뭐 어때 좀".split(separator: " ").map(String.init))
        var target=query
        if let plan=MainNewsDigestPolicy.plan(query) {
            let n=String(plan.count)
            target=SearchPattern.replace(target,#"(?<![\p{L}\p{N}])"#+n+#"\s*(?:대\s*(?=뉴스)|(?:개|가지|건|news|headlines)(?![\p{L}\p{N}]))|(?<![\p{L}\p{N}])(?:top|주요)\s*"#+n+#"(?![\p{L}\p{N}])"#," ")
            if plan.count==10 {target=SearchPattern.replace(target,#"(?<![\p{L}\p{N}])열\s*(?:가지|개|대)(?![\p{L}\p{N}])"#," ")}
            target=SearchPattern.replace(target,#"(?:뉴스|소식|news|headlines)\s*"#+n+#"\s*(?:개|건|가지)(?![\p{L}\p{N}])"#," ")
            target=SearchPattern.replace(target,#"(?<![\p{L}\p{N}])(20[0-9]{2})[-./년]\s*([0-9]{1,2})[-./월]\s*([0-9]{1,2})(?:일)?(?![\p{L}\p{N}])"#," ")
            target=SearchPattern.replace(target,#"(?<![\p{L}\p{N}])(?:주요|뉴스|소식|news|headlines|today(?:'s)?|yesterday|그제|그저께)(?![\p{L}\p{N}])"#," ")
        }
        let tokens = SearchPattern.replace(PublicSearchQueryCleaner.clean(target).lowercased(), #"[^\p{L}\p{N}.]+"#, " ").split(separator: " ").map(String.init)
        var seen = Set<String>()
        return Array(tokens.filter { $0.utf16.count >= 2 && !fillers.contains($0) && seen.insert($0).inserted }.prefix(12))
    }

    public static func evaluate(query: String, input: PublicSearchCoverageInput, now: Date = Date(), calendar: Calendar = .current) -> Result {
        let recomputed:Set<String>=["검색 근거 부족","출처 없음","질문 대상 확인","가격과 단위 확인","사실의 기준 날짜 확인","공식 원문 조회 필요",authorityWarning]
        var gaps = input.additionalChecks.prefix(12).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !recomputed.contains($0) && !MainSearchPricingGoal.isGap($0) && (MainNewsDigestPolicy.plan(query,now:now)==nil || $0 != MainNewsDigestPolicy.candidateGap) }.map { bounded($0, 80) }
        // App-generated search metadata never substitutes for evidence in the body.
        let evidence = input.evidence.components(separatedBy: "[검색 메타데이터:").first ?? ""
        let sources = input.sources.filter { PublicSearchText.publicURL($0.url) != nil }
        if !input.ok || evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { gaps.append("검색 근거 부족") }
        if sources.isEmpty { gaps.append("출처 없음") }
        let repo = SearchPattern.has(query, SearchPattern.github), music = SearchPattern.has(query, SearchPattern.music + "|text.to.music")
        let repoWords: Set<String> = ["깃허브", "기트허브", "깃허브에서", "github", "공개", "저장소"]
        let terms = anchors(query).filter { !(repo && repoWords.contains($0)) }
        let pricing=MainSearchPricingGoal.contract(query),market=MainMarketSearchPolicy.requiresLookup(query),marketPrice=market && MainSearchGoalPlan.priceRequested(query)
        if pricing==nil, !(repo && music), let first = terms.first, evidence.range(of: first, options: .caseInsensitive) == nil { gaps.append("질문 대상 확인") }
        let needsPrice=pricing==nil && (market ? marketPrice : SearchPattern.has(query,#"얼마|가격|주가|환율|시세|요금|\bprice\b|\bquote\b"#))
        if needsPrice && !SearchPattern.has(evidence, #"\d[\d,.]*\s*(원|달러|엔|위안|유로|USD|KRW|JPY|CNY)|[$₩¥€]\s*\d"#) { gaps.append("가격과 단위 확인") }
        if marketPrice && !hasMarketReferenceDate(evidence,now:now) || !marketPrice && pricing==nil && SearchPattern.has(query, "오늘|지금|현재|최신|최근|실시간|비자|법률|규정|인증") && !SearchPattern.has(evidence, #"20\d{2}[-./년]\s*\d{1,2}|\d{1,2}월\s*\d{1,2}일"#) { gaps.append("사실의 기준 날짜 확인") }
        if SearchPattern.has(query, "비교|차이|장단점|비자|법률|규정|인증") && input.pageReadCount == 0 { gaps.append("원문 확인 필요") }
        if MainSearchPolicy.airportFacility(query) && input.pageReadCount == 0 { gaps.append("공항 공식 시설 안내 원문 확인 필요") }
        if SearchPattern.has(query,#"공식|공시|\bofficial\b"#) {gaps.append(authorityWarning);if input.pageReadCount==0 {gaps.append("공식 원문 조회 필요")}}
        if repo && !sources.contains(where: { source in
            guard let url = URL(string: source.url), url.host?.lowercased() == "github.com" else { return false }
            return url.path.split(separator: "/").count >= 2
        }) { gaps.append("공개 GitHub 저장소 근거 확인") }
        if repo && input.pageReadCount == 0 { gaps.append("공개 GitHub README 본문 확인 필요") }
        if repo && SearchPattern.has(query, "상업|상용|commercial|라이선스|license") { gaps.append("상업적 사용은 README 요약만으로 확인되지 않음; 저장소 LICENSE 전문과 모델 가중치·데이터 이용 조건 별도 확인 필요") }
        if music && !SearchPattern.has(evidence, "musicgen|music.{0,24}(generat|creat)|text.to.music|음악.{0,20}(생성|작곡)|작곡") { gaps.append("요청한 음악 생성 기능 확인") }
        if SearchPattern.has(query, "(프로야구|KBO|야구).{0,20}(순위|랭킹)|(순위|랭킹).{0,20}(프로야구|KBO|야구)") {
            let teams = ["KIA", "삼성", "LG", "두산", "KT", "SSG", "롯데", "한화", "키움", "NC"]
            if !teams.allSatisfy({ SearchPattern.has(evidence, "(?<![a-z])" + $0 + "(?![a-z])") }) || !SearchPattern.has(evidence, #"승률|게임차|승\s*패|승리|패배|PCT|standings"#) { gaps.append("KBO 전체 팀 순위표 확인; 경기 일정이나 한 팀 소식으로 대체 금지") }
        }
        let football = PublicSearchLeaguePolicy.footballRanking(query)
        if football { gaps += footballGaps(query, evidence, now, calendar) }
        if SearchPattern.has(evidence, "상충|서로 다|확인하지 못|확인할 수 없|불확실") { gaps.append("상충 또는 불확실한 근거") }
        var seen = Set<String>()
        gaps = gaps.filter { seen.insert($0).inserted }
        let prefixes = ["축구 리그·대회 확인", "요청한 축구 리그 순위", "축구 전체 팀 순위표", "요청한 축구 시즌 확인", "축구 순위의 요청 날짜·기준 시점"]
        return .init(missing: gaps, blocksFootballAnswer: football && gaps.contains(where: { gap in prefixes.contains(where: gap.hasPrefix) }))
    }

    public static let authorityWarning="공식 원문과 운영 주체 확인 필요; 제목·도메인 모양이나 검색 발췌만으로 공식 확인 불가"
    public static func requiresFreshObservation(_ query:String)->Bool {
        MainSearchPricingGoal.contract(query)?.fresh==true || SearchPattern.has(query,#"오늘|어제|내일|지금|현재|최신|최근|실시간|속보|날씨|예보|주가|환율|시세|순위|일정|뉴스|재고|영업|운영|가격|얼마|요금|규정|법률|법령|인증|\b(?:price|quote|current|latest|today|news)\b"#)
    }
    private static func hasMarketReferenceDate(_ evidence:String,now:Date)->Bool {
        let pattern = #"(?<![\p{L}\p{N}])(20[0-9]{2})[-./년]\s*([0-9]{1,2})[-./월]\s*([0-9]{1,2})(?:일)?(?![\p{L}\p{N}])"#
        return SearchPattern.matches(evidence,pattern).contains {raw in
            let parts=(1...3).compactMap {SearchPattern.first(raw,pattern,group:$0).flatMap(Int.init)}
            guard parts.count==3 else{return false};let date=String(format:"%04d-%02d-%02d",parts[0],parts[1],parts[2])
            return MainNewsDigestPolicy.publicationDay(date) != nil && date<=MainNewsDigestPolicy.dayString(now)
        }
    }

    private static func footballGaps(_ query: String, _ evidence: String, _ now: Date, _ calendar: Calendar) -> [String] {
        var gaps: [String] = []
        if let league = PublicSearchLeaguePolicy.footballLeague(query) {
            if !SearchPattern.has(evidence, league.pattern) { gaps.append("요청한 축구 리그 순위 확인 필요") }
            let positions = Set(SearchPattern.matches(evidence, #"(?m)^\s*(?:\|\s*)?([0-9]{1,2})(?:\s*\||[.)]\s+|\s+(?=[\p{L}]))"#, group: 1).compactMap(Int.init))
            if !SearchPattern.has(evidence, "순위|standings|league table") || !SearchPattern.has(evidence, #"승점|points|\bPTS\b"#) || !(1...league.teams).allSatisfy(positions.contains) { gaps.append("축구 전체 팀 순위표·승점 확인 필요; 경기 일정이나 단일 팀 기사로 대체 금지") }
        } else { gaps.append("축구 리그·대회 확인 필요") }
        // A full civil date must not be mistaken for a YYYY/YY season prefix.
        let explicit = SearchPattern.first(query, #"(?<![0-9])20[0-9]{2}[-./][0-9]{1,2}[-./][0-9]{1,2}(?![0-9])"#)
        let seasonPattern = #"(?<![0-9])(20[0-9]{2})\s*[-/–]\s*(20[0-9]{2}|[0-9]{2})(?![0-9]|\s*[-./]\s*[0-9])"#
        if explicit == nil, let first = SearchPattern.first(query, seasonPattern, group: 1), let second = SearchPattern.first(query, seasonPattern, group: 2) {
            if !SearchPattern.has(evidence, first + #"\s*[-/–]\s*(?:20)?"# + second.suffix(2)) { gaps.append("요청한 축구 시즌 확인 필요") }
        } else {
            var civil = calendar
            // Gregorian document dates regardless of the user's display calendar.
            civil = Calendar(identifier: .gregorian); civil.timeZone = calendar.timeZone
            let day: Date
            if let explicit {
                let parts = SearchPattern.replace(explicit, "[./]", "-").split(separator: "-").compactMap { Int($0) }
                guard parts.count == 3, let candidate = civil.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                      civil.component(.year, from: candidate) == parts[0], civil.component(.month, from: candidate) == parts[1], civil.component(.day, from: candidate) == parts[2] else {
                    gaps.append("축구 순위의 요청 날짜·기준 시점 확인 필요; 유효한 날짜를 확인하지 못함"); return gaps
                }
                day = candidate
            } else { day = civil.date(byAdding: .day, value: query.contains("어제") ? -1 : 0, to: now) ?? now }
            let y = civil.component(.year, from: day), m = civil.component(.month, from: day), d = civil.component(.day, from: day)
            let datePattern = "(?:\(y)[-./]0?\(m)[-./]0?\(d)|\(y)년\\s*\(m)월\\s*\(d)일)(?![0-9])"
            if !SearchPattern.has(evidence, "(?:기준|as of|standings|table).{0,30}" + datePattern + "|" + datePattern + ".{0,30}(?:기준|순위|standings|table)") { gaps.append("축구 순위의 요청 날짜·기준 시점 확인 필요; 기사 게시일만으로 현재 순위를 단정하지 않음") }
        }
        return gaps
    }

    private static func bounded(_ text: String, _ limit: Int) -> String {
        var output = "", count = 0
        for scalar in text.unicodeScalars {
            let size = scalar.value > 0xFFFF ? 2 : 1
            if count + size > limit { break }; output.unicodeScalars.append(scalar); count += size
        }
        return output
    }
}
