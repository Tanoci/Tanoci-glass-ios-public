import Foundation

/// Query selectors, not retrieved evidence, a quote feed or publisher permission.
public enum MainMarketSourceDirectory {
    public struct NewsSource:Sendable {public let name:String,domain:String,section:String}
    public static let news:[NewsSource]=[
        .init(name:"한국경제",domain:"hankyung.com",section:"https://www.hankyung.com/koreamarket/1113"),
        .init(name:"매일경제",domain:"mk.co.kr",section:"https://www.mk.co.kr/news/stock/"),
        .init(name:"이데일리",domain:"edaily.co.kr",section:"https://www.edaily.co.kr/article/stock"),
        .init(name:"서울경제",domain:"sedaily.com",section:"https://www.sedaily.com/NewsList/GA"),
        .init(name:"파이낸셜뉴스",domain:"fnnews.com",section:"https://www.fnnews.com/section/002001000")]
    public static func domains(_ query:String,previous:[String]=[])->[String] {
        guard PerplexityQueryPolicy.publicQuery(query) != nil else{return []}
        let previous=Array(MainSearchGoalPlan.unique(previous.filter(PerplexityQueryPolicy.publicDomain)).prefix(5))
        guard MainMarketSearchPolicy.requiresLookup(query) else{return previous}
        if MainSearchGoalPlan.priceRequested(query) {return SearchPattern.has(query,#"그\s*(?:출처|기사|사이트)|같은\s*출처|출처에서"#) ? previous : []}
        // Include the same English index aliases accepted by the market router;
        // an English foreign index must not be narrowed to Korean newspapers.
        if SearchPattern.has(query,#"미국|뉴욕|나스닥|다우|S&P|미장|일본|니케이|닛케이|중국|상하이|홍콩|항셍|유럽|영국|독일|프랑스|해외|글로벌|세계|아시아|\b(?:NASDAQ|DOW(?:\s+JONES)?|US\s+stock|NIKKEI|HANG\s+SENG|Japan|China|Hong\s+Kong|Europe|UK|Germany|France|global|world)\b"#) {return previous}
        let preferred=news.map(\.domain)
        let known=MainSearchGoalPlan.unique(previous.map {domain in let lower=domain.lowercased();return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower}.filter {preferred.contains($0)})
        return Array(MainSearchGoalPlan.unique(known+preferred).prefix(5))
    }
    private static func host(_ url:String)->String? {
        guard let value=PublicSearchText.publicURL(url),let host=URL(string:value)?.host?.lowercased() else{return nil}
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    public static func priority(_ url:String)->Int {guard let host=host(url) else{return news.count};return news.firstIndex {$0.domain==host} ?? news.count}
    public static func providerExcerptOnly(_ url:String)->Bool {
        guard let host=host(url) else{return false}
        return (news.map(\.domain)+["yna.co.kr","newsis.com","biz.chosun.com","markettimes.co.kr","twig24.com"]).contains {host==$0 || host.hasSuffix("."+$0)}
    }
    public static var metadata:[String:Any] {
        ["metadata_not_evidence":true,"candidate_count":news.count,"preferred_news_domains":news.map(\.domain),"retrieval_method":"existing_search_api_excerpts","selection_scope":"domestic_market_priority","direct_crawl_enabled":false,"publisher_ai_permission_verified":false,"realtime_quote_connected":false,"quote_contract_required":true]
    }
    public static let answerGuidance="먼저 실제 확보한 검색 자료의 기준 날짜와 핵심 시황·변동 요인을 간결히 정리해 답하세요. 뉴스 발췌는 보도 내용의 근거이지 실시간 시세가 아닙니다. 현재가를 확인하지 못했더라도 확인된 최신 뉴스는 구분해서 설명하세요. 자료가 없으면 그 범위를 솔직히 말하고, 검증되지 않은 시황이나 수치를 만들지 마세요. 출처 디렉터리는 조회 후보일 뿐 검색 성공·AI 활용 허가·사실 확인을 뜻하지 않으며 후보 링크를 근거로 인용하지 마세요. 공급자가 허용한 검색 발췌를 짧게 요약하고 실제 출처를 표시하세요. 기사를 전재하거나 별도 허가 없이 본문을 직접 수집하지 마세요. 답변 뒤 필요하면 관심 시장이나 종목 한 가지만 물어보되 보유·투자 사실을 추정하거나 링크만 안내하며 답변을 끝내지 마세요."
}

public enum MainSearchMarketCapability {
    public static func annotate(query:String,result original:[String:Any])->[String:Any] {
        guard MainMarketSearchPolicy.requiresLookup(query) else{return original}
        var result=original
        result["realtime_quote_available"]=false;result["quote_capability"]="not_connected";result["coverage"]="search_reference_only"
        result["fact_verified"]=false;result["semantic_verification"]=false;result["reported_price_scope"]="source_attributed_as_of_only";result["reported_price_as_of_required"]=true
        result["market_source_directory"]=MainMarketSourceDirectory.metadata
        var guide=result["guidance"] as? String ?? ""
        for text in [guidance,referenceGuidance,MainMarketSourceDirectory.answerGuidance] where !guide.contains(text) {guide += " "+text}
        result["guidance"]=guide;return result
    }
    private static let guidance="주식 시황·증시 동향·종목 주가·현재가 질문은 public_search로 최신 근거를 확인하세요. 주식의 뜻·개념·원리·매수 방법 같은 일반 설명은 시황 뉴스 조회로 대체하지 마세요. market_news 결과는 날짜가 확인된 검색 문서의 제목·발췌이지 실시간 거래소 시세가 아닙니다. realtime_quote_available=false이면 현재 가격·실시간 지수·등락률을 단정하거나 기사 속 숫자를 지금 값으로 읽지 마세요. 같은 종목의 가격은 출처와 시세 기준일을 밝혀 보도값으로만 답하세요. 본문 검증·투자 권유·매수 사실 확인을 했다고 말하지 마세요. 보유 종목·재산을 추정하거나 매수·매도와 수익을 보장하지 말고 보도 사실과 의견을 구분하세요. 같은 질문을 다시 받아도 정중하게 다시 조회하고 사용자에게 책임을 돌리지 마세요."
    private static let referenceGuidance="실시간 연결이 없어도 실제 확보한 출처 발췌에 정확히 같은 종목의 가격·통화·시세 기준 날짜 또는 시각이 명시되어 있으면, 'YYYY-MM-DD 해당 시각 기준 출처가 보도한 가격'으로 한정해 먼저 답할 수 있습니다. 그 숫자는 검색 출처의 보도 내용이지 현재가 확인이나 시세 재배포 권한의 증거가 아닙니다. 문서 게시일·조회 시각과 시세 기준 날짜·시각을 구분하세요. 미래 날짜·시세 기준 미확인·유사한 다른 회사·다른 시장·단위의 숫자는 요청한 가격으로 사용하지 말고 미확인 범위를 설명하세요. 가격 근거가 없더라도 확보한 관련 뉴스는 출처·게시일을 나눠 답하세요."
}
