import Foundation

public enum TranslationFailure: Error, Equatable, Sendable {
    case invalidConfiguration, invalidInput, invalidEvent, negotiationMismatch, server, sourceTranscription, overload, closed
}
public enum TranslationTurnDetection: String, Sendable { case speakerDetection = "speaker_detection", serverVAD = "server_vad" }
public struct TranslationConfiguration: Equatable, Sendable {
    public static let audioLanguages: Set<String> = ["ko", "en", "ja", "zh", "es", "de", "fr", "it", "pt", "ru", "pl", "vi", "th", "id",
                                                     "ar", "tr", "hi", "ms", "nl", "ur", "nb", "sv", "da", "he", "fi", "is", "cs", "fil"]
    /// qwen3-asr-flash-realtime names Norwegian `no`, while LiveTranslate and the app use `nb` (#406).
    public static func transcriptionLanguage(_ language: String) -> String { language == "nb" ? "no" : language }
    public let targetLanguage: String
    public let sourceLanguage: String?
    public let includeAudio: Bool
    public let turnDetection: TranslationTurnDetection
    public let hotwords: [String: String]
    public init(targetLanguage: String, sourceLanguage: String? = nil, includeAudio: Bool = true, turnDetection: TranslationTurnDetection = .speakerDetection,
                hotwords: [String: String] = [:]) throws {
        guard Self.audioLanguages.contains(targetLanguage), sourceLanguage.map(Self.audioLanguages.contains) ?? true,
              sourceLanguage == nil || turnDetection == .serverVAD, hotwords.count <= 1_000,
              hotwords.allSatisfy({ !$0.key.isEmpty && !$0.value.isEmpty && $0.key.utf16.count <= 200 && $0.value.utf16.count <= 200 }) else { throw TranslationFailure.invalidConfiguration }
        self.targetLanguage = targetLanguage; self.sourceLanguage = sourceLanguage; self.includeAudio = includeAudio; self.turnDetection = turnDetection
        self.hotwords = hotwords
    }
}
public enum TranslationResponseStatus: String, Equatable, Sendable { case completed, cancelled, failed, incomplete }
public enum TranslationBoundary: Equatable, Sendable { case start, stop }
public enum TranslationEvent: Equatable, Sendable {
    case ready
    case speechStarted(itemID: String, speakerID: Int?)
    case speechStopped
    case boundary(TranslationBoundary, itemID: String, offsetMilliseconds: Int64)
    case sourceLinked(sourceID: String, outputID: String)
    case responseLinked(responseID: String, outputID: String)
    case source(itemID: String, text: String, final: Bool, language: String?, speakerID: Int?)
    case translated(responseID: String, itemID: String, text: String, final: Bool, audioTranscript: Bool, speakerID: Int?)
    case audio(responseID: String, itemID: String, pcm24k: Data)
    case audioDone(responseID: String, itemID: String)
    case responseDone(responseID: String, status: TranslationResponseStatus)
    case finished
}
public enum TranslationAction: Equatable, Sendable {
    case send(String)
    case event(TranslationEvent)
    /// Confirmed translation text for TTS, excluding Qwen's revisable stash.
    case speechText(responseID: String, itemID: String, text: String, speakerID: Int?)
}

/// Qwen 3.8 LiveTranslate has its own nested settings and automatic responses.
/// No Omni prompt, response.create, function execution, or image upload is used.
public struct LiveTranslateProtocol: Sendable {
    public let configuration: TranslationConfiguration
    public private(set) var ready = false
    public private(set) var finishing = false
    public private(set) var closed = false
    private var updateSent = false
    private var sourceText: [String: String] = [:]
    private var translatedText: [String: String] = [:]
    private var audioText: [String: String] = [:]
    private var speakers: [String: Int] = [:]
    private var speakerOrder: [String] = []
    private var finalized: Set<String> = []
    private var finalOrder: [String] = []
    public init(configuration: TranslationConfiguration) { self.configuration = configuration }

