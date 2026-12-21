import Foundation

@MainActor public protocol TranslationConnection: AnyObject {
    /// Returns only after exact model/session negotiation. cancel unblocks start/finish.
    func start(configuration: TranslationConfiguration, installationID: String,
               onEvent: @escaping @MainActor (TranslationEvent) -> Void,
               onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws
    func send(_ pcm16k: Data) throws
    func finish() async throws
    func cancel()
}
@MainActor public protocol TranslationAudioIO: AnyObject {
    func observeRecovery(_ observer: @escaping @MainActor (Bool) -> Void)
    func start(glassesOutputUID: String, onPCM: @escaping @MainActor (Data) -> Void,
               onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws
    func makeSpeaker(route: TranslationOutputRoute) throws -> any TranslationPhysicalSpeaker
    /// Removes input tap immediately, including during later output-route rebuilds.
    func sealInput()
    /// Invalidates pending start and waits for app-owned input and output to stop.
    func stop() async
}
public extension TranslationAudioIO {
    func observeRecovery(_ observer: @escaping @MainActor (Bool) -> Void) {}
}
@MainActor public protocol TranslationGlassesInput: AnyObject {
    var timeoutStage: GlassesCapturePolicy.TimeoutStage? { get }
    /// Only the verified translation PCM channel. Command dispatch alone is not ready.
    func start(onPCM: @escaping @MainActor (Data) -> Void,
               onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws
    /// Invalidates pending start, seals callbacks first, then awaits transport stop.
    /// Idempotent and scoped to this owner's capture; never unbinds/resets the device.
    func stop() async
}
public extension TranslationGlassesInput {
    var timeoutStage: GlassesCapturePolicy.TimeoutStage? { nil }
}
public enum LiveTranslationPhase: Equatable, Sendable { case idle, preparing, active, stopping, closed }

/// One-use ordinary two-direction session. Reopening creates fresh sockets,
/// protocol state and capture ownership. It never falls back to phone-only input.
@MainActor public final class LiveTranslationSession {
    public private(set) var phase: LiveTranslationPhase = .idle
    public private(set) var failure: VoiceFailure?
    public private(set) var failureOrigin: TranslationFailureOrigin?
    private var preparingOrigin: TranslationFailureOrigin = .audioRoute
    public private(set) var wearerConnecting = false
    public private(set) var partnerConnecting = false
    public private(set) var audioRecovering = false
    /// The phone microphone and speaker are running. From here iOS keeps the audio going in the background,
    /// so leaving the app during the start notices does not have to end interpretation.
    public private(set) var audioStarted = false
    public private(set) var startupAnnouncementFinished = false
    public let router: TranslationRouter
    public var onChange: (@MainActor () -> Void)?
    public var onWarning: (@MainActor (TranslationRoutingWarning) -> Void)?
    private let audio: any TranslationAudioIO
    private var glasses: any TranslationGlassesInput
    /// Makes a fresh single-use glasses capture, so an active session can reopen only the glasses microphone (#408).
    private let makeGlasses: (@MainActor () -> any TranslationGlassesInput)?
    private var glassesRestart: Task<Void, Never>?
    /// Seconds to wait before each attempt to reopen the glasses microphone. A Bluetooth drop usually
    /// comes back within the 8 s grace the app gives the glasses connection.
    static let glassesRestartDelays: [UInt64] = [1, 3, 8]
    private let startupNotices: TranslationStartupNotices?
    private let activities: ActivityCoordinator
    private let reservedLease: ActivityLease?
    private let connectionFactory: @MainActor () -> any TranslationConnection
    private let partnerLanguage: String
    private let installationID: String
    private let clock: @MainActor () -> Int64
    private let drainTimeout: UInt64
    private var partner: (any TranslationConnection)?
    private var wearer: (any TranslationConnection)?
    private var partnerConnectionID = UUID()
    private var wearerConnectionID = UUID()
    private var partnerReady = false
    private var wearerReadyToken: UUID?
    private var inputOpen = false
    private var loggedFirstGlassesPCM = false
    #if DEBUG
    private var phonePCMFrameCount = 0
    private var phonePCMDiagnosticLogCount = 0
    #endif
    private var lease: ActivityLease?
    private var lifetime = UUID()
    private var timer: Task<Void, Never>?
    private var startupDeadline: Task<Void, Never>?
    private var partnerTask: Task<Void, Never>?
    private var wearerTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var abortRequested = false

