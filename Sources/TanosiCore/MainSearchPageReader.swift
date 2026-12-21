import Foundation

public struct MainSearchPageReader:Sendable {
    public typealias Fetch=@Sendable(PublicSourcePageRequest) async throws->String?
    private let fetch:Fetch
    public init(fetch:@escaping Fetch){self.fetch=fetch}
    public func enrich(query:String,raw:String,forceRead:Bool=false) async throws->String {
        try Task.checkCancellation()
        guard PublicSearchQueryPolicy.allowed(query),var result=SearchJSON.parse(raw),SearchJSON.boolean(result["ok"])==true,
              forceRead || !MainSearchEvidence.missingForRepair(query:query,result:result).isEmpty else{return raw}
        let sources=Array(MainSearchEvidence.sources(result).filter {(try? PublicSourcePageRequest($0.url)) != nil}.prefix(2))
        let fetched=try await withThrowingTaskGroup(of:(Int,String?).self) {group in
            for (index,source) in sources.enumerated() {group.addTask {
                do {
                    let request=try PublicSourcePageRequest(source.url)
                    let raw=try await searchBounded(3000) {try await fetch(request)}
                    guard let body=raw ?? nil,body.utf16.count<=PublicSourcePageRequest.maximumBodyBytes else{return(index,nil)}
                    let text=Self.excerpt(body,query:query);return(index,text.utf16.count>=80 ? text : nil)
                } catch is CancellationError {throw CancellationError()}catch{return(index,nil)}
            }}
            var collected:[(Int,String)]=[]
            for try await (index,text) in group {if let text {collected.append((index,text))}}
            return collected.sorted {$0.0<$1.0}
        }
        try Task.checkCancellation()
        result["page_read_count"]=fetched.count;result["page_attempt_count"]=sources.count
        if !fetched.isEmpty {
            result["evidence"]=SearchJSON.prefix(result["evidence"] as? String ?? "",7000)+"\n"+fetched.map {index,text in
                "[원문 일부: \(sources[index].title) | \(sources[index].url); 사실 검증 완료를 뜻하지 않음]\n"+text
            }.joined(separator:"\n")
        }
        return SearchJSON.encode(result) ?? raw
    }
    public static func excerpt(_ raw:String,query:String)->String {
        let stripped=SearchPattern.replace(SearchPattern.replace(SearchJSON.prefix(raw,PublicSourcePageRequest.maximumBodyBytes),#"(?is)<(script|style|noscript|nav|footer|header)\b[^>]*>.*?</\1\s*>"#," "),#"(?s)<!--.*?-->"#," ")
        let text=PublicSearchText.clean(stripped,limit:PublicSourcePageRequest.maximumBodyBytes),terms=PublicSearchCoverageReview.anchors(query)
        let offsets=Array(Set(terms.compactMap {term in text.range(of:term,options:.caseInsensitive).map {NSRange($0,in:text).location}})).sorted().prefix(3)
        if !terms.isEmpty && offsets.isEmpty {return ""}
        var starts:[Int]=[]
        for offset in offsets.isEmpty ? [0] : Array(offsets) {let start=max(0,offset-180);if !starts.contains(where:{abs($0-start)<600}) {starts.append(start)}}
        let excerpts=starts.compactMap {start->String? in
            var end=min(text.utf16.count,start+1000),start=start
            while start<end && Range(NSRange(location:start,length:0),in:text)==nil {start+=1}
            while end>start && Range(NSRange(location:end,length:0),in:text)==nil {end-=1}
            guard let range=Range(NSRange(location:start,length:end-start),in:text) else{return nil};return String(text[range])
        }
        return SearchJSON.prefix(excerpts.joined(separator:" … "),2600)
    }
}
