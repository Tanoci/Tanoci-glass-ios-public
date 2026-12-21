import Foundation

/// Ten-minute session memory of public source references, never a fresh-search receipt.
public struct MainSearchSourceContext:Sendable {
    private struct Entry:Sendable {let identity:Set<String>,topic:String?,timeScope:Set<String>,sources:[MainSearchSource],at:Int64}
    private var entry:Entry?
    private let now:@Sendable()->Int64
    public init(now:@escaping @Sendable()->Int64={Int64(Date().timeIntervalSince1970*1000)}) {self.now=now}
    public mutating func clear(){entry=nil}
    private static let timeScopePattern=#"(?<![0-9])20[0-9]{2}(?:\s*[-./년]\s*[0-9]{1,2}(?:\s*[-./월]\s*[0-9]{1,2}\s*일?)?)?|오늘|어제|내일|지금|현재|최신|최근|실시간|속보"#
    private static let freshness=#"오늘|어제|내일|지금|현재|최신|최근|실시간|속보|날씨|기온|예보|주가|환율|시세|가격|요금|얼마|순위|성적|승점|경기\s*결과|일정|뉴스|재고|영업\s*(?:중|여부|시간)|운영\s*(?:중|여부)|법률|법령|규정|인증|\b(?:pricing|prices?|costs?|how\s+much)\b"#
    private static func identity(_ query:String)->Set<String> {
        let stripped=SearchPattern.replace(SearchPattern.replace(query,timeScopePattern," "),"낚시터|낚시|맛집|식당|카페|어종|조황|미끼|채비|입장료|입장|요금|가격|준비물|규정|법률|법령|인증|영업시간|영업|물때|날씨|뉴스|순위|성적|승점|지수|주가|시황|일정|추천|비교|도보|자동차|민물|바다"," ")
        let excluded=Set("근처 주변 인근 여기 이곳 거기 그곳 서울 부산 인천 대구 대전 광주 울산 세종 제주 경기 강원 충북 충남 전북 전남 경북 경남 강화 한국 국내 미국 어때 알려 찾아".split(separator:" ").map(String.init))
        return Set(PublicSearchCoverageReview.anchors(stripped).map {SearchPattern.replace($0,"[은는이가의]$","")}.filter {$0.utf16.count>=2 && !excluded.contains($0)})
    }
    private static func timeScope(_ query:String)->Set<String> {Set(SearchPattern.matches(query.lowercased(),timeScopePattern).map {SearchPattern.replace($0,#"\s+"#,"")})}
    private mutating func matching(_ query:String)->(Entry,Int64)? {
        guard let previous=entry else{return nil}
        let age=now().subtractingReportingOverflow(previous.at)
        guard !age.overflow,(0...600_000).contains(age.partialValue),PerplexityQueryPolicy.publicQuery(query) != nil else{clear();return nil}
        let topic=MainSearchWorkflow.plan(query)?.topic
        guard Self.identity(query)==previous.identity,Self.timeScope(query)==previous.timeScope,topic==nil || previous.topic==nil || topic==previous.topic else{return nil}
        return(previous,age.partialValue)
    }
    public mutating func staticFollowupAllowed(_ query:String)->Bool {matching(query) != nil && !SearchPattern.has(query,Self.freshness)}
    public mutating func ageMS(_ query:String)->Int64? {matching(query)?.1}
    public mutating func sources(_ query:String)->[MainSearchSource] {matching(query)?.0.sources ?? []}
    public mutating func domains(_ query:String)->[String] {Array(MainSearchGoalPlan.unique(sources(query).compactMap {URL(string:$0.url)?.host}.filter(PerplexityQueryPolicy.publicDomain)).prefix(5))}
    public mutating func remember(query:String,result:[String:Any]) {
        guard PerplexityQueryPolicy.publicQuery(query) != nil else{clear();return}
        if SearchJSON.boolean(result["historical_context_only"])==true || SearchJSON.boolean(result["source_context_used"])==true {if matching(query)==nil {clear()};return}
        guard SearchJSON.boolean(result["ok"])==true else{clear();return}
        let sources=Array(MainSearchEvidence.sources(result).filter {Self.readableReference($0.url)}.prefix(5)),identity=Self.identity(query),timestamp=now()
        guard !sources.isEmpty,!identity.isEmpty,timestamp>=0 else{clear();return}
        entry = .init(identity:identity,topic:MainSearchWorkflow.plan(query)?.topic,timeScope:Self.timeScope(query),sources:sources,at:timestamp)
    }
    /// A URL is only a reference here. A transport must still pin a public DNS
    /// resolution, refuse redirects and bound response bytes before reading it.
    public static func readableReference(_ url:String)->Bool {
        PublicSearchText.publicURL(url) != nil && (URLComponents(string:url)?.port==nil || URLComponents(string:url)?.port==443)
    }
}
