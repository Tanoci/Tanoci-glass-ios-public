import Foundation

public enum TranslationRoutingWarning: Equatable, Sendable {
    case source(TranslationSourceWarningCode)
    case suppressedNonKorean, wearerRestartFailed
}
public struct RoutedTranslationTurn: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let fromWearer: Bool
    public let sourceText: String
    public let translatedText: String
    public let audioPCM: Data?
}

/// Android ordinary interpretation's two-lane event composition. No sockets or
/// input capture here: the session owner admits only its current connection.
@MainActor public final class TranslationRouter {
    private struct Key: Hashable { let wearer: Bool; let id: String }
    public private(set) var closed = false
    public private(set) var activeDirection: Bool?
    /// When the glasses microphone last gave Korean the wearer is saying (#408).
    private var lastWearerSpeechAt: Int64?
    /// After the wearer's last recognized words, the phone microphone stays closed to the partner lane this long.
    public static let wearerSpeechHoldMilliseconds: Int64 = 1_000
    public private(set) var failure: VoiceFailure?
    public private(set) var wearerEpoch: TranslationWearerEpoch
    public let partnerToken = UUID()
    public private(set) var wearerText = TranslationTranscript()
    public private(set) var partnerText = TranslationTranscript()
    /// Turn IDs (as in `turns`) taken back after being shown, so a history already copied
    /// from `turns` can drop them too. Bounded; IDs are unique per session.
    public private(set) var discardedTurnIDs: [String] = []
    private func discardPartnerResponse(_ response: String) {
        partnerText.discard(responseID: response)
        discardedTurnIDs.append("p:" + response)
        if discardedTurnIDs.count > 200 { discardedTurnIDs.removeFirst(discardedTurnIDs.count - 200) }
    }
    public var onChange: (@MainActor () -> Void)?
    public var onFailure: (@MainActor (VoiceFailure) -> Void)?
    public var onWarning: (@MainActor (TranslationRoutingWarning) -> Void)?
    private var order: [Key] = []
    private var recordedAudio: [Key: Data] = [:]
    private var audioOrder: [Key] = []
    private var completedAudio: Set<Key> = []
    private var wearerAdmission = TranslationSourceAdmission(wearer: true)
    private var partnerAdmission: TranslationSourceAdmission
    private var wearerLanguage: TranslationLanguageGate
    private var partnerLanguage = TranslationLanguageGate(wearer: false)
 private var koreanSpeech = TranslationKoreanSpeechGate(waitForFinalTranscript: false)
    private var echo = TranslationPlaybackEchoGuard()
    private var sourceWarnings = TranslationSourceWarnings()
    private let speaker: @MainActor (TranslationOutputRoute) throws -> any TranslationPhysicalSpeaker
    private let clock: @MainActor () -> Int64
    private let outputTail: UInt64
    private var wearerSpeechRelease: Task<Void, Never>?
    private lazy var output: TranslationOutputQueue = TranslationOutputQueue(factory: speaker,
        onFailure: { [weak self] _ in self?.reportFailure(.audioUnavailable) },
        onPlayback: { [weak self] route, id, audible in
            guard let self, !closed else { return }
            echo.playback(phone: route == .phone, responseID: id, audible: audible, nowMilliseconds: clock())
        }, tailNanoseconds: outputTail)

    /// Korean heard by the phone microphone itself; nil leaves partner translations as they are.
    private let ambient: TranslationAmbientSpeechFilter?

