import Foundation

/// Known whitespace repairs only. Callers retain the original accepted user turn
/// for consent, intention, speech and answer context; this is a lookup formatter.
public enum ConversationSpacing {
    public static func meaningful(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) }
    }
    public static func normalize(_ text: String) -> String {
        guard text.utf16.count <= 4_000, !text.contains(where: { "\"'`“”‘’".contains($0) }) else { return text }
        var result = text
        let requests = ["찾아줘", "찾아주세요", "찾아봐", "알려줘", "알려주세요", "추천해줘", "검색해줘"].sorted { $0.count > $1.count }
        for word in requests {
            let pattern = #"(?<![\p{L}\p{N}])"# + spaced(word) + #"(?=$|[\s.!?,])"#
            let ending = word.hasSuffix("주세요") ? "주세요" : String(word.suffix(1)), stem = String(word.dropLast(ending.count))
            let valid = NSRegularExpression.escapedPattern(for: stem) + #"\s*"# + NSRegularExpression.escapedPattern(for: ending)
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let range = Range(match.range, in: result) else { continue }
                if !SearchPattern.full(String(result[range]), valid) { result.replaceSubrange(range, with: word) }
            }
        }
        for word in ["치킨집", "고깃집", "맛집", "식당", "음식점"] {
            result = SearchPattern.replace(result, #"(?<![\p{L}\p{N}])"# + spaced(word) + #"(?=$|[\s.!?,]|[은는이가을를에])"#, word)
        }
        return result
    }
    private static func spaced(_ word: String) -> String {
        word.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s*"#)
    }
}

extension PublicSearchQueryCleaner {
    public static func isSearchable(_ question: String) -> Bool { meaningfulTokens(question).contains { $0.utf16.count >= 2 } }
    /// Keep the requested food/name. Explanation requests remain on the original
    /// user turn, but are not appended to Kakao business-name keyword constraints.
    public static func cleanPlace(_ question: String) -> String {
        var subject = ConversationSpacing.normalize(question)
        let explanation = #"(?:어떤|무슨)\s*(?:음식|메뉴)(?:이|가|들(?:이|가))?\s*(?:좋은지|맛있는지|유명한지|인기(?:가)?\s*있는지)(?:도)?\s*(?:같이\s*|함께\s*)?(?:알려|말해)\s*(?:줘(?:요)?|주세요)|(?:왜\s*추천하는지|추천\s*(?:이유|사유))(?:도|를)?\s*(?:같이\s*|함께\s*)?(?:알려|말해)\s*(?:줘(?:요)?|주세요)"#
        if let range = subject.range(of: explanation, options: .regularExpression),
           SearchPattern.has(String(subject[..<range.lowerBound]), "맛집|식당|치킨집|술집|카페|음식점") { subject.removeSubrange(range) }
        subject = SearchPattern.replace(subject, #"[.!?。！？,，]+(?=\s|$)"#, " ")
        let fillers: Set<String> = ["이건", "그건", "저건", "진짜", "정말", "제발"]
        let result = meaningfulTokens(subject).filter { !fillers.contains($0) }.map { token in
            SearchPattern.first(token, #"\A(맛집|식당|치킨집|술집|카페)으\z"#, group: 1) ?? token
        }.joined(separator: " ")
        return result.isEmpty ? question.trimmingCharacters(in: .whitespacesAndNewlines) : result
    }
}

public struct NamedNearbyQuery: Equatable, Sendable {
    public let anchor: String, target: String
    public init(anchor: String, target: String) { self.anchor = anchor; self.target = target }
}

/// Detecting an explicit current-place request is not an OS permission or relay
/// consent grant. Named anchors must be resolved independently of phone location.
public enum NearbySearchPolicy {
    private static let current = #"(?<![\p{L}\p{N}\p{M}_])(?:내|여기|이곳|이|현재\s*위치|지금\s*위치)(?:에서)?\s*(?:근처|주변|근방)(?:에|에서|의)?"#
    private static let leading = #"^\s*(?:근처|주변|근방)(?:에|에서|의)?\s*"#
    public static func requestsCurrentLocation(_ question: String) -> Bool {
        let normalized = SearchPattern.replace(question.trimmingCharacters(in: .whitespacesAndNewlines), #"\s+"#, " ")
        return SearchPattern.has(normalized, current) || SearchPattern.has(normalized, leading)
    }
    public static func searchQuery(_ question: String) -> String {
        var text = SearchPattern.replace(SearchPattern.replace(question, current, " "), leading, " ")
        text = SearchPattern.replace(text, #"\s*(?:좀\s*)?(?:찾아|검색해|알아봐|추천해|알려)\s*(?:줘|주세요|줄래|주시겠어요)?[?.!~]*\s*$"#, " ")
        text = SearchPattern.replace(text, #"\s+"#, " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let result = PublicSearchQueryCleaner.cleanPlace(text)
        return result.isEmpty ? question.trimmingCharacters(in: .whitespacesAndNewlines) : result
    }
    public static func namedNearbyQuery(_ question: String) -> NamedNearbyQuery? {
        guard !requestsCurrentLocation(question) else { return nil }
        let normalized = SearchPattern.replace(question.trimmingCharacters(in: .whitespacesAndNewlines), #"\s+"#, " ")
        let pattern = #"\A(.+?)\s*(?:근처|주변|인근|근방)(?:에|에서|의)?\s+(.+)\z"#
        guard let first = SearchPattern.first(normalized, pattern, group: 1), let second = SearchPattern.first(normalized, pattern, group: 2) else { return nil }
        let anchor = first.trimmingCharacters(in: .whitespacesAndNewlines), target = second.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !anchor.isEmpty, !target.isEmpty else { return nil }
        return .init(anchor: anchor, target: target)
    }
}
