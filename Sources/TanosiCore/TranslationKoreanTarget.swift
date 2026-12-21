import Foundation

/// Port of Android isNativeKoreanTargetClean. Spoken transcript evidence can
/// reject an output clause; it cannot prove the language of physical PCM.
public enum TranslationKoreanTarget {
    public static func isClean(_ text: String) -> Bool {
        let units = text.utf16
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, units.count <= 8_000,
              !units.contains(where: { (0x3040...0x30ff).contains($0) }),
              units.contains(where: { (0xac00...0xd7a3).contains($0) || (0x1100...0x11ff).contains($0) }) else { return false }
        let segments = text.components(separatedBy: CharacterSet(charactersIn: ".!?;:。！？\r\n"))
        return !segments.contains { segment in
            let words = latinWords(segment).map { $0.lowercased() }
            guard !words.isEmpty else { return false }
            let hasKorean = segment.utf16.contains { (0xac00...0xd7a3).contains($0) }
            let separatedGreeting = segment.components(separatedBy: ",").contains { part in
                !part.utf16.contains { (0xac00...0xd7a3).contains($0) } && bareUtterances.contains(latinWords(part).map { $0.lowercased() }.joined(separator: " "))
            }
            let inlineGreeting = matches(greetings, segment).contains { match in
                let raw = latinWords(match)
                return raw.dropFirst().contains { $0.first?.isLowercase == true } || raw.allSatisfy { $0.allSatisfy(\.isUppercase) }
            }
            let adjacentClause = zip(words, words.dropFirst()).contains { twoWordClauses.contains($0 + " " + $1) }
            return (!hasKorean && (words.count >= 2 || bareUtterances.contains(words.joined(separator: " ")))) ||
                separatedGreeting || inlineGreeting || adjacentClause ||
                (words.count >= 3 && words.filter { grammar.contains($0) }.count >= 2) ||
                (words.count >= 3 && imperatives.contains(words[0]) && (!hasKorean || words.contains { grammar.contains($0) }))
        }
    }
    static func hasContradictoryCompletedClause(_ text: String) -> Bool {
        guard let end = text.lastIndex(where: { ".!?。！？\n".contains($0) }) else { return false }
        return !isClean(String(text[...end]))
    }
    private static func latinWords(_ value: String) -> [String] { matches(latin, value) }
    private static func matches(_ regex: NSRegularExpression, _ text: String) -> [String] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }
    private static let latin = try! NSRegularExpression(pattern: "[A-Za-z]+(?:['’][A-Za-z]+)?")
    private static let greetings = try! NSRegularExpression(pattern: "(?<![A-Za-z])(?:hello there|good morning|good afternoon|good evening|please wait|thank you)(?![A-Za-z])", options: .caseInsensitive)
    private static let bareUtterances: Set<String> = ["hello", "hello there", "hi", "goodbye", "thanks", "thankyou", "thank you", "good morning", "good afternoon", "good evening", "please wait"]
    private static let twoWordClauses: Set<String> = ["i am", "i will", "i have", "you are", "we are", "they are", "it is", "he is", "she is", "can you", "could you", "would you", "thank you", "how are", "please wait"]
    private static let imperatives: Set<String> = ["turn", "see", "go", "take", "come", "give", "tell", "make", "look", "listen", "wait", "help"]
    private static let grammar: Set<String> = ["i", "you", "we", "they", "he", "she", "it", "my", "your", "our", "their", "am", "is", "are", "was", "were", "have", "has", "had", "do", "does", "did", "can", "could", "will", "would", "should", "must", "not", "don't", "didn't", "the", "a", "an", "to", "for", "from", "with", "where", "what", "when", "why", "how", "please", "thank", "me", "him", "her", "us", "them", "in", "on", "at", "see", "here", "there", "if", "then", "because", "now", "today", "tomorrow"]
}
