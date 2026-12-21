import Foundation

public struct TranslationTranscriptTurn: Equatable, Sendable, Identifiable {
    public let id: String
    public let sourceText: String
    public let translatedText: String
}

/// One microphone's RAM-only projection. Keep separate instances per direction.
/// Provider identity edges are the only association; arrival order is never one.
public struct TranslationTranscript: Sendable {
    public private(set) var heard = ""
    public private(set) var draft = ""
    private var draftResponseID: String?
    private var currentSourceID: String?
    private var sources = TranslationTranscriptMap<String>()
    private var sourceByOutput = TranslationTranscriptMap<String>()
    private var outputByResponse = TranslationTranscriptMap<String>()
    private var finalSources = TranslationTranscriptMap<Bool>()
    private var texts = TranslationTranscriptMap<String>()
    private var completed = TranslationTranscriptMap<TranslationResponseStatus>()
    /// Sources whose whole translation was judged not to be the partner (nearby Korean, the
    /// wearer's own voice): neither they nor their translation are shown or recorded.
    private var discardedSources = TranslationTranscriptMap<Bool>()
    public init() {}
    public static func sourceTurnID(_ sourceID: String) -> String { "source-only:\(sourceID)" }

    public mutating func accept(_ event: TranslationEvent) {
        switch event {
        case .source(let id, let text, let final, _, _):
            if currentSourceID != id {
                currentSourceID = id
            }
            if discardedSources[id] == true { break }
            if Self.hasText(text) { heard = Self.bounded(text) }
            if Self.hasText(text) { sources.set(id, heard) }
            if final, Self.hasText(text) { finalSources.set(id, true) }
        case .sourceLinked(let source, let output): sourceByOutput.set(output, source)
        case .responseLinked(let response, let output): outputByResponse.set(response, output)
        case .translated(let response, let item, let text, let final, _, _):
            if Self.hasText(response), Self.hasText(text) {
                let bounded = Self.bounded(text)
                if !final, let previous = texts[response], previous.hasPrefix(bounded) { break }
                if completed[response] != .cancelled { texts.set(response, bounded) }
                if Self.hasText(item) { outputByResponse.set(response, item) }
                if completed[response] == nil {
                    if final {
                        if draftResponseID == response { draft = ""; draftResponseID = nil }
                    } else {
                        draft = bounded; draftResponseID = response
                    }
                }
            }
        case .responseDone(let response, let status):
            if Self.hasText(response) { completed.set(response, status) }
            if draftResponseID == response { draft = ""; draftResponseID = nil }
            let source = outputByResponse[response].flatMap { sourceByOutput[$0] }
            if currentSourceID != nil && source == currentSourceID {
                heard = ""; currentSourceID = nil
            }
        default: break
        }
    }

    /// Removes a response already shown in part, together with its source.
    public mutating func discard(responseID response: String) {
        guard Self.hasText(response) else { return }
        completed.set(response, .cancelled)
        texts.remove(response)
        if draftResponseID == response { draft = ""; draftResponseID = nil }
        guard let source = outputByResponse[response].flatMap({ sourceByOutput[$0] }) else { return }
        discardedSources.set(source, true)
        sources.remove(source); finalSources.remove(source)
        if currentSourceID == source { heard = ""; currentSourceID = nil }
    }

    public var turns: [TranslationTranscriptTurn] {
        completed.order.compactMap { id in
            guard completed[id] == .completed, let text = texts[id], Self.hasText(text) else { return nil }
            let source = sourceText(for: id)
            return TranslationTranscriptTurn(id: id, sourceText: source, translatedText: text)
        }
    }
    /// Keep a received sentence visible and recordable even if the provider's
    /// terminal response event is delayed or lost during a route interruption.
    public var recordableTurns: [TranslationTranscriptTurn] {
        let translated = texts.order.compactMap { id -> TranslationTranscriptTurn? in
            // A provider may mark a response incomplete after already
            // returning usable translated text. Keep that caption visible;
            // response status must not erase text the user has received.
            guard let text = texts[id], Self.hasText(text) else { return nil }
            return TranslationTranscriptTurn(id: id, sourceText: sourceText(for: id), translatedText: text)
        }
        let translatedSources = Set<String>(texts.order.compactMap { id -> String? in
            guard let text = texts[id], Self.hasText(text) else { return nil }
            return outputByResponse[id].flatMap { sourceByOutput[$0] }
        })
        let sourceOnly = sources.order.compactMap { id -> TranslationTranscriptTurn? in
            guard finalSources[id] == true, !translatedSources.contains(id),
                  let text = sources[id], Self.hasText(text) else { return nil }
            return TranslationTranscriptTurn(id: Self.sourceTurnID(id), sourceText: text, translatedText: "")
        }
        return translated + sourceOnly
    }
    /// Source items waiting for a linked translation remain visible when a new utterance starts.
    public var pendingSourceTurns: [TranslationTranscriptTurn] {
        let covered = Set(recordableTurns.compactMap { outputByResponse[$0.id].flatMap { sourceByOutput[$0] } })
        return sources.order.compactMap { id in
            guard id != currentSourceID, !covered.contains(id), let text = sources[id], Self.hasText(text) else { return nil }
            return TranslationTranscriptTurn(id: id, sourceText: text, translatedText: "")
        }
    }
    private func sourceText(for id: String) -> String {
        outputByResponse[id].flatMap { sourceByOutput[$0] }.flatMap { sources[$0] }
            ?? ""
    }
    public mutating func clear() { self = Self() }
public mutating func removeWearerSpeechSuffix(using echo: TranslationPlaybackEchoGuard, nowMilliseconds: Int64) {
    guard echo.hasRecentWearerSpeech(nowMilliseconds: nowMilliseconds) else { return }
    for id in texts.order {
        guard let text = texts[id] else { continue }
        var filtered = echo.removingWearerSpeechSuffix(from: text, nowMilliseconds: nowMilliseconds)
        let source = sourceText(for: id).trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceSentences = source.filter { ".?!".contains($0) }.count
        if filtered == text, sourceSentences > 0, let last = source.last, ".?!".contains(last) {
            let translationEnds = text.indices.filter { ".?!".contains(text[$0]) }
            if translationEnds.count >= sourceSentences {
                let end = translationEnds[sourceSentences - 1]
                if text.index(after: end) < text.endIndex {
                    filtered = String(text[...end])
                }
            }
        }
        if filtered != text { texts.set(id, filtered) }
    }
    draft = echo.removingWearerSpeechSuffix(from: draft, nowMilliseconds: nowMilliseconds)
}
    private static func hasText(_ text: String) -> Bool { text.contains { !$0.isWhitespace } }
    private static func bounded(_ text: String) -> String { String(decoding: text.utf16.prefix(8_000), as: UTF16.self) }
}

/// Android linkedMap insertion order: updating a key does not refresh its age.
private struct TranslationTranscriptMap<Value: Sendable>: Sendable {
    private var values: [String: Value] = [:]
    private(set) var order: [String] = []
    subscript(_ key: String) -> Value? { values[key] }
    mutating func set(_ key: String, _ value: Value) {
        if values[key] == nil { order.append(key) }
        values[key] = value
        if order.count > 100 { values.removeValue(forKey: order.removeFirst()) }
    }
    mutating func remove(_ key: String) {
        guard values.removeValue(forKey: key) != nil else { return }
        order.removeAll { $0 == key }
    }
}
