import AVFoundation
import Foundation
import Speech
import TanosiCore

/// Owns the shared iOS session and phone microphone while the two native model
/// connections remain independent. The coordinator owns the ActivityCoordinator
/// microphone/speaker lease and closes its output FIFO before calling stop.
@MainActor final class TranslationAudioSession: TranslationAudioIO {
    private enum Phase { case idle, preparing, active, failed, stopping }
    private var phase: Phase = .idle
    private var generation = UUID()
    private var ownsSession = false
    private var microphoneUID: String?
    private var glassesOutputUID: String?
    private var selectedOutput: TranslationOutputRoute = .glasses
    private var transitioning = false
    private var needsCaptureRebuild = false
    private var captureEngine: AVAudioEngine?
    private var captureFormat: AVAudioFormat?
    private var captureTap = false
    private var inputSealed = false
    private var captureMailbox: MicrophoneMailbox?
    private var captureObserver: NSObjectProtocol?
    private var observers: [NSObjectProtocol] = []
    private var routeReconciliation: Task<Void, Never>?
    /// #408: the last time the phone microphone delivered PCM, and the watch that restores the route when it stops.
    private var lastPhonePCMAt: TimeInterval = 0
    private var inputWatch: Task<Void, Never>?
    /// A phone microphone silent this long while interpretation is active is treated as taken away (a call, Siri,
    /// another app) and the route is restored. iOS does not always send the end of an interruption.
    static let inputStallSeconds: TimeInterval = 10
    private var routeRecoveryID = UUID()
    private weak var currentSpeaker: TranslationPCMPlayer?
    private var stopping: Task<Void, Never>?
    private var onPCM: (@MainActor (Data) -> Void)?
    private var onFailure: (@MainActor (VoiceFailure) -> Void)?
    private var onRecovery: (@MainActor (Bool) -> Void)?
    private let speechEnhancementEnabled: @MainActor () -> Bool
    /// Also hears the phone microphone in Korean, on device, to spot Korean said nearby.
    var phoneKoreanListener: TranslationPhoneKoreanListener?
    // #432: 이어폰 모드에서는 작은 안경 스피커용 음량 보정을 하지 않는다.
    init(speechEnhancementEnabled: @escaping @MainActor () -> Bool = { GlassesSpeechOutputPreference.isEnhanced() && !EarphoneOutputPreference.isEnabled() }) {
        self.speechEnhancementEnabled = speechEnhancementEnabled
    }
    func observeRecovery(_ observer: @escaping @MainActor (Bool) -> Void) { onRecovery = observer }

