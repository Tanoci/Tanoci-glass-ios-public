@preconcurrency import AVFoundation
import Foundation
import TanosiCore

#if canImport(FirebaseAuth) && canImport(FirebaseFunctions)
import FirebaseAuth
import FirebaseFunctions
#endif

@MainActor enum ChirpVoiceStyle: String, CaseIterable {
    case female, male

    var title: String { self == .male ? "남성 보이스" : "여성 보이스" }

    static func selected() -> Self {
        #if canImport(FirebaseAuth)
        guard let uid = Auth.auth().currentUser?.uid, !uid.isEmpty,
              let value = UserDefaults.standard.string(forKey: "tanosi.chirp.voice.\(uid)") else { return .female }
        return Self(rawValue: value) ?? .female
        #else
        return .female
        #endif
    }

    func save() {
        #if canImport(FirebaseAuth)
        guard let uid = Auth.auth().currentUser?.uid, !uid.isEmpty else { return }
        UserDefaults.standard.set(rawValue, forKey: "tanosi.chirp.voice.\(uid)")
        #endif
    }
}

@MainActor enum ChirpSpeech {
    /// The server's per-user request limit; retrying at once only spends more of it.
    nonisolated static func isRateLimited(_ error: Error) -> Bool {
#if canImport(FirebaseFunctions)
        let value = error as NSError
        return value.domain == FunctionsErrorDomain && value.code == FunctionsErrorCode.resourceExhausted.rawValue
#else
        return false
#endif
    }
    static func synthesize(_ text: String, language: String = "ko", voiceStyle: ChirpVoiceStyle? = nil) async throws -> Data {
#if canImport(FirebaseAuth) && canImport(FirebaseFunctions)
        guard Auth.auth().currentUser != nil else { throw VoiceFailure.accessDenied }
        let languageCode = ["ko": "ko-KR", "en": "en-US", "ja": "ja-JP", "zh": "cmn-CN",
                            "es": "es-ES", "de": "de-DE", "fr": "fr-FR", "it": "it-IT",
                            "pt": "pt-BR", "ru": "ru-RU", "pl": "pl-PL", "vi": "vi-VN", "th": "th-TH", "id": "id-ID",
                            // #406: Arabic and Urdu use the locales Google's Chirp voices are published under.
                            "ar": "ar-XA", "tr": "tr-TR", "hi": "hi-IN", "ms": "ms-MY", "nl": "nl-NL", "ur": "ur-IN",
                            "nb": "nb-NO", "sv": "sv-SE", "da": "da-DK", "he": "he-IL", "fi": "fi-FI", "is": "is-IS",
                            "cs": "cs-CZ", "fil": "fil-PH"][language] ?? "ko-KR"
        let selectedStyle = voiceStyle ?? ChirpVoiceStyle.selected()
        var pcm = Data()
        for chunk in chunks(text) {
            try Task.checkCancellation()
            let callable = Functions.functions(region: "asia-northeast3").httpsCallable("chirpTts")
            callable.timeoutInterval = 30
            var request: [String: Any] = ["text": chunk, "languageCode": languageCode]
            request["voiceStyle"] = selectedStyle.rawValue
            let result = try await callable.call(request)
            guard let response = result.data as? [String: Any],
                  let encoded = response["pcm"] as? String,
                  let data = Data(base64Encoded: encoded), !data.isEmpty, data.count.isMultiple(of: 2),
                  pcm.count + data.count <= 8_000_000 else { throw VoiceFailure.invalidProtocol }
            pcm.append(data)
        }
        guard !pcm.isEmpty else { throw VoiceFailure.invalidProtocol }
        return pcm
#else
        throw VoiceFailure.configuration
#endif
    }

    private static func chunks(_ text: String) -> [String] {
        var result: [String] = [], chunk = "", byteCount = 0
        for scalar in text.unicodeScalars {
            let width = scalar.utf8.count
            if byteCount + width > 4_000 {
                result.append(chunk); chunk = ""; byteCount = 0
            }
            chunk.unicodeScalars.append(scalar); byteCount += width
        }
        if !chunk.isEmpty { result.append(chunk) }
        return result
    }
}