    public func sessionUpdate() throws -> String {
        var translation: [String: Any] = ["language": configuration.targetLanguage]
        if !configuration.hotwords.isEmpty { translation["corpus"] = ["phrases": configuration.hotwords] }
        if let source = configuration.sourceLanguage {
            var turnDetection: [String: Any] = ["type": "server_vad", "silence_duration_ms": 800]
            // Partner speech from a nearby device reaches the phone mic quieter
            // than wearer speech reaches the glasses mic; make Thai VAD more sensitive.
            if source == "th" {
                turnDetection["threshold"] = 0.1
            }
            let session: [String: Any] = ["modalities": ["text"], "sample_rate": 16_000,
                                          "input_audio_format": "pcm", "turn_detection": turnDetection,
                                          "input_audio_transcription": ["model": "qwen3-asr-flash-realtime",
                                                                        "language": TranslationConfiguration.transcriptionLanguage(source)],
                                          "translation": translation]
            return try OmniProtocol.json(["type": "session.update", "session": session])
        }
        var session: [String: Any] = [
            "output_modalities": ["text"],
            "audio": [
                "input": [
                    "format": ["type": "pcm", "sample_rate": 16_000],
                    "turn_detection": ["type": configuration.turnDetection.rawValue]
                ],
            ],
            "translation": translation]
        return try OmniProtocol.json(["type": "session.update", "session": session])
    }
    public func appendAudio(_ pcm16k: Data) throws -> String {
        guard ready, !finishing, !closed else { throw TranslationFailure.closed }
        guard !pcm16k.isEmpty, pcm16k.count.isMultiple(of: 2), pcm16k.count <= 64_000 else { throw TranslationFailure.invalidInput }
        return try OmniProtocol.json(["type": "input_audio_buffer.append", "audio": pcm16k.base64EncodedString()])
    }
    public mutating func requestFinish() throws -> [TranslationAction] {
        if finishing { return [] }
        guard ready, !closed else { throw TranslationFailure.closed }
        finishing = true
        return [.send(try OmniProtocol.json(["type": "session.finish"]))]
    }
    public mutating func cancel() { closed = true; ready = false; sourceText = [:]; translatedText = [:]; audioText = [:]; speakers = [:]; speakerOrder = []; finalized = []; finalOrder = [] }

