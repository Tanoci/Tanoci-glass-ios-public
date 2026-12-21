import Foundation

/// Android's narrow prepared-source supplement. A cache match is neither a
/// live search nor verification of the requested fact. Primary search remains.
public enum HermesPreparedEvidence {
    public static func evidence(_ query: String, sources: [HermesPreparedSource], nowMS: Int64) -> String? {
        guard PublicSearchQueryPolicy.allowed(query), query.utf16.count <= 300 else { return nil }
        let q = query.lowercased()
        guard !SearchPattern.has(q,"최신|실시간|오늘|현재|가격|시세|판매|경매|latest|current|today|price|auction") else { return nil }
        var matches: [HermesPreparedSource] = [], seen = Set<String>()
        for source in sources {
            guard HermesProtocol.validateSource(source,nowMS:nowMS), let reviewed = ReviewedPublicSources.source(source.url) else { continue }
            let match: Bool
            if reviewed.id.hasPrefix("node22-") { match = matchesNode(q,url:source.url) }
            else if reviewed.region == "KR", reviewed.sector == "news" { match = matchesAnnouncement(q,source:reviewed) }
            else if source.url == "https://collectionapi.metmuseum.org/public/collection/v1/objects/45734" {
                match = source.sector == "arts" && source.license == "CC0-1.0" && source.title.lowercased().contains("quail") && source.title.lowercased().contains("millet")
                    && (SearchPattern.has(q,#"\bquail\s+and\s+millet\b"#) || SearchPattern.has(q,#"kiyohara\s+yukinobu|키요하라\s*유키노부"#) && SearchPattern.has(q,"quail|메추라기") && SearchPattern.has(q,"millet|기장"))
                    && !SearchPattern.has(q,"호쿠사이|hokusai|great wave|가나가와")
            } else { match = false }
            if match, seen.insert(source.url).inserted { matches.append(source); if matches.count == 3 { break } }
        }
        guard !matches.isEmpty else { return nil }
        let citations: [[String:Any]] = matches.map { source in
            var row: [String:Any] = ["title":source.title,"url":source.url,"checked_at":source.checkedAt,"expires_at_ms":source.expiresAtMS,
                "license":source.license,"terms_url":source.termsURL,"attribution":source.attribution]
            if let notice = source.licenseNotice { row["license_notice"] = notice }
            if let published = ReviewedPublicSources.source(source.url)?.publishedAt { row["published_at"] = published }; return row
        }
        let text = matches.map { source in
            let published = ReviewedPublicSources.source(source.url)?.publishedAt.map { "; 발표일: \($0); 현재 상황이나 오늘 뉴스 아님" } ?? ""
            return "\(source.title)\n[수집본 확인 시각: \(source.checkedAt)\(published)]\n\(source.text)"
        }.joined(separator:"\n\n")
        return SearchJSON.encode(["ok":true,"provider":"tanoci_corpus",
            "evidence":"[사전 준비한 제한된 공개 수집본; 원문 실시간 재조회·정확성 검증 아님; 질문 조건과 다르면 사용 금지]\n"+text,
            "sources":citations,"source_count":citations.count,"cache_hit":true,"search_executed":false,
            "corpus_coverage":"limited","fallback_recommended":true,"semantic_verification":false])
    }
    private static func matchesNode(_ query: String, url: String) -> Bool {
        guard SearchPattern.has(query,#"node(?:\.js|js)?|노드"#) else { return false }
        let pattern = #"(?:node(?:\.js|js)?|노드|\bv|\bversion|버전)\s*v?(\d+(?:\.\d+){0,2})|(\d+(?:\.\d+){0,2})\s*(?:버전|version\b)"#
        let versions = SearchPattern.matches(query,pattern,group:1)+SearchPattern.matches(query,pattern,group:2)
        guard versions.allSatisfy({ $0 == "22.20.0" }) else { return false }
        let page = String(url.split(separator:"/").last ?? "").replacingOccurrences(of:".html",with:"")
        let aliases = ["buffer":"버퍼","fs":#"파일\s*시스템"#,"worker_threads":#"워커\s*스레드"#,"stream":"스트림","test":#"테스트\s*러너"#]
        return SearchPattern.has(query,"(?<![a-z0-9_])"+NSRegularExpression.escapedPattern(for:page)+"(?![a-z0-9_])") || aliases[page].map { SearchPattern.has(query,$0) } == true
    }
    private static func matchesAnnouncement(_ query: String, source: ReviewedPublicSource) -> Bool {
        guard let published = source.publishedAt,
              SearchPattern.matches(query,#"20\d{2}-\d{2}-\d{2}"#).allSatisfy({ $0 == published }),
              SearchPattern.matches(query,#"(?<![0-9])20\d{2}(?:년)?(?![0-9])"#).allSatisfy({ $0.prefix(4) == published.prefix(4) }) else { return false }
        let terms: Set<String> = source.topicTerms.isEmpty && source.id == "kr-mois-129413" ? ["추석","물가"] : source.topicTerms
        guard terms.count >= 2, terms.filter({query.contains($0.lowercased())}).count >= 2,
              ["행정안전부","행안부",published,"보도자료"].contains(where:query.contains) else { return false }
        var scope = terms.union(["행정안전부","행안부","보도자료","발표일","발표","등록일","자료","뉴스","내용","요약해줘","요약해주세요","요약","알려주세요","알려줘","설명해주세요","설명해줘","설명","정리해줘","정리","해주세요","해줘","주세요","대해","관련","무엇","어떤","좀"])
        if source.id == "kr-mois-129413" { scope.formUnion(["추석","명절","물가안정관리","물가","안정","관리","총력"]) }
        var remaining = SearchPattern.replace(query,#"20\d{2}-\d{2}-\d{2}|(?<![0-9])20\d{2}년?(?![0-9])"#," ")
        for term in scope.sorted(by:{ $0.utf16.count > $1.utf16.count }) { remaining = remaining.replacingOccurrences(of:term.lowercased(),with:" ") }
        remaining = SearchPattern.replace(remaining,#"(?:^|\s)(?:은|는|을|를|이|가|에|의|에서|대한)(?=\s|$)"#," ")
        return remaining.allSatisfy { $0.isWhitespace || ".,?!:;'\"()[]-·".contains($0) }
    }
}
