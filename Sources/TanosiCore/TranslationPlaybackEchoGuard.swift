import Foundation

/// Android's in-memory spoken-reference matching. This is not acoustic echo
/// cancellation or speaker identification. Phone speaker audio can reach both
/// the phone and glasses microphones. Feed actual physical playback state,
/// never socket reception, queue insertion, or an estimated playback duration.
public struct TranslationPlaybackEchoGuard: Sendable {
    private struct Key: Hashable, Sendable { let phone: Bool; let id: String }
    private struct Reference: Sendable { var texts: [String] = []; var active = false; var until: Int64 = 0 }
    private struct Input: Sendable { var references: Set<Key>; let started: Int64; let until: Int64; var echoed = false }
    private var outputs: [Key: Reference] = [:]
    private var outputOrder: [Key] = []
    private var inputs: [Key: Input] = [:]
    private var inputOrder: [Key] = []
private var recentWearerSpeech: [(text: String, until: Int64)] = []
private var recentWearerTranslations: [(text: String, until: Int64)] = []
private var crossMicrophoneEchoes: Set<String> = []
private var crossMicrophoneOrder: [String] = []
    public init() {}
public mutating func rememberWearerTranslation(_ text: String, nowMilliseconds: Int64) {
let value = Self.normalized(text)
guard Self.longEnough(value) else { return }
recentWearerTranslations.removeAll { $0.until <= nowMilliseconds }
recentWearerTranslations.append((value, Self.deadline(nowMilliseconds, after: 12_000)))
if recentWearerTranslations.count > 12 { recentWearerTranslations.removeFirst(recentWearerTranslations.count - 12) }
}
public mutating func matchesWearerTranslation(source: TranslationEvent, nowMilliseconds: Int64) -> Bool {
guard case .source(let id, let text, let final, _, _) = source, !id.isEmpty else { return false }
if crossMicrophoneEchoes.contains(id) { return true }
guard !final else { return false }
let heard = Self.normalized(text)
guard Self.longEnough(heard) else { return false }
let matched = recentWearerTranslations.contains { reference in
guard nowMilliseconds < reference.until else { return false }
let lengths = (heard.utf16.count, reference.text.utf16.count)
return min(lengths.0, lengths.1) * 10 >= max(lengths.0, lengths.1) * 6 &&
(heard == reference.text || Self.resembles(heard, reference.text, thresholdPercent: 50))
}
if matched {
crossMicrophoneEchoes.insert(id); crossMicrophoneOrder.append(id)
if crossMicrophoneOrder.count > 200 { crossMicrophoneEchoes.remove(crossMicrophoneOrder.removeFirst()) }
#if DEBUG
NSLog("[Translation] cross microphone duplicate suppressed before partner output")
#endif
}
return matched
}
public mutating func rememberWearerSpeech(_ text: String, nowMilliseconds: Int64) {
let value = Self.normalized(text)
guard value.utf16.count >= 4, value.unicodeScalars.contains(where: { (0xAC00...0xD7AF).contains($0.value) }) else { return }
recentWearerSpeech.removeAll { $0.until <= nowMilliseconds }
recentWearerSpeech.append((value, Self.deadline(nowMilliseconds, after: 10_000)))
if recentWearerSpeech.count > 12 { recentWearerSpeech.removeFirst(recentWearerSpeech.count - 12) }
}
public func matchesWearerSpeech(_ translatedKorean: String, nowMilliseconds: Int64) -> Bool {
let heard = Self.normalized(translatedKorean)
guard heard.utf16.count >= 4 else { return false }
return recentWearerSpeech.contains { reference in
nowMilliseconds < reference.until && heard == reference.text
}
}
public func removingWearerSpeechSuffix(from translation: String, nowMilliseconds: Int64) -> String {
    let trimmed = translation.trimmingCharacters(in: .whitespacesAndNewlines)
    for reference in recentWearerSpeech where nowMilliseconds < reference.until {
        for index in trimmed.indices {
            if index != trimmed.startIndex {
                let preceding = trimmed[trimmed.index(before: index)]
                guard preceding.isWhitespace || preceding.isPunctuation else { continue }
            }
            let suffix = String(trimmed[index...])
            let heard = Self.normalized(suffix)
            let sharedEnding = zip(heard.reversed(), reference.text.reversed()).prefix { $0.0 == $0.1 }.count
            if heard == reference.text ||
                (heard.count >= 2 && reference.text.hasPrefix(heard)) ||
                (heard.count == 1 && reference.text.hasPrefix(heard) && index != trimmed.startIndex &&
                 trimmed[trimmed.index(before: index)] == "?" && suffix.last == ",") ||
                (heard.count <= reference.text.count + 2 && sharedEnding >= 3) {
                return String(trimmed[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }
    return translation
}
public func hasRecentWearerSpeech(nowMilliseconds: Int64) -> Bool {
    recentWearerSpeech.contains { nowMilliseconds < $0.until }
}

    public mutating func output(phone: Bool, event: TranslationEvent) {
        guard case .translated(let id, _, let text, _, let spoken, _) = event, spoken, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let key = Key(phone: phone, id: id)
        var ref = outputs[key] ?? Reference()
        let normalized = Self.normalized(text)
        if !normalized.isEmpty, !ref.texts.contains(normalized) {
            ref.texts.append(normalized)
            // shortcut: retains 12 recent spoken sentences per response; raise only if playback queues longer turns.
            if ref.texts.count > 12 { ref.texts.removeFirst() }
        }
        storeOutput(key, ref)
    }
    public mutating func playback(phone: Bool, responseID: String, audible: Bool, nowMilliseconds: Int64) {
        let key = Key(phone: phone, id: responseID)
        var ref = outputs[key] ?? Reference()
        if audible || ref.active { ref.until = Self.deadline(nowMilliseconds, after: 1_500) }
        ref.active = audible; storeOutput(key, ref)
        if audible {
            for inputKey in Array(inputs.keys) where inputKey.phone == phone || (phone && !inputKey.phone) {
                guard let input = inputs[inputKey], nowMilliseconds <= Self.deadline(input.started, after: 1_500) else { continue }
                inputs[inputKey]?.references.insert(key)
            }
        }
    }
    public mutating func input(phone: Bool, event: TranslationEvent, nowMilliseconds: Int64) {
        guard case .speechStarted(let id, _) = event, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = capture(phone: phone, id: id, now: nowMilliseconds)
    }
    public mutating func matches(phone: Bool, source: TranslationEvent, nowMilliseconds: Int64) -> Bool {
        guard case .source(let id, let value, _, _, _) = source else { return false }
        let key = Key(phone: phone, id: id)
        var snapshot = inputs[key] ?? capture(phone: phone, id: id, now: nowMilliseconds)
        guard nowMilliseconds <= snapshot.until else { return false }
        if snapshot.echoed { return true }
        let text = Self.normalized(value)
        guard text.utf16.count >= 2 else { return false }
        let matched = snapshot.references.contains { reference in
            let minimum = text.unicodeScalars.contains { $0.value > 127 } ? 2 : 6
            return outputs[reference]?.texts.contains { spoken in
                text == spoken || (text.utf16.count >= minimum && spoken.contains(text)) || Self.resembles(text, spoken)
            } == true
        }
        if matched { snapshot.echoed = true; inputs[key] = snapshot }
        return matched
    }
public mutating func clear() { outputs = [:]; outputOrder = []; inputs = [:]; inputOrder = []; recentWearerSpeech = []; recentWearerTranslations = []; crossMicrophoneEchoes = []; crossMicrophoneOrder = [] }
    private mutating func storeOutput(_ key: Key, _ reference: Reference) {
        if outputs[key] == nil { outputOrder.append(key) }; outputs[key] = reference
        if outputOrder.count > 200 { outputs.removeValue(forKey: outputOrder.removeFirst()) }
    }
    private mutating func capture(phone: Bool, id: String, now: Int64) -> Input {
        let references = Set(outputs.compactMap { key, ref in
            (key.phone == phone || (key.phone && !phone)) && (ref.active || now < ref.until) ? key : nil
        })
        let snapshot = Input(references: references, started: now, until: Self.deadline(now, after: 30_000))
        let key = Key(phone: phone, id: id)
        if inputs[key] == nil { inputOrder.append(key) }; inputs[key] = snapshot
        if inputOrder.count > 200 { inputs.removeValue(forKey: inputOrder.removeFirst()) }
        return snapshot
    }
    private static func deadline(_ time: Int64, after duration: Int64) -> Int64 { min(max(0, time), Int64.max - duration) + duration }
private static func resembles(_ source: String, _ spoken: String, thresholdPercent: Int = 60) -> Bool {
        let cjk = source.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
        let width = cjk ? 2 : 3
        let minimum = cjk ? 8 : 16
        let heard = Array(source.prefix(256)), played = Array(spoken.prefix(512))
        guard min(heard.count, played.count) >= minimum else { return false }
        func grams(_ characters: [Character]) -> Set<String> {
            Set((0...(characters.count - width)).map { String(characters[$0..<($0 + width)]) })
        }
        let heardGrams = grams(heard), playedGrams = grams(played)
return heardGrams.intersection(playedGrams).count * 100 >= min(heardGrams.count, playedGrams.count) * thresholdPercent
    }
private static func longEnough(_ text: String) -> Bool {
let cjk = text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
return text.utf16.count >= (cjk ? 8 : 16)
}
    private static func normalized(_ value: String) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        let prefix = String(decoding: value.utf16.prefix(8_000), as: UTF16.self)
            .lowercased(with: locale).folding(options: .diacriticInsensitive, locale: locale)
        let units = prefix.utf16.filter { unit in
            guard let scalar = UnicodeScalar(unit) else { return false }
            return CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
        }
        return String(decoding: units, as: UTF16.self)
    }
}
