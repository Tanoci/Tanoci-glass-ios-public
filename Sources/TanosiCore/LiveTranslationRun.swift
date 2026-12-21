import Foundation

public enum LiveTranslationRunPhase: Equatable, Sendable {
    case idle, preparing, active, reconnecting, stopping, closed
}

/// One explicit user run with fresh, fully retired dual-lane attempts. History
/// survives network recovery; input and output PCM are never buffered or replayed.
@MainActor public final class LiveTranslationRun {
    public private(set) var phase: LiveTranslationRunPhase = .idle
    public private(set) var failure: VoiceFailure?
    public private(set) var failureOrigin: TranslationFailureOrigin?
    public private(set) var turns: [RoutedTranslationTurn]
    /// Turns taken back after being shown (nearby Korean), across every session of this run.
    public private(set) var discardedTurnIDs: Set<String> = []
    public private(set) var wearerHeard = ""
    public private(set) var partnerHeard = ""
    public private(set) var wearerDraft = ""
    public private(set) var partnerDraft = ""
    public private(set) var activeDirection: Bool?
    public private(set) var wearerEnabled: Bool
    public private(set) var wearerConnecting = false
    public private(set) var partnerConnecting = false
    public private(set) var audioRecovering = false
    public private(set) var startupAnnouncementFinished = false
    public var onChange: (@MainActor () -> Void)?
    public var onWarning: (@MainActor (TranslationRoutingWarning) -> Void)?
    private let factory: @MainActor (Bool, TranslationNoticeConsumption, ActivityLease?) throws -> LiveTranslationSession
    private let clock: @MainActor () -> Int64
    private let sleep: @MainActor (UInt64) async throws -> Void
    private let consumption = TranslationNoticeConsumption()
    private var recovery = TranslationRecoveryPolicy()
    private var base: [RoutedTranslationTurn]
    private var current: LiveTranslationSession?
    private var worker: Task<Void, Never>?
    private var closedWaiter: CheckedContinuation<Void, Never>?
    private var audible = true
    private var activeSince: Int64?
    private var failedAt: Int64?
    private let reservedLease: ActivityLease?
    private var startedAt: Int64?
    /// Support-report codes (#408): event=41 code=<failure> first=<origin> attempt=<n> sinceStartMs=<run time> retry=<rebuilt>.
    static let failureCodes: [VoiceFailure] = [.configuration, .microphoneDenied, .network, .accessDenied, .rateLimited, .invalidProtocol,
        .audioUnavailable, .glassesMicrophoneUnavailable, .overloaded, .timeout, .interrupted, .busy, .glassesDisconnected]
    static let originCodes: [TranslationFailureOrigin] = [.connection, .inputClock, .audioRoute, .glassesCapture, .glassesCaptureControl,
        .glassesCaptureStopQuiet, .glassesCaptureStart, .glassesCaptureInput, .output]
    /// How long this run has been going, for logs and support reports.
    public var runMilliseconds: Int64 { startedAt.map { max(0, clock() - $0) } ?? 0 }
    /// The current session has started the phone audio (it may still be connecting or playing the start
    /// notices). iOS does not let a backgrounded app start recording, but lets audio already running go on.
    public var audioStarted: Bool { current?.audioStarted == true }

