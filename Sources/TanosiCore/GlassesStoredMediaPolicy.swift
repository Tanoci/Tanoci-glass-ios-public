import Foundation

/// One ordinary, on-glasses photo/video operation. Status callbacks are
/// observations, not attributable file/recording receipts. No media is fetched.
public struct GlassesStoredMediaPolicy: Sendable {
    public enum Phase: Equatable, Sendable { case idle, checking, configuring, photoSettling, starting, recording, stopping, closed }
    public enum Command: Equatable, Sendable {
        case readStatus, configure(GlassesVideoSettings), photo, start(GlassesVideoSettings), stop
    }
    public enum Effect: Equatable, Sendable {
        case command(Command), result(GlassesControlDispatch), released(reconnectRequired: Bool)
    }
    public private(set) var phase: Phase = .idle
    public let action: GlassesControlAction
    public private(set) var settings: GlassesVideoSettings
    private var phaseStarted: TimeInterval = 0
    private var deadline: TimeInterval = 8
    private var maximumRecordingEnd: TimeInterval = 0
    private var nextPoll: TimeInterval = 1
    private var lastStatusObserved: TimeInterval = -.infinity
    private var reported = false
    private var configurationPending = false
    private var issued = false
    public init(action: GlassesControlAction, settings: GlassesVideoSettings = .init()) {
        self.action = action; self.settings = settings
    }
    public mutating func begin() -> [Effect] {
        guard phase == .idle else { return [] }
        if action == .startRecording, !settings.selectable { return finish(.settingsUnavailable, blocked: false) }
        if action == .stopRecording {
            phase = .stopping; issued = true; reported = true
            return [.command(.stop), .result(.requested), .command(.readStatus)]
        }
        phase = .checking
        return [.command(.readStatus)]
    }
    public mutating func status(recording: Bool, otherBusy: Bool, observedAt: TimeInterval, now: TimeInterval) -> [Effect] {
        guard valid(observedAt, now: now), observedAt >= lastStatusObserved, phase != .idle, phase != .closed else { return [] }
        lastStatusObserved = observedAt
        if now >= deadline { return expired() }
        switch phase {
        case .checking:
            guard !recording, !otherBusy else { return finish(.busy, blocked: false) }
            phaseStarted = now; nextPoll = now + 1
            if action == .photo {
                issued = true; reported = true; phase = .photoSettling; deadline = now + 10
                return [.command(.photo), .result(.requested)]
            }
            // The start command carries its own validated FPS and duration.
            // Some firmware does not answer the separate config readback.
            issued = true; reported = true; phase = .starting; phaseStarted = now
            deadline = now + 12; maximumRecordingEnd = now + Double(settings.seconds) + 15
            return [.command(.start(settings)), .result(.requested)]
        case .configuring:
            return recording || otherBusy ? finish(.busy, blocked: true) : []
        case .photoSettling:
            // Android's two-second camera reservation is a settle window only.
            // Also require an idle observation received after that window.
            if observedAt >= phaseStarted + 2, !recording, !otherBusy { return finish(nil, blocked: false) }
        case .starting:
            if otherBusy { return finish(nil, blocked: true) }
            if recording { phase = .recording; phaseStarted = now; deadline = min(now + 8, maximumRecordingEnd) }
        case .recording:
            if otherBusy { return finish(nil, blocked: true) }
            if !recording { return finish(nil, blocked: false) }
            deadline = min(now + 8, maximumRecordingEnd)
        case .stopping:
            // Do not label this as proof that this specific stop caused it.
            if !recording, !otherBusy { return finish(nil, blocked: false) }
        case .idle, .closed: break
        }
        return []
    }
    public mutating func configuration(_ actual: GlassesVideoSettings, observedAt: TimeInterval, now: TimeInterval) -> [Effect] {
        guard phase == .configuring, valid(observedAt, now: now) else { return [] }
        if now >= deadline { return expired() }
        configurationPending = false
        guard actual.validReadback else { return finish(.settingsUnavailable, blocked: false) }
        settings = actual
        issued = true; reported = true; phase = .starting; phaseStarted = now
        deadline = now + 12; maximumRecordingEnd = now + Double(settings.seconds) + 15; nextPoll = now + 1
        return [.command(.start(settings)), .result(.requested)]
    }
    public mutating func tick(now: TimeInterval) -> [Effect] {
        guard now.isFinite, now >= phaseStarted, phase != .idle, phase != .closed else { return [] }
        if now >= deadline { return expired() }
        if now >= nextPoll { nextPoll = now + 1; return [.command(.readStatus)] }
        return []
    }
    public mutating func disconnected() -> [Effect] {
        guard phase != .closed else { return [] }
        return finish(.disconnected, blocked: issued || configurationPending)
    }
    public mutating func cancel() -> [Effect] {
        guard phase != .closed else { return [] }
        return finish(issued ? .outcomeUnknown : .unavailable, blocked: issued || configurationPending)
    }
    private func valid(_ observed: TimeInterval, now: TimeInterval) -> Bool {
        observed.isFinite && now.isFinite && observed >= phaseStarted && observed <= now
    }
    private mutating func expired() -> [Effect] {
        finish(configurationPending ? .settingsUnavailable : .outcomeUnknown, blocked: issued || configurationPending)
    }
    private mutating func finish(_ result: GlassesControlDispatch?, blocked: Bool) -> [Effect] {
        phase = .closed
        var effects: [Effect] = []
        if !reported, let result { reported = true; effects.append(.result(result)) }
        effects.append(.released(reconnectRequired: blocked))
        return effects
    }
}