/// Plays walking cues synthesized through Google Chirp 3 HD.
@MainActor final class WalkingSpeech: WalkingSpeaking {
    var onFailure: (@MainActor () -> Void)?
    private let gate: WalkingAudioGate
    private var work: Task<Void, Never>?
private var prepared: (text: String, task: Task<Data, Error>)?
    private var revision = UUID()
    private var closed = false
    private var player: AVAudioPlayer?
    private var systemSpeech: AVSpeechSynthesizer?
    private var observers: [NSObjectProtocol] = []

    init(gate: WalkingAudioGate) { self.gate = gate }

    func speakLatest(_ text: String, completion: @escaping @MainActor () -> Void) {
enqueue(text, prepared: nil, completion: completion)
}
func speakStartupStatus(completion: @escaping @MainActor () -> Void) {
enqueue("경로를 준비하고 있어요.", prepared: nil, completion: completion)
}
func speakWaitingStatus() {
        let text = "잠시만 더 기다려 주세요."
        enqueue(text, prepared: Task { try await synthesize(text) }, completion: {})
}
func prepareLatest(_ text: String) {
guard !closed, !text.isEmpty, text.utf16.count <= 800 else { return }
if prepared?.text == text { return }
prepared?.task.cancel()
let task = Task {
return try await synthesize(text)
}
prepared = (text, task)
}
func speakPreparedLatest(_ text: String, completion: @escaping @MainActor () -> Void) {
guard let prepared, prepared.text == text else { speakLatest(text, completion: completion); return }
self.prepared = nil
enqueue(text, prepared: prepared.task, completion: completion)
}
func prepareOpeningAndBriefing(_ briefingText: String, briefingSpeaker: WalkingSpeech) {
let greeting = "안내를 시작합니다."
guard !briefingText.isEmpty, (greeting + " " + briefingText).utf16.count <= 800 else { return }
if prepared?.text != greeting { prepareLatest(greeting) }
if briefingSpeaker.prepared?.text != briefingText { briefingSpeaker.prepareLatest(briefingText) }
}
    func speakOpeningAndBriefing(_ briefingText: String, briefingSpeaker: WalkingSpeech,
                                 onAudioReady: @escaping @MainActor () -> Void,
                                 completion: @escaping @MainActor () -> Void) {
        let greeting = "안내를 시작합니다."
        guard !briefingText.isEmpty, (greeting + " " + briefingText).utf16.count <= 800 else {
            onFailure?(); return
        }
prepareOpeningAndBriefing(briefingText, briefingSpeaker: briefingSpeaker)
guard let openingTask = prepared?.task, briefingSpeaker.prepared?.task != nil else {
            onFailure?(); return
        }
        enqueue(greeting, prepared: openingTask, playbackRate: 1.03,
                onAudioReady: onAudioReady) { [weak briefingSpeaker] in
            guard let briefingSpeaker else { return }
            briefingSpeaker.speakPreparedLatest(briefingText, completion: completion)
        }
    }
private func enqueue(_ text: String, prepared: Task<Data, Error>?,
                     playbackRate: Float = 1.08,
                     onAudioReady: (@MainActor () -> Void)? = nil,
                     completion: @escaping @MainActor () -> Void) {
        guard !closed, !text.isEmpty, text.utf16.count <= 800 else { return }
if prepared == nil { stop() }
else { revision = UUID(); work?.cancel(); player?.stop() }
        let ticket = revision, previous = work
        work = Task { [self] in
            await previous?.value
            guard revision == ticket, !closed, !Task.isCancelled else { return }
let pcm: Data
do {
if let prepared { pcm = try await prepared.value }
else { pcm = try await synthesize(text) }
}
            catch is CancellationError { return }
catch {
    if prepared != nil, let retried = try? await synthesize(text) { pcm = retried }
    else {
        let played = await playSystemSpeech(text, ticket: ticket)
        guard revision == ticket, !closed, !Task.isCancelled else { return }
        work = nil
        if played { completion() } else { onFailure?() }
        return
    }
}
            guard revision == ticket, !closed, !Task.isCancelled else { return }
onAudioReady?()
            let requestedAt = WalkingClock.seconds
            var lease: WalkingAudioGate.Reservation?
            while lease == nil && WalkingClock.seconds - requestedAt < 5 {
                lease = gate.reserve()
                if lease == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                guard revision == ticket, !closed, !Task.isCancelled else {
                    if let lease { gate.release(lease) }
                    return
                }
            }
guard let lease else { if revision == ticket, !closed { onFailure?() }; return }
            installObservers(ticket: ticket)
            let audio = AVAudioSession.sharedInstance()
            var activated = false
            var delivered = false
            do {
                try Task.checkCancellation()
                guard revision == ticket else { throw CancellationError() }
                if !lease.usesConversationSession {
                    try audio.setCategory(.playback, mode: .voicePrompt,
                        options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
                    try audio.setActive(true)
                    activated = true
                }
let output = try AVAudioPlayer(data: Self.wave(Self.amplified(pcm)))
output.enableRate = true
output.rate = playbackRate
output.volume = 1
                player = output
                guard output.play() else { throw VoiceFailure.audioUnavailable }
                let deadline = WalkingClock.seconds + 100
                while output.isPlaying {
                    try Task.checkCancellation()
                    guard revision == ticket, WalkingClock.seconds < deadline else { throw VoiceFailure.timeout }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                delivered = true
            } catch is CancellationError { }
            catch { if revision == ticket, !closed { onFailure?() } }
            player?.stop()
            player = nil
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers = []
            if activated {
                for attempt in 0..<3 {
                    do { try audio.setActive(false, options: .notifyOthersOnDeactivation); break }
                    catch {
                        if !delivered { onFailure?() }
                        guard attempt < 2, !Task.isCancelled else { break }
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                }
            }
            if lease.usesConversationSession {
                await Task { try? await Task.sleep(nanoseconds: 250_000_000) }.value
            }
            gate.release(lease)
            guard revision == ticket, !closed, !Task.isCancelled else { return }
            work = nil
            if delivered { completion() }
        }
    }

    private func playSystemSpeech(_ text: String, ticket: UUID) async -> Bool {
        guard let voice = AVSpeechSynthesisVoice(language: "ko-KR") else { return false }
        var lease: WalkingAudioGate.Reservation?
        let deadline = WalkingClock.seconds + 5
        while lease == nil, WalkingClock.seconds < deadline {
            lease = gate.reserve()
            if lease == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard revision == ticket, !Task.isCancelled else { return false }
        }
        guard let lease else { return false }
        defer { gate.release(lease) }
        let synth = AVSpeechSynthesizer()
        systemSpeech = synth
        defer { synth.stopSpeaking(at: .immediate); systemSpeech = nil }
        let audio = AVAudioSession.sharedInstance()
        if !lease.usesConversationSession {
            do {
                try audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                try audio.setActive(true)
            } catch { return false }
        }
        defer {
            if !lease.usesConversationSession {
                try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        synth.speak(utterance)
        try? await Task.sleep(nanoseconds: 150_000_000)
        let speechDeadline = WalkingClock.seconds + 90
        while synth.isSpeaking {
            guard revision == ticket, !Task.isCancelled, WalkingClock.seconds < speechDeadline else { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return revision == ticket && !Task.isCancelled
    }

    func stop() {
        revision = UUID()
        work?.cancel()
        systemSpeech?.stopSpeaking(at: .immediate)
        systemSpeech = nil
prepared?.task.cancel(); prepared = nil
        player?.stop()
    }

    func close() async { closed = true; stop(); await work?.value; work = nil }

    private func installObservers(ticket: UUID) {
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] notice in
            guard let raw = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            Task { @MainActor in guard let self, self.revision == ticket else { return }; self.onFailure?(); self.stop() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] notice in
            guard let raw = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
            Task { @MainActor in guard let self, self.revision == ticket else { return }; self.onFailure?(); self.stop() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.revision == ticket else { return }
                self.onFailure?()
                self.stop()
            }
        })
    }

    private func synthesize(_ text: String) async throws -> Data {
    try await ChirpSpeech.synthesize(text)
}
private static func wave(_ pcm: Data) -> Data {
        var data = Data()
        func append(_ value: UInt32) {
            let value = value.littleEndian
            withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(pcm.count + 36))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(16)
        data.append(contentsOf: [1, 0, 1, 0])
        append(24_000)
        append(48_000)
        data.append(contentsOf: [2, 0, 16, 0])
        data.append(contentsOf: "data".utf8)
        append(UInt32(pcm.count))
        data.append(pcm)
        return data
    }

    private static func amplified(_ pcm: Data) -> Data {
        var samples = pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        for index in samples.indices {
            let sample = Int32(samples[index])
            samples[index] = Int16(clamping: sample * 2 * 32_767 / (32_767 + abs(sample)))
        }
        return samples.withUnsafeBytes { Data($0) }
    }

}