    public init(initialTurns: [RoutedTranslationTurn] = [], initiallyWearerEnabled: Bool = true,
        reservedLease: ActivityLease? = nil,
        factory: @escaping @MainActor (Bool, TranslationNoticeConsumption, ActivityLease?) throws -> LiveTranslationSession,
        clock: @escaping @MainActor () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) },
        sleep: @escaping @MainActor (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0 * 1_000_000) }) {
        base = Array(initialTurns.suffix(100)); turns = base; wearerEnabled = initiallyWearerEnabled
        self.reservedLease = reservedLease
        self.factory = factory; self.clock = clock; self.sleep = sleep
    }
    public func begin(glassesOutputUID: String, audible: Bool) {
        guard phase == .idle else { return }
        self.audible = audible; phase = .preparing; startedAt = clock(); onChange?()
        worker = Task { @MainActor [self] in await maintain(outputUID: glassesOutputUID) }
    }
    public func setAudible(_ value: Bool) { audible = value; current?.setAudible(value) }
    public func setWearerEnabled(_ value: Bool) {
        guard phase == .idle || phase == .preparing || phase == .active || phase == .reconnecting else { return }
        wearerEnabled = value; current?.setWearerEnabled(value); onChange?()
    }
    public func clearHistory() {
        base = []; turns = []; wearerHeard = ""; partnerHeard = ""; wearerDraft = ""; partnerDraft = ""; activeDirection = nil
        current?.clearHistory(); onChange?()
    }
    public func stop(drain: Bool) async {
        guard phase != .closed else { return }
        phase = .stopping; onChange?()
        // Cancellation of start triggers immediate abort. A requested normal drain
        // therefore cancels the maintenance loop only AFTER the physical barrier.
        if !drain { worker?.cancel() }
        await current?.stop(drain: drain)
        worker?.cancel(); await worker?.value
        worker = nil; phase = .closed; wearerConnecting = false; partnerConnecting = false; audioRecovering = false; onChange?()
    }
    private func maintain(outputUID: String) async {
        // Counted in release builds too: a rebuild is what shows "연결 중" mid-interpretation.
        var attempt = 0
        while phase != .stopping && !Task.isCancelled {
            attempt += 1
            #if DEBUG
            NSLog("[TranslationTiming] session attempt #%ld", attempt)
            #endif
            let next: LiveTranslationSession
            do { next = try factory(wearerEnabled, consumption, reservedLease) }
            catch { failure = error as? VoiceFailure ?? .configuration; failureOrigin = .connection; break }
            current = next; activeSince = nil; failedAt = nil; startupAnnouncementFinished = false
            next.onChange = { [weak self, weak next] in
                guard let self, let next, current === next else { return }
                if next.phase == .closed { let waiter = closedWaiter; closedWaiter = nil; waiter?.resume() }
                refresh(next)
            }
            next.onWarning = { [weak self, weak next] warning in
                guard let self, let next, current === next, phase != .stopping else { return }; onWarning?(warning)
            }
            var startFailure: VoiceFailure?
            do { try await next.start(glassesOutputUID: outputUID, audible: audible, reservedLease: reservedLease) }
            catch { startFailure = error as? VoiceFailure ?? .interrupted }
            if startFailure == nil && next.phase != .closed && phase != .stopping && !Task.isCancelled {
                await withCheckedContinuation { closedWaiter = $0 }
            }
            // This barrier also covers a start that threw before acquiring its lease.
            await next.stop(drain: false)
            refresh(next); base = turns.filter { !$0.translatedText.isEmpty }
            next.onChange = nil; next.onWarning = nil; current = nil
            wearerHeard = ""; partnerHeard = ""; wearerDraft = ""; partnerDraft = ""; wearerConnecting = false; partnerConnecting = false; audioRecovering = false
            guard phase != .stopping, !Task.isCancelled else { break }
            guard let error = next.failure ?? startFailure else { break }
            let elapsed = activeSince.map { max(0, (failedAt ?? clock()) - $0) } ?? 0
            let delay = recovery.nextDelayMilliseconds(error, origin: next.failureOrigin, healthyMilliseconds: elapsed)
            let failureCode = (Self.failureCodes.firstIndex(of: error) ?? -2) + 1
            let originCode = next.failureOrigin.flatMap { Self.originCodes.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            SupportRing.shared.record(.translation, "event=41 code=\(failureCode) first=\(originCode) attempt=\(attempt) sinceStartMs=\(runMilliseconds) retry=\(delay != nil)")
            guard let delay else {
                // Release log on purpose: only the error kind and its origin, no speech content.
                NSLog("[TranslationTiming] session attempt #%ld failed after %.1f min: %@, origin %@; no more retries", attempt,
                      Double(runMilliseconds) / 60_000, String(describing: error), String(describing: next.failureOrigin))
                failure = error; failureOrigin = next.failureOrigin; break
            }
            NSLog("[TranslationTiming] session attempt #%ld failed after %.1f min: %@, origin %@; rebuilding the session in %llums", attempt,
                  Double(runMilliseconds) / 60_000, String(describing: error), String(describing: next.failureOrigin), delay)
            phase = .reconnecting; onChange?()
            do { try await sleep(delay) } catch { break }
            guard phase != .stopping, !Task.isCancelled else { break }
        }
        phase = .closed; wearerConnecting = false; partnerConnecting = false; audioRecovering = false; onChange?()
    }
    private func refresh(_ session: LiveTranslationSession) {
        if session.failure != nil && failedAt == nil { failedAt = clock() }
        if session.phase == .active, phase != .active, phase != .stopping,
           session.router.wearerEpoch.enabled != wearerEnabled {
            // A switch changed while a reconnect was negotiating. Apply the last
            // user intent as soon as that attempt opens its active-state controls.
            session.setWearerEnabled(wearerEnabled)
        }
        turns = Array((base + session.router.turns).suffix(100))
        discardedTurnIDs.formUnion(session.router.discardedTurnIDs)
        wearerHeard = session.router.wearerText.heard; partnerHeard = session.router.partnerText.heard
        wearerDraft = session.router.wearerText.draft; partnerDraft = session.router.partnerText.draft
        if let direction = session.router.activeDirection { activeDirection = direction }
        if session.phase == .active && phase != .stopping { wearerEnabled = session.router.wearerEpoch.enabled }
        wearerConnecting = session.wearerConnecting; partnerConnecting = session.partnerConnecting
        audioRecovering = session.audioRecovering
        startupAnnouncementFinished = session.startupAnnouncementFinished
        if phase != .stopping {
            if session.phase == .active {
                if activeSince == nil { activeSince = clock() }
                phase = .active
            } else if session.phase == .preparing {
                phase = .preparing
            } else if session.failure != nil { phase = .reconnecting }
        }
        onChange?()
    }
}