    /// The caller must resolve/confirm this A2DP UID as the connected glasses.
    /// BLE UUIDs, advertised names, and arbitrary current output are not substitutes.
    func start(glassesOutputUID: String, onPCM: @escaping @MainActor (Data) -> Void,
               onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws {
        guard phase == .idle && stopping == nil else { throw VoiceFailure.busy }
        guard !glassesOutputUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw VoiceFailure.audioUnavailable }
        generation = UUID(); let ticket = generation; phase = .preparing
        inputSealed = false
        self.glassesOutputUID = glassesOutputUID; self.onPCM = onPCM; self.onFailure = onFailure
        do {
            guard await requestPermission() else { throw VoiceFailure.microphoneDenied }
            try requireCurrent(ticket)
            let session = AVAudioSession.sharedInstance()
            // HFP would couple glasses output to glasses microphone. The phone lane
            // keeps built-in input while A2DP supplies the independent output profile.
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP])
            try session.setActive(true); ownsSession = true
            guard let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { throw VoiceFailure.audioUnavailable }
            microphoneUID = mic.uid; selectedOutput = .glasses
            try session.setPreferredInput(mic); try session.overrideOutputAudioPort(.none)
            configureEchoCancelledInput(session, route: .glasses)
            try await settle(route: .glasses, ticket: ticket)
            try startCapture(ticket: ticket)
            phase = .active; installObservers(ticket: ticket); startInputWatch(ticket: ticket)
        } catch {
            if generation == ticket { await stop() }
            throw error
        }
    }
    func makeSpeaker(route: TranslationOutputRoute) throws -> any TranslationPhysicalSpeaker {
        guard phase == .active && ownsSession else { throw VoiceFailure.audioUnavailable }
        let ticket = generation
        let speaker = TranslationPCMPlayer(prepareRoute: { [weak self] in
            guard let self else { throw TranslationOutputFailure.closed }
            try self.requireCurrent(ticket); try await self.prepareOutput(route, ticket: ticket)
            guard let engine = self.captureEngine, engine.isRunning else { throw VoiceFailure.audioUnavailable }
            return engine
        }, routeIsValid: { [weak self] in
            guard let self else { return false }
            return self.generation == ticket && self.phase == .active && !self.transitioning && self.routeMatches(route)
        }, speechEnhancementEnabled: { [weak self] in route == .glasses && self?.speechEnhancementEnabled() == true }, onFailure: { [weak self] in
            // The player gave up on one sentence. Restore the route; the output queue skips that sentence (#408).
            guard let self, self.generation == ticket, self.phase == .active else { return }
            self.scheduleRouteReconciliation(ticket: ticket)
        })
        currentSpeaker = speaker; return speaker
    }
    func sealInput() {
        inputSealed = true; captureMailbox?.close(); captureMailbox = nil; onPCM = nil
        if captureTap { captureEngine?.inputNode.removeTap(onBus: 0); captureTap = false }
    }
    func stop() async {
        if let stopping { await stopping.value; return }
        generation = UUID(); phase = .stopping; transitioning = false; onRecovery?(false)
        inputWatch?.cancel(); inputWatch = nil
        routeRecoveryID = UUID(); routeReconciliation?.cancel(); routeReconciliation = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
        let speaker = currentSpeaker; speaker?.stop()
        phoneKoreanListener?.stop()
        captureMailbox?.close()
        onPCM = nil; onFailure = nil
        let task = Task { @MainActor [weak self] in
            await speaker?.release()
            guard let self else { return }
            self.stopCapture()
            if self.ownsSession {
                // Stop all app-owned I/O before relinquishing the feature lease.
                // iOS can keep rejecting deactivation after an interruption;
                // an unbounded wait would prevent every subsequent attempt.
                var deactivationError: Error?
                for attempt in 0..<30 {
                    do {
                        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                        deactivationError = nil
                        break
                    } catch {
                        deactivationError = error
                        if attempt == 29 { break }
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                }
                if let deactivationError {
                    NSLog("Translation audio session deactivation failed after I/O stopped: %@", String(describing: deactivationError))
                }
                self.ownsSession = false
            }
            self.currentSpeaker = nil; self.microphoneUID = nil; self.glassesOutputUID = nil; self.phase = .idle
        }
        stopping = task; await task.value; stopping = nil
    }
    private func requestPermission() async -> Bool {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined:
            return await withCheckedContinuation { continuation in session.requestRecordPermission { continuation.resume(returning: $0) } }
        @unknown default: return false
        }
    }
    private func prepareOutput(_ route: TranslationOutputRoute, ticket: UUID) async throws {
        try requireCurrent(ticket)
        // A turn can arrive while iOS is restoring the selected Bluetooth route.
        // Wait for that restoration instead of treating it as an output failure.
        while transitioning {
            try requireCurrent(ticket)
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard phase == .active else { throw VoiceFailure.audioUnavailable }
        if selectedOutput == route && routeMatches(route) && captureIsStable { return }
        transitioning = true; needsCaptureRebuild = false; selectedOutput = route
        do {
            let session = AVAudioSession.sharedInstance()
            guard let mic = session.availableInputs?.first(where: { $0.uid == microphoneUID && $0.portType == .builtInMic }) else { throw VoiceFailure.audioUnavailable }
            if session.currentRoute.inputs.first?.uid != mic.uid { try session.setPreferredInput(mic) }
            // Input selection can recompute the route; set the speaker override last.
            try session.overrideOutputAudioPort(route == .phone ? .speaker : .none)
            configureEchoCancelledInput(session, route: route)
            try await settle(route: route, ticket: ticket)
            // A deliberate output switch can change the hardware format or stop
            // the input engine. Rebuild only then; never switch to HFP microphone.
            if needsCaptureRebuild || !captureIsStable {
                captureMailbox?.flush()
                try startCapture(ticket: ticket)
            }
            try requireCurrent(ticket)
            guard routeMatches(route), captureIsStable else { throw VoiceFailure.audioUnavailable }
            #if DEBUG
            NSLog("[Translation] output route ready: %@", route == .phone ? "iPhone speaker" : "glasses A2DP")
            if route == .phone {
                if #available(iOS 18.2, *) {
                    NSLog("[Translation] iPhone echo cancelled input enabled: %@", String(session.isEchoCancelledInputEnabled))
                } else { NSLog("[Translation] iPhone echo cancelled input unavailable on this iOS version") }
            }
            #endif
            transitioning = false
        } catch {
            if generation == ticket {
                transitioning = false
                // One sentence's output switch failing (often while the phone is locked) used to end the whole
                // run. Lose only that sentence's sound and go back to the glasses route; reconciliation fails the
                // session only if the route cannot be restored at all (#408).
                if phase == .active {
                    NSLog("[Translation] output switch to %@ failed; skipping that sentence", route == .phone ? "iPhone speaker" : "glasses")
                    selectedOutput = .glasses
                    scheduleRouteReconciliation(ticket: ticket)
                }
            }
            throw error
        }
    }
    private func settle(route: TranslationOutputRoute, ticket: UUID) async throws {
        // Bluetooth profile changes commonly outlast the old two-second bound.
        for _ in 0..<400 {
            try requireCurrent(ticket)
            if routeMatches(route) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw VoiceFailure.audioUnavailable
    }
    private func requireCurrent(_ ticket: UUID) throws {
        guard generation == ticket, phase == .preparing || phase == .active, !Task.isCancelled else { throw TranslationOutputFailure.closed }
    }
    private func routeMatches(_ route: TranslationOutputRoute) -> Bool {
        guard ownsSession, let microphoneUID, let glassesOutputUID else { return false }
        let current = AVAudioSession.sharedInstance().currentRoute
        guard current.inputs.count == 1, current.inputs[0].portType == .builtInMic, current.inputs[0].uid == microphoneUID,
              current.outputs.count == 1 else { return false }
        let output = current.outputs[0]
        switch route {
        case .phone: return output.portType == .builtInSpeaker
        case .glasses: return output.portType == .bluetoothA2DP && output.uid == glassesOutputUID
        }
    }
    private var captureIsStable: Bool {
        guard let captureEngine, captureEngine.isRunning, let captureFormat else { return false }
        return captureEngine.inputNode.outputFormat(forBus: 0) == captureFormat
    }
    private func startCapture(ticket: UUID) throws {
        stopCapture()
        let engine = AVAudioEngine(); captureEngine = engine
        // Keep one hardware engine for capture and output. Dynamic translation
        // players attach upstream of this mixer; stopping a player keeps input live.
        _ = engine.mainMixerNode
        let input = engine.inputNode; let format = input.outputFormat(forBus: 0)
        guard (8_000...192_000).contains(format.sampleRate), (1...2).contains(format.channelCount),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: target) else { throw VoiceFailure.audioUnavailable }
        let mailbox = MicrophoneMailbox(maxBufferedBytes: 320_000, deliver: { [weak self] data in
            guard let self, self.generation == ticket, self.phase == .active else { return }
            self.lastPhonePCMAt = ProcessInfo.processInfo.systemUptime; self.onPCM?(data)
            self.phoneKoreanListener?.append(data)
        }, fail: { [weak self] error in
            guard let self, self.generation == ticket else { return }
            if self.transitioning { self.needsCaptureRebuild = true } else { self.fail(error) }
        })
        captureFormat = format
        if !inputSealed {
          captureMailbox = mailbox
          input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard buffer.frameLength <= 8_192 else { mailbox.reject(.audioUnavailable); return }
            let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16_000 / format.sampleRate) + 128)
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { mailbox.reject(.audioUnavailable); return }
            var supplied = false; var error: NSError?
            let result = converter.convert(to: output, error: &error) { _, state in
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true; state.pointee = .haveData; return buffer
            }
            guard error == nil, result != .error else { mailbox.reject(.audioUnavailable); return }
            guard output.frameLength > 0, let pointer = output.audioBufferList.pointee.mBuffers.mData else { return }
            let pcm = Data(bytes: pointer, count: Int(output.frameLength) * 2)
            for offset in stride(from: 0, to: pcm.count, by: 3_200) { mailbox.push(pcm.subdata(in: offset..<min(offset + 3_200, pcm.count))) }
          }
          captureTap = true
        } else { mailbox.close() }
        engine.prepare(); try engine.start()
        guard routeMatches(selectedOutput) else { throw VoiceFailure.audioUnavailable }
        captureObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == ticket, self.phase == .active else { return }
                if self.transitioning { self.needsCaptureRebuild = true }
                else { self.scheduleRouteReconciliation(ticket: ticket) }
            }
        }
    }
    private func stopCapture() {
        if let captureObserver { NotificationCenter.default.removeObserver(captureObserver); self.captureObserver = nil }
        captureMailbox?.close(); captureMailbox = nil
        if captureTap { captureEngine?.inputNode.removeTap(onBus: 0); captureTap = false }
        captureEngine?.stop(); captureEngine = nil; captureFormat = nil
    }
    private func startInputWatch(ticket: UUID) {
        lastPhonePCMAt = ProcessInfo.processInfo.systemUptime
        inputWatch?.cancel()
        inputWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                guard let self, self.generation == ticket, self.phase == .active else { return }
                // A sealed input (finishing) and a route being restored deliver no PCM on purpose.
                guard !self.inputSealed, !self.transitioning, self.routeReconciliation == nil else {
                    self.lastPhonePCMAt = ProcessInfo.processInfo.systemUptime; continue
                }
                guard ProcessInfo.processInfo.systemUptime - self.lastPhonePCMAt >= Self.inputStallSeconds else { continue }
                NSLog("[Translation] phone microphone delivered no audio for %.0fs; restoring the audio route", Self.inputStallSeconds)
                SupportRing.shared.record(.translation, "event=44 reason=phone_input_stalled ok=false")
                self.lastPhonePCMAt = ProcessInfo.processInfo.systemUptime
                self.needsCaptureRebuild = true
                self.scheduleRouteReconciliation(ticket: ticket)
            }
        }
    }
    private func installObservers(ticket: UUID) {
        for name in [AVAudioSession.routeChangeNotification, AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification] {
            let routeChange = name == AVAudioSession.routeChangeNotification
            let interruption = name == AVAudioSession.interruptionNotification
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                Task { @MainActor in
                    guard let self, self.generation == ticket, self.phase == .active else { return }
                    if routeChange && self.transitioning { return }
                    if routeChange && self.routeMatches(self.selectedOutput) && self.captureIsStable { return }
                    if routeChange { self.scheduleRouteReconciliation(ticket: ticket) }
                    else if interruption {
                        // iOS can report the interruption's beginning and end as
                        // separate notifications. Reconcile after the route and
                        // engine have had time to settle instead of closing the run
                        // on the first half of that pair.
                        if let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                           AVAudioSession.InterruptionType(rawValue: raw) == .began {
                            // Its end may never come; the input watch restores the route if the microphone stays silent.
                            NSLog("[Translation] audio session interruption began")
                            SupportRing.shared.record(.translation, "event=46 ok=false")
                            return
                        }
                        self.scheduleRouteReconciliation(ticket: ticket)
                    } else { self.fail(.interrupted) }
                }
            })
        }
    }
    private func scheduleRouteReconciliation(ticket: UUID) {
        guard routeReconciliation == nil else { return }
        let recoveryID = UUID(); routeRecoveryID = recoveryID
        routeReconciliation = Task { @MainActor [weak self] in
            guard let self else { return }
            var beganTransition = false
            defer {
                if self.routeRecoveryID == recoveryID {
                    if beganTransition { self.transitioning = false }
                    self.routeReconciliation = nil
                    if beganTransition { self.onRecovery?(false) }
                }
            }
            do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
            guard self.generation == ticket, self.phase == .active, !self.transitioning else { return }
            if self.routeMatches(self.selectedOutput) && self.captureIsStable { return }
            self.transitioning = true; beganTransition = true; self.onRecovery?(true)
            var attempt = 0
            var waitingForOutput = false
            while !Task.isCancelled {
                guard self.generation == ticket, self.routeRecoveryID == recoveryID,
                      self.phase == .active else { return }
                do {
                    try await self.restoreAudioSession(ticket: ticket)
                    if self.needsCaptureRebuild || !self.captureIsStable {
                        self.needsCaptureRebuild = false
                        self.captureMailbox?.flush()
                        try self.startCapture(ticket: ticket)
                    }
                    guard self.routeMatches(self.selectedOutput), self.captureIsStable else { throw VoiceFailure.audioUnavailable }
                    return
                } catch { }
                // Rebuild the entire run after repeated route failures instead of
                // leaving its button in a permanent reconnecting state.
                if attempt >= 2 {
                    // #408: the phone microphone still works and only the output is missing, usually the glasses'
                    // Bluetooth audio dropping for a while when the phone is locked. Rebuilding the run then ended
                    // interpretation in the background. Keep translating (captions and the phone side) and keep
                    // trying every 8 s until the output returns. A microphone that cannot be restored still fails.
                    guard self.captureIsStable else { self.fail(.audioUnavailable); return }
                    if !waitingForOutput {
                        waitingForOutput = true
                        NSLog("[Translation] audio output %@ unavailable; interpretation continues while waiting for it",
                              self.selectedOutput == .glasses ? "glasses" : "phone")
                        SupportRing.shared.record(.translation, "event=48 recovering=true")
                    }
                }
                let waitMilliseconds = min(8_000, 500 << min(attempt, 4))
                attempt = min(attempt + 1, 4)
                do { try await Task.sleep(nanoseconds: UInt64(waitMilliseconds) * 1_000_000) } catch { return }
            }
        }
    }
    private func restoreAudioSession(ticket: UUID) async throws {
        try requireCurrent(ticket)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP])
        try session.setActive(true)
        ownsSession = true
        guard let microphone = session.availableInputs?.first(where: {
            $0.portType == .builtInMic && ($0.uid == microphoneUID || microphoneUID == nil)
        }) else { throw VoiceFailure.audioUnavailable }
        microphoneUID = microphone.uid
        try session.setPreferredInput(microphone)
        try session.overrideOutputAudioPort(selectedOutput == .phone ? .speaker : .none)
        configureEchoCancelledInput(session, route: selectedOutput)
        try await settle(route: selectedOutput, ticket: ticket)
        try requireCurrent(ticket)
    }
    private func configureEchoCancelledInput(_ session: AVAudioSession, route: TranslationOutputRoute) {
        guard #available(iOS 18.2, *) else { return }
        do {
            if route == .phone && session.isEchoCancelledInputAvailable {
                try session.setPrefersEchoCancelledInput(true)
            } else if session.prefersEchoCancelledInput {
                try session.setPrefersEchoCancelledInput(false)
            }
        } catch { NSLog("[Translation] echo cancelled input unavailable: %@", String(describing: error)) }
    }
    private func fail(_ error: VoiceFailure) {
        guard phase == .active || phase == .preparing else { return }
        phase = .failed; transitioning = false; currentSpeaker?.stop(); stopCapture()
        // The upper owner closes the shared FIFO then calls stop to relinquish the
        // session/feature lease. No automatic route fallback or microphone restart.
        onFailure?(error)
    }
}

