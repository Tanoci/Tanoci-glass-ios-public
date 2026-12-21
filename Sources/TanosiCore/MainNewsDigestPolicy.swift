import Foundation

/// Candidate/date coverage, never verification of distinct events or importance.
public enum MainNewsDigestPolicy {
    public struct Plan:Equatable,Sendable {public let count:Int;public let targetDate:String?;public let invalidExplicitDate:Bool}
    static var korea:Calendar {var c=Calendar(identifier:.gregorian);c.timeZone=TimeZone(identifier:"Asia/Seoul")!;return c}
    static func dayString(_ date:Date)->String {let p=korea.dateComponents([.year,.month,.day],from:date);return String(format:"%04d-%02d-%02d",p.year!,p.month!,p.day!)}
    private static let explicit = #"(?<![0-9])(20[0-9]{2})[-./년]\s*([0-9]{1,2})[-./월]\s*([0-9]{1,2})(?:일)?(?![0-9])"#
    public static func plan(_ query:String,now:Date = Date())->Plan? {
        guard now.timeIntervalSince1970.isFinite,SearchPattern.has(query,"뉴스|소식|news|headlines") else{return nil}
        let pattern = #"(?<![0-9])([0-9]{1,2})\s*(?:대\s*(?=뉴스)|개|가지|건|news|headlines)|(?:top|주요)\s*([0-9]{1,2})(?![0-9])"#
        let regex=try! NSRegularExpression(pattern:pattern,options:.caseInsensitive)
        let match=regex.firstMatch(in:query,range:NSRange(query.startIndex...,in:query))
        let number=match.flatMap { m in (1..<m.numberOfRanges).compactMap { Range(m.range(at:$0),in:query).flatMap {Int(query[$0])} }.first } ?? (SearchPattern.has(query,#"열\s*(?:가지|개|대)"#) ? 10 : 0)
        guard (2...10).contains(number) else{return nil}
        if let raw=SearchPattern.first(query,explicit) {
            let parts=(1...3).compactMap {SearchPattern.first(raw,explicit,group:$0).flatMap(Int.init)}
            let d=parts.count==3 ? validDate(parts[0],parts[1],parts[2]) : nil
            return .init(count:number,targetDate:d.map(dayString),invalidExplicitDate:d==nil)
        }
        let offset:Int?
        if SearchPattern.has(query,"그제|그저께") {offset = -2}
        else if SearchPattern.has(query,#"어제|\byesterday\b"#) {offset = -1}
        else if SearchPattern.has(query,#"오늘|\btoday(?:'s)?\b"#) {offset = 0}
        else {offset=nil}
        return .init(count:number,targetDate:offset.flatMap {korea.date(byAdding:.day,value:$0,to:now)}.map(dayString),invalidExplicitDate:false)
    }
    private static func validDate(_ y:Int,_ m:Int,_ d:Int)->Date? {
        let c=korea;guard let value=c.date(from:DateComponents(year:y,month:m,day:d)),c.component(.year,from:value)==y,c.component(.month,from:value)==m,c.component(.day,from:value)==d else{return nil};return value
    }
    static func publicationDay(_ raw:String?)->String? {
        guard let raw else{return nil}
        if SearchPattern.full(raw,#"[0-9]{4}-[0-9]{2}-[0-9]{2}"#) {
            let parts=raw.split(separator:"-").compactMap {Int($0)}
            return parts.count==3 ? validDate(parts[0],parts[1],parts[2]).map(dayString) : nil
        }
        let f=ISO8601DateFormatter()
        if let d=f.date(from:raw) {return dayString(d)}
        f.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        return f.date(from:raw).map(dayString)
    }
    public static let candidateGap="뉴스 목록의 요청 개수·게시 날짜에 맞는 출처 후보 부족"
    public static let selectionCheck="뉴스 목록의 서로 다른 사건·중요도·분야 균형 확인 필요; 링크 수는 주요 사건 수가 아님"
    public static func repairChecks(query:String,result:[String:Any],now:Date = Date())->[String] {
        guard let p=plan(query,now:now),!p.invalidExplicitDate else{return []}
        let eligible=MainSearchEvidence.sources(result).filter {p.targetDate==nil || publicationDay($0.publishedAt)==p.targetDate}
        return eligible.count<p.count ? [candidateGap] : []
    }
    public static func checks(query:String,result:[String:Any],now:Date = Date())->[String] {
        guard let p=plan(query,now:now) else{return []}
        if p.invalidExplicitDate {return ["뉴스 요청 날짜 오류: 날짜를 확인해야 하며 오늘로 임의 대체하지 않음",selectionCheck]}
        return repairChecks(query:query,result:result,now:now)+[selectionCheck]
    }
    public static func annotate(query:String,result:[String:Any],now:Date = Date())->[String:Any] {
        guard let p=plan(query,now:now) else{return result};var r=result
        let sources=MainSearchEvidence.sources(result),known=sources.compactMap {publicationDay($0.publishedAt)}
        r["news_digest"]=["requested_count":p.count,"target_date":p.targetDate as Any? ?? NSNull(),"time_zone":"Asia/Seoul","invalid_explicit_date":p.invalidExplicitDate,
            "candidate_source_count":sources.count,"dated_source_count":known.count,"in_range_source_count":p.targetDate.map {day in known.filter {$0==day}.count} as Any? ?? NSNull(),
            "publication_date_unknown_count":sources.count-known.count,"distinct_events_verified":false,"importance_verified":false,"scope":"candidate_metadata_not_answer_verification"]
        let old=r["guidance"] as? String ?? "";if !old.contains(guidance) {r["guidance"]=old+" "+guidance}
        if p.invalidExplicitDate {r["news_date_clarification_required"]=true};return r
    }
    public static let guidance="주요 뉴스 목록은 같은 사건의 중복 보도를 묶고 요청한 날짜·지역·분야가 맞는 서로 다른 사건만 고르세요. sources의 게시일은 사건 발생일·시세 기준시각과 다르고 조회 시각은 오늘 기사라는 증거가 아닙니다. 한국시간 오늘과 지난 24시간을 구분하며 날짜 없는 기사·다른 날짜 자료로 개수를 채우지 마세요. 각 사건은 핵심 사실·중요한 이유를 확인된 범위에서 짧게 설명하고 화면에는 실제 출처 링크를 연결하세요. 요청 개수보다 근거가 적으면 확인한 개수와 부족한 점을 말하고 순위나 사건을 만들지 마세요. 후속 질문에는 선택한 사건과 실제 출처를 이어 확인하세요. 중요도는 선정 관점이며 객관적 공식 순위로 단정하지 마세요."
}
