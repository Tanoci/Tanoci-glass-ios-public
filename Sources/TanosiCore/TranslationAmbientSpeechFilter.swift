import Foundation

/// Removes Korean that nearby people said from the partner lane's Korean translation.
///
/// The partner model translates the phone-microphone audio directly, so Korean spoken
/// nearby can appear in its Korean output even when its English source transcript left
/// it out. Korean into Korean comes back almost verbatim. An on-device Korean
/// transcription of the same microphone is remembered here, and a translated sentence
/// that is nearly the same text, heard before that sentence appeared, is treated as
/// ambient speech rather than a translation of the partner.
///
/// Only references heard before a sentence first appeared count. Korean speech the
/// phone hears afterwards (for example the glasses playing that very translation) can
/// never remove it.
@MainActor public final class TranslationAmbientSpeechFilter {
    /// One heard utterance. Recognition keeps extending its text, so each extension
    /// keeps its own heard time: speech heard later (the glasses playing a translation)
    /// joins the same utterance but must not count as heard before that translation.
    private struct Reference {
        let id: String
        var text: String
        /// Ends (in letters) of the parts of `text`, each with the time it was first heard.
        var parts: [(end: Int, heardAt: Int64)]
        var until: Int64
        /// The text heard before `cutoff`.
        func heard(before cutoff: Int64) -> String {
            guard let end = parts.last(where: { $0.heardAt < cutoff })?.end else { return "" }
            return String(text.prefix(end))
        }
    }
    private var references: [Reference] = []
    /// Per response, when each sentence index of the translation was first seen.
    private var sentenceSeen: [String: [Int64]] = [:]
    private var responseOrder: [String] = []
    private let clock: @MainActor () -> Int64
    /// How long a heard Korean utterance can still remove a translated sentence.
    public static let referenceLifetimeMilliseconds: Int64 = 15_000
    /// Shorter sentences ("네", "거기") cannot be told apart from real short translations.
    public static let minimumLetters = 6
    /// Share of the sentence's letter pairs that must also appear in the heard Korean.
    /// Longer sentences may differ a little more: the phone's recognition and the
    /// provider word nearby speech differently, yet still share most of it.
    public static let matchPercent = 60
    public static let longMatchPercent = 50
    public static let longSentenceLetters = 12
    /// An unfinished sentence is shown while it grows. A Korean fragment of nearby
    /// speech is hidden from its first words instead of flashing up in the chat.
    public static let minimumFragmentLetters = 2
    /// The translation can show its first words about as soon as on-device recognition
    /// does. A sentence needs longer than this to be completed, synthesized and played,
    /// so its own playback heard by the phone still starts after this margin.
    public static let firstSeenMarginMilliseconds: Int64 = 1_000

