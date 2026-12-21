import Foundation

public enum GlassesVisualPhotoFailure: Error, Equatable, Sendable {
    case unavailable, disconnected, busy, reconnectRequired, privacyLocked, timeout, invalidImage, cancelled
}
@MainActor public protocol GlassesVisualPhotoPort: AnyObject {
    func visualPhoto(target: GlassesControlTarget) async throws -> Data
}

/// One AI-photo command and one image callback. A received image is not proof
/// that the camera is idle; keep reservation until a later idle observation.
public struct GlassesVisualPhotoPolicy: Sendable {
    public enum Phase: Equatable, Sendable { case idle, checking, capturing, settling, closed }
    public enum Command: Equatable, Sendable { case readStatus, capture }
    public enum Effect: Equatable, Sendable {
        case command(Command), imageAccepted, failure(GlassesVisualPhotoFailure), released(reconnectRequired: Bool)
    }
    public private(set) var phase: Phase = .idle
    private var issuedAt: TimeInterval?, receivedAt: TimeInterval?
    private var deadline: TimeInterval = 3, nextPoll: TimeInterval = 1, lastStatus: TimeInterval = -.infinity
    private var reported = false
    public init() {}
    public mutating func begin() -> [Effect] {
        guard phase == .idle else { return [] }; phase = .checking
        return [.command(.readStatus)]
    }
    public mutating func status(cameraBusy: Bool, otherBusy: Bool, observedAt: TimeInterval, now: TimeInterval) -> [Effect] {
        guard valid(observedAt,now), observedAt >= lastStatus, phase != .idle, phase != .closed else { return [] }
        lastStatus = observedAt
        if now >= deadline { return finish(.timeout,blocked:issuedAt != nil) }
        switch phase {
        case .checking:
guard !cameraBusy, !otherBusy else { return [] }
            phase = .capturing; issuedAt = now; deadline = now+15; nextPoll = now+1
            return [.command(.capture)]
        case .capturing:
            if otherBusy { return finish(.busy,blocked:true) }
        case .settling:
            if !cameraBusy, let issuedAt, let receivedAt, observedAt >= max(issuedAt+2,receivedAt) { return finish(nil,blocked:false) }
        case .idle, .closed: break
        }
        return []
    }
    public mutating func image(byteCount: Int, observedAt: TimeInterval, now: TimeInterval) -> [Effect] {
        guard phase == .capturing, let issuedAt, valid(observedAt,now), observedAt >= issuedAt else { return [] }
        if now >= deadline { return finish(.timeout,blocked:true) }
        phase = .settling; receivedAt = now; deadline = now+5; nextPoll = now+1
        reported = true
        return (4...12_000_000).contains(byteCount) ? [.imageAccepted,.command(.readStatus)] : [.failure(.invalidImage),.command(.readStatus)]
    }
    public mutating func tick(now: TimeInterval) -> [Effect] {
        guard now.isFinite, now >= 0, phase != .idle, phase != .closed else { return [] }
        if now >= deadline { return finish(.timeout,blocked:issuedAt != nil) }
        if now >= nextPoll { nextPoll = now+1; return [.command(.readStatus)] }
        return []
    }
    public mutating func cancel(_ failure: GlassesVisualPhotoFailure = .cancelled) -> [Effect] {
        guard phase != .closed else { return [] }; return finish(failure,blocked:issuedAt != nil)
    }
    private func valid(_ observed: TimeInterval, _ now: TimeInterval) -> Bool { observed.isFinite && now.isFinite && observed >= 0 && observed <= now }
    private mutating func finish(_ failure: GlassesVisualPhotoFailure?, blocked: Bool) -> [Effect] {
        phase = .closed; var effects: [Effect] = []
        if !reported, let failure { effects.append(.failure(failure)); reported = true }
        effects.append(.released(reconnectRequired:blocked)); return effects
    }
}
