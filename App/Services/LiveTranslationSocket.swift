import Foundation
import TanosiCore

/// One directional LiveTranslate connection. Audio ownership, direction/language
/// admission, and physical playback receipts belong to the two-lane coordinator.
/// A connection never reconnects automatically or replays previously sent PCM.
@MainActor final class LiveTranslationSocket: TranslationConnection {
    enum Phase { case idle, preparing, active, finishing }
    private(set) var phase: Phase = .idle
    private let broker: AIAccessBroker
    private var protocolState: LiveTranslateProtocol?
private var chirpEnabled = false
private var targetLanguage = "ko"
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var speechTask: Task<Void, Never>?
    /// #408: tells the owner when sentence speech keeps failing (true) and when it works again (false).
    /// Captions keep coming from the text events either way, so without this the glasses just went quiet.
    var onSpeechTrouble: (@MainActor (Bool) -> Void)?
    private var speechFailures = 0
    /// A sentence still waiting for its speech this long after it arrived is skipped (its caption stays),
    /// so one slow request cannot leave every later sentence far behind the captions (#408).
    static let staleSpeechSeconds: TimeInterval = 15
/// Each sentence (or clause after a comma) is spoken whole once the provider has confirmed it, while the
/// speaker goes on talking. Unconfirmed (stash) text is never spoken. Spoken letters are tracked so a later provider rewrite is never read twice.
nonisolated private static func makeChunker() -> SpeechSentenceChunker { SpeechSentenceChunker(revisionSafe: true) }
private var sentenceChunker = LiveTranslationSocket.makeChunker()
private var speechWorkCount: [String: Int] = [:]
private var finalSpeechText: [String: (itemID: String, text: String, speakerID: Int?)] = [:]
private var latestSpeechText: [String: (itemID: String, text: String, speakerID: Int?)] = [:]
    private var pendingSpeechResponses = Set<String>()
    private var cancelledSpeechResponses = Set<String>()
    private var deferredSpeechCompletions: [String: TranslationEvent] = [:]
    /// Everything spoken so far per response. Each spoken phrase is reported with this whole text,
    /// so captions, echo and language checks see the sentence as it grows instead of one fragment.
    private var spokenSoFar: [String: String] = [:]
    private var heartbeat: WebSocketHeartbeat?
    // Allow one bounded conversation utterance to queue with network backpressure.
    private var outbound = VoiceSendQueue(limit: 3_000_000, messageLimit: 256)
    private var generation = UUID()
    private var readyWaiter: CheckedContinuation<Void, Error>?
    private var finishWaiter: CheckedContinuation<Void, Error>?
    private var onEvent: (@MainActor (TranslationEvent) -> Void)?
    private var onFailure: (@MainActor (VoiceFailure) -> Void)?

    /// Korean heard nearby by the phone microphone; such sentences are not spoken to the wearer.
    private let ambient: TranslationAmbientSpeechFilter?

    init(configuration: VoiceConfiguration = .read(), ambient: TranslationAmbientSpeechFilter? = nil) {
        broker = AIAccessBroker(configuration: configuration); self.ambient = ambient
    }