    public init(partnerLanguage: String, installationID: String, initiallyWearerEnabled: Bool = true,
                audio: any TranslationAudioIO, glasses: any TranslationGlassesInput,
                makeGlasses: (@MainActor () -> any TranslationGlassesInput)? = nil, activities: ActivityCoordinator,
                reservedLease: ActivityLease? = nil,
                connectionFactory: @escaping @MainActor () -> any TranslationConnection,
                startupNotices: TranslationStartupNotices? = nil,
                clock: @escaping @MainActor () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) },
                drainTimeoutNanoseconds: UInt64 = 25_000_000_000, outputTailNanoseconds: UInt64 = 120_000_000,
                ambient: TranslationAmbientSpeechFilter? = nil) throws {
        guard partnerLanguage != "ko", TranslationConfiguration.audioLanguages.contains(partnerLanguage),
              !installationID.isEmpty else { throw VoiceFailure.configuration }
        self.partnerLanguage = partnerLanguage; self.installationID = installationID
        self.audio = audio; self.glasses = glasses; self.makeGlasses = makeGlasses; self.activities = activities
        self.reservedLease = reservedLease
        self.startupNotices = startupNotices
        self.connectionFactory = connectionFactory; self.clock = clock; drainTimeout = drainTimeoutNanoseconds
        router = TranslationRouter(initiallyWearerEnabled: initiallyWearerEnabled, partnerLanguage: partnerLanguage,
            speaker: { try audio.makeSpeaker(route: $0) }, clock: clock, outputTailNanoseconds: outputTailNanoseconds,
            ambient: ambient)
        router.onChange = { [weak self] in self?.onChange?() }
        router.onWarning = { [weak self] warning in
            guard let self, phase != .stopping, phase != .closed, failure == nil else { return }
            onWarning?(warning)
        }
        router.onFailure = { [weak self] in self?.fail($0, origin: .output) }
    }
    /// Caller provides a resolved glasses A2DP identity, never a BLE UUID or an
    /// arbitrary current Bluetooth route. Optional ready cue must use owned audio.
    public func start(glassesOutputUID: String, audible: Bool,
                      readyCue: (@MainActor () async throws -> Void)? = nil,
                      reservedLease suppliedLease: ActivityLease? = nil) async throws {
        guard phase == .idle else { throw VoiceFailure.busy }
        if let suppliedLease {
            guard suppliedLease.feature == .translation,
                  suppliedLease.resources.isSuperset(of: [.microphone, .speaker, .glassesMedia]),
                  activities.owns(suppliedLease) else { throw VoiceFailure.busy }
            lease = suppliedLease
        } else {
            do { lease = try activities.acquire(.translation, resources: [.microphone, .speaker, .glassesMedia]) }
            catch { throw VoiceFailure.busy }
        }
        phase = .preparing; let ticket = lifetime; setAudible(audible); onChange?()
        // Synthesize every startup notice while audio, AI lanes and the glasses
        // microphone start, so no notice waits for TTS when its turn comes.
        startupNotices?.prepare()
        #if DEBUG
        let timingStart = clock()
        NSLog("[TranslationTiming] session start")
        #endif
        audio.observeRecovery { [weak self] recovering in
            guard let self, self.lifetime == ticket, self.phase == .active else { return }
            self.audioRecovering = recovering; self.onChange?()
        }
        try await withTaskCancellationHandler(operation: {
            do {
                try await audio.start(glassesOutputUID: glassesOutputUID, onPCM: { [weak self] in self?.phonePCM($0, ticket: ticket) },
                    onFailure: { [weak self] in self?.fail($0, ticket: ticket, origin: .audioRoute) })
                try requireStarting(ticket)
                #if DEBUG
                NSLog("[TranslationTiming] audio session ready (+%lldms)", clock() - timingStart)
                #endif
                audioStarted = true
                preparingOrigin = .connection
                // Audio setup, the two provider handshakes, the ready cue and
                // the glasses capture handshake each have their own bounds.
                // The aggregate must not expire before those bounded steps can
                // finish, and the preparing cue must not serialize AI startup.
                // The glasses step may resend an unanswered start twice in place
                // (up to 45 s), so the aggregate allows for that as well.
                startupDeadline = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 95_000_000_000) } catch { return }
                    guard let self, lifetime == ticket, phase == .preparing else { return }
                    fail(.timeout, origin: preparingOrigin)
                }
                let preparingNotice = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await startupNotices?.play(.preparing)
                }
                async let a: Void = connectPartner(ticket: ticket)
                async let b: Void = connectWearer(ticket: ticket)
                try await a; try await b
                try requireStarting(ticket)
                #if DEBUG
                NSLog("[TranslationTiming] AI lanes connected (+%lldms)", clock() - timingStart)
                #endif
                guard partnerReady, !router.wearerEpoch.enabled || wearerReadyToken == router.wearerEpoch.token else { throw VoiceFailure.network }
preparingOrigin = .glassesCapture
                // The glasses microphone starts while the preparing notice plays.
                // Its PCM is dropped until `inputOpen`, so the notice is never sent.
                try await glasses.start(onPCM: { [weak self] in self?.glassesPCM($0, ticket: ticket) },
                    onFailure: { [weak self] error in self?.glassesFailed(error, ticket: ticket) })
                try requireStarting(ticket)
                #if DEBUG
                NSLog("[TranslationTiming] glasses mic ready (+%lldms)", clock() - timingStart)
                #endif
                _ = await preparingNotice.value
                try requireStarting(ticket)
                #if DEBUG
                NSLog("[TranslationTiming] preparing notice done; session active (+%lldms)", clock() - timingStart)
                #endif
                phase = .active; startupDeadline?.cancel(); startupDeadline = nil
                startTimer(ticket: ticket); onChange?()
                try await Task.sleep(nanoseconds: 200_000_000)
                // The single glasses notice (played while preparing) already tells
                // the wearer that interpretation starts after the iPhone notices.
                await startupNotices?.play(.partnerGuide)
                await startupNotices?.play(.partnerStart)
                await startupNotices?.settleTail()
                try Task.checkCancellation()
guard lifetime == ticket, phase == .active, failure == nil else { throw VoiceFailure.interrupted }
startupAnnouncementFinished = true; onChange?()
                #if DEBUG
                NSLog("[TranslationTiming] start notices finished; interpretation shown as started (+%lldms)", clock() - timingStart)
                #endif
try await readyCue?()
try Task.checkCancellation()
guard lifetime == ticket, phase == .active, failure == nil else { throw VoiceFailure.interrupted }
inputOpen = true
            } catch {
                if lifetime == ticket, phase == .preparing, failure == nil {
                    failure = error as? VoiceFailure ?? .interrupted
                    failureOrigin = failure == .timeout ? glassesFailureOrigin(.timeout) : preparingOrigin
                }
                await stop(drain: false); throw failure ?? (error as? VoiceFailure ?? .interrupted)
            }
        }, onCancel: { [weak self] in Task { @MainActor in await self?.stop(drain: false) } })
    }
    public func setAudible(_ value: Bool) { router.setAudible(value); startupNotices?.setAudible(value) }
    public func clearHistory() { router.clearHistory() }
    public func setWearerEnabled(_ enabled: Bool) {
        guard phase == .active, router.setWearerEnabled(enabled) else { return }
        wearerTask?.cancel(); wearer?.cancel(); wearer = nil; wearerConnectionID = UUID(); wearerReadyToken = nil
        wearerConnecting = enabled; onChange?()
        guard enabled else { return }
        let ticket = lifetime; let token = router.wearerEpoch.token
        wearerTask = Task { [weak self] in
            guard let self else { return }
            do { try await connectWearer(ticket: ticket) }
            catch {
                guard !Task.isCancelled, lifetime == ticket, phase == .active,
                      router.wearerEpoch.current(token) else { return }
                if isTransientLaneFailure(error as? VoiceFailure ?? .network) {
                    scheduleWearerReconnect(ticket: ticket, token: token)
                } else {
                    disableWearerAfterFailure(ticket: ticket, token: token)
                }
            }
        }
    }
    /// Input admission closes synchronously before any SDK stop callback can fire.
    public func stop(drain: Bool) async {
        startupNotices?.cancel()
        if let stopTask {
            if !drain { abortRequested = true; inputOpen = false; audio.sealInput(); router.seal(); partner?.cancel(); wearer?.cancel() }
            await stopTask.value; return
        }
        guard phase != .closed else { return }
        let shouldDrain = drain && phase == .active && failure == nil
        abortRequested = !shouldDrain
        inputOpen = false; phase = .stopping; audio.sealInput()
        if !shouldDrain { router.seal(); partner?.cancel(); wearer?.cancel() }
        startupDeadline?.cancel(); startupDeadline = nil
        partnerTask?.cancel(); partnerTask = nil
        wearerTask?.cancel(); wearerTask = nil
        glassesRestart?.cancel(); glassesRestart = nil
        if wearerReadyToken == nil { wearer?.cancel() }
        onChange?()
        let task = Task { @MainActor [self] in
            // No resource lease is relinquished until SDK, FIFO and AVAudioSession
            // have all completed their cancellation-independent release barriers.
            if lease != nil { await glasses.stop() }
            if shouldDrain {
                let deadline = Task { @MainActor [weak self] in
                    guard let delay = self?.drainTimeout else { return }
                    do { try await Task.sleep(nanoseconds: delay) } catch { return }
                    guard let self, phase == .stopping, !abortRequested else { return }
                    failure = failure ?? .timeout; partner?.cancel(); wearer?.cancel(); await router.close()
                }
                do {
                    async let a: Void = finish(partner)
                    async let b: Void = finish(wearerReadyToken == nil ? nil : wearer)
                    try await a; try await b
                    router.finishPending(); try await router.drainOutput()
                } catch { if !abortRequested { failure = failure ?? (error as? VoiceFailure ?? .network) } }
                deadline.cancel()
            }
            lifetime = UUID(); partner?.cancel(); wearer?.cancel(); partner = nil; wearer = nil
            partnerReady = false; partnerConnecting = false; wearerReadyToken = nil; wearerConnecting = false
            audioRecovering = false
            timer?.cancel(); timer = nil
            await router.close()
            await startupNotices?.release()
            if lease != nil { await audio.stop() }
            if let lease, lease != reservedLease { activities.release(lease) }
            self.lease = nil
            phase = .closed; onChange?()
        }
        stopTask = task; await task.value
    }
    private func connectPartner(ticket: UUID) async throws {
        guard lifetime == ticket, failure == nil,
              phase == .preparing || phase == .active, !Task.isCancelled else { throw CancellationError() }
        let lane = connectionFactory(); partner = lane
        let token = router.partnerToken; let connectionID = UUID(); partnerConnectionID = connectionID
        partnerConnecting = true; onChange?()
        do {
            try await lane.start(configuration: TranslationConfiguration(targetLanguage: "ko", sourceLanguage: partnerLanguage, turnDetection: .serverVAD), installationID: installationID,
                onEvent: { [weak self] in self?.event(wearer: false, token: token, connectionID: connectionID, event: $0, ticket: ticket) },
                onFailure: { [weak self] error in
                    guard let self, lifetime == ticket, partnerConnectionID == connectionID else { return }
                    if phase == .active, isTransientLaneFailure(error) {
                        schedulePartnerReconnect(ticket: ticket, connectionID: connectionID)
                    }
                    else if phase == .preparing { fail(error, ticket: ticket) }
                    else if phase == .active { fail(error, ticket: ticket) }
                })
            guard lifetime == ticket, failure == nil, phase == .preparing || phase == .active,
                  partnerConnectionID == connectionID, !Task.isCancelled else { throw CancellationError() }
            partnerReady = true; partnerConnecting = false; onChange?()
        } catch {
            lane.cancel()
            if partnerConnectionID == connectionID {
                partnerReady = false
                if phase == .preparing { partnerConnecting = false; fail(error as? VoiceFailure ?? .network, ticket: ticket) }
                else if phase == .active, !isTransientLaneFailure(error as? VoiceFailure ?? .network) {
                    fail(error as? VoiceFailure ?? .network, ticket: ticket)
                }
            }
            throw error
        }
    }
    private func connectWearer(ticket: UUID) async throws {
        guard lifetime == ticket, failure == nil, phase == .preparing || phase == .active, !Task.isCancelled else { throw CancellationError() }
        guard router.wearerEpoch.enabled else { wearerConnecting = false; return }
        let token = router.wearerEpoch.token; let lane = connectionFactory(); wearer = lane
        let connectionID = UUID(); wearerConnectionID = connectionID
        wearerConnecting = true; onChange?()
        do {
            try await lane.start(configuration: TranslationConfiguration(targetLanguage: partnerLanguage, sourceLanguage: "ko", turnDetection: .serverVAD), installationID: installationID,
                onEvent: { [weak self] in self?.event(wearer: true, token: token, connectionID: connectionID, event: $0, ticket: ticket) },
                onFailure: { [weak self] error in
                    guard let self, lifetime == ticket, wearerConnectionID == connectionID, phase == .active,
                          router.wearerEpoch.current(token) else { return }
                    // Rebuild only the wearer lane. Partner translation and the
                    // phone microphone remain live throughout this recovery.
                    if isTransientLaneFailure(error) { scheduleWearerReconnect(ticket: ticket, token: token) }
                    else { disableWearerAfterFailure(ticket: ticket, token: token) }
                })
            guard lifetime == ticket, phase == .preparing || phase == .active,
                  wearerConnectionID == connectionID, router.wearerEpoch.current(token), !Task.isCancelled else { throw CancellationError() }
            wearerReadyToken = token; wearerConnecting = false; onChange?()
        } catch {
            lane.cancel()
            if phase == .preparing { fail(error as? VoiceFailure ?? .network, ticket: ticket) }
            throw error
        }
    }
    private func event(wearer: Bool, token: UUID, connectionID: UUID, event: TranslationEvent, ticket: UUID) {
        guard lifetime == ticket, phase != .closed, failure == nil, router.current(wearer: wearer, token: token) else { return }
        guard wearer ? wearerConnectionID == connectionID : partnerConnectionID == connectionID else { return }
        if event == .finished && phase != .stopping {
            if wearer {
                scheduleWearerReconnect(ticket: ticket, token: token)
            } else {
                schedulePartnerReconnect(ticket: ticket, connectionID: connectionID)
            }
            return
        }
        #if DEBUG
        let lane = wearer ? "wearer" : "partner"
        switch event {
        case .source(_, let text, let final, let language, _):
            NSLog("[Translation] %@ source transcript: %ld chars, final=%@, language=%@", lane, text.count, String(final), language ?? "unknown")
        case .translated(_, _, let text, let final, _, _):
            NSLog("[Translation] %@ translated text: %ld chars, final=%@", lane, text.count, String(final))
        case .audio(_, _, let pcm):
            NSLog("[Translation] %@ translated audio received: %ld bytes", lane, pcm.count)
        default: break
        }
        #endif
        router.receive(wearer: wearer, token: token, event: event, eventScope: connectionID)
    }
    private func schedulePartnerReconnect(ticket: UUID, connectionID: UUID) {
        guard lifetime == ticket, phase == .active, partnerConnectionID == connectionID else { return }
        partnerTask?.cancel(); partner?.cancel(); partner = nil; partnerConnectionID = UUID(); partnerReady = false
        partnerConnecting = true; onChange?()
        partnerTask = Task { [weak self] in
            guard let self else { return }
            var attempt = 0
            while !Task.isCancelled, lifetime == ticket, phase == .active {
                let milliseconds = min(30_000, 1_000 << min(attempt, 5))
                do { try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000) }
                catch { return }
                guard !Task.isCancelled, lifetime == ticket, phase == .active else { return }
                do {
                    try await connectPartner(ticket: ticket)
                    return
                } catch {
                    guard !Task.isCancelled, lifetime == ticket, phase == .active else { return }
                    partner?.cancel(); partner = nil; partnerReady = false
                    partnerConnecting = true; onChange?()
                    attempt = min(attempt + 1, 5)
                }
            }
        }
    }
    private func scheduleWearerReconnect(ticket: UUID, token: UUID) {
        guard lifetime == ticket, phase == .active, router.wearerEpoch.current(token) else { return }
        wearerTask?.cancel(); wearer?.cancel(); wearer = nil; wearerConnectionID = UUID(); wearerReadyToken = nil
        wearerConnecting = true; onChange?()
        wearerTask = Task { [weak self] in
            guard let self else { return }
            var attempt = 0
            while !Task.isCancelled, lifetime == ticket, phase == .active,
                  router.wearerEpoch.current(token) {
                let milliseconds = min(30_000, 1_000 << min(attempt, 5))
                do { try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000) }
                catch { return }
                guard !Task.isCancelled, lifetime == ticket, phase == .active,
                      router.wearerEpoch.current(token) else { return }
                do {
                    try await connectWearer(ticket: ticket)
                    return
                } catch {
                    guard !Task.isCancelled, lifetime == ticket, phase == .active,
                          router.wearerEpoch.current(token) else { return }
                    guard isTransientLaneFailure(error as? VoiceFailure ?? .network) else {
                        disableWearerAfterFailure(ticket: ticket, token: token); return
                    }
                    wearer?.cancel(); wearer = nil; wearerReadyToken = nil
                    wearerConnecting = true; onChange?()
                    attempt = min(attempt + 1, 5)
                }
            }
        }
    }
    private func disableWearerAfterFailure(ticket: UUID, token: UUID) {
        guard lifetime == ticket, phase == .active, router.wearerEpoch.current(token) else { return }
        wearerConnectionID = UUID(); wearer?.cancel(); wearer = nil; wearerReadyToken = nil
        _ = router.setWearerEnabled(false); wearerConnecting = false
        onWarning?(.wearerRestartFailed); onChange?()
    }
    private func phonePCM(_ data: Data, ticket: UUID) {
        guard lifetime == ticket, failure == nil, phase == .preparing || phase == .active, partnerReady, let partner else { return }
        guard validPCM(data) else { fail(.audioUnavailable, origin: .inputClock); return }
#if DEBUG
        phonePCMFrameCount += 1
        if phonePCMDiagnosticLogCount < 8 {
            var peak = 0
            var sumSquares = 0.0
            var sampleCount = 0
            for offset in stride(from: 0, to: data.count - 1, by: 2) {
                let bits = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
                let sample = Int(Int16(bitPattern: bits))
                peak = max(peak, abs(sample))
                sumSquares += Double(sample * sample)
                sampleCount += 1
            }
            if phonePCMDiagnosticLogCount == 0 || peak >= 300 || phonePCMFrameCount.isMultiple(of: 20) {
                let rms = sampleCount > 0 ? sqrt(sumSquares / Double(sampleCount)) : 0
                NSLog("[Translation] phone mic PCM bytes=%ld peak=%d rms=%.1f inputOpen=%@", data.count, peak, rms, inputOpen ? "yes" : "no")
                phonePCMDiagnosticLogCount += 1
            }
        }
#endif
        let connectionID = partnerConnectionID
        // While the wearer speaks, the partner lane gets silence instead of the wearer's own voice (#408).
        let open = inputOpen && !router.wearerIsSpeaking
        do { try partner.send(open ? data : Data(repeating: 0, count: data.count)) }
        catch {
            guard partnerReady, partnerConnectionID == connectionID else { return }
            let failure = error as? VoiceFailure ?? .network
            if isTransientLaneFailure(failure) {
                schedulePartnerReconnect(ticket: ticket, connectionID: connectionID)
            } else {
                fail(failure)
            }
        }
    }
    private func isTransientLaneFailure(_ failure: VoiceFailure) -> Bool {
        switch failure {
        case .network, .timeout, .rateLimited, .audioUnavailable, .overloaded, .interrupted, .glassesDisconnected: return true
        case .configuration, .microphoneDenied, .accessDenied, .invalidProtocol,
             .glassesMicrophoneUnavailable, .busy: return false
        }
    }
    private func glassesPCM(_ data: Data, ticket: UUID) {
        guard lifetime == ticket, inputOpen, phase == .preparing || phase == .active,
              let ready = wearerReadyToken, router.wearerEpoch.current(ready), let wearer else { return }
        guard validPCM(data) else { fail(.audioUnavailable, origin: .glassesCapture); return }
        #if DEBUG
        if !loggedFirstGlassesPCM {
            loggedFirstGlassesPCM = true
            NSLog("[Translation] glasses microphone PCM reached wearer lane: %ld bytes", data.count)
        }
        #endif
        do { try wearer.send(data) }
        catch {
            // The socket reports lane loss before `send` throws. Its callback
            // clears the ready token and starts lane-only recovery; do not turn
            // that same disconnect into a failure of the whole session.
            guard wearerReadyToken == ready else { return }
            let failure = error as? VoiceFailure ?? .network
            if isTransientLaneFailure(failure) {
                scheduleWearerReconnect(ticket: ticket, token: ready)
            } else {
                fail(failure)
            }
        }
    }
    /// While the session is active, a glasses microphone failure (a Bluetooth drop, an SDK ACK error during
    /// silence, a stop from the firmware) reopens only that microphone. Rebuilding the whole session also
    /// restarts the phone's audio, which iOS does not allow while the phone is locked, so the run ended (#408).
    private func glassesFailed(_ error: VoiceFailure, ticket: UUID) {
        guard lifetime == ticket else { return }
        guard phase == .active, failure == nil, makeGlasses != nil, isTransientLaneFailure(error) else {
            fail(error, ticket: ticket, origin: glassesFailureOrigin(error)); return
        }
        guard glassesRestart == nil else { return }
        let origin = glassesFailureOrigin(error)
        NSLog("[Translation] glasses microphone failed: %@, origin %@; reopening only the glasses microphone",
              String(describing: error), String(describing: origin))
        SupportRing.shared.record(.translation, "event=40 ok=false")
        let failed = glasses
        glassesRestart = Task { @MainActor [weak self] in
            await failed.stop()
            for (attempt, seconds) in Self.glassesRestartDelays.enumerated() {
                do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
                guard let self, self.lifetime == ticket, self.phase == .active, self.failure == nil,
                      let make = self.makeGlasses else { return }
                let next = make(); self.glasses = next
                do {
                    try await next.start(onPCM: { [weak self] in self?.glassesPCM($0, ticket: ticket) },
                                         onFailure: { [weak self] in self?.glassesFailed($0, ticket: ticket) })
                    guard self.lifetime == ticket, self.phase == .active else { return }
                    NSLog("[Translation] glasses microphone reopened on attempt %ld", attempt + 1)
                    SupportRing.shared.record(.translation, "event=40 ok=true")
                    self.glassesRestart = nil
                    return
                } catch {
                    await next.stop()
                    NSLog("[Translation] reopening the glasses microphone failed on attempt %ld: %@", attempt + 1,
                          String(describing: error))
                }
            }
            guard let self, self.lifetime == ticket else { return }
            self.glassesRestart = nil
            self.fail(error, ticket: ticket, origin: origin)
        }
    }
    private func validPCM(_ data: Data) -> Bool { !data.isEmpty && data.count <= 3_200 && data.count.isMultiple(of: 2) }
    private func glassesFailureOrigin(_ error: VoiceFailure) -> TranslationFailureOrigin {
        guard error == .timeout else { return .glassesCapture }
        switch glasses.timeoutStage {
        case .stopResponse: return .glassesCaptureControl
        case .stopQuiet: return .glassesCaptureStopQuiet
        case .startResponse: return .glassesCaptureStart
        case .firstAudio: return .glassesCaptureInput
        case .activeAudio, nil: return .glassesCapture
        }
    }
    private func startTimer(ticket: UUID) {
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                guard let self, lifetime == ticket, phase != .closed else { return }
                router.advance()
            }
        }
    }
    private func finish(_ lane: (any TranslationConnection)?) async throws {
        do { try await lane?.finish() }
        catch { partner?.cancel(); wearer?.cancel(); throw error }
    }
    private func requireStarting(_ ticket: UUID) throws {
        guard lifetime == ticket, phase == .preparing, failure == nil, !Task.isCancelled else { throw failure ?? .interrupted }
    }
    private func fail(_ error: VoiceFailure, ticket: UUID? = nil, origin: TranslationFailureOrigin = .connection) {
        guard ticket == nil || lifetime == ticket, failure == nil, phase == .preparing || phase == .active else { return }
        failure = error; failureOrigin = origin; inputOpen = false; router.seal(); partner?.cancel(); wearer?.cancel()
        Task { @MainActor [weak self] in await self?.stop(drain: false) }
    }
}