    public init(initiallyWearerEnabled: Bool = true, partnerLanguage: String? = nil,
                speaker: @escaping @MainActor (TranslationOutputRoute) throws -> any TranslationPhysicalSpeaker,
                clock: @escaping @MainActor () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) },
                outputTailNanoseconds: UInt64 = 120_000_000, ambient: TranslationAmbientSpeechFilter? = nil) {
        self.ambient = ambient
        wearerEpoch = TranslationWearerEpoch(initiallyEnabled: initiallyWearerEnabled)
        wearerLanguage = TranslationLanguageGate(wearer: true, targetLanguage: partnerLanguage)
        partnerAdmission = TranslationSourceAdmission(wearer: false, selectedLanguage: partnerLanguage, requireFinalSource: !initiallyWearerEnabled)
        self.speaker = speaker; self.clock = clock; outputTail = outputTailNanoseconds
    }
    public var turns: [RoutedTranslationTurn] {
        let a = Dictionary(uniqueKeysWithValues: wearerText.recordableTurns.map { ($0.id, $0) })
        let b = Dictionary(uniqueKeysWithValues: partnerText.recordableTurns.map { ($0.id, $0) })
        let pending = Dictionary(uniqueKeysWithValues: wearerText.pendingSourceTurns.map { (Key(wearer: true, id: "source:\($0.id)"), $0) } +
            partnerText.pendingSourceTurns.map { (Key(wearer: false, id: "source:\($0.id)"), $0) })
        return order.compactMap { key -> RoutedTranslationTurn? in
            guard let turn = (key.wearer ? a : b)[key.id] ?? pending[key] else { return nil }
            return RoutedTranslationTurn(id: "\(key.wearer ? "w" : "p"):\(key.id)", fromWearer: key.wearer,
                sourceText: turn.sourceText, translatedText: turn.translatedText,
                audioPCM: completedAudio.contains(key) ? recordedAudio[key] : nil)
        }
    }
    public func current(wearer: Bool, token: UUID) -> Bool {
        !closed && failure == nil && (wearer ? wearerEpoch.current(token) : token == partnerToken)
    }
    @discardableResult public func setWearerEnabled(_ value: Bool) -> Bool {
        guard !closed, failure == nil, wearerEpoch.change(value) else { return false }
        let token = wearerEpoch.token
        output.cancelLane(.phone)
        wearerSpeechRelease?.cancel(); wearerSpeechRelease = nil; output.releaseGlasses(); endWearerHold()
        wearerAdmission.close(); wearerAdmission = TranslationSourceAdmission(wearer: true)
        wearerLanguage = TranslationLanguageGate(wearer: true, targetLanguage: partnerAdmission.selectedLanguage)
        if let code = sourceWarnings.retired(wearer: true) { onWarning?(.source(code)) }
        guard wearerEpoch.token == token, !closed, failure == nil else { return true }
        consume(partnerAdmission.updatePolicy(requireFinalSource: !value), wearer: false)
        onChange?(); return true
    }
    public func setAudible(_ value: Bool) { guard !closed else { return }; output.mute(!value) }
    /// The wearer is speaking Korean now: the glasses microphone recognized their words within the hold.
    /// The phone microphone hears the wearer too, and the partner lane, fixed to the partner's language, turned
    /// that Korean into made-up sentences ("그런 건 없어요") shown as the partner's (#408).
    public var wearerIsSpeaking: Bool {
        guard let last = lastWearerSpeechAt else { return false }
        return clock() - last < Self.wearerSpeechHoldMilliseconds
    }
    public func receive(wearer: Bool, token: UUID, event: TranslationEvent, eventScope: UUID? = nil) {
        guard current(wearer: wearer, token: token) else { return }
        // Scope ALL exact edges together. A provider may reuse IDs after OFF→ON;
        // that must not join the old socket's text or terminal output tombstones.
        let event = scoped(event, token: eventScope ?? token)
        if wearer {
            // The glasses microphone also hears the partner, so voice activity alone must not
            // pause the partner's speech: that held every sentence until the partner stopped.
            // Speech pauses only while the wearer's words are actually being translated.
            if case .speechStopped = event, wearerSpeechRelease != nil, let started = wearerHoldStartedAt {
                let remaining = max(0, started + Self.wearerHoldLimitMilliseconds - clock())
                scheduleWearerSpeechRelease(after: UInt64(min(1_000, remaining)) * 1_000_000)
            }
        }
        let now = clock()
        echo.input(phone: !wearer, event: event, nowMilliseconds: now)
        echo.output(phone: wearer, event: event)
 let replay = echo.matches(phone: !wearer, source: event, nowMilliseconds: now) ||
 (!wearer && echo.matchesWearerTranslation(source: event, nowMilliseconds: now))
        let actions = wearer ? wearerAdmission.route(event, nowMilliseconds: now, playbackEcho: replay)
            : partnerAdmission.route(event, nowMilliseconds: now, playbackEcho: replay)
#if DEBUG
        if !wearer, partnerAdmission.selectedLanguage == "en" {
            switch event {
            case .source(let id, _, let final, let language, _):
                NSLog("[Translation] English source item=%@ final=%@ language=%@ admitted=%@ echo=%@",
                      id, String(final), language ?? "missing",
                      String(actions.contains { if case .deliver(.source(_, _, _, _, _)) = $0 { return true }; return false }), String(replay))
            case .sourceLinked(let source, let output):
                NSLog("[Translation] English source link source=%@ output=%@", source, output)
            case .responseLinked(let response, let output):
                NSLog("[Translation] Korean response link response=%@ output=%@", response, output)
            case .translated(let response, let item, let text, let final, _, _):
                NSLog("[Translation] Korean translation response=%@ item=%@ chars=%ld final=%@ delivered=%@",
                      response, item, text.count, String(final),
                      String(actions.contains { if case .deliver(.translated(_, _, _, _, _, _)) = $0 { return true }; return false }))
            case .responseDone(let response, let status):
                NSLog("[Translation] Korean completion response=%@ status=%@ delivered=%@",
                      response, String(describing: status),
                      String(actions.contains { if case .deliver(.responseDone(_, _)) = $0 { return true }; return false }))
            default: break
            }
        }
#endif
        consume(actions, wearer: wearer)
    }
    /// The session calls this on a monotonic timer even when the server is quiet.
    public func advance() {
        guard !closed else { return }
        consume(wearerAdmission.advance(nowMilliseconds: clock()), wearer: true)
        consume(partnerAdmission.advance(nowMilliseconds: clock()), wearer: false)
        let queue = output
        speechActions(koreanSpeech.advance(nowMilliseconds: clock(), sink: { Self.sink($0, into: queue) }))
    }
    public func finishPending() {
        guard !closed else { return }
        consume(wearerAdmission.finishPending(), wearer: true)
        consume(partnerAdmission.finishPending(), wearer: false)
    }
    public func drainOutput() async throws { try await output.drain() }
    /// Longest the partner's speech waits for the wearer in one stretch. Past it, the
    /// partner's sentences play even if wearer-lane text keeps arriving.
    static let wearerHoldLimitMilliseconds: Int64 = 8_000
    private var wearerHoldStartedAt: Int64?
    /// Set once a stretch reached the limit; cleared when the wearer's response ends.
    private var wearerHoldCapped = false
    private func holdGlassesForWearer(_ queue: TranslationOutputQueue) {
        let now = clock()
        let started = wearerHoldStartedAt ?? now
        wearerHoldStartedAt = started
        let remaining = started + Self.wearerHoldLimitMilliseconds - now
        guard !wearerHoldCapped, remaining > 0 else {
            // The limit is reached: let the partner's speech play now.
            wearerHoldCapped = true
            wearerSpeechRelease?.cancel(); wearerSpeechRelease = nil
            queue.releaseGlasses()
            return
        }
        queue.holdGlasses()
        // The release never lands past the limit.
        scheduleWearerSpeechRelease(after: UInt64(min(1_000, remaining)) * 1_000_000)
    }
    private func endWearerHold() { wearerHoldStartedAt = nil; wearerHoldCapped = false }
    /// Synchronous abort boundary; physical release is awaited by close below.
    private func scheduleWearerSpeechRelease(after delay: UInt64 = 1_000_000_000) {
        wearerSpeechRelease?.cancel()
        wearerSpeechRelease = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard let self, !self.closed else { return }
            self.output.releaseGlasses()
            self.wearerSpeechRelease = nil
            // A release that lands on the limit caps this stretch; an earlier one ends it.
            if let started = self.wearerHoldStartedAt,
               self.clock() - started >= Self.wearerHoldLimitMilliseconds { self.wearerHoldCapped = true }
            if !self.wearerHoldCapped { self.wearerHoldStartedAt = nil }
        }
    }
    public func seal() {
        wearerSpeechRelease?.cancel(); wearerSpeechRelease = nil
        closed = true
        wearerAdmission.close(); partnerAdmission.close(); koreanSpeech.close(); echo.clear()
        sourceWarnings = .init()
        output.cancelLane(.phone); output.cancelLane(.glasses)
    }
    public func close() async {
        seal()
        await output.close()
    }
    public func clearHistory() {
        wearerText.clear(); partnerText.clear(); order = []; recordedAudio = [:]; audioOrder = []; completedAudio = []; activeDirection = nil; onChange?()
    }
    private func consume(_ actions: [TranslationAdmissionAction], wearer: Bool) {
        let token = wearer ? wearerEpoch.token : partnerToken
        for action in actions {
            // Warning/UI callbacks may synchronously retire and reopen a lane.
            // Remaining actions from the retired admission must not resolve it.
            guard current(wearer: wearer, token: token) else { return }
            switch action {
            case .deliver(let event): deliver(event, wearer: wearer)
            case .waiting: break
            case .unresolvedAudio(let reason):
                if let code = sourceWarnings.unresolved(wearer: wearer, code: reason) { onWarning?(.source(code)) }
            case .resolvedAudio:
                if let code = sourceWarnings.resolved(wearer: wearer) { onWarning?(.source(code)) }
            }
        }
    }
    private func deliver(_ incoming: TranslationEvent, wearer: Bool) {
        var event = incoming
        if !wearer, case .translated(let response, let item, let text, let final, let spoken, let speaker) = event {
            // The partner model translates audio, so Korean said nearby can join a translation that
            // its English source left out. Remove those sentences like the wearer's own speech.
            let withoutWearer = echo.removingWearerSpeechSuffix(from: text, nowMilliseconds: clock())
            let filtered = ambient?.removingAmbientSentences(from: withoutWearer, responseID: response, final: final) ?? withoutWearer
            // Ambient Korean can open a response that goes on to translate the partner: until the
            // response is final, skip this update instead of cancelling everything that follows.
            if filtered.isEmpty, !withoutWearer.isEmpty, !final { return }
            if filtered != text {
                if filtered.isEmpty {
                    let queue = output
                    speechActions(koreanSpeech.suppress(response, sink: { Self.sink($0, into: queue) }))
                    // Nearby Korean only: take back what was shown of it, and its source line.
                    discardPartnerResponse(response)
                    record(.responseDone(responseID: response, status: .cancelled), wearer: false)
                    return
                }
                event = .translated(responseID: response, itemID: item, text: filtered, final: final, audioTranscript: spoken, speakerID: speaker)
            }
        }
        let admitted = wearer ? wearerLanguage.admit(event) : partnerLanguage.admit(event)
        let queue = output
        if wearer, !admitted, case .translated(let id, _, _, _, _, _) = event {
            queue.responseDone(route: .phone, responseID: id, status: .cancelled)
            record(.responseDone(responseID: id, status: .failed), wearer: true)
        }
 if wearer, admitted, case .source(_, let text, _, _, _) = event {
 if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lastWearerSpeechAt = clock() }
 echo.rememberWearerSpeech(text, nowMilliseconds: clock())
 partnerText.removeWearerSpeechSuffix(using: echo, nowMilliseconds: clock())
 }
 if wearer, admitted, case .translated(_, _, let text, _, _, _) = event {
 echo.rememberWearerTranslation(text, nowMilliseconds: clock())
 }
 if !wearer, admitted,
 case .translated(let id, _, let text, let final, let spoken, _) = event,
 !final, spoken, !koreanSpeech.isApproved(id),
 echo.matchesWearerSpeech(text, nowMilliseconds: clock()) {
 speechActions(koreanSpeech.suppress(id, sink: { Self.sink($0, into: queue) }))
 discardPartnerResponse(id)
 record(.responseDone(responseID: id, status: .cancelled), wearer: false)
 return
 }
        if !wearer {
            speechActions(koreanSpeech.observe(event, sourceAdmitted: admitted, nowMilliseconds: clock(), sink: { Self.sink($0, into: queue) }))
        }
        guard admitted, !closed else { return }
        switch event {
        case .audio(let id, _, let pcm):
            let key = Key(wearer: wearer, id: id)
            if recordedAudio[key] == nil {
                recordedAudio[key] = Data(); audioOrder.append(key)
                if audioOrder.count > 20 {
                    let retired = audioOrder.removeFirst()
                    recordedAudio.removeValue(forKey: retired)
                    completedAudio.remove(retired)
                }
            }
            if recordedAudio[key, default: Data()].count + pcm.count <= 1_440_000 {
                recordedAudio[key, default: Data()].append(pcm)
            }
            if wearer {
                // A full output drops this sentence's speech only; interpretation goes on.
                if !queue.append(route: .phone, responseID: id, pcm: pcm) {
                    queue.responseDone(route: .phone, responseID: id, status: .failed)
                }
            } else {
                let result = koreanSpeech.append(responseID: id, pcm: pcm, nowMilliseconds: clock(), sink: { Self.sink($0, into: queue) })
                speechActions(result.actions)
            }
        case .responseDone(let id, let status):
            completedAudio.insert(Key(wearer: wearer, id: id))
            if wearer {
                queue.responseDone(route: .phone, responseID: id, status: status)
                wearerSpeechRelease?.cancel(); wearerSpeechRelease = nil; queue.releaseGlasses(); endWearerHold()
                record(event, wearer: true)
            }
            else {
                speechActions(koreanSpeech.responseDone(id, status: status, nowMilliseconds: clock(), sink: { Self.sink($0, into: queue) }))
                if status != .completed || koreanSpeech.isApproved(id) {
                    record(event, wearer: false)
                }
            }
        case .translated(_, _, let text, _, _, _):
            activeDirection = wearer
            if wearer {
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { holdGlassesForWearer(queue) }
                record(event, wearer: true)
            }
            else {
                // Keep every provider translation visible. Language-quality
                // checks may gate speech playback, but must not hide captions
                // that contain names, borrowed words, or mixed-language text.
                record(event, wearer: false)
            }
        case .source:
            activeDirection = wearer
            record(event, wearer: wearer)
        case .audioDone(let id, _):
            completedAudio.insert(Key(wearer: wearer, id: id))
            record(event, wearer: wearer)
        default: record(event, wearer: wearer)
        }
    }
    private static func sink(_ value: TranslationSpeechOutput, into queue: TranslationOutputQueue) -> Bool {
        switch value {
        case .pcm(let id, let data):
            // A full output drops this sentence's speech only. Reporting it as accepted keeps the
            // speech gate working; a refused sink would stop all later partner speech.
            if !queue.append(route: .glasses, responseID: id, pcm: data) {
                queue.responseDone(route: .glasses, responseID: id, status: .failed)
            }
            return true
        case .responseDone(let id, let status): queue.responseDone(route: .glasses, responseID: id, status: status); return true
        }
    }
    private func speechActions(_ actions: [TranslationSpeechAction]) {
        for action in actions {
            guard !closed else { return }
            switch action {
            case .approved(let event):
                if case .translated(let id, _, _, _, _, _) = event,
                   !partnerText.recordableTurns.contains(where: { $0.id == id }) {
                    record(event, wearer: false)
                }
                if case .translated(let id, _, _, _, _, _) = event, let status = koreanSpeech.completedStatus(id) {
                    record(.responseDone(responseID: id, status: status), wearer: false)
                }
            case .revoked(let id): record(.responseDone(responseID: id, status: .cancelled), wearer: false)
            case .suppressedNonKoreanAudio: onWarning?(.suppressedNonKorean)
            case .outputFailure:
                // The gate's own buffer filled up. Start a fresh gate and drop the waiting glasses
                // speech instead of rebuilding the whole interpretation session.
                #if DEBUG
                NSLog("[Translation] partner speech gate overflowed; restarting it without ending the session")
                #endif
                koreanSpeech.close(); koreanSpeech = TranslationKoreanSpeechGate(waitForFinalTranscript: false)
                output.cancelLane(.glasses)
                return
            }
        }
    }
    private func record(_ event: TranslationEvent, wearer: Bool) {
        if wearer { wearerText.accept(event) } else { partnerText.accept(event) }
        if !wearer {
            switch event {
            case .translated, .source, .sourceLinked, .responseLinked:
                partnerText.removeWearerSpeechSuffix(using: echo, nowMilliseconds: clock())
            default: break
            }
        }
        if case .source(let id, _, _, _, _) = event {
            let key = Key(wearer: wearer, id: "source:\(id)")
            if !order.contains(key) { order.append(key) }
            if order.count > 100 { order.removeFirst() }
        } else if case .translated(let id, _, _, _, _, _) = event {
            let key = Key(wearer: wearer, id: id)
            if !order.contains(key) { order.append(key) }
            if order.count > 100 { order.removeFirst() }
        } else if case .source(let id, let text, true, _, _) = event,
                  text.contains(where: { !$0.isWhitespace }) {
            let key = Key(wearer: wearer, id: TranslationTranscript.sourceTurnID(id))
            if !order.contains(key) { order.append(key) }
            if order.count > 100 { order.removeFirst() }
        } else if case .responseDone(let id, .completed) = event {
            let key = Key(wearer: wearer, id: id)
            if !order.contains(key) { order.append(key) }
            if order.count > 100 { order.removeFirst() }
        }
        onChange?()
    }
    private func reportFailure(_ value: VoiceFailure) {
        guard !closed, failure == nil else { return }
        failure = value; output.cancelLane(.phone); output.cancelLane(.glasses); onFailure?(value)
    }
    private func scoped(_ event: TranslationEvent, token: UUID) -> TranslationEvent {
        func id(_ value: String) -> String { value.isEmpty ? "" : token.uuidString + ":" + value }
        switch event {
        case .speechStarted(let item, let speaker): return .speechStarted(itemID: id(item), speakerID: speaker)
        case .boundary(let kind, let item, let time): return .boundary(kind, itemID: id(item), offsetMilliseconds: time)
        case .sourceLinked(let source, let output): return .sourceLinked(sourceID: id(source), outputID: id(output))
        case .responseLinked(let response, let output): return .responseLinked(responseID: id(response), outputID: id(output))
        case .source(let item, let text, let final, let language, let speaker): return .source(itemID: id(item), text: text, final: final, language: language, speakerID: speaker)
        case .translated(let response, let item, let text, let final, let audio, let speaker): return .translated(responseID: id(response), itemID: id(item), text: text, final: final, audioTranscript: audio, speakerID: speaker)
        case .audio(let response, let item, let pcm): return .audio(responseID: id(response), itemID: id(item), pcm24k: pcm)
        case .audioDone(let response, let item): return .audioDone(responseID: id(response), itemID: id(item))
        case .responseDone(let response, let status): return .responseDone(responseID: id(response), status: status)
        default: return event
        }
    }
}
