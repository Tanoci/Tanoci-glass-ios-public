import Foundation

/// Optional external public lookup. Passing this filter is not user consent.
public enum PerplexityQueryPolicy {
    public static func publicQuery(_ query:String)->String? {
        let q=query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard PublicSearchQueryPolicy.allowed(q), !SearchPattern.has(q,#"(?:^|\s)(?:내|제|우리|저희|나는|난|저는|제가|내가)(?:\s|가|의)|\b(?:I|we|my|our)\s|보유|매수했|투자했|샀(?:어|던|는데|다|습니다)|(?:갖고|가지고)\s*있|계좌|잔고|투자금|비공개|private|\b(?:latitude|longitude|gps|lat|lon)\b|(?<![0-9])-?[0-9]{1,3}\.[0-9]{4,}"#) else {return nil}
        return q
    }
    public static func publicDomain(_ domain:String)->Bool {
        domain.utf16.count<=253 && SearchPattern.full(domain,#"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}"#)
        && ![".local",".internal",".localhost"].contains(where:domain.lowercased().hasSuffix)
    }
    public static func unscopedNearby(_ query:String)->Bool {
        SearchPattern.has(query,#"근처|주변|인근|여기|이곳|이\s*근방"#) && !SearchPattern.has(query,#"서울|부산|인천|대구|대전|광주|울산|세종|제주|경기|강원|충청|충북|충남|전북|전남|경북|경남|강화|[가-힣]{2,8}(?:역|시청|공항|군|구|동|읍|면)(?:\s|근처|주변|에서|의)"#)
    }
    public static func marketLookupQuery(_ query:String,now:Date = Date())->String {
        guard MainMarketSearchPolicy.requiresLookup(query),publicQuery(query) != nil,
              !SearchPattern.has(query,#"20[0-9]{2}|[0-9]{1,2}\s*(?:월|일|[-/.])|어제|그제|그저께|지난|작년|재작년|올해|이번|내일|모레|다음|최근\s*[0-9]+|\b(?:yesterday|last|previous|tomorrow|next|since|between)\b"#) else {return query}
        let cal=MainNewsDigestPolicy.korea,parts=cal.dateComponents([.year,.month,.day],from:now)
        guard let y=parts.year,let m=parts.month,let d=parts.day else{return query}
        let qualified="\(query) (조회 기준: \(y)년 \(m)월 \(d)일, KST)"
        return qualified.utf16.count<=300 ? qualified : query
    }
}
