import Foundation

/// Emits complete translated sentences from the cumulative text events sent by LiveTranslate.
/// With `firstPhraseCharacters` set, it also emits a phrase before the sentence ends so speech
/// can start while the speaker is still talking. That mode, and `revisionSafe`, never speak the
/// same words twice, even when the provider later rewrites text that was already spoken.
public struct SpeechSentenceChunker: Sendable {
    private var received: [String: String] = [:]
    private var pending: [String: String] = [:]
    private var finished: [String] = []
    /// Phrase mode: letters (not spaces or punctuation) of each response already handed out.
    private var consumedLetters: [String: Int] = [:]
    /// Sentence mode: letters of the last sentence handed out, to find it again after a rewrite.
    private var lastSpoken: [String: String] = [:]
    private let firstPhraseCharacters: Int?
    private let nextPhraseCharacters: Int
    private let revisionSafe: Bool

    /// `firstPhraseCharacters` nil keeps sentence-only chunks. Otherwise the first phrase of a
    /// response is emitted once it has that many characters, and later phrases wait for
    /// `nextPhraseCharacters`: the first one plays while the next gathers, which keeps the
    /// number of speech requests low without leaving a gap.
    /// `revisionSafe` (implied by phrases) tracks spoken letters instead of text prefixes, for
    /// streams whose earlier text may be rewritten, such as stable-but-unconfirmed translation.
    public init(firstPhraseCharacters: Int? = nil, nextPhraseCharacters: Int = 16, revisionSafe: Bool = false) {
        self.firstPhraseCharacters = firstPhraseCharacters.map { max(1, $0) }
        self.nextPhraseCharacters = max(1, nextPhraseCharacters)
        self.revisionSafe = revisionSafe || firstPhraseCharacters != nil
    }

    public mutating func append(responseID: String, cumulativeText: String, final: Bool) -> [String] {
        guard !responseID.isEmpty, cumulativeText.utf16.count <= 24_000,
              !finished.contains(responseID) else { return [] }
        if revisionSafe { return appendPhrases(responseID, cumulativeText, final: final, first: firstPhraseCharacters) }

        let previous = received[responseID] ?? ""
        let addition = cumulativeText.hasPrefix(previous) ? String(cumulativeText.dropFirst(previous.count)) : cumulativeText
        received[responseID] = cumulativeText
        var remainder = (pending[responseID] ?? "") + addition
        var sentences: [String] = []

        while let boundary = remainder.range(of: Self.sentenceBoundary, options: .regularExpression) {
            let sentence = remainder[..<boundary.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { sentences.append(sentence) }
            remainder = String(remainder[boundary.upperBound...])
        }

        if final {
            let lastSentence = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
            if !lastSentence.isEmpty { sentences.append(lastSentence) }
            received.removeValue(forKey: responseID)
            pending.removeValue(forKey: responseID)
            finish(responseID)
        } else {
            pending[responseID] = remainder
        }
        return sentences
    }

    private static let sentenceBoundary = #"(?<=[.!?。！？…‥؟؛։⁈⁉])(?:[\"'”’」』）】》〉]+)?(?:\s+|$)|(?<=.{5},)\s+|(?<=.{5}[，、])"#

    /// The unspoken part is found by counting the letters already handed out, so a provider
    /// rewrite (spacing, punctuation, a word completed differently) cannot replay earlier words.
    private mutating func appendPhrases(_ responseID: String, _ text: String, final: Bool, first: Int?) -> [String] {
        let stored = consumedLetters[responseID] ?? 0
        var consumed = stored
        // Text that only grew keeps the confirmed position; only a real rewrite needs a new search.
        let appended = received[responseID].map { text.hasPrefix($0) } ?? true
        var remainder: String
        if first == nil, consumed > 0, !appended, let last = lastSpoken[responseID],
           let resumed = Self.afterSpokenSentence(in: text, lastSpoken: last, consumedLetters: consumed) {
            // Sentence mode only hands out whole sentences, so resume after the sentence that best
            // matches the last one spoken, even if the provider reworded or split it.
            remainder = resumed.remainder; consumed = resumed.letters
        } else {
            remainder = Self.unspoken(text, afterLetters: consumed)
            if first == nil, consumed > 0, !appended, !Self.endsSentence(text.dropLast(remainder.count)) {
                // The resume point fell inside a rewritten sentence that was already heard: skip to its end.
                if let end = remainder.range(of: Self.sentenceBoundary, options: .regularExpression) {
                    remainder = String(remainder[end.upperBound...])
                } else if final {
                    remainder = ""
                } else {
                    // Keep comparing against the last settled text until this rewrite settles.
                    return []
                }
                consumed = Self.letters(text.dropLast(remainder.count))
            }
        }
        if first == nil, !appended, let settled = Self.lastSentenceLetters(text.dropLast(remainder.count)) {
            // A new search moved the resume point: the sentence ending there is now the last one heard.
            lastSpoken[responseID] = settled
        }
        if received[responseID] == nil, received.count >= 128 { received.removeAll() }
        received[responseID] = text
        var used = 0
        var sentences: [String] = []
        while let boundary = remainder.range(of: Self.sentenceBoundary, options: .regularExpression) {
            let sentence = remainder[..<boundary.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.letters(sentence) > 0 { sentences.append(sentence) }
            used += Self.letters(remainder[..<boundary.upperBound])
            remainder = String(remainder[boundary.upperBound...])
        }
        if final {
            let lastSentence = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.letters(lastSentence) > 0 { sentences.append(lastSentence) }
            consumedLetters.removeValue(forKey: responseID)
            lastSpoken.removeValue(forKey: responseID)
            received.removeValue(forKey: responseID)
            finish(responseID)
            return sentences
        }
        if first == nil, let last = sentences.last {
            if lastSpoken[responseID] == nil, lastSpoken.count >= 128 { lastSpoken.removeAll() }
            lastSpoken[responseID] = Self.letterString(last)
        }
        if let first {
            let minimum = consumed > 0 || !sentences.isEmpty ? nextPhraseCharacters : first
            if let cut = Self.phraseBoundary(in: remainder, minimum: minimum) {
                let phrase = remainder[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
                if Self.letters(phrase) > 0 { sentences.append(phrase) }
                used += Self.letters(remainder[..<cut])
            }
        }
        // Also keep a resume point found by a new search, even when nothing new was spoken.
        if consumed + used != stored {
            if consumedLetters[responseID] == nil, consumedLetters.count >= 128 { consumedLetters.removeAll() }
            consumedLetters[responseID] = consumed + used
        }
        return sentences
    }

    private mutating func finish(_ responseID: String) {
        finished.append(responseID)
        if finished.count > 128 { finished.removeFirst() }
    }

    /// The sentence that best matches `lastSpoken` (shared beginning or ending, in letters) among those
    /// that could have been spoken, and the text after it. Nil when none shares a letter at either end.
    static func afterSpokenSentence(in text: String, lastSpoken: String, consumedLetters: Int) -> (remainder: String, letters: Int)? {
        let reach = consumedLetters + max(6, consumedLetters / 2)
        var best: (end: String.Index, letters: Int, score: Int)?
        var start = text.startIndex
        while start < text.endIndex,
              let boundary = text.range(of: sentenceBoundary, options: .regularExpression, range: start..<text.endIndex) {
            let sentence = letterString(text[start..<boundary.lowerBound])
            let endLetters = letters(text[..<boundary.upperBound])
            if endLetters <= reach {
                let prefix = zip(sentence, lastSpoken).prefix { $0.0 == $0.1 }.count
                let suffix = zip(sentence.reversed(), lastSpoken.reversed()).prefix { $0.0 == $0.1 }.count
                let score = max(prefix, suffix)
                if score > (best?.score ?? 0) { best = (boundary.upperBound, endLetters, score) }
            }
            guard boundary.upperBound > start else { break }
            start = boundary.upperBound
        }
        // Any shared beginning or ending counts: the best match is the sentence that was heard.
        guard let best else { return nil }
        return (String(text[best.end...]), best.letters)
    }
    private static func endsSentence<S: StringProtocol>(_ text: S) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return true }
        return ".!?。！？…‥؟؛։⁈⁉,，、\"'”’」』）】》〉".contains(last)
    }
    /// Letters of the last sentence in `text`, found with the same boundary rule as speech (so a decimal
    /// point is not a sentence end), or nil when it has none.
    private static func lastSentenceLetters<S: StringProtocol>(_ text: S) -> String? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var start = body.startIndex
        var search = body.startIndex
        while search < body.endIndex,
              let boundary = body.range(of: sentenceBoundary, options: .regularExpression, range: search..<body.endIndex) {
            // The match at the very end is this sentence's own terminator.
            if boundary.upperBound < body.endIndex { start = boundary.upperBound }
            guard boundary.upperBound > search else { break }
            search = boundary.upperBound
        }
        let letters = letterString(body[start...])
        return letters.isEmpty ? nil : letters
    }
    private static func letterString<S: StringProtocol>(_ text: S) -> String {
        var letters = ""
        for character in text where isLetter(character) { letters.append(character) }
        return letters
    }

