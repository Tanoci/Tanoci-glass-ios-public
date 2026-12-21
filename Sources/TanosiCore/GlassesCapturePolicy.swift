import Foundation

public enum GlassesCaptureCommand: Int, Equatable, Sendable { case start = 3, stop = 5 }
public enum GlassesCaptureEvent: Equatable, Sendable {
    case state(Int), pcm(index: Int, data: Data), otherAudio, fault(VoiceFailure)
    /// The glasses rejected some command (SDK ACK error). The SDK does not say which
    /// command, so it may belong to a file, live or settings request rather than this capture.
    case commandError
}
public enum GlassesCaptureEffect: Equatable, Sendable {
    case command(GlassesCaptureCommand), ready, audio(Data), failed(VoiceFailure)
    /// Matching SDK stop response followed by an observed quiet interval only.
    /// This is NOT a receipt that the vendor's private decoder queue is empty.
    case closed(stopObserved: Bool)
}

/// One capture attempt. Owners with uncertain prior device state can require a
/// baseline stop; exclusive owners can start directly because redundant idle
/// stops may not produce an SDK callback. Untagged callbacks cannot prove
/// hardware origin. The adapter fences callback generations and prohibits
/// reuse after an unobserved stop. No private decoder/buffer APIs are used.
public struct GlassesCapturePolicy: Sendable {
    public enum Phase: Equatable, Sendable { case idle, baselineStop, baselineQuiet, starting, active, stopping, stopQuiet, closed }
    public enum TimeoutStage: Equatable, Sendable { case stopResponse, stopQuiet, startResponse, firstAudio, activeAudio }
    public private(set) var phase: Phase = .idle
    public private(set) var failure: VoiceFailure?
    public private(set) var timeoutStage: TimeoutStage?
    private var deadline: Int64 = 0
    private var quietSince: Int64 = 0
    private var lastIndex: Int?
    private var startObserved = false
    private let quietMilliseconds: Int64
    private let requiresBaselineStop: Bool
    private var startRetriesLeft: Int
    /// Between a retry's stop and its next start: a late receipt of the unanswered start is expected here.
    private var retryingStart = false
    /// Set by a command error while translation audio is flowing. A new frame before this
    /// time shows the error was for another command; no frame by then fails the capture.
    private var commandErrorDeadline: Int64?
    /// How long an active capture waits for new translation audio after a command error.
    public static let commandErrorGraceMilliseconds: Int64 = 3_000
    /// `startRetryLimit` is how many more times a start that got neither a start
    /// response nor translation PCM is retried in place (stop, quiet, start)
    /// before failing. The owner keeps its other connections across the retry.
    public init(quietMilliseconds: Int64 = 300, requiresBaselineStop: Bool = true, startRetryLimit: Int = 0) {
        self.quietMilliseconds = max(0, quietMilliseconds)
        self.requiresBaselineStop = requiresBaselineStop
        self.startRetriesLeft = max(0, startRetryLimit)
    }

