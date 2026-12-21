import Foundation

/// Local current-turn retrieval hints. Neither inferred user facts nor evidence.
public enum MainSearchGoalPlan {
    public struct Pricing:Equatable,Sendable {
        public let models:[String],provider:String?,fresh:Bool
        public var json:[String:Any] {["kind":"api_pricing","requested_models":models,"provider_hint":provider as Any? ?? NSNull(),"fresh_lookup_required":fresh,"required_fields":["model","input_rate","output_rate","currency","billing_unit","time_context"],"preferred_comparison_unit":"per_1000000_tokens","unit_conversion_requires_explicit_source_unit":true,"hypothesis_only":true,"semantic_verified":false,"authority_verified":false]}
    }
    public struct Plan:Equatable,Sendable {
        public let goal:String,profile:String,publicQueries:[String],requiredChecks:[String],requestedCount:Int?,dateScope:String?,pricing:Pricing?
        public var json:[String:Any] {["goal":goal,"profile":profile,"required_checks":requiredChecks,"hypothesis":["scope":"current_turn","method":"local_keyword_heuristic_not_ai_intent_inference","is_user_fact":false,"is_memory":false,"is_evidence":false,"persistence":"none"],"requested_count":requestedCount as Any? ?? NSNull(),"date_scope":dateScope as Any? ?? NSNull(),"verified":false,"realtime_quote_guaranteed":false,"goal_contract":pricing?.json as Any? ?? NSNull()]}
    }
    private static let fresh = #"오늘|어제|그제|지금|현재|최신|최근|실시간|속보|뉴스|소식|주가|환율|시세|가격|얼마|요금|재고|영업|운영|출시|법률|법령|규정|인증|비자|\b(?:today|yesterday|current|latest|recent|live|news|headlines|price|quote)\b"#
    private static let comparison = #"비교|차이|장단점|그리고|각각|둘\s*다|동시에|\b(?:vs|versus|compare|comparison)\b"#
    private static let explicitPrice = #"얼마|현재가|시세|가격|환율|요금|\b(?:how much|current\s+(?:stock\s+)?price|latest\s+(?:stock\s+)?price|quote)\b"#
    private static let marketNewsFacet = #"뉴스|소식|시황|장세|동향|보도|전망|예측|이유|원인|영향|하락|상승|급등|급락|올랐|내렸|움직|마감|흐름|\b(?:news|headlines|outlook|forecast|reason|why|analysis|trend)\b"#
    private static let privateContext = #"\bGPS\b|위도|경도|좌표|[-+]?[0-9]{1,3}\.[0-9]{3,}\s*[,/]\s*[-+]?[0-9]{1,3}\.[0-9]{3,}|(?:내|나의|제|우리|저희)\s*(?:딸|아들|가족|남편|아내|계좌|주소|집|포트폴리오|보유|주식|종목|자산|잔고|평단)|\b(?:my|our)\s+(?:holdings?|portfolio|shares?|stocks?|balance|account|address|location|family)\b|(?:보유|평단|매수\s*단가|계좌\s*잔고|투자\s*금액)|[0-9]+\s*(?:주|shares?).{0,20}(?:갖고|샀|샀어|hold|own)|(?:비공개|프라이빗|private).{0,20}(?:대화|기록|문서|파일|코드|내용|conversation|records?|documents?)"#
    public static let pricingModelPattern = #"(?<![a-z0-9])(?:gpt[- ]?[0-9][a-z0-9._-]*|o[1-9](?:[-.][a-z0-9]+)*|claude[- ][a-z0-9._-]+|gemini[- ][a-z0-9._-]+|qwen[- ][a-z0-9._-]+)(?![a-z0-9])"#
    public static func pricingContract(_ query:String)->Pricing? {
        guard SearchPattern.has(query,#"\bAPI\b|API(?=가격|요금|비용)|에이\s*피\s*아이|토큰|\btokens?\b"#),SearchPattern.has(query,#"가격|요금|비용|얼마|단가|\b(?:pricing|prices?|costs?|how\s+much)\b"#) else{return nil}
        let providers=[("openai",#"open\s*ai|chatgpt|\bgpt(?:[- ]|\b)|지\s*피\s*티|오픈\s*에이아이"#),("anthropic","anthropic|claude|클로드"),("google","gemini|제미나이"),("alibaba","qwen|알리바바")]
        return .init(models:Array(unique(SearchPattern.matches(query,pricingModelPattern).map {$0.lowercased().replacingOccurrences(of:" ",with:"-")}).prefix(4)),provider:providers.first {SearchPattern.has(query,$0.1)}?.0,fresh:!SearchPattern.has(query,#"20[0-9]{2}|지난|작년|예전|당시|\b(?:historical|previous|last\s+year)\b"#))
    }
    public static func priceRequested(_ query:String)->Bool {
        SearchPattern.has(query,explicitPrice) || !SearchPattern.has(query,marketNewsFacet) && SearchPattern.has(query,#"주가|지수|\b(?:(?:stock|share)\s+price|index)\b"#)
    }
    private static func publicCurrentQuery(_ raw:String)->String? {
        guard raw.utf16.count<=300,PublicSearchQueryPolicy.allowed(raw),!SearchPattern.has(raw,privateContext) else{return nil}
        let q=SearchPattern.replace(raw.trimmingCharacters(in:.whitespacesAndNewlines),#"\s+"#," ")
        return PublicSearchQueryPolicy.allowed(q) ? q : nil
    }
    private static func suffix(_ query:String,_ text:String)->String? {publicCurrentQuery(query+" "+text)}
    static func unique(_ values:[String])->[String] {var seen=Set<String>();return values.filter {seen.insert($0).inserted}}
    public static func plan(_ query:String,now:Date = Date())->Plan? {
        guard let q=publicCurrentQuery(query),!MainSearchPolicy.definitelyDirect(q) else{return nil}
        let digest=MainNewsDigestPolicy.plan(q,now:now);guard digest?.invalidExplicitDate != true else{return nil}
        let market=MainMarketSearchPolicy.requiresLookup(q),pricing=pricingContract(q),needsPrice=priceRequested(q)
        let sporty=SearchPattern.has(q,SearchPattern.sports) && (SearchPattern.has(q,#"순위|랭킹|성적|결과|스코어|몇\s*대\s*몇|우승|일정|득점|승패|이겼|\b(?:standings|table|score|results?|schedule|fixtures)\b"#) || SearchPattern.has(q,fresh))
        let compare=SearchPattern.has(q,comparison),isFresh=SearchPattern.has(q,fresh) || market || sporty
        var checks=["질문 대상과 출처의 직접 근거 확인"]
        if isFresh {checks.append("사실의 기준 날짜·시각 확인; 조회 시각과 구분")}
        if compare {checks.append("비교 대상별 근거와 동일 조건 확인")}
        if pricing != nil {checks += ["API 모델별 입력·출력 가격, 통화와 청구 토큰 수 확인","API 요금 조회 시점과 실제 적용 날짜 구분"]}
        if sporty {checks.append("요청한 리그·시즌·경기와 기록 기준 시점 확인")}
        if market {checks += needsPrice ? ["가격·통화·단위와 가격 기준 시각 확인","최근 보도와 가격 근거를 분리; 웹검색은 거래소 실시간 시세 보장 아님"] : ["최근 보도 사실과 전망 의견 구분; 웹검색은 거래소 실시간 시세 보장 아님"]}
        if let digest {checks += ["요청한 뉴스 \(digest.count)개에 맞는 출처 후보 확인",digest.targetDate.map {"게시 날짜 \($0) 확인; 날짜 없는 자료로 채우지 않음"} ?? "요청한 뉴스 기간 확인; 최신을 오늘로 임의 대체하지 않음","서로 다른 사건·중복 보도와 요청 분야 확인; 링크 수는 사건 수가 아님","주요 뉴스의 중요도는 선정 관점이며 검증된 공식 순위가 아님"]}
        let goal:String,profile:String,candidates:[String?]
        if pricing != nil {goal="api_pricing";profile="standard";candidates=[q,suffix(q,"모델별 입력 출력 가격 통화 100만 토큰 청구 단위"),suffix(q,"공식 API pricing 요금표 적용 날짜")]}
        else if let digest {
            goal="news_digest";profile="news_digest"
            let dated=digest.targetDate.flatMap {suffix(q,$0)} ?? q
            candidates=generalNewsRequest(q) ? [dated,suffix(dated,"정치 경제 주요 사건"),suffix(dated,"사회 스포츠 주요 사건")] : [dated,suffix(dated,"주요 사건 보도"),suffix(dated,"추가 기사 게시 날짜")]
        } else if market {
            goal="market_lookup";profile="standard"
            let period=SearchPattern.has(q,#"20[0-9]{2}|어제|그제|지난|작년|올해|이번|내일|모레|다음|\b(?:yesterday|last|previous|tomorrow|next|since|between)\b"#)
            candidates=needsPrice ? [q,suffix(q,period ? "요청 기간 가격 통화 기준 시각" : "최신 확인 가격 통화 기준 시각"),suffix(q,period ? "요청 기간 관련 뉴스 보도 날짜" : "최근 뉴스 보도 날짜")] : [q,suffix(q,"최근 뉴스 보도 날짜")]
        } else if sporty {
            goal="sports_lookup";profile="standard"
            let facet=SearchPattern.has(q,"순위|랭킹|standings|table") ? (SearchPattern.has(q,"야구|KBO|MLB|baseball") ? "전체 순위표 승패 승률 기준 날짜" : "전체 순위표 기록 기준 날짜") : SearchPattern.has(q,"일정|schedule|fixtures") ? "경기 일정 날짜 시간" : "경기 기록 날짜 결과"
            candidates=[q,suffix(q,facet)]
        } else if compare {goal="comparison";profile="standard";candidates=[q,suffix(q,"동일 조건 비교 근거")]}
        else if isFresh {goal="fresh_factual_lookup";profile="standard";candidates=[q,suffix(q,"근거 기준 날짜")]}
        else {goal="public_fact_lookup";profile=SearchPattern.has(q,#"일반\s*검색|표준\s*검색|\b(?:standard|normal)\s+search\b"#) ? "standard" : "fast";candidates=[q]}
        let queries=Array(unique(candidates.compactMap {$0}.compactMap(publicCurrentQuery)).prefix(3));guard !queries.isEmpty else{return nil}
        return .init(goal:goal,profile:profile,publicQueries:queries,requiredChecks:unique(checks),requestedCount:digest?.count,dateScope:digest?.targetDate,pricing:pricing)
    }
    public static func repairQuery(_ query:String,missingChecks:[String],now:Date = Date())->String? {
        guard let q=publicCurrentQuery(query),!MainSearchPolicy.definitelyDirect(q),MainNewsDigestPolicy.plan(q,now:now)?.invalidExplicitDate != true,
              !missingChecks.contains(where:{SearchPattern.has($0,#"(?<![0-9])(?:401|403|429|5[0-9]{2})(?![0-9])|authentication|authorization|permission.denied|privacy|quota|rate.limit|missing.api.key|timeout|network.error|server.error|운영 실패|인증 실패|권한 거부|권한 오류|개인정보|비공개|\bGPS\b|네트워크 오류|서버 오류|한도 초과"#)}) else{return nil}
        if pricingContract(q) != nil,missingChecks.contains(where:{pricingGaps.contains($0)}) {return suffix(q,"모델별 API 입력 출력 가격 통화 100만 토큰 청구 단위 공식 pricing 적용 날짜")}
        let hints=missingChecks.compactMap {check->String? in
            if check==MainNewsDigestPolicy.selectionCheck || check.hasPrefix("뉴스 요청 날짜 오류:") {return nil}
            if check==MainNewsDigestPolicy.candidateGap {return "추가 뉴스 기사 게시 날짜"}
            if check.contains("가격") || check.contains("시세") {return priceRequested(q) ? "가격 단위 기준 시각" : nil}
            if ["기준 날짜","기준 시점","기준 시각","게시 날짜"].contains(where:check.contains) {return "기준 날짜 시각"}
            if check.contains("전체 팀 순위표") || check.contains("전체 순위표") {return "전체 순위표 기록 기준 날짜"}
            if check.contains("질문 대상 확인") {return "동일 대상 근거"}
            if check.contains("공식") {return "공식 공개 원문"}
            if check.contains("원문 확인") {return "공개 원문"}
            if ["검색 근거 부족","출처 없음"].contains(check) {return "관련 공개 출처"};return nil
        }
        let selected=unique(hints).prefix(2);return selected.isEmpty ? nil : suffix(q,selected.joined(separator:" "))
    }
    static let pricingGaps:Set<String>=["API 요금의 모델 확인","API 입력 토큰 가격 확인","API 출력 토큰 가격 확인","API 요금 통화 확인","API 요금의 토큰 수·청구 단위 확인","API 요금 조회 시점·적용 날짜 확인","API 요금 원문 조회 필요"]
    private static func generalNewsRequest(_ q:String)->Bool {
        let withoutDates=SearchPattern.replace(q,#"20[0-9]{2}[-./년]\s*[0-9]{1,2}[-./월]\s*[0-9]{1,2}(?:일)?"#," ")
        let residue=SearchPattern.replace(withoutDates,#"그저께|그제|오늘|어제|최신|최근|지난해|올해|주요|뉴스|소식|열\s*(?:가지|개|대)|정리해\s*줘|알려\s*줘|보여\s*줘|검색해\s*줘|요약해\s*줘|대한민국|한국|국내|세계|국제|글로벌|미국|일본|중국|해외|today(?:'s)?|yesterday|latest|recent|top|news|headlines|korea|world|global|[0-9]{1,2}\s*(?:대|개|가지|건)?"#," ")
        return !SearchPattern.has(residue,#"[\p{L}\p{N}]"#)
    }
}