    /// Text after the first `count` letters, without leading spaces or punctuation. When a rewrite
    /// lands that point inside a word of spaced text, the rest of that word was already heard
    /// in its earlier form, so speech resumes at the next word.
    static func unspoken(_ text: String, afterLetters count: Int) -> String {
        guard count > 0 else { return text }
        var index = text.startIndex
        var seen = 0
        while index < text.endIndex, seen < count {
            if isLetter(text[index]) { seen += 1 }
            index = text.index(after: index)
        }
        let spaced = text.contains { $0.isWhitespace }
        if spaced, index > text.startIndex, index < text.endIndex,
           isLetter(text[text.index(before: index)]), isLetter(text[index]) {
            index = text[index...].firstIndex(where: { $0.isWhitespace }) ?? text.endIndex
        }
        while index < text.endIndex, !isLetter(text[index]) { index = text.index(after: index) }
        return String(text[index...])
    }

    /// The last place where at least `minimum` visible characters can be spoken without cutting a word.
    /// Spaced text is cut at its last space, so a word that may still grow stays behind.
    /// Unspaced Japanese is cut after `、` or a particle that is followed by a non-hiragana character.
    static func phraseBoundary(in text: String, minimum: Int) -> String.Index? {
        let spaced = text.trimmingCharacters(in: .whitespacesAndNewlines).contains { $0.isWhitespace }
        var best: String.Index?
        var visible = 0
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if spaced {
                if character.isWhitespace, visible >= minimum { best = index }
            } else if next < text.endIndex, visible + 1 >= minimum, "、はがをにでともへて".contains(character),
                      !isHiragana(text[next]) {
                best = next
            }
            if !character.isWhitespace { visible += 1 }
            index = next
        }
        return best
    }

    private static func letters<S: StringProtocol>(_ text: S) -> Int { text.reduce(0) { $0 + (isLetter($1) ? 1 : 0) } }
    private static func isLetter(_ character: Character) -> Bool { character.isLetter || character.isNumber }
    private static func isHiragana(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        return (0x3041...0x309F).contains(scalar.value)
    }
}
