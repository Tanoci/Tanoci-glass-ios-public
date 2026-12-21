import Foundation
import NaturalLanguage

public enum TranslationSourceVerdict: Equatable, Sendable { case pending, accepted, rejected }

/// Android NativeSourceAdmission's source-language rules. A partial script is a
/// hint; contradictory final language/script evidence remains uncertain.
public enum TranslationSourceClassifier {
    public static func normalizedLanguage(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let part = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(with: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "_", with: "-").split(separator: "-", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let aliases = ["korean": "ko", "kor": "ko", "english": "en", "eng": "en", "chinese": "zh", "mandarin": "zh", "cmn": "zh", "zho": "zh", "japanese": "ja", "jpn": "ja",
                       // #406: Qwen ASR names Norwegian `no`; older and other providers use `tl`/`iw`.
                       "no": "nb", "nn": "nb", "nob": "nb", "tl": "fil", "tagalog": "fil", "filipino": "fil", "iw": "he"]
        let code = aliases[part] ?? part
        return TranslationConfiguration.audioLanguages.contains(code) ? code : nil
    }
    public static func classify(text: String, final: Bool, language: String?, wearer: Bool) -> TranslationSourceVerdict {
        // Android's take(8000) and Char predicates operate on UTF-16 code units.
        let units = Array(text.utf16.prefix(8_000))
        let letters = units.filter { UnicodeScalar($0).map { CharacterSet.letters.contains($0) } ?? false }.count
        let hangul = units.filter { (0xac00...0xd7a3).contains($0) || (0x1100...0x11ff).contains($0) }.count
        let han = units.filter { (0x3400...0x9fff).contains($0) }.count
        let kana = units.filter { (0x3040...0x30ff).contains($0) }.count
        let thai = units.filter { (0x0e00...0x0e7f).contains($0) }.count
        let words = String(decoding: units, as: UTF16.self).split(whereSeparator: \.isWhitespace).count
        let korean = hangul >= (final ? 1 : 2) && hangul * 10 >= letters * 7
        let code = normalizedLanguage(language)
        let foreign = hangul == 0 && (han >= 2 || kana >= 2 || thai > 0 || (letters >= 12 && words >= 3) ||
            (!wearer && !final && code == "en" && letters >= 4 && words >= 1))
        let providerKorean = code == "ko" && hangul >= 4 && hangul * 2 >= letters
        if wearer && final && letters > 0 && !korean && !providerKorean { return .rejected }
        let isKorean: Bool
        if final, let code, code != "ko", korean { return .pending }
        if final, code == "ko", foreign { return .pending }
        if final, code == "ko" { isKorean = korean || providerKorean }
        else if final, let code, code != "ko" { isKorean = false }
        else if korean { isKorean = true }
        else if foreign { isKorean = false }
        else if final, hangul == 0, letters >= 2 { isKorean = false }
        else { return .pending }
        let accepted = wearer ? isKorean : !isKorean
        return accepted ? .accepted : final ? .rejected : .pending
    }

    public static func selectedLanguageVerdict(text: String, final: Bool, expected: String, providerLanguage: String? = nil) -> TranslationSourceVerdict {
        let units = Array(text.utf16.prefix(8_000))
        let hangul = units.filter { (0xAC00...0xD7A3).contains($0) }.count
        let han = units.filter { (0x3400...0x9FFF).contains($0) }.count
        let kana = units.filter { (0x3040...0x30FF).contains($0) }.count
        let thai = units.filter { (0x0E00...0x0E7F).contains($0) }.count
        let letters = units.filter { UnicodeScalar($0).map { CharacterSet.letters.contains($0) } ?? false }.count
        guard letters > 0 else { return .pending }
        if expected == "en", units.contains(where: { unit in
            guard let scalar = UnicodeScalar(unit), CharacterSet.letters.contains(scalar) else { return false }
            return !((0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) ||
                     (0x00C0...0x024F).contains(unit) || (0x1E00...0x1EFF).contains(unit))
        }) { return .rejected }
        if expected == "en" {
            if normalizedLanguage(providerLanguage) == "en" { return .accepted }
            if letters >= 5 {
                let recognizer = NLLanguageRecognizer()
                recognizer.processString(String(decoding: units, as: UTF16.self))
                let probabilities = recognizer.languageHypotheses(withMaximum: 5)
                let english = probabilities[.english] ?? 0
                let other = probabilities.filter { $0.key != .english }.values.max() ?? 0
                if other >= 0.95 && english < 0.05 { return final ? .rejected : .pending }
            }
            return .accepted
        }
        if hangul > 0 { return .rejected }
        if thai > 0 { return expected == "th" ? .accepted : .rejected }
        // #406: scripts that name the language (or a pair sharing the script) decide at once, like Thai.
        let arabic = units.filter { (0x0600...0x06FF).contains($0) || (0x0750...0x077F).contains($0) || (0x08A0...0x08FF).contains($0) ||
            (0xFB50...0xFDFF).contains($0) || (0xFE70...0xFEFF).contains($0) }.count
        let hebrew = units.filter { (0x0590...0x05FF).contains($0) || (0xFB1D...0xFB4F).contains($0) }.count
        let devanagari = units.filter { (0x0900...0x097F).contains($0) }.count
        if arabic > 0 { return expected == "ar" || expected == "ur" ? .accepted : .rejected }
        if hebrew > 0 { return expected == "he" ? .accepted : .rejected }
        if devanagari > 0 { return expected == "hi" ? .accepted : .rejected }
// Indonesian speech is often short, conversational, and lexically close to
// Malay. Apple's language recognizer can label those partial transcripts as
// Malay or English, which would hold translated audio until the source is
// rejected. Keep script conflicts blocked, but admit Latin-script Indonesian
// as soon as it contains a word; the selected source lane is already fixed.
// Malay is as close to Indonesian, Apple has no Filipino recognizer, and Norwegian,
// Danish and Swedish are mistaken for one another in short speech: admit them the same way (#406).
if ["id", "ms", "fil", "nb", "da", "sv"].contains(expected) {
let sample = String(decoding: units, as: UTF16.self)
let hasLatinLetter = units.contains { (0x0041...0x005A).contains($0) || (0x0061...0x007A).contains($0) }
return hasLatinLetter && !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .accepted : .pending
}
        if expected == "ja" {
            if kana > 0 { return .accepted }
            if han == 0 { return letters >= 4 || final ? .rejected : .pending }
        } else if expected == "zh" {
            if kana > 0 { return .rejected }
            if han == 0 { return letters >= 4 || final ? .rejected : .pending }
        } else if han > 0 || kana > 0 {
            return .rejected
        }
        let sample = String(decoding: units, as: UTF16.self)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 5)
        let selected = hypotheses.filter { normalizedLanguage($0.key.rawValue) == expected }.values.max() ?? 0
        let other = hypotheses.filter { normalizedLanguage($0.key.rawValue) != expected }.values.max() ?? 0
        if selected >= 0.1 && selected * 1.5 >= other { return .accepted }
        if final && other >= 0.7 { return .rejected }
        return final ? .rejected : .pending
    }
}