/// On-device Korean transcription of the phone microphone during interpretation, used only
/// to recognize Korean said nearby in the partner translation. Audio never leaves the device:
/// without on-device Korean recognition or speech permission it stays off.
@MainActor final class TranslationPhoneKoreanListener {
    private let filter: TranslationAmbientSpeechFilter
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ko-KR"))
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var utterance = ""
    private var startedAt: TimeInterval = 0
    private var lastText = ""
    private var lastChange: TimeInterval = 0
    private var stopped = false
    /// A pause this long ends the utterance, so later speech gets its own heard time.
    private static let pauseSeconds: TimeInterval = 1.0
    /// Recognition requests are renewed well before Apple's per-request limit.
    private static let maximumRequestSeconds: TimeInterval = 50

    init(filter: TranslationAmbientSpeechFilter) { self.filter = filter }

    /// Asks once if speech permission was never asked. Interpretation does not wait on the answer.
    static func requestAuthorizationIfNeeded() async {
        guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else { return }
        _ = await withCheckedContinuation { reply in SFSpeechRecognizer.requestAuthorization { reply.resume(returning: $0) } }
    }

    /// Phone microphone PCM, 16 kHz mono Int16, on the main actor.
    func append(_ pcm: Data) {
        guard !stopped, !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if request != nil, (!lastText.isEmpty && now - lastChange >= Self.pauseSeconds) ||
            now - startedAt >= Self.maximumRequestSeconds {
            finishUtterance()
        }
        if request == nil, !startUtterance(now: now) { return }
        guard let format, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count / 2)),
              let channel = buffer.int16ChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(pcm.count / 2)
        pcm.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            memcpy(channel, base, pcm.count)
        }
        request?.append(buffer)
    }

    func stop() {
        stopped = true
        finishUtterance()
    }

    private func startUtterance(now: TimeInterval) -> Bool {
        guard now >= retryAfter, SFSpeechRecognizer.authorizationStatus() == .authorized, let recognizer,
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            // Checked again on later audio; permission can be granted while interpretation runs.
            return false
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        let id = UUID().uuidString
        self.request = request; utterance = id; startedAt = now; lastText = ""; lastChange = now
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            if let text = result?.bestTranscription.formattedString, !text.isEmpty {
                Task { @MainActor [weak self] in self?.heard(text, utterance: id) }
            }
            if error != nil {
                Task { @MainActor [weak self] in self?.recognitionFailed(utterance: id) }
            }
        }
        return true
    }

    /// Consecutive recognition errors; after a few, recognition rests before trying again.
    private var failures = 0
    private var retryAfter: TimeInterval = 0
    private static let maximumQuickRetries = 3
    private static let retryRestSeconds: TimeInterval = 10

    /// A request that ended with an error no longer takes audio: drop it so the next
    /// audio opens a new one. A late error of an older request leaves the current one alone.
    private func recognitionFailed(utterance id: String) {
        guard !stopped, id == utterance, request != nil else { return }
        finishUtterance()
        failures += 1
        if failures >= Self.maximumQuickRetries {
            failures = 0; retryAfter = ProcessInfo.processInfo.systemUptime + Self.retryRestSeconds
        }
    }

    private func heard(_ text: String, utterance id: String) {
        guard !stopped else { return }
        if id == utterance { failures = 0 }
        if id == utterance, text != lastText { lastText = text; lastChange = ProcessInfo.processInfo.systemUptime }
        // Results of a finished utterance still arrive; they keep that utterance's own heard time.
        filter.rememberHeardKorean(id: id, text: text)
    }

    private func finishUtterance() {
        request?.endAudio(); request = nil
        task?.finish(); task = nil
        lastText = ""
    }
}

