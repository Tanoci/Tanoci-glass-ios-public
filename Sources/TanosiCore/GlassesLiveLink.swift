import Foundation

public enum GlassesLiveLinkFailure: Error, Equatable, Sendable {
    case disconnected, busy, timeout, rejected, lowBattery, invalidAddress, interrupted, reconnectRequired
    public var message: String {
        switch self {
        case .disconnected: return "안경을 연결한 뒤 다시 시도해 주세요."
        case .busy: return "안경에서 진행 중인 촬영·녹음·전송을 종료한 뒤 다시 시도해 주세요."
        case .timeout: return "안경 라이브 연결의 응답을 확인하지 못했어요."
        case .rejected: return "안경이 라이브 연결 요청을 수락하지 않았어요."
        case .lowBattery: return "안경 배터리가 부족해 라이브를 시작할 수 없어요. 안경을 충전한 뒤 다시 시도해 주세요."
        case .invalidAddress: return "안경 라이브 연결 주소를 확인하지 못했어요."
        case .interrupted: return "안경 라이브 연결이 끊겼어요."
        case .reconnectRequired: return "이전 라이브 연결의 종료를 확인하지 못했어요. 안경을 다시 연결해 주세요."
        }
    }
}

public enum GlassesLiveLinkEvent: Equatable, Sendable {
    /// LIVE mode is active; the phone can join the glasses hotspot now.
    case hotspotReady
    /// SDK LIVE mode and RTSP URL are ready; iPhone association is still separate.
    case opened(GlassesRTSPEndpoint)
    case failed(GlassesLiveLinkFailure)
    case closed(confirmed: Bool)
}

@MainActor public protocol GlassesLiveLinkPort: AnyObject {
    func isLiveDeviceCurrent(_ device: UUID) -> Bool
    func retirePreviousLiveLink() async -> Bool
    func openLiveLink(device: UUID, owner: UUID, ssid: String, password: String,
        receive: @escaping @MainActor (GlassesLiveLinkEvent) -> Void) throws
    /// Scoped to the operation that issued enter; never exits somebody else's mode.
    func closeLiveLink(owner: UUID)
}

public extension GlassesLiveLinkPort {
    func retirePreviousLiveLink() async -> Bool { true }
}

/// Times are monotonic seconds relative to this request. Generic action success
/// is not a readiness receipt. No SDK object or Wi-Fi credential enters this policy.
public struct GlassesLiveLinkPolicy: Sendable {
    public enum Phase: Equatable, Sendable { case checking, starting, ready, closing, closed }
    public enum Action: Equatable, Sendable {
        case readStatus, enter, exit, event(GlassesLiveLinkEvent)
    }
    public private(set) var phase: Phase = .checking
    private var entered = false
    private var liveObserved = false
    private var hotspotAnnounced = false
    private var endpoint: GlassesRTSPEndpoint?
    private var phaseStarted: TimeInterval = 0
    private var deadline: TimeInterval = 8
    private var nextPoll: TimeInterval = 1
    /// Enter commands sent; a task conflict (9) sends another after `enterRetryAt` (#436).
    private var enterAttempts = 1
    private var enterRetryAt: TimeInterval?
    public init() {}