    func start(configuration: TranslationConfiguration, installationID: String,
               onEvent: @escaping @MainActor (TranslationEvent) -> Void,
               onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws {
        guard phase == .idle else { throw VoiceFailure.busy }
        generation = UUID(); let ticket = generation
        protocolState = LiveTranslateProtocol(configuration: configuration)
        self.chirpEnabled = configuration.includeAudio
        self.targetLanguage = configuration.targetLanguage
#if DEBUG
        let model = configuration.sourceLanguage == nil ? ServiceContract.translationModel : ServiceContract.fixedSourceTranslationModel
        NSLog("[Translation] opening lane source=%@ target=%@ model=%@", configuration.sourceLanguage ?? "auto", configuration.targetLanguage, model)
#endif
        self.onEvent = onEvent; self.onFailure = onFailure; phase = .preparing
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 25_000_000_000) } catch { return }
            guard let self, generation == ticket, phase == .preparing else { return }
            terminate(.timeout)
        }
        try await withTaskCancellationHandler(operation: {
            do {
                try Task.checkCancellation()
                let access = try await broker.access(installationID: installationID)
                try requireCurrent(ticket)
                let endpoint = configuration.sourceLanguage == nil ? access.translationWebSocketURL : access.fixedSourceTranslationWebSocketURL
                var request = URLRequest(url: endpoint); request.timeoutInterval = 12
                request.setValue(try access.authorization(for: endpoint,
                    now: .init(Int64(Date().timeIntervalSince1970))), forHTTPHeaderField: "Authorization")
                let settings = URLSessionConfiguration.ephemeral
                settings.httpShouldSetCookies = false; settings.urlCredentialStorage = nil; settings.urlCache = nil
                let session = URLSession(configuration: settings, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
                let socket = session.webSocketTask(with: request); socket.maximumMessageSize = 1_500_000
                self.session = session; self.socket = socket
                // Twelve seconds for the WS/session exchange after credential acquisition.
                deadline?.cancel()
                deadline = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
                    guard let self, generation == ticket, phase == .preparing else { return }
                    terminate(.timeout)
                }
                try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                    readyWaiter = waiter; socket.resume()
                    reader = Task { [weak self] in await self?.receive(socket, ticket: ticket) }
                }
                try requireCurrent(ticket)
            } catch {
                if generation == ticket { terminate(error as? VoiceFailure ?? .network) }
                throw error
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in if let self, generation == ticket { cancel() } }
        })
    }

    func send(_ pcm16k: Data) throws {
        guard phase == .active, let state = protocolState else { throw VoiceFailure.invalidProtocol }
        do { try enqueue(state.appendAudio(pcm16k), ticket: generation) }
        catch { let failure = error as? VoiceFailure ?? .invalidProtocol; terminate(failure); throw failure }
    }

    /// Queues session.finish after every accepted frame and waits for the server's
    /// tail result. Callers stop capture before invoking this method.
    func finish() async throws {
        if phase == .idle { return }
        guard phase == .active else { throw VoiceFailure.busy }
        let ticket = generation
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            guard let actions = try protocolState?.requestFinish() else { throw VoiceFailure.invalidProtocol }
            phase = .finishing
            deadline?.cancel()
            deadline = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                guard let self, generation == ticket, phase == .finishing else { return }
                terminate(.timeout)
            }
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                finishWaiter = waiter
                do { for action in actions { if case .send(let text) = action { try enqueue(text, ticket: ticket) } } }
                catch { terminate(error as? VoiceFailure ?? .invalidProtocol) }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in if let self, generation == ticket { cancel() } }
        })
    }

    func cancel() { terminate(nil) }

    private func receive(_ socket: URLSessionWebSocketTask, ticket: UUID) async {
        do {
            while generation == ticket, !Task.isCancelled {
                let packet = try await socket.receive(); try requireCurrent(ticket)
                let bytes: Data
                switch packet {
                case .string(let text): bytes = Data(text.utf8)
                case .data(let data): bytes = data
                @unknown default: throw VoiceFailure.invalidProtocol
                }
#if DEBUG
                logThaiSourceEvent(bytes)
                logSourceSessionEvent(bytes)
                logEnglishTranslationEvent(bytes)
#endif
                let actions: [TranslationAction]
                do { actions = try protocolState?.receive(bytes) ?? [] }
                catch let failure as TranslationFailure {
                    #if DEBUG
                    NSLog("[Translation] protocol receive failed: %@", String(describing: failure))
                    #endif
                    switch failure {
                    case .server: throw VoiceFailure.network
                    case .overload: throw VoiceFailure.overloaded
                    case .closed, .invalidEvent:
                        // #408: an unexpected session end or one malformed event reconnects this lane. It used to be
                        // a permanent protocol error: the partner lane ended interpretation, the wearer lane turned off.
                        NSLog("[Translation] provider %@; reconnecting this connection",
                              failure == .closed ? "ended the session unasked" : "sent an invalid event")
                        SupportRing.shared.record(.translation, failure == .closed ? "event=42 reason=session_finished ok=false" : "event=42 ok=false")
                        throw VoiceFailure.network
                    default: throw VoiceFailure.invalidProtocol
                    }
                } catch { throw VoiceFailure.invalidProtocol }
                for action in actions {
                    try requireCurrent(ticket)
                    switch action {
                    case .send(let text): try enqueue(text, ticket: ticket)
                    case .speechText(let responseID, let itemID, let text, let speakerID):
                        if chirpEnabled {
                            latestSpeechText[responseID] = (itemID, text, speakerID)
                            let segments = sentenceChunker.append(responseID: responseID, cumulativeText: text, final: false)
                                .map { (responseID, itemID, $0, speakerID) }
                            scheduleSpeech(segments, ticket: ticket)
                        }
                    case .event(let event):
                        var speechSegments: [(responseID: String, itemID: String, text: String, speakerID: Int?)] = []
                        if case let .translated(responseID, itemID, text, final, _, speakerID) = event, final, chirpEnabled {
                            latestSpeechText[responseID] = (itemID, text, speakerID)
                            speechSegments = sentenceChunker.append(responseID: responseID, cumulativeText: text, final: final)
                                .map { (responseID, itemID, $0, speakerID) }
                            if pendingSpeechResponses.contains(responseID) || !speechSegments.isEmpty {
                                finalSpeechText[responseID] = (itemID, text, speakerID)
                            }
                        }
                        var deferredCompletion = false
                        if case let .responseDone(responseID, status) = event {
                            if (status == .completed || status == .cancelled || status == .incomplete), chirpEnabled, let latest = latestSpeechText[responseID] {
                                speechSegments = sentenceChunker.append(responseID: responseID, cumulativeText: latest.text, final: true)
                                    .map { (responseID, latest.itemID, $0, latest.speakerID) }
                                if !speechSegments.isEmpty { finalSpeechText[responseID] = latest }
                            }
                            if (status == .completed || status == .cancelled || status == .incomplete),
                               pendingSpeechResponses.contains(responseID) || !speechSegments.isEmpty {
                                deferredSpeechCompletions[responseID] = event
                                deferredCompletion = true
                            }
                            if status != .completed && status != .cancelled && status != .incomplete,
                               pendingSpeechResponses.contains(responseID) {
                                cancelledSpeechResponses.insert(responseID)
                            }
                            if !deferredCompletion { latestSpeechText.removeValue(forKey: responseID); spokenSoFar.removeValue(forKey: responseID) }
                        }
                        if event == .ready {
                            guard phase == .preparing else { continue }
                            phase = .active; deadline?.cancel(); deadline = nil
                            startHeartbeat(socket, ticket: ticket)
                            let waiter = readyWaiter; readyWaiter = nil; waiter?.resume()
                        }
                        if !deferredCompletion { onEvent?(event) }
                        // A synchronous callback may cancel the entire two-lane session.
                        guard generation == ticket else { return }
                        scheduleSpeech(speechSegments, ticket: ticket)
                        if event == .finished { await speechTask?.value; terminate(nil, finished: true); return }
                    }
                }
            }
        } catch {
            if generation == ticket { terminate(error as? VoiceFailure ?? .network) }
        }
    }
    private func scheduleSpeech(_ segments: [(responseID: String, itemID: String, text: String, speakerID: Int?)], ticket: UUID) {
        for segment in segments {
            let responseID = segment.responseID
            let itemID = segment.itemID
            let sentence = segment.text
            let speakerID = segment.speakerID
            #if DEBUG
            NSLog("[TranslationTiming] speech phrase queued (to %@): %ld chars, confirmed so far %ld chars", targetLanguage,
                  sentence.count, latestSpeechText[responseID]?.text.count ?? 0)
            #endif
            pendingSpeechResponses.insert(responseID)
            speechWorkCount[responseID, default: 0] += 1
            // When the sentence arrived, not when its turn to be spoken comes.
            let arrivedAt = ambient?.now
            let queuedAt = ProcessInfo.processInfo.systemUptime
            let previousSpeech = speechTask
            speechTask = Task { @MainActor [weak self] in
                await previousSpeech?.value
                guard let self, generation == ticket, !Task.isCancelled else { return }
                // Korean said nearby comes back almost verbatim in a Korean translation; skip it.
                let ambientSpeech = targetLanguage == "ko" && arrivedAt.map { ambient?.isAmbientSentence(sentence, firstSeen: $0) == true } == true
                #if DEBUG
                if ambientSpeech { NSLog("[TranslationTiming] speech phrase skipped as ambient Korean: %ld chars", sentence.count) }
                let synthesisStarted = ProcessInfo.processInfo.systemUptime
                #endif
                let stale = ProcessInfo.processInfo.systemUptime - queuedAt > Self.staleSpeechSeconds
                if stale {
                    NSLog("[Translation] sentence speech skipped: waited over %.0fs behind earlier sentences", Self.staleSpeechSeconds)
                    SupportRing.shared.record(.translation, "event=47 reason=response_timeout ok=false")
                }
                if !cancelledSpeechResponses.contains(responseID) && !ambientSpeech && !stale {
                    do {
                        let pcm: Data
                        do { pcm = try await ChirpSpeech.synthesize(sentence, language: targetLanguage) }
                        catch {
                            try Task.checkCancellation()
                            if ChirpSpeech.isRateLimited(error) { throw error }
                            pcm = try await ChirpSpeech.synthesize(sentence, language: targetLanguage)
                        }
                        #if DEBUG
                        NSLog("[TranslationTiming] speech phrase synthesized (to %@): %ld chars in %lldms", targetLanguage,
                              sentence.count, Int64((ProcessInfo.processInfo.systemUptime - synthesisStarted) * 1_000))
                        #endif
                        if speechFailures >= 2 { onSpeechTrouble?(false) }
                        speechFailures = 0
                        if generation == ticket, !Task.isCancelled,
                           !cancelledSpeechResponses.contains(responseID) {
                            // Only sentences that were actually synthesized join the reported text, in speaking order.
                            let earlier = spokenSoFar[responseID] ?? ""
                            let joined = earlier.isEmpty ? sentence : earlier + (Self.joinsWithSpace(earlier, sentence) ? " " : "") + sentence
                            if spokenSoFar[responseID] == nil, spokenSoFar.count >= 64 { spokenSoFar.removeAll() }
                            spokenSoFar[responseID] = joined
                            onEvent?(.translated(responseID: responseID, itemID: itemID, text: joined, final: false, audioTranscript: true, speakerID: speakerID))
                            onEvent?(.audio(responseID: responseID, itemID: itemID, pcm24k: pcm))
                            onEvent?(.audioDone(responseID: responseID, itemID: itemID))
                        }
                    } catch {
                        guard generation == ticket, !Task.isCancelled else { return }
                        NSLog("[Translation] sentence speech synthesis failed: %@", String(describing: error))
                        speechFailures += 1
                        if speechFailures == 2 {
                            SupportRing.shared.record(.translation, "event=47 reason=playback_failed ok=false")
                            onSpeechTrouble?(true)
                        }
                    }
                }
                finishSpeechChunk(responseID, ticket: ticket)
            }
        }
    }
    /// Spaced languages (Korean, English) rejoin phrases with a space; Japanese and Chinese do not.
    private static func joinsWithSpace(_ earlier: String, _ next: String) -> Bool {
        func unspaced(_ character: Character?) -> Bool {
            guard let value = character?.unicodeScalars.first?.value else { return false }
            return (0x3040...0x30FF).contains(value) || (0x4E00...0x9FFF).contains(value) || (0x3000...0x303F).contains(value)
        }
        return !unspaced(earlier.last) && !unspaced(next.first)
    }
    private func finishSpeechChunk(_ responseID: String, ticket: UUID) {
        guard generation == ticket else { return }
        let remaining = (speechWorkCount[responseID] ?? 1) - 1
        guard remaining == 0 else { speechWorkCount[responseID] = remaining; return }
        speechWorkCount.removeValue(forKey: responseID)
        if !cancelledSpeechResponses.contains(responseID),
           let final = finalSpeechText.removeValue(forKey: responseID) {
            onEvent?(.translated(responseID: responseID, itemID: final.itemID, text: final.text,
                                final: true, audioTranscript: true, speakerID: final.speakerID))
        }
        pendingSpeechResponses.remove(responseID)
        cancelledSpeechResponses.remove(responseID)
        if let completion = deferredSpeechCompletions.removeValue(forKey: responseID) {
            latestSpeechText.removeValue(forKey: responseID); spokenSoFar.removeValue(forKey: responseID)
            onEvent?(completion)
        }
    }
    private func enqueue(_ text: String, ticket: UUID) throws {
        guard generation == ticket, let socket else { throw VoiceFailure.network }
        // In-flight first entry stays counted until async send completes.
        try outbound.append(text)
        guard writer == nil else { return }
        writer = Task { [weak self] in
            guard let self else { return }
            do {
                while generation == ticket, !Task.isCancelled, let text = outbound.first {
                    try await socket.send(.string(text)); try requireCurrent(ticket); outbound.removeFirst()
                }
                if generation == ticket { writer = nil }
            } catch { if generation == ticket { terminate(error as? VoiceFailure ?? .network) } }
        }
    }
    private func terminate(_ failure: VoiceFailure?, finished: Bool = false) {
        let report = phase == .active || phase == .finishing
        let notify = onFailure
        generation = UUID(); phase = .idle
        deadline?.cancel(); deadline = nil; reader?.cancel(); reader = nil; writer?.cancel(); writer = nil
speechTask?.cancel(); speechTask = nil
        pendingSpeechResponses.removeAll(); cancelledSpeechResponses.removeAll(); deferredSpeechCompletions.removeAll()
        speechWorkCount.removeAll(); finalSpeechText.removeAll(); latestSpeechText.removeAll(); spokenSoFar.removeAll(); sentenceChunker = Self.makeChunker()
        heartbeatTask?.cancel(); heartbeatTask = nil; heartbeat?.close(); heartbeat = nil
        socket?.cancel(with: finished ? .normalClosure : .goingAway, reason: nil); socket = nil
        session?.invalidateAndCancel(); session = nil
        protocolState?.cancel(); protocolState = nil; outbound = VoiceSendQueue(limit: 3_000_000, messageLimit: 256)
        onEvent = nil; onFailure = nil
        let ready = readyWaiter; readyWaiter = nil
        let finish = finishWaiter; finishWaiter = nil
        let error: Error = failure ?? CancellationError()
        ready?.resume(throwing: error)
        if finished { finish?.resume() } else { finish?.resume(throwing: error) }
        if report, let failure { notify?(failure) }
    }
    private func requireCurrent(_ ticket: UUID) throws {
        try Task.checkCancellation(); guard generation == ticket else { throw CancellationError() }
    }
    private static var monotonicMilliseconds: Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1_000) }
    private func startHeartbeat(_ socket: URLSessionWebSocketTask, ticket: UUID) {
        heartbeat = WebSocketHeartbeat(nowMilliseconds: Self.monotonicMilliseconds)
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard let self, generation == ticket else { return }
                handleHeartbeat(heartbeat?.poll(nowMilliseconds: Self.monotonicMilliseconds), socket: socket, ticket: ticket)
            }
        }
    }
    private func handleHeartbeat(_ action: WebSocketHeartbeatAction?, socket: URLSessionWebSocketTask, ticket: UUID) {
        guard generation == ticket, let action else { return }
        switch action {
        case .timeout: terminate(.timeout)
        case .connectionFailure: terminate(.network)
        case .ping(let id):
            // Real control frame; never fabricate an application-level JSON ping.
            socket.sendPing { [weak self] error in
                let succeeded = error == nil
                Task { @MainActor [weak self] in
                    guard let self, generation == ticket else { return }
                    let result = heartbeat?.pong(id: id, succeeded: succeeded, nowMilliseconds: Self.monotonicMilliseconds)
                    handleHeartbeat(result, socket: socket, ticket: ticket)
                }
            }
        }
    }