public enum TranslationAdmissionAction: Equatable, Sendable {
    case deliver(TranslationEvent)
    /// Internal metadata only. The two-second wait is not a discard deadline.
    case waiting(responseID: String)
    case unresolvedAudio(TranslationSourceWarningCode)
    case resolvedAudio
}

private struct AdmissionIndex<Value: Sendable>: Sendable {
    private var values: [String: Value] = [:]
    private var order: [String] = []
    subscript(_ id: String) -> Value? { values[id] }
    var entries: [(String, Value)] { order.compactMap { key in values[key].map { (key, $0) } } }
    mutating func set(_ id: String, _ value: Value) {
        if values[id] == nil { order.append(id) }; values[id] = value
        if order.count > 200 { values.removeValue(forKey: order.removeFirst()) }
    }
}

/// Bounded pre-playback admission for one physical input lane. Call advance with
/// a monotonic clock while active; timers never depend on provider timestamps.
/// Exact provider links take precedence; ambiguous unlinked responses remain buffered.
public struct TranslationSourceAdmission: Sendable {
    public let wearer: Bool
    public let selectedLanguage: String?
    public private(set) var requireFinalSource: Bool
    public private(set) var closed = false
    public private(set) var bufferedBytes = 0
    public var pendingCount: Int { active.count }
    private struct Pending: Sendable {
        let started: Int64
        var events: [TranslationEvent] = []
        var bytes = 0
        var textUnits = 0
        var allowed = false
        var firstAudio: Int64?
        var audioOrder = Int64.max
        var audioReleased = false
        var waitReported = false
    }
    private var nextAudio: Int64 = 0
    private var sourceVerdicts = AdmissionIndex<TranslationSourceVerdict>()
    private var sourceSeenAt = AdmissionIndex<Int64>()
    private var finalSources = AdmissionIndex<Bool>()
    private var sourceByOutput = AdmissionIndex<String>()
    private var inferredSourceByOutput = AdmissionIndex<String>()
    private var outputByResponse = AdmissionIndex<String>()
private var outputsByResponse = AdmissionIndex<[String]>()
    private var terminal = AdmissionIndex<Bool>()
    private var active: [String: Pending] = [:]
    public init(wearer: Bool, selectedLanguage: String? = nil, requireFinalSource: Bool = false) {
        self.wearer = wearer; self.selectedLanguage = selectedLanguage; self.requireFinalSource = requireFinalSource
    }