    public mutating func status(livingMode: Bool, otherBusy: Bool, observedAt: TimeInterval, now: TimeInterval) -> [Action] {
        guard now.isFinite, observedAt.isFinite, observedAt >= phaseStarted, observedAt <= now else { return [] }
        let expired = tick(now: now)
        if expired.contains(where: { if case .event = $0 { return true }; return false }) { return expired }
        // A retry enter that fell due in this tick must still go out: status callbacks often arrive first (#436).
        let retry: [Action] = expired.contains(.enter) ? [.enter] : []
        switch phase {
        case .checking:
            if livingMode || otherBusy { return fail(.busy, now: now) }
            entered = true; phase = .starting; phaseStarted = now; deadline = now + 30; nextPoll = now + 1
            return [.enter]
        case .starting:
            if otherBusy { return fail(.busy, now: now) }
            liveObserved = livingMode
            let hotspot: [Action] = livingMode && !hotspotAnnounced ? [.event(.hotspotReady)] : []
            if !hotspot.isEmpty {
                hotspotAnnounced = true
                // The hotspot association has its own 30-second deadline and
                // starts after the camera has entered LIVE mode.
                deadline = max(deadline, now + 40)
            }
            return retry + hotspot + openIfReady(now: now)
        case .ready:
            if !livingMode || otherBusy { return fail(.interrupted, now: now) }
            return []
        case .closing:
            if !livingMode { phase = .closed; return [.event(.closed(confirmed: true))] }
            return []
        case .closed: return []
        }
    }
    public mutating func streamURL(_ raw: String, observedAt: TimeInterval, now: TimeInterval) -> [Action] {
        guard now.isFinite, phase == .starting, observedAt.isFinite, observedAt >= phaseStarted, observedAt <= now else { return [] }
        if now >= deadline { return fail(.timeout, now: now) }
        guard let value = try? GlassesRTSPEndpoint(raw) else { return fail(.invalidAddress, now: now) }
        // Changing an already received address cannot silently redirect this owner.
        if let endpoint, endpoint != value { return fail(.invalidAddress, now: now) }
        endpoint = value
        let opened = openIfReady(now: now)
        return opened.isEmpty ? [.readStatus] : opened
    }
    public mutating func actionResult(code: UInt32, observedAt: TimeInterval, now: TimeInterval) -> [Action] {
        guard now.isFinite, phase == .starting, observedAt.isFinite, observedAt >= phaseStarted, observedAt <= now else { return [] }
        if now >= deadline { return fail(.timeout, now: now) }
        // ACK 0 is intentionally insufficient: it has no command/request identity.
        // CRPACKError.LowBattery is 0x08 in the bundled glasses SDK.
        if code == 9 {
            // Task conflict: the glasses are still finishing the previous task, typically the LIVE mode a reconnect
            // has just left. Failing at once made the time machine reopen and get refused again and again, stuck at 0%
            // (#436, device log). As the file link does: leave LIVE mode, then enter again after a pause, 4 times at most.
            if liveObserved || enterRetryAt != nil { return [] }
            guard enterAttempts < 4 else { return fail(.busy, now: now) }
            enterRetryAt = now + 3; deadline = max(deadline, now + 30)
            return [.exit]
        }
        return code == 0 ? [] : fail(code == 0x08 ? .lowBattery : .rejected, now: now)
    }
    public mutating func tick(now: TimeInterval) -> [Action] {
        guard now.isFinite, now >= 0, phase != .closed else { return [] }
        if phase == .closing, now >= deadline { phase = .closed; return [.event(.closed(confirmed: false))] }
        // Some glasses stop answering status polls while RTSP video is active.
        // The live socket and device link report actual media/link loss.
        if phase != .ready, now >= deadline { return fail(.timeout, now: now) }
        if phase == .starting, let retry = enterRetryAt, now >= retry {
            enterRetryAt = nil; enterAttempts += 1; nextPoll = now + 1
            return [.enter]
        }
        if now >= nextPoll { nextPoll = now + 1; return [.readStatus] }
        return []
    }
    public mutating func close(now: TimeInterval) -> [Action] {
        guard now.isFinite, now >= 0, phase != .closing, phase != .closed else { return [] }
        if !entered { phase = .closed; return [.event(.closed(confirmed: true))] }
        phase = .closing; phaseStarted = now; deadline = now + 8; nextPoll = now + 1
        return [.exit, .readStatus]
    }
    public mutating func disconnected() -> [Action] {
        guard phase != .closed else { return [] }
        let reportFailure = phase != .closing
        phase = .closed
        return (reportFailure ? [.event(.failed(.disconnected))] : []) + [.event(.closed(confirmed: !entered))]
    }
    private mutating func fail(_ failure: GlassesLiveLinkFailure, now: TimeInterval) -> [Action] {
        [.event(.failed(failure))] + close(now: now)
    }
    private mutating func openIfReady(now: TimeInterval) -> [Action] {
        guard liveObserved, let endpoint else { return [] }
        phase = .ready; deadline = now + 8
        return [.event(.opened(endpoint))]
    }
}