    public mutating func begin(now: Int64) -> [GlassesCaptureEffect] {
        guard phase == .idle else { return [] }
        if requiresBaselineStop {
            phase = .baselineStop; deadline = after(now, 5_000); quietSince = now
            return [.command(.stop)]
        }
        phase = .starting; startObserved = false; lastIndex = nil; retryingStart = false; deadline = after(now, 10_000)
        return [.command(.start)]
    }
    public mutating func stop(now: Int64) -> [GlassesCaptureEffect] {
        switch phase {
        case .closed, .stopping, .stopQuiet: return []
        case .idle: phase = .closed; return [.closed(stopObserved: true)]
        case .baselineStop: phase = .stopping; return [] // Existing stop is still in flight.
        case .baselineQuiet: phase = .stopQuiet; return []
        case .starting, .active:
            phase = .stopping; deadline = after(now, 5_000); lastIndex = nil
            return [.command(.stop)]
        }
    }
    public mutating func receive(_ incoming: GlassesCaptureEvent, now: Int64) -> [GlassesCaptureEffect] {
        // Incoming activity at the quiet boundary must reset the quiet interval,
        // not let a timer transition discard that very activity.
        let timedOut: Bool
        switch phase {
        case .baselineStop, .baselineQuiet, .starting, .stopping, .stopQuiet: timedOut = now >= deadline
        // Silence is a valid translation input state. Do not retire an active
        // capture just because the wearer or conversation paused speaking.
        // A frame arriving at the command-error deadline still proves the capture is alive.
        case .active:
            let isFrame: Bool
            if case .pcm = incoming { isFrame = true } else { isFrame = false }
            timedOut = (startObserved && lastIndex == nil && now >= deadline) ||
                // A frame exactly at the deadline is still in time; one after it is not.
                (commandErrorDeadline.map { isFrame ? now > $0 : now >= $0 } == true)
        case .idle, .closed: timedOut = false
        }
        // A command error outside an active capture may be the answer to this capture's own
        // start or stop, so it keeps the previous fault handling there.
        let event: GlassesCaptureEvent = incoming == .commandError && phase != .active ? .fault(.interrupted) : incoming
        // A fault arriving at the start deadline is reported as that fault, not hidden behind a start retry.
        let isFault: Bool
        if case .fault = event { isFault = true } else { isFault = false }
        let expired = timedOut && !(phase == .starting && isFault) ? advance(now: now) : []
        guard expired.isEmpty, phase != .closed, phase != .idle else { return expired }
        switch event {
        case .commandError:
            // Translation audio is flowing, so this capture's start was already accepted.
            // Keep the session unless the audio actually stops after the error.
            if commandErrorDeadline == nil { commandErrorDeadline = after(now, Self.commandErrorGraceMilliseconds) }
            return []
        case .fault(let error):
            // Callback loss (including mailbox overflow) invalidates a quiet
            // observation. Best-effort stop is not a successful stop receipt.
            let needsStop = phase == .starting || phase == .active
            let notice = report(error); phase = .closed
            return notice + (needsStop ? [.command(.stop)] : []) + [.closed(stopObserved: false)]
        case .state(let value):
            if value == GlassesCaptureCommand.stop.rawValue {
                if phase == .baselineStop { phase = .baselineQuiet; quietSince = now }
                else if phase == .stopping { phase = .stopQuiet; quietSince = now }
                // SDK control callbacks have no capture-generation identifier.
                // A delayed stop receipt from a previous run can arrive while
                // this run is starting or active, so only consume it when this
                // policy is actually waiting for a stop.
            } else if value == GlassesCaptureCommand.start.rawValue {
                if phase == .starting {
                    // The current exclusive capture received its start receipt.
                    // Become ready without waiting for the wearer to speak, but
                    // still fail if the translation PCM stream never begins.
                    startObserved = true; phase = .active
                    return [.ready]
                } else if phase == .baselineStop {
                    quietSince = now
                } else if phase == .baselineQuiet && retryingStart {
                    // The unanswered start answered late, after the retry's stop. Stop it again and
                    // restart the quiet observation instead of giving up on this capture.
                    phase = .baselineStop; quietSince = now
                    return [.command(.stop)]
                } else if phase == .baselineQuiet || phase == .stopQuiet {
                    // An unexpected restart invalidates the quiet-stop observation.
                    let error = report(.interrupted); phase = .closed
                    return error + [.command(.stop), .closed(stopObserved: false)]
                }
            } else if phase == .active || phase == .starting {
                return fail(.interrupted, now: now)
            }
        case .otherAudio:
            if phase == .baselineStop || phase == .baselineQuiet || phase == .stopQuiet { quietSince = now }
            // The SDK can deliver its general audio callback alongside the
            // dedicated translation channel. Translation PCM and its stall
            // deadline are the source of truth for this capture.
        case .pcm(let index, let data):
            if phase == .baselineStop { quietSince = now; return [] }
            if phase == .baselineQuiet || phase == .stopQuiet { quietSince = now; return [] }
            // Some firmware delivers the command receipt late or omits it while
            // still starting the dedicated translation stream. A valid frame on
            // this exclusively bound translation channel is stronger evidence
            // that capture started than the control receipt; don't discard it.
            guard phase == .active || phase == .starting else { return [] }
            guard index >= 0, !data.isEmpty, data.count.isMultiple(of: 2), data.count <= 3_200 else {
                return fail(.audioUnavailable, now: now)
            }
            // The bounded SDK mailbox may discard old live PCM while the main
            // actor handles output routing. Missing frames are not a capture
            // disconnect; resume from the newest frame instead of restarting
            // the entire interpretation session.
            if let lastIndex, index == lastIndex { return [] }
            if let lastIndex, index < lastIndex, index != 0 { return [] }
            lastIndex = index; commandErrorDeadline = nil
            if phase == .starting { phase = .active; return [.ready, .audio(data)] }
            return [.audio(data)]
        }
        return []
    }
    public mutating func advance(now: Int64) -> [GlassesCaptureEffect] {
        switch phase {
        case .baselineStop:
            // Some firmware stops streaming but never acknowledges an idle-stop.
            // A bounded quiet interval after the command lets the next exclusive
            // capture start; continued callbacks still fail at the hard deadline.
            if now >= deadline {
                timeoutStage = .stopResponse; phase = .closed
                return report(.timeout) + [.closed(stopObserved: false)]
            }
            if elapsed(now, since: quietSince) >= max(1_000, quietMilliseconds) {
                phase = .starting; startObserved = false; lastIndex = nil; retryingStart = false; deadline = after(now, 10_000)
                return [.command(.start)]
            }
        case .baselineQuiet, .stopping, .stopQuiet:
            // The absolute deadline wins even if a late callback/timer is quiet.
            if now >= deadline {
                switch phase {
                case .baselineStop, .stopping: timeoutStage = .stopResponse
                case .baselineQuiet, .stopQuiet: timeoutStage = .stopQuiet
                default: break
                }
                phase = .closed; return report(.timeout) + [.closed(stopObserved: false)]
            }
            if (phase == .baselineQuiet || phase == .stopQuiet), elapsed(now, since: quietSince) >= quietMilliseconds {
                if phase == .baselineQuiet {
                    phase = .starting; startObserved = false; lastIndex = nil; retryingStart = false; deadline = after(now, 10_000)
                    return [.command(.start)]
                }
                phase = .closed; return [.closed(stopObserved: true)]
            }
        case .starting:
            if now >= deadline {
                if startRetriesLeft > 0 {
                    // No start response and no translation PCM. Resynchronize with
                    // the same stop, quiet, start sequence a rebuilt session would
                    // use, so the owner does not tear down its other connections.
                    // A late response for the previous start is only activity now.
                    startRetriesLeft -= 1; retryingStart = true
                    phase = .baselineStop; deadline = after(now, 5_000); quietSince = now
                    return [.command(.stop)]
                }
                timeoutStage = startObserved ? .firstAudio : .startResponse
                return fail(.timeout, now: now)
            }
        case .active:
            if startObserved && lastIndex == nil && now >= deadline {
                timeoutStage = .firstAudio
                return fail(.timeout, now: now)
            }
            if let errorDeadline = commandErrorDeadline, now >= errorDeadline {
                // No translation audio since the command error: treat it as before, a capture fault.
                commandErrorDeadline = nil
                return fail(.interrupted, now: now)
            }
        case .idle, .closed: break
        }
        return []
    }
    private mutating func fail(_ error: VoiceFailure, now: Int64) -> [GlassesCaptureEffect] {
        let notice = report(error)
        return notice + stop(now: now)
    }
    private mutating func report(_ error: VoiceFailure) -> [GlassesCaptureEffect] {
        guard failure == nil else { return [] }; failure = error; return [.failed(error)]
    }
    private func elapsed(_ now: Int64, since: Int64) -> Int64 {
        let delta = now.subtractingReportingOverflow(since)
        return delta.overflow ? Int64.max : max(0, delta.partialValue)
    }
    private func after(_ now: Int64, _ interval: Int64) -> Int64 {
        let sum = now.addingReportingOverflow(interval); return sum.overflow ? Int64.max : sum.partialValue
    }
}