    public mutating func receive(_ bytes: Data) throws -> [TranslationAction] {
        guard !closed else { return [] }
        do { return try process(bytes) }
        catch { cancel(); throw error }
    }
    private mutating func process(_ bytes: Data) throws -> [TranslationAction] {
        guard bytes.count <= 1_500_000, let e = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any], let type = e["type"] as? String else { throw TranslationFailure.invalidEvent }
        if type == "error" { throw TranslationFailure.server }
        if type == "session.created" {
            guard !updateSent else { return [] }; updateSent = true; return [.send(try sessionUpdate())]
        }
        if type == "session.updated" {
            guard updateSent else { throw TranslationFailure.invalidEvent }
            try validateEcho(e)
            if ready { return [] }; ready = true; return [.event(.ready)]
        }
        if type == "session.finished" {
            // #408: the provider ending a session nobody asked to finish (a duration or idle limit) closes this
            // connection only; the lane reconnects instead of treating it as a protocol error that ends interpretation.
            guard finishing else { throw TranslationFailure.closed }
            cancel(); return [.event(.finished)]
        }
        guard ready else { throw TranslationFailure.invalidEvent }
        switch type {
        case "input_audio_buffer.speech_started":
            let item = try Self.identity(e, "item_id")
            let speaker = Self.integer(e["speaker_id"], maximum: 1_000_000).map(Int.init)
            if let speaker { rememberSpeaker(item, speaker) }
            var actions: [TranslationAction] = [.event(.speechStarted(itemID: item, speakerID: speaker))]
            if let offset = Self.integer(e["audio_start_ms"], maximum: 86_400_000) { actions.append(.event(.boundary(.start, itemID: item, offsetMilliseconds: offset))) }
            return actions
        case "input_audio_buffer.speech_stopped":
            var actions: [TranslationAction] = [.event(.speechStopped)]
            if let item = try? Self.identity(e, "item_id"), let offset = Self.integer(e["audio_end_ms"], maximum: 86_400_000) { actions.append(.event(.boundary(.stop, itemID: item, offsetMilliseconds: offset))) }
            return actions
        case "conversation.item.created":
            guard let item = e["item"] as? [String: Any], item["role"] as? String == "assistant" else { return [] }
            guard let source = try? Self.identity(e, "previous_item_id"), let output = try? Self.identity(item, "id") else { return [] }
            if let speaker = speakers[source] { rememberSpeaker(output, speaker) }
            return [.event(.sourceLinked(sourceID: source, outputID: output))]
        case "response.output_item.added":
            guard let item = e["item"] as? [String: Any], item["type"] as? String != "function_call" else { throw TranslationFailure.invalidEvent }
            return [.event(.responseLinked(responseID: try Self.identity(e, "response_id"), outputID: try Self.identity(item, "id")))]
case "conversation.item.input_audio_transcription.text":
guard configuration.sourceLanguage != nil else { return [] }
let item = try Self.identity(e, "item_id")
guard !finalized.contains("source:" + item) else { return [] }
let value = try Self.text(e, "text") + (e["stash"] == nil ? "" : Self.text(e, "stash"))
guard value.utf16.count <= 24_000 else { throw TranslationFailure.overload }
Self.makeRoom(in: &sourceText, for: item, finalized: finalized, prefix: "source:")
sourceText[item] = value
let language = (e["language"] as? String).flatMap { Self.language($0) }
return [.event(.source(itemID: item, text: value, final: false, language: language, speakerID: speakers[item]))]
        case "conversation.item.input_audio_transcription.delta", "conversation.item.input_audio_transcription.completed":
            let item = try Self.identity(e, "item_id"), final = type.hasSuffix("completed")
            let key = "source:" + item
            if finalized.contains(key) { return [] }
            let text = try Self.text(e, final ? "transcript" : "delta")
            Self.makeRoom(in: &sourceText, for: item, finalized: finalized, prefix: "source:")
            let value = try Self.accumulate(text, item: item, final: final, preserveEmptyFinal: false, map: &sourceText)
            if final { rememberFinal(key) }
            let language = (e["language"] as? String).flatMap { Self.language($0) }
            return [.event(.source(itemID: item, text: value, final: final, language: language, speakerID: speakers[item]))]
        case "response.audio_transcript.text":
            guard configuration.sourceLanguage != nil else { return [] }
            let item = try Self.identity(e, "item_id"), response = try Self.identity(e, "response_id")
            guard !finalized.contains("response:" + response), !finalized.contains("audioText:" + item) else { return [] }
            let text = try Self.text(e, "text")
            let previous = audioText[item] ?? ""
            guard !text.isEmpty, text != previous else { return [] }
            let increment = text.hasPrefix(previous) ? String(text.dropFirst(previous.count)) : text
            Self.makeRoom(in: &audioText, for: item, finalized: finalized, prefix: "audioText:")
            let value = try Self.accumulate(increment, item: item, final: false, map: &audioText)
            return [.event(.translated(responseID: response, itemID: item, text: value,
                final: false, audioTranscript: true, speakerID: speakers[item]))]
        case "response.text.text":
guard configuration.sourceLanguage != nil else { return [] }
let item = try Self.identity(e, "item_id"), response = try Self.identity(e, "response_id")
guard !finalized.contains("response:" + response), !finalized.contains("text:" + item) else { return [] }
let text = try Self.text(e, "text")
let stash = e["stash"] == nil ? "" : try Self.text(e, "stash")
let value = text + stash
if translatedText[item] == value { return [] }
guard value.utf16.count <= 24_000 else { throw TranslationFailure.overload }
Self.makeRoom(in: &translatedText, for: item, finalized: finalized, prefix: "text:")
translatedText[item] = value
            return [
                .event(.translated(responseID: response, itemID: item, text: value, final: false, audioTranscript: false, speakerID: speakers[item])),
                .speechText(responseID: response, itemID: item, text: text, speakerID: speakers[item])
            ]
        case "response.text.delta", "response.text.done", "response.audio_transcript.delta", "response.audio_transcript.done":
            let item = try Self.identity(e, "item_id"), response = try Self.identity(e, "response_id")
            if finalized.contains("response:" + response) { return [] }
            let audio = type.contains("audio_transcript"), final = type.hasSuffix("done")
            let key = (audio ? "audioText:" : "text:") + item
            if finalized.contains(key) { return [] }
            let text = try Self.text(e, final ? (audio ? "transcript" : "text") : "delta")
            let value: String
            if audio {
                Self.makeRoom(in: &audioText, for: item, finalized: finalized, prefix: "audioText:")
                value = try Self.accumulate(text, item: item, final: final, map: &audioText)
            } else {
                Self.makeRoom(in: &translatedText, for: item, finalized: finalized, prefix: "text:")
                value = try Self.accumulate(text, item: item, final: final, map: &translatedText)
            }
            if final { rememberFinal(key) }
            let translated = TranslationAction.event(.translated(responseID: response, itemID: item, text: value, final: final, audioTranscript: audio, speakerID: speakers[item]))
            if final || audio { return [translated] }
            return [translated, .speechText(responseID: response, itemID: item, text: value, speakerID: speakers[item])]
        case "response.audio.delta":
            return []
        case "response.audio.done":
            return []
        case "response.done":
            guard let response = e["response"] as? [String: Any], let raw = response["status"] as? String,
                  let status = TranslationResponseStatus(rawValue: raw) else { throw TranslationFailure.invalidEvent }
            let id = try Self.identity(response, "id"), key = "response:" + id
            if finalized.contains(key) { return [] }
            var actions: [TranslationAction] = []
            if let output = response["output"] {
                guard let items = output as? [[String: Any]], items.count <= 128 else { throw TranslationFailure.invalidEvent }
                for item in items {
                    guard item["type"] as? String != "function_call" else { throw TranslationFailure.invalidEvent }
                let itemID = try Self.identity(item, "id")
                actions.append(.event(.responseLinked(responseID: id, outputID: itemID)))
                guard !finalized.contains("text:" + itemID),
                      let content = item["content"] as? [[String: Any]] else { continue }
                for part in content where part["type"] as? String == "text" {
                    let finalText = try Self.text(part, "text")
                    let text = finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? translatedText[itemID] ?? ""
                        : finalText
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    // #408: the sentence is final, so forget its text. It used to stay stored, and after 128 sentences
                    // (about 15 minutes of conversation) the lane failed with an overload and interpretation stopped.
                    translatedText.removeValue(forKey: itemID)
                    rememberFinal("text:" + itemID)
                    actions.append(.event(.translated(responseID: id, itemID: itemID, text: text, final: true, audioTranscript: false, speakerID: speakers[itemID])))
                }
                }
            }
            rememberFinal(key); actions.append(.event(.responseDone(responseID: id, status: status))); return actions
        case "conversation.item.input_audio_transcription.failed":
            if let item = try? Self.identity(e, "item_id") {
                sourceText.removeValue(forKey: item)
                rememberFinal("source:" + item)
            }
            return []
        case "response.function_call_arguments.delta", "response.function_call_arguments.done": throw TranslationFailure.invalidEvent
        default: return []
        }
    }

    private static func accumulate(_ text: String, item: String, final: Bool, preserveEmptyFinal: Bool = true, map: inout [String: String]) throws -> String {
        let existing = map[item] ?? ""
        let value = final ? (preserveEmptyFinal && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? existing : text) : existing + text
        guard value.utf16.count <= 24_000, map[item] != nil || map.count < 128 else { throw TranslationFailure.overload }
        if final { map.removeValue(forKey: item) } else { map[item] = value }
        return value
    }
    private mutating func rememberSpeaker(_ item: String, _ value: Int) {
        if speakers[item] == nil { speakerOrder.append(item) }; speakers[item] = value
        if speakerOrder.count > 256 { speakers.removeValue(forKey: speakerOrder.removeFirst()) }
    }
    /// Keeps a text map under its 128-item bound without failing the lane (#408): finished items go first, then,
    /// if a provider never finished some, the rest. Losing an unfinished caption beats ending interpretation.
    private static func makeRoom(in map: inout [String: String], for item: String, finalized: Set<String>, prefix: String) {
        guard map[item] == nil, map.count >= 128 else { return }
        for key in Array(map.keys) where finalized.contains(prefix + key) { map.removeValue(forKey: key) }
        while map.count >= 128, let key = map.keys.first { map.removeValue(forKey: key) }
    }
    private mutating func rememberFinal(_ key: String) {
        if finalized.insert(key).inserted { finalOrder.append(key) }
        if finalOrder.count > 512 { finalized.remove(finalOrder.removeFirst()) }
    }
    private static func identity(_ event: [String: Any], _ field: String) throws -> String {
        guard let value = event[field] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.utf8.count <= 256,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw TranslationFailure.invalidEvent }
        return value
    }
    private static func text(_ event: [String: Any], _ field: String) throws -> String {
        guard let value = event[field] as? String, value.utf16.count <= 24_000 else { throw TranslationFailure.invalidEvent }; return value
    }
    private static func integer(_ value: Any?, maximum: Double) -> Int64? {
        // JSONDecoder's numeric contract rejects JSON booleans, unlike NSNumber
        // bridging. This stays identical on Apple and Windows Foundation.
        guard let number = value as? NSNumber, let bytes = try? JSONSerialization.data(withJSONObject: [number]),
              let decoded = try? JSONDecoder().decode([Double].self, from: bytes), let d = decoded.first else { return nil }
        return d.isFinite && d >= 0 && d <= maximum && d.rounded(.towardZero) == d ? Int64(d) : nil
    }
    private static func language(_ value: String) -> String? {
        TranslationSourceClassifier.normalizedLanguage(value)
    }
    /// A missing field is unknown; a present malformed or mismatched field is an
    /// error. Never coerce strings/booleans to negotiated rates or modalities.
    private func validateEcho(_ event: [String: Any]) throws {
        func node(_ path: [String]) throws -> Any? {
            var current: Any = event
            for name in path {
                guard let object = current as? [String: Any] else { throw TranslationFailure.negotiationMismatch }
                guard let next = object[name] else { return nil }; current = next
            }
            return current
        }
if let source = configuration.sourceLanguage {
for (path, expected) in [(["session", "translation", "language"], configuration.targetLanguage),
(["session", "input_audio_transcription", "language"], TranslationConfiguration.transcriptionLanguage(source)),
(["session", "turn_detection", "type"], "server_vad"),
(["session", "input_audio_format"], "pcm")] {
if let value = try node(path), value as? String != expected { throw TranslationFailure.negotiationMismatch }
}
if let value = try node(["session", "sample_rate"]), Self.integer(value, maximum: 192_000) != 16_000 { throw TranslationFailure.negotiationMismatch }
if let value = try node(["session", "modalities"]), value as? [String] != ["text"] { throw TranslationFailure.negotiationMismatch }
return
}
        for (path, expected) in [(["session", "audio", "input", "turn_detection", "type"], configuration.turnDetection.rawValue),
                                 (["session", "audio", "input", "format", "type"], "pcm"),
                                 (["session", "audio", "output", "format", "type"], "pcm"),
                                 (["session", "translation", "language"], configuration.targetLanguage)] {
            if let value = try node(path), value as? String != expected { throw TranslationFailure.negotiationMismatch }
        }
        for (direction, expected) in [("input", 16_000), ("output", 24_000)] {
            if let value = try node(["session", "audio", direction, "format", "sample_rate"]), Self.integer(value, maximum: 192_000) != Int64(expected) { throw TranslationFailure.negotiationMismatch }
        }
        if let raw = try node(["session", "output_modalities"]) {
            guard let modalities = raw as? [String], modalities == ["text"] else { throw TranslationFailure.negotiationMismatch }
        }
    }
}

public enum TranslationInputPolicy {
    public static func shouldGate(suppressDuringOutput: Bool, buffered: Bool, ownOutput: Bool, otherOutput: Bool) -> Bool {
        suppressDuringOutput && !buffered && (ownOutput || otherOutput)
    }
    public static func frame(_ pcm: Data, gated: Bool, continuousClock: Bool) -> Data? {
        gated ? (continuousClock ? Data(repeating: 0, count: pcm.count) : nil) : pcm
    }
}
