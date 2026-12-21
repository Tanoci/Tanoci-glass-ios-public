import Foundation

@MainActor public protocol GlassesCapturePort: AnyObject {
    /// Exclusive binding on the existing SDK delegate, with bounded callbacks.
    func openCapture(receive: @escaping @MainActor (GlassesCaptureEvent) -> Void) throws -> UUID
    /// `recovering` permits a driver to perform its stop/quiet resynchronization
    /// before reusing a link whose previous stop response was lost.
    func openCapture(recovering: Bool, receive: @escaping @MainActor (GlassesCaptureEvent) -> Void) throws -> UUID
    func sendCapture(_ command: GlassesCaptureCommand, owner: UUID) throws
    /// Unobserved termination must prevent immediate reuse of that physical link.
    func closeCapture(owner: UUID, stopObserved: Bool)
}

@MainActor public extension GlassesCapturePort {
    func openCapture(recovering: Bool, receive: @escaping @MainActor (GlassesCaptureEvent) -> Void) throws -> UUID {
        try openCapture(receive: receive)
    }
}

/// Concrete translation input orchestration; SDK calls remain in the App port.
/// A stop response plus quiet callbacks is recorded honestly, not promoted to a
/// vendor decoder-drained guarantee. Every instance is single-use.
@MainActor public final class GlassesTranslationCapture: TranslationGlassesInput {
    public private(set) var stopObserved: Bool?
    public private(set) var failure: VoiceFailure?
    public var timeoutStage: GlassesCapturePolicy.TimeoutStage? { policy.timeoutStage }
    private let port: any GlassesCapturePort
    private let clock: @MainActor () -> Int64
    private var policy: GlassesCapturePolicy
    private let policyRequiresBaselineStop: Bool
    private var owner: UUID?
    private var timer: Task<Void, Never>?
    private var started = false
    private var closed = false
    private var inputSealed = false
    private var loggedFirstAudio = false
    private var startWaiter: CheckedContinuation<Void, Error>?
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []
    private var onPCM: (@MainActor (Data) -> Void)?
    private var onFailure: (@MainActor (VoiceFailure) -> Void)?
    #if DEBUG
    private var startedAt: Int64 = 0
    private var startCommands = 0
    private var lastStartCommandAt: Int64 = 0
    #endif

    public init(port: any GlassesCapturePort,
                clock: @escaping @MainActor () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) },
                quietMilliseconds: Int64 = 300, requiresBaselineStop: Bool = true, startRetryLimit: Int = 0) {
        self.port = port; self.clock = clock; self.policyRequiresBaselineStop = requiresBaselineStop
        policy = GlassesCapturePolicy(quietMilliseconds: quietMilliseconds, requiresBaselineStop: requiresBaselineStop,
                                      startRetryLimit: startRetryLimit)
    }
    public func start(onPCM: @escaping @MainActor (Data) -> Void,
                      onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws {
        guard !started, !closed else { throw VoiceFailure.busy }
        try Task.checkCancellation(); started = true
        self.onPCM = onPCM; self.onFailure = onFailure
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                startWaiter = continuation
                #if DEBUG
                startedAt = clock()
                #endif
                do {
                    owner = try port.openCapture(recovering: policyRequiresBaselineStop) { [weak self] event in self?.receive(event) }
                    apply(policy.begin(now: clock()))
                    if !closed { startTimer() }
                } catch { terminate(error as? VoiceFailure ?? .interrupted) }
            }
        }, onCancel: { Task { @MainActor [weak self] in await self?.stop() } })
        try Task.checkCancellation()
    }
    public func stop() async {
        inputSealed = true; onPCM = nil
        if let pending = startWaiter { startWaiter = nil; pending.resume(throwing: failure ?? VoiceFailure.interrupted) }
        guard !closed else { return }
        apply(policy.stop(now: clock()))
        guard !closed else { return }
        await withCheckedContinuation { stopWaiters.append($0) }
    }
    /// Also usable by a deterministic owner clock; the production timer calls it.
    public func advance() { guard !closed else { return }; apply(policy.advance(now: clock())) }
    private func receive(_ event: GlassesCaptureEvent) {
        guard !closed else { return }; apply(policy.receive(event, now: clock()))
    }
    private func apply(_ effects: [GlassesCaptureEffect]) {
        for effect in effects {
            guard !closed else { return }
            switch effect {
            case .command(let command):
                guard let owner else { terminate(.interrupted); return }
                #if DEBUG
                logCommand(command)
                #endif
                do { try port.sendCapture(command, owner: owner) }
                catch { terminate(error as? VoiceFailure ?? .interrupted); return }
            case .ready:
                guard !inputSealed else { continue }
                #if DEBUG
                let now = clock()
                NSLog("[TranslationTiming] glasses mic ready %lldms after start command #%ld (+%lldms since capture start)",
                      now - lastStartCommandAt, startCommands, now - startedAt)
                #endif
                let pending = startWaiter; startWaiter = nil; pending?.resume()
            case .audio(let data):
                if !inputSealed {
                    #if DEBUG
                    if !loggedFirstAudio {
                        loggedFirstAudio = true
                        NSLog("[Translation] glasses SDK delivered first decoded PCM: %ld bytes", data.count)
                    }
                    #endif
                    onPCM?(data)
                }
            case .failed(let error): report(error)
            case .closed(let observed): finish(observed: observed)
            }
        }
    }
    private func report(_ error: VoiceFailure) {
        guard failure == nil else { return }
        #if DEBUG
        NSLog("[TanosiBLE] DNS capture failed: %@, timeout stage: %@",
              String(describing: error), String(describing: policy.timeoutStage))
        #endif
        failure = error; inputSealed = true; onPCM = nil
        let pending = startWaiter; startWaiter = nil; pending?.resume(throwing: error)
        onFailure?(error)
    }
    #if DEBUG
    private func logCommand(_ command: GlassesCaptureCommand) {
        let now = clock()
        switch command {
        case .start:
            startCommands += 1; lastStartCommandAt = now
            NSLog("[TranslationTiming] glasses mic start command #%ld (+%lldms since capture start)", startCommands, now - startedAt)
        case .stop:
            if policy.phase == .baselineStop && startCommands > 0 {
                NSLog("[TranslationTiming] glasses mic gave no start response; stopping to send start again (+%lldms since capture start)",
                      now - startedAt)
            } else {
                NSLog("[TranslationTiming] glasses mic stop command (+%lldms since capture start)", now - startedAt)
            }
        }
    }
    #endif
    private func terminate(_ error: VoiceFailure) { report(error); finish(observed: false) }
    private func finish(observed: Bool) {
        guard !closed else { return }; closed = true; inputSealed = true; stopObserved = observed
        timer?.cancel(); timer = nil; onPCM = nil; onFailure = nil
        if let owner { port.closeCapture(owner: owner, stopObserved: observed) }; owner = nil
        let start = startWaiter; startWaiter = nil; start?.resume(throwing: failure ?? VoiceFailure.interrupted)
        let pending = stopWaiters; stopWaiters.removeAll(); pending.forEach { $0.resume() }
    }
    private func startTimer() {
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                guard let self, !closed else { return }; advance()
            }
        }
    }
}