/// #377: on-device Korean recognition of each sentence in the AI conversation, next to the server's.
/// The server recognizer often mishears short commands ("길 안내해 줘" → "길었네요"); the conversation
/// shows and sends the clearer of the two. Audio stays on the phone; off without speech permission.
@MainActor final class ConversationKoreanDictation {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ko-KR"))
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var itemID: String?
    private var tasks: [String: SFSpeechRecognitionTask] = [:]
    private var texts: [String: String] = [:]
    private var finished = Set<String>()
    private var order: [String] = []
    /// Words of the app's commands, so they win over sound-alikes.
    static let hints = ["길 안내", "길 안내해 줘", "까지 길 안내", "가는 길 알려 줘", "알람", "알람 맞춰 줘", "타이머", "통역",
                        "일본어 통역", "영어 통역", "중국어 통역", "통역 시작해", "날씨", "사진 찍어 줘", "전화해 줘", "문자 보내 줘",
                        "일정", "메모해 줘", "노래 틀어 줘", "랜덤 재생", "음악 꺼 줘", "오전", "오후", "그만"]

    private var ready: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized &&
            recognizer?.supportsOnDeviceRecognition == true && recognizer?.isAvailable == true
    }

    /// A new sentence starts (server VAD); the pre-roll holds the audio just before it.
    func begin(itemID id: String, preRoll: Data) {
        finish()
        guard ready, let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.contextualStrings = Self.hints
        request.addsPunctuation = true
        self.request = request; itemID = id
        order.append(id)
        while order.count > 12 { let old = order.removeFirst(); texts[old] = nil; finished.remove(old); tasks.removeValue(forKey: old)?.cancel() }
        tasks[id] = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let done = result?.isFinal == true || error != nil
            Task { @MainActor [weak self] in self?.heard(id, text, done: done) }
        }
        append(preRoll)
    }

    /// Phone or glasses microphone PCM, 16 kHz mono Int16.
    func append(_ pcm: Data) {
        guard let request, !pcm.isEmpty, pcm.count.isMultiple(of: 2), let format,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count / 2)),
              let channel = buffer.int16ChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(pcm.count / 2)
        pcm.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            memcpy(channel, base, pcm.count)
        }
        request.append(buffer)
    }

    /// The sentence ended (server VAD): the final result follows shortly.
    func finish() {
        request?.endAudio(); request = nil; itemID = nil
    }

    func stop() {
        finish()
        for task in tasks.values { task.cancel() }
        tasks = [:]; texts = [:]; finished = []; order = []
    }

    /// The final text of that sentence, waiting at most `timeout` seconds; nil when it was not recognized here.
    func result(for id: String, timeout: Double = 1.2) async -> String? {
        guard order.contains(id) else { return nil }
        if itemID == id { finish() }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !finished.contains(id), ProcessInfo.processInfo.systemUptime < deadline, order.contains(id) {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return texts[id]
    }

    private func heard(_ id: String, _ text: String?, done: Bool) {
        guard order.contains(id) else { return }
        if let text, !text.isEmpty { texts[id] = text }
        if done { finished.insert(id); tasks[id] = nil }
    }
}