/// One ordered bounded mailbox for control AND PCM callback arrival. Queueing a
/// MainActor task per frame would otherwise retain unbounded audio before gating.
public final class GlassesCaptureInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [GlassesCaptureEvent] = []
    private var bytes = 0
    private var scheduled = false
    private var closed = false
    private var failed = false
    public init() {}
    public func push(_ event: GlassesCaptureEvent) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !closed, !failed else { return false }
        let size: Int
        if case .pcm(_, let data) = event { size = data.count } else { size = 0 }
        if size > 3_200 {
            events = [.fault(.overloaded)]; bytes = 0; failed = true
        } else {
            while events.count >= 64 || bytes + size > 32_000 {
                guard let index = events.firstIndex(where: {
                    if case .pcm = $0 { return true }
                    if case .otherAudio = $0 { return true }
                    return false
                }) else {
                    events = [.fault(.overloaded)]; bytes = 0; failed = true
                    break
                }
                if case .pcm(_, let oldData) = events[index] { bytes -= oldData.count }
                events.remove(at: index)
            }
            if !failed { events.append(event); bytes += size }
        }
        let launch = !scheduled; scheduled = true; return launch
    }
    public func drain() -> [GlassesCaptureEvent] {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return [] }
        let batch = events; events.removeAll(); bytes = 0; scheduled = false
        if failed { closed = true }
        return batch
    }
    public func close() {
        lock.lock(); defer { lock.unlock() }
        closed = true; events.removeAll(); bytes = 0
    }
}
