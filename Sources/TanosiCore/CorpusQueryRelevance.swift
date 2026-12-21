import Foundation

/// Conservative Android subject/facet gate for the fixed reviewed corpus.
/// Unknown subjects fall through to ordinary search, not guessed corpus answers.
public enum CorpusQueryRelevance {
    private static func normalized(_ value: String) -> String { value.precomposedStringWithCompatibilityMapping.lowercased() }
    private static let current = #"최신|실시간|오늘|현재|지금|최근|뉴스|가격|시세|판매|경매|\b(?:latest|current|today|recent|news|price|auction)\b"#
    private static let instructions = "알려주세요 알려줘 설명해주세요 설명해줘 요약해주세요 요약해줘 검색해주세요 검색해줘 찾아주세요 찾아줘 비교해주세요 비교해줘 정리해주세요 정리해줘 어떻게 무엇인가요 무엇인지 뭔가요 어떤 왜 알려 설명 요약 검색 비교 정리 차이점 차이 사용법 방법 동작 문서 공식 내용 대해 관련 누구야 누구 뭐야 좀 해줘 주세요".split(separator: " ").map(String.init).sorted { $0.count > $1.count }
    private static let englishStops = Set("a an the what how why is are does do can in on to of for and or with from using use vs versus explain compare difference search find please tell me about official documentation docs summary summarize".split(separator: " ").map(String.init))
    private static let particles = #"(?:^|\s)(?:은|는|을|를|이|가|에|의|에서|대한|하고|와|과|도|로|으로|나요|하나요|하니|하는지)(?=\s|$)"#
    private static let aliases = ["buffer": "버퍼", "fs": #"파일\s*시스템"#, "worker_threads": #"워커\s*스레드"#, "stream": "스트림", "test": #"테스트\s*러너"#, "crypto": "암호화", "timers": "타이머", "path": "경로"]
    private static let facets: [(String, [String])] = [("메모리", ["memory", "arraybuffer"]), ("공유", ["share", "shared", "sharing"]), ("복사", ["copy", "copied", "copies"]), ("초기화", ["initializ", "zero-filled"]), ("할당", ["alloc", "allocation"]), ("성능", ["performance"]), ("인코딩", ["encoding"]), ("비동기", ["asynchronous", "async"]), ("동기", ["synchronous", "sync"]), ("파일", ["file"]), ("읽기", ["read"]), ("쓰기", ["write"]), ("옵션", ["option"]), ("명령", ["command", "--test"]), ("실행", ["run", "execute"]), ("테스트", ["test"])]

    public static func matches(query: String, url: String, title: String, text: String) -> Bool {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.utf16.count <= 600, let reviewed = ReviewedPublicSources.source(url) else { return false }
        let q = normalized(query), content = normalized(title + "\n" + text)
        if SearchPattern.has(q, current) { return false }
        if reviewed.id.hasPrefix("node22-") { return node(q, url, content) }
        if reviewed.id.hasPrefix("met-object-") { return art(q, url, title, text) }
        if reviewed.region == "KR" && reviewed.sector == "news" { return announcement(q, reviewed) }
        return false
    }
    private static func node(_ q: String, _ url: String, _ content: String) -> Bool {
        let name = String(url.split(separator: "/").last ?? "").replacingOccurrences(of: ".html", with: "")
        let page = "(?<![a-z0-9_])" + NSRegularExpression.escapedPattern(for: name) + "(?![a-z0-9_])", alias = aliases[name]
        guard SearchPattern.has(q, page) || alias.map({ SearchPattern.has(q, $0) }) == true else { return false }
        if SearchPattern.has(q, "깃허브|github|헤르메스|hermes|readme|repository|저장소|낚시|fishing|스포츠|sports|축구|야구|음악|music") { return false }
        let node = #"(?<![a-z0-9_])node(?:\.js|js)?(?![a-z0-9_])|노드"#
        let specific = #"(?<![a-z0-9_])(?:buffer|fs|assert|crypto|stream|process|util|path|os|dns|http|https|tls|net|sqlite)[.:][a-z0-9_$]+"#
        guard SearchPattern.has(q, node) || SearchPattern.has(q, specific) || ["buffer", "fs", "test"].contains(name) else { return false }
        let version = #"(?:node(?:\.js|js)?|노드|\bv|\bversion|버전)\s*v?(\d+(?:\.\d+){0,2})|(\d+(?:\.\d+){0,2})\s*(?:버전|version\b)"#
        let versions = SearchPattern.matches(q, version, group: 1) + SearchPattern.matches(q, version, group: 2)
        guard !versions.contains(where: { !$0.isEmpty && $0 != "22.20.0" }) else { return false }
        var remaining = SearchPattern.replace(SearchPattern.replace(SearchPattern.replace(q, #"\bv?22\.20\.0\b"#, " "), node, " "), page, " ")
        if let alias { remaining = SearchPattern.replace(remaining, alias, " ") }
        let apis = SearchPattern.matches(q, specific).filter { $0 != "node.js" }
        guard apis.allSatisfy({ containsTerm(content, $0) }) else { return false }
        for api in apis { remaining = remaining.replacingOccurrences(of: api, with: " ") }
        if q.contains("node:test") {
            guard name == "test", containsTerm(content, "node:test") else { return false }
            remaining = remaining.replacingOccurrences(of: "node:test", with: " ")
        }
        for (word, alternatives) in facets.sorted(by: { $0.0.count > $1.0.count }) where remaining.contains(word) {
            guard alternatives.contains(where: content.contains) else { return false }; remaining = remaining.replacingOccurrences(of: word, with: " ")
        }
        return residualSupported(remaining, content)
    }
    private static func art(_ q: String, _ url: String, _ title: String, _ text: String) -> Bool {
        let t = normalized(title), body = normalized(text), object = String(url.split(separator: "/").last ?? "")
        let artist = SearchPattern.first(body, #"artistdisplayname:\s*([^\n]+)"#, group: 1)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleTerms = SearchPattern.replace(t, #"[^\p{L}\p{N}]+"#, " ").split(separator: " ").map(String.init).filter { $0.utf16.count >= 3 && !englishStops.contains($0) && !["painting", "drawing", "portrait", "untitled", "unknown"].contains($0) }
        var remaining = q
        let wave = #"가나가와\s*(?:큰\s*)?파도|큰\s*파도"#, exactWave = SearchPattern.has(q, #"가나가와\s*(?:큰\s*)?파도|큰\s*파도"#) && t.contains("under the wave off kanagawa")
        if exactWave { remaining = SearchPattern.replace(remaining, wave, " ") }
        let exactObject = SearchPattern.has(q, "(?<![0-9])" + NSRegularExpression.escapedPattern(for: object) + "(?![0-9])")
        let exactTitle = !titleTerms.isEmpty && titleTerms.allSatisfy { containsTerm(q, $0) }
        var exactArtist = artist.utf16.count >= 6 && q.contains(artist)
        for (pattern, name) in [(#"반\s*고흐"#, "vincent van gogh"), ("모네", "claude monet"), ("호쿠사이", "katsushika hokusai"), (#"키요하라\s*유키노부"#, "kiyohara yukinobu")] where SearchPattern.has(q, pattern) && artist == name {
            exactArtist = true; remaining = SearchPattern.replace(remaining, pattern, " ")
        }
        guard exactObject || exactTitle || exactArtist || exactWave else { return false }
        remaining = remaining.replacingOccurrences(of: object, with: " ").replacingOccurrences(of: t, with: " ")
        if !artist.isEmpty { remaining = remaining.replacingOccurrences(of: artist, with: " ") }
        remaining = SearchPattern.replace(remaining, #"\bmet\b|메트로폴리탄|작품|그림|작가|화가|정보|메타데이터|\b(?:artwork|artist|metadata)\b"#, " ")
        return residualSupported(remaining, t + "\n" + body)
    }
    private static func announcement(_ q: String, _ source: ReviewedPublicSource) -> Bool {
        guard let date = source.publishedAt, source.topicTerms.count >= 2, source.topicTerms.allSatisfy({ q.contains($0.lowercased()) }),
              ["행정안전부", "행안부", "보도자료", date].contains(where: q.contains) else { return false }
        guard SearchPattern.matches(q, #"20\d{2}-\d{2}-\d{2}"#).allSatisfy({ $0 == date }), SearchPattern.matches(q, #"(?<![0-9])20\d{2}(?:년)?(?![0-9])"#).allSatisfy({ $0.prefix(4) == date.prefix(4) }) else { return false }
        var scope = source.topicTerms.union(["행정안전부", "행안부", "보도자료", "발표일", "발표", "등록일", "자료", "뉴스", "정보"])
        if source.id == "kr-mois-129413" { scope.formUnion(["추석", "명절", "물가안정관리", "물가", "안정", "관리", "총력"]) }
        var remaining = SearchPattern.replace(q.replacingOccurrences(of: date, with: " "), #"(?<![0-9])20\d{2}년?(?![0-9])"#, " ")
        for word in scope.sorted(by: { $0.count > $1.count }) { remaining = remaining.replacingOccurrences(of: word.lowercased(), with: " ") }
        return residualSupported(remaining, "")
    }
    private static func containsTerm(_ text: String, _ term: String) -> Bool { SearchPattern.has(text, "(?<![a-z0-9_$])" + NSRegularExpression.escapedPattern(for: term) + "(?![a-z0-9_$])") }
    private static func residualSupported(_ value: String, _ content: String) -> Bool {
        var remaining = value
        for word in instructions { remaining = remaining.replacingOccurrences(of: word, with: " ") }
        remaining = SearchPattern.replace(remaining, particles, " ")
        return SearchPattern.matches(remaining, #"[a-z0-9_$]+(?:[.:][a-z0-9_$]+)*|[가-힣]+|[\p{L}\p{N}]+"#).allSatisfy { term in
            englishStops.contains(term) || term.unicodeScalars.contains(where: { (97...122).contains($0.value) }) && containsTerm(content, term)
        }
    }
}