#if DEBUG
    private func logEnglishTranslationEvent(_ data: Data) {
        guard protocolState?.configuration.sourceLanguage == "en", targetLanguage == "ko",
              let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch type {
        case "conversation.item.input_audio_transcription.completed":
            NSLog("[Translation] English source completed item=%@", event["item_id"] as? String ?? "missing")
        case "response.created":
            let response = event["response"] as? [String: Any]
            NSLog("[Translation] Korean response created id=%@", response?["id"] as? String ?? "missing")
        case "response.text.text", "response.text.done":
            NSLog("[Translation] Korean text event=%@ response=%@ chars=%ld", type,
                  event["response_id"] as? String ?? "missing", (event["text"] as? String ?? "").count)
        case "response.done":
            let response = event["response"] as? [String: Any]
            NSLog("[Translation] Korean response done id=%@ status=%@", response?["id"] as? String ?? "missing",
                  response?["status"] as? String ?? "missing")
        default: break
        }
    }
    /// Whether the speech-recognition model takes the partner's language (#406): the language it echoes back
    /// in `session.updated`, and any provider error, for every fixed-source session.
    private func logSourceSessionEvent(_ data: Data) {
        guard let source = protocolState?.configuration.sourceLanguage,
              let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch type {
        case "session.updated":
            let session = event["session"] as? [String: Any]
            let transcription = session?["input_audio_transcription"] as? [String: Any]
            NSLog("[Translation] source=%@ session.updated asr language=%@", source, transcription?["language"] as? String ?? "missing")
        case "error":
            let error = event["error"] as? [String: Any]
            NSLog("[Translation] source=%@ provider error type=%@ code=%@ param=%@ message=%@", source,
                  error?["type"] as? String ?? "unknown", error?["code"] as? String ?? "unknown",
                  error?["param"] as? String ?? "none", error?["message"] as? String ?? "none")
        default:
            break
        }
    }
    private func logThaiSourceEvent(_ data: Data) {
        guard protocolState?.configuration.sourceLanguage == "th",
              let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch type {
        case "input_audio_buffer.speech_started", "input_audio_buffer.speech_stopped":
            NSLog("[Translation] Thai model event=%@", type)
        case "conversation.item.input_audio_transcription.text",
             "conversation.item.input_audio_transcription.delta",
             "conversation.item.input_audio_transcription.completed":
            let text = (event["text"] as? String) ?? (event["transcript"] as? String) ?? ""
            NSLog("[Translation] Thai ASR event=%@ language=%@ chars=%ld", type, event["language"] as? String ?? "missing", text.count)
        case "response.text.text", "response.text.done", "response.done":
            NSLog("[Translation] Thai translation event=%@", type)
        case "error":
            let error = event["error"] as? [String: Any]
            NSLog("[Translation] Thai provider error type=%@ code=%@", error?["type"] as? String ?? "unknown", error?["code"] as? String ?? "unknown")
        default:
            break
        }
    }
#endif
}