    public mutating func route(_ event: TranslationEvent, nowMilliseconds: Int64, playbackEcho: Bool = false) -> [TranslationAdmissionAction] {
        guard !closed else { return [] }
        let now = max(0, nowMilliseconds)
        var actions = advance(nowMilliseconds: now)
        switch event {
        case .source(let item, let text, let final, let language, let speaker):
            guard !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, finalSources[item] == nil else { return actions }
            let base = TranslationSourceClassifier.classify(text: text, final: final, language: language, wearer: wearer)
            let shortEnglish = !wearer && selectedLanguage == "en" && !final &&
                text.unicodeScalars.contains(where: { (0x0041...0x005A).contains($0.value) || (0x0061...0x007A).contains($0.value) }) &&
                !text.unicodeScalars.contains(where: { (0xAC00...0xD7A3).contains($0.value) })
            let selected = selectedLanguage.map { expected in
                if expected == "en",
                   let actual = TranslationSourceClassifier.normalizedLanguage(language), actual != expected { return TranslationSourceVerdict.rejected }
                return TranslationSourceClassifier.selectedLanguageVerdict(text: text, final: final, expected: expected, providerLanguage: language)
            } ?? .accepted
            let decision: TranslationSourceVerdict = playbackEcho ? (final ? .rejected : .pending) :
                (base == .accepted || shortEnglish) && selected == .accepted ? .accepted :
                (base == .rejected || selected == .rejected ? .rejected : .pending)
            sourceVerdicts.set(item, decision)
        sourceSeenAt.set(item, now)
            if final { finalSources.set(item, true) }
            if decision == .accepted { actions.append(.deliver(.source(itemID: item, text: text, final: final, language: TranslationSourceClassifier.normalizedLanguage(language), speakerID: speaker))) }
            bindUniqueUnlinkedResponse(now: now)
            actions += refresh(); return actions
        case .sourceLinked(let source, let output):
        if !source.isEmpty && !output.isEmpty {
            if let inferred = inferredSourceByOutput[output], inferred != source {
                for (response, item) in outputByResponse.entries where item == output {
                    actions += reject(response, warning: nil)
                }
            }
            sourceByOutput.set(output, source)
        }
        case .responseLinked(let response, let output): link(response, output)
        default: break
        }
        let response: String
        switch event {
        case .audio(let id, let item, _): response = id; link(id, item)
        case .translated(let id, let item, _, _, _, _): response = id; link(id, item)
        case .responseDone(let id, _): response = id
        default: actions.append(.deliver(event)); actions += refresh(); return actions
        }
        guard !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return actions }
        if !wearer, selectedLanguage != nil, verdict(response) == .accepted,
           (!requireFinalSource || isFinal(response)), terminal[response] != true {
            // Korean output can arrive before partner ASR settles; release later chunks once its linked source is accepted.
            #if DEBUG
            NSLog("[Translation] Released accepted partner response=%@", response)
            #endif
            actions += refresh()
            if terminal[response] == true {
                if case .translated = event { actions.append(.deliver(event)) }
                return actions
            }
            if case .responseDone(_, let status) = event {
                let pending = active.removeValue(forKey: response)
                bufferedBytes -= pending?.bytes ?? 0
                terminal.set(response, true)
                actions.append(.deliver(.responseDone(responseID: response,
                    status: status == .cancelled || status == .incomplete ? .completed : status)))
            } else {
                actions.append(.deliver(event))
            }
            return actions
        }
        if let allowed = terminal[response] {
            if allowed, case .translated = event { actions.append(.deliver(event)) }
            return actions
        }
        if case .responseDone(_, let status) = event,
           (status == .cancelled || status == .incomplete), selectedLanguage != nil,
           active[response]?.events.contains(where: {
               if case .translated(_, _, let text, _, _, _) = $0 { return !text.isEmpty }
               return false
           }) == true {
            // Keep usable translated text until its source is verified.
            actions += route(.responseDone(responseID: response, status: .completed), nowMilliseconds: now)
            return actions
        }
        if case .responseDone(_, let status) = event,
           (status == .cancelled || status == .incomplete),
           active[response]?.allowed == true, verdict(response) == .accepted {
            let pending = active.removeValue(forKey: response)
            bufferedBytes -= pending?.bytes ?? 0
            terminal.set(response, true)
            actions.append(.deliver(.responseDone(responseID: response, status: .completed)))
            return actions
        }
        if case .responseDone(_, let status) = event {
            let englishToKorean = !wearer && selectedLanguage == "en"
            if status != .completed ||
                (!englishToKorean && active[response]?.firstAudio == nil && active[response]?.allowed != true) {
                actions += reject(response, warning: nil); actions += refresh(); return actions
            }
        }
        if active[response] == nil {
            guard active.count < 8 else {
                actions += reject(response, warning: nil)
                if case .audio(_, _, let pcm) = event, !pcm.isEmpty { actions.append(.unresolvedAudio(.audioCapacity)) }
                return actions
            }
            active[response] = Pending(started: now)
        }
        guard var pending = active[response] else { return actions }
        let bytes: Int, units: Int
        if case .audio(_, _, let pcm) = event { bytes = pcm.count } else { bytes = 0 }
        if case .translated(_, _, let text, _, _, _) = event { units = text.utf16.count } else { units = 0 }
        if bytes > 0, pending.firstAudio == nil {
            pending.firstAudio = now; nextAudio += 1; pending.audioOrder = nextAudio
        }
        active[response] = pending
        guard bytes <= 1_440_000 - bufferedBytes, pending.events.count < 1_024, units <= 64_000 - pending.textUnits else {
            actions += reject(response, warning: .audioCapacity); actions += refresh(); return actions
        }
        pending.events.append(event); pending.bytes += bytes; pending.textUnits += units; bufferedBytes += bytes
        active[response] = pending
        bindUniqueUnlinkedResponse(now: now)
        actions += refresh(); return actions
    }

    public mutating func advance(nowMilliseconds: Int64) -> [TranslationAdmissionAction] {
        guard !closed else { return [] }
        let now = max(0, nowMilliseconds); var actions: [TranslationAdmissionAction] = []
        // Stable ordering ensures expiry releases the same pending audio order.
        for (id, value) in active.sorted(by: { $0.value.audioOrder == $1.value.audioOrder ? $0.key < $1.key : $0.value.audioOrder < $1.value.audioOrder }) {
            guard !value.audioReleased else { continue }
            if let first = value.firstAudio {
                let waited = now >= first ? now - first : 0
                if waited >= 12_000 { actions += reject(id, warning: .identityUnresolved) }
                else if waited >= 2_000, !value.waitReported {
                    active[id]?.waitReported = true; actions.append(.waiting(responseID: id))
                }
            } else if now >= value.started, now - value.started >= 30_000 { actions += reject(id, warning: nil) }
        }
        actions += refresh(); return actions
    }
    public mutating func updatePolicy(requireFinalSource: Bool) -> [TranslationAdmissionAction] {
        self.requireFinalSource = requireFinalSource
        return closed ? [] : refresh()
    }
    public mutating func finishPending() -> [TranslationAdmissionAction] {
        guard !closed else { return [] }; var actions: [TranslationAdmissionAction] = []
        for (id, value) in active.sorted(by: { $0.key < $1.key }) where !value.allowed && verdict(id) != .accepted { actions += reject(id, warning: nil) }
        actions += refresh(); return actions
    }
    public mutating func close() {
    closed = true; active = [:]; terminal = .init(); sourceVerdicts = .init(); sourceSeenAt = .init(); finalSources = .init()
        sourceByOutput = .init(); inferredSourceByOutput = .init(); outputByResponse = .init(); outputsByResponse = .init(); bufferedBytes = 0
    }

    private mutating func link(_ id: String, _ item: String) {
        guard !id.isEmpty, !item.isEmpty else { return }
        outputByResponse.set(id, item)
        var outputs = outputsByResponse[id] ?? []
        if !outputs.contains(item) { outputs.append(item) }
        outputsByResponse.set(id, outputs)
    }
    private mutating func bindUniqueUnlinkedResponse(now: Int64) {
        guard selectedLanguage != nil else { return }
        let recent = sourceSeenAt.entries.filter { source, seenAt in
            now >= seenAt && now - seenAt <= 5_000 &&
            sourceVerdicts[source] == .accepted &&
            !outputsByResponse.entries.contains(where: { $0.1.contains { sourceByOutput[$0] == source } })
        }
        guard recent.count == 1, let sourceID = recent.first?.0 else { return }
        let responses = active.filter { response, pending in
            guard source(response) == nil,
                  let output = outputByResponse[response], sourceByOutput[output] == nil else { return false }
            return pending.events.contains { event in
                switch event {
                case .translated(_, _, let text, _, _, _): return !text.isEmpty
                case .audio(_, _, let pcm): return !pcm.isEmpty
                default: return false
                }
            }
        }
        guard responses.count == 1, let response = responses.keys.first,
              let outputID = outputByResponse[response] else { return }
        sourceByOutput.set(outputID, sourceID)
        inferredSourceByOutput.set(outputID, sourceID)
        #if DEBUG
        NSLog("[Translation] Recovered unlinked response=%@ source=%@", response, sourceID)
        #endif
    }
    private func source(_ id: String) -> String? {
        // A response can emit text and audio under different output item IDs.
        // Keep the source-linked item even when a later event names another item.
        (outputsByResponse[id] ?? []).compactMap { sourceByOutput[$0] }.first
    }
    private func verdict(_ id: String) -> TranslationSourceVerdict? { source(id).flatMap { sourceVerdicts[$0] } }
    private func isFinal(_ id: String) -> Bool { source(id).flatMap { finalSources[$0] } == true }
    private func finalUncertain(_ id: String) -> Bool { isFinal(id) && verdict(id) == .pending }
    private mutating func reject(_ id: String, warning: TranslationSourceWarningCode?) -> [TranslationAdmissionAction] {
        let pending = active.removeValue(forKey: id); bufferedBytes -= pending?.bytes ?? 0
        let wasReleased = pending?.audioReleased == true || terminal[id] == true
        terminal.set(id, false)
        var actions: [TranslationAdmissionAction] = wasReleased ? [.deliver(.responseDone(responseID: id, status: .cancelled))] : []
        if let warning, pending?.firstAudio != nil { actions.append(.unresolvedAudio(warning)) }
        return actions
    }
    private mutating func refresh() -> [TranslationAdmissionAction] {
        var actions: [TranslationAdmissionAction] = []
        for (id, allowed) in terminal.entries where allowed {
            if verdict(id) == .rejected || finalUncertain(id) || (requireFinalSource && !isFinal(id)) { actions += reject(id, warning: nil) }
        }
        var earlierPending = false
        let ordered = active.sorted { $0.value.audioOrder == $1.value.audioOrder ? $0.key < $1.key : $0.value.audioOrder < $1.value.audioOrder }
        for (id, _) in ordered {
            guard var p = active[id] else { continue }
            if verdict(id) == .rejected { actions += reject(id, warning: nil) }
            else if finalUncertain(id) { actions += reject(id, warning: wearer ? .languageUncertain : nil) }
            else if requireFinalSource && !isFinal(id) && p.audioReleased { actions += reject(id, warning: nil) }
            else if requireFinalSource && !isFinal(id) { if p.firstAudio != nil { earlierPending = true } }
            else if (verdict(id) == .accepted || p.allowed) && (!earlierPending || p.firstAudio == nil || p.audioReleased) {
                p.allowed = true; let events = p.events
                let releasesAudio = !p.audioReleased && events.contains {
                    if case .audio(_, _, let pcm) = $0 { return !pcm.isEmpty }; return false
                }
                bufferedBytes -= p.bytes; p.bytes = 0; p.textUnits = 0; p.events = []
                for event in events {
                    if case .audio(_, _, let pcm) = event, !pcm.isEmpty { p.audioReleased = true }
                    actions.append(.deliver(event))
                }
                if events.contains(where: { if case .responseDone = $0 { return true }; return false }) { active.removeValue(forKey: id); terminal.set(id, true) }
                else { active[id] = p }
                if releasesAudio { actions.append(.resolvedAudio) }
            } else if p.firstAudio != nil && !p.audioReleased { earlierPending = true }
        }
        return actions
    }
}