    public init(clock: @escaping @MainActor () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) }) {
        self.clock = clock
    }

    /// `id` names one heard utterance; its cumulative text replaces the previous text.
    public func rememberHeardKorean(id: String, text: String) {
        let now = clock()
        references.removeAll { $0.until <= now }
        let value = Self.letters(text)
        guard !id.isEmpty, Self.isKorean(value) else { return }
        let until = now + Self.referenceLifetimeMilliseconds
        if let index = references.firstIndex(where: { $0.id == id }) {
            // Rewritten letters revise audio already heard and keep their time; only the
            // letters beyond the previous length are newly heard audio.
            let previous = references[index].text.count, length = value.count
            var parts = references[index].parts.compactMap { part -> (end: Int, heardAt: Int64)? in
                let end = min(part.end, length)
                return end > 0 ? (end, part.heardAt) : nil
            }
            if length > previous { parts.append((length, now)) }
            references[index].text = value; references[index].parts = parts; references[index].until = until
        } else {
            references.append(Reference(id: id, text: value, parts: [(value.count, now)], until: until))
            if references.count > 24 { references.removeFirst(references.count - 24) }
        }
    }

    /// Translation text without its ambient Korean sentences. Call with every cumulative
    /// update of a response so each sentence keeps the time it first appeared.
    public func removingAmbientSentences(from translation: String, responseID: String, final: Bool = true) -> String {
        let now = clock()
        let sentences = Self.sentences(translation)
        guard !responseID.isEmpty, !sentences.isEmpty else { return translation }
        var seen = sentenceSeen[responseID] ?? []
        if sentenceSeen[responseID] == nil {
            responseOrder.append(responseID)
            if responseOrder.count > 64 { sentenceSeen.removeValue(forKey: responseOrder.removeFirst()) }
        }
        while seen.count < sentences.count { seen.append(now) }
        sentenceSeen[responseID] = seen
        var removed = false
        let unfinished = !final && !(translation.trimmingCharacters(in: .whitespacesAndNewlines).last.map { ".!?。！？".contains($0) } ?? true)
        let kept = sentences.enumerated().filter { index, sentence in
            let fragment = unfinished && index == sentences.count - 1
            let ambient = isAmbient(sentence, firstSeen: seen[index], now: now, fragment: fragment)
            removed = removed || ambient
            return !ambient
        }.map(\.element)
        guard removed else { return translation }
        #if DEBUG
        NSLog("[Translation] ambient Korean removed from partner translation: %ld of %ld sentences",
              sentences.count - kept.count, sentences.count)
        #endif
        return kept.joined(separator: " ")
    }

    /// For speech made sentence by sentence: whether this sentence, ready to be spoken
    /// now, is ambient Korean.
    public func isAmbientSentence(_ sentence: String) -> Bool {
        let now = clock()
        return isAmbient(sentence, firstSeen: now, now: now)
    }
    /// The same check for a sentence that arrived at `firstSeen` and is spoken later: Korean
    /// heard after it arrived (someone reading the caption aloud) cannot skip its speech.
    public func isAmbientSentence(_ sentence: String, firstSeen: Int64) -> Bool {
        isAmbient(sentence, firstSeen: firstSeen, now: clock())
    }
    /// The filter's clock, for recording when a sentence arrived.
    public var now: Int64 { clock() }

    public func clear() { references = []; sentenceSeen = [:]; responseOrder = [] }

    private func isAmbient(_ sentence: String, firstSeen: Int64, now: Int64, fragment: Bool = false) -> Bool {
        let value = Self.letters(sentence)
        guard value.count >= (fragment ? Self.minimumFragmentLetters : Self.minimumLetters), Self.isKorean(value) else { return false }
        return references.contains { reference in
            guard reference.until > now else { return false }
            let heard = reference.heard(before: firstSeen + Self.firstSeenMarginMilliseconds)
            return !heard.isEmpty && Self.contained(value, in: heard)
        }
    }

    /// Letter pairs of `sentence` found in `heard`, as a share of the sentence's pairs.
    static func contained(_ sentence: String, in heard: String) -> Bool {
        let a = Array(sentence), b = Array(heard)
        guard a.count >= 2, b.count >= 2 else { return false }
        func pairs(_ characters: [Character]) -> [String] {
            (0..<(characters.count - 1)).map { String(characters[$0...($0 + 1)]) }
        }
        let own = pairs(a), other = Set(pairs(b))
        let required = a.count >= longSentenceLetters ? longMatchPercent : matchPercent
        return own.filter(other.contains).count * 100 >= own.count * required
    }

    /// Sentences split after `. ! ?` (and full-width forms), keeping their punctuation.
    static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if ".!?。！？".contains(character) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result.append(trimmed) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { result.append(rest) }
        return result
    }

    /// Letters and digits only, lowercased, so spacing and punctuation do not matter.
    static func letters(_ text: String) -> String {
        String(String(text.prefix(4_000)).lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Mostly Hangul: at least 70% of the letters.
    static func isKorean(_ letters: String) -> Bool {
        guard !letters.isEmpty else { return false }
        let hangul = letters.unicodeScalars.filter { (0xAC00...0xD7A3).contains($0.value) }.count
        return hangul * 10 >= letters.unicodeScalars.count * 7
    }
}
