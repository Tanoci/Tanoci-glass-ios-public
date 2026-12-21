import Foundation

public enum GlassesFileLinkFailure: Error, Equatable, Sendable {
    case disconnected, busy, timeout, rejected, lowBattery, invalidAddress, interrupted, reconnectRequired
    public var message: String {
        switch self {
        case .disconnected: return "안경을 연결한 뒤 다시 시도해 주세요."
        case .busy: return "안경에서 진행 중인 촬영·녹음·전송을 종료한 뒤 다시 시도해 주세요."
        case .timeout: return "안경 파일 연결의 응답을 확인하지 못했어요."
        case .rejected: return "안경이 파일 연결 요청을 수락하지 않았어요."
        case .lowBattery: return "안경 배터리가 30% 이하라 파일을 보낼 수 없어요. 안경을 충전한 뒤 다시 가져와 주세요."
        case .invalidAddress: return "안경 파일 연결 주소를 확인하지 못했어요."
        case .interrupted: return "안경 파일 연결이 끊겼어요."
        case .reconnectRequired: return "이전 파일 연결의 종료를 확인하지 못했어요. 안경을 다시 연결해 주세요."
        }
    }
}

public enum GlassesFileLinkEvent: Equatable, Sendable {
    /// Join the glasses hotspot while the SDK is still resolving its file URL.
    case modeReady
    /// SDK FILE mode and base URL are ready; iPhone association is still separate.
    case opened(GlassesMediaEndpoint)
    case failed(GlassesFileLinkFailure)
    case closed(confirmed: Bool)
}

@MainActor public protocol GlassesFileLinkPort: AnyObject {
    func isFileDeviceCurrent(_ device: UUID) -> Bool
    func openFileLink(device: UUID, owner: UUID, ssid: String, password: String,
        receive: @escaping @MainActor (GlassesFileLinkEvent) -> Void) throws
    /// Scoped to the operation that issued enter; never exits somebody else's mode.
    func closeFileLink(owner: UUID)
    /// 블루투스로 읽은 안경의 사진·영상 개수 (#394). Wi-Fi 없이 빈 안경을 알아낸다. 답이 없으면 nil.
    func glassesMediaFileCount(device: UUID) async -> (photos: UInt32, videos: UInt32)?
    /// 종료가 확인되지 않은 이전 파일 연결을 다시 정리한다 (#394). 안경 파일 모드가 꺼진 것을 확인하면 true.
    func retirePreviousFileLink() async -> Bool
}

public extension GlassesFileLinkPort {
    func glassesMediaFileCount(device: UUID) async -> (photos: UInt32, videos: UInt32)? { nil }
    func retirePreviousFileLink() async -> Bool { true }
}

/// Times are monotonic seconds relative to this request. Generic action success
/// is not a readiness receipt. No SDK object or Wi-Fi credential enters this policy.
public struct GlassesFileLinkPolicy: Sendable {
    public enum Phase: Equatable, Sendable { case checking, starting, ready, closing, closed }
    public enum Action: Equatable, Sendable {
        case readStatus, enter, exit, event(GlassesFileLinkEvent)
    }
    public private(set) var phase: Phase = .checking
    private var entered = false
    private var syncObserved = false
    private var modeReadyAt: TimeInterval?
    private var modeReadyAnnounced = false
    private var endpoint: GlassesMediaEndpoint?
    private var phaseStarted: TimeInterval = 0
    private var deadline: TimeInterval = 15
    private var nextPoll: TimeInterval = 1
    private var enterAttempts = 1
    private var enterRetryAt: TimeInterval?
    public init() {}
    /// Seconds after FILE mode is observed before the hotspot join starts.
    public static let hotspotAnnounceDelay: TimeInterval = 2
    /// #416: While a long video downloads over Wi-Fi, BLE status replies can lag for several
    /// seconds. Allow this long without a status reply before treating the link as lost.
    public static let readyStatusGrace: TimeInterval = 20
    /// Status is read twice a second while FILE mode starts, once a second otherwise.
    private var pollInterval: TimeInterval { phase == .starting ? 0.5 : 1 }

    public mutating func status(fileSync: Bool, otherBusy: Bool, observedAt: TimeInterval, now: TimeInterval) -> [Action] {
        guard now.isFinite, observedAt.isFinite, observedAt >= phaseStarted, observedAt <= now else { return [] }
        let expired = tick(now: now)
        if expired.contains(where: { if case .event = $0 { return true }; return false }) { return expired }
        switch phase {
        case .checking:
            if fileSync || otherBusy { return fail(.busy, now: now) }
            entered = true; phase = .starting; phaseStarted = now; deadline = now + 20; nextPoll = now + 1
            return [.enter]
        case .starting:
            if otherBusy { return fail(.busy, now: now) }
            if !fileSync, let enterRetryAt, now >= enterRetryAt {
                self.enterRetryAt = nil
                enterAttempts += 1
                return [.enter]
            }
            let becameReady = fileSync && !syncObserved
            syncObserved = fileSync
            // The vendor example waits five seconds for the FILE hotspot to start broadcasting.
            // Announce after two: the hotspot side keeps checking association and still applies
            // its configuration no earlier than five seconds, so only idle waiting is removed (#365).
            if becameReady { modeReadyAt = now + Self.hotspotAnnounceDelay; deadline = now + 60 }
            if !fileSync { modeReadyAt = nil }
            let hotspotReady = !modeReadyAnnounced && fileSync && now >= (modeReadyAt ?? .infinity)
            if hotspotReady { modeReadyAnnounced = true }
            return (hotspotReady ? [.event(.modeReady)] : []) + openIfReady(now: now)
        case .ready:
            if !fileSync || otherBusy { return fail(.interrupted, now: now) }
            deadline = now + Self.readyStatusGrace
            return []
        case .closing:
            if !fileSync { phase = .closed; return [.event(.closed(confirmed: true))] }
            return []
        case .closed: return []
        }
    }
    public mutating func baseURL(_ raw: String, observedAt: TimeInterval, now: TimeInterval) -> [Action] {
        guard phase == .starting, observedAt.isFinite, observedAt >= phaseStarted, observedAt <= now else { return [] }
        if now >= deadline { return fail(.timeout, now: now) }
        guard let value = try? GlassesMediaEndpoint(raw) else { return fail(.invalidAddress, now: now) }
        // Changing an already received address cannot silently redirect this owner.
        if let endpoint, endpoint != value { return fail(.invalidAddress, now: now) }
        endpoint = value
        let opened = openIfReady(now: now)
        return opened.isEmpty ? [.readStatus] : opened
    }
    public mutating func actionResult(code: UInt32, observedAt: TimeInterval, now: TimeInterval) -> [Action] {
        guard phase == .starting, observedAt.isFinite, observedAt >= phaseStarted, observedAt <= now else { return [] }
        if now >= deadline { return fail(.timeout, now: now) }
        // Generic action results have no request identity; only task-conflict 9
        // can justify retrying enter. Other codes cannot reject this file request,
        // except CRPACKError.LowBattery (0x08): the glasses refuse FILE mode at 30% or less
        // and say so ("Low battery: 28 <= 30"). Waiting for the deadline only hides that (#416).
        if code == 0x08, !syncObserved { return fail(.lowBattery, now: now) }
        if code == 9 {
            if syncObserved || enterRetryAt != nil { return [] }
            guard enterAttempts < 4 else { return fail(.busy, now: now) }
            enterRetryAt = now + 3
            return []
        }
        return []
    }
    public mutating func tick(now: TimeInterval) -> [Action] {
        guard now.isFinite, now >= 0, phase != .closed else { return [] }
        if phase == .closing, now >= deadline { phase = .closed; return [.event(.closed(confirmed: false))] }
        if now >= deadline { return fail(.timeout, now: now) }
        if now >= nextPoll {
            nextPoll = now + pollInterval
            return phase == .closing ? [.exit, .readStatus] : [.readStatus]
        }
        return []
    }
    public mutating func close(now: TimeInterval) -> [Action] {
        guard phase != .closing, phase != .closed else { return [] }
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
    private mutating func fail(_ failure: GlassesFileLinkFailure, now: TimeInterval) -> [Action] {
        [.event(.failed(failure))] + close(now: now)
    }
    private mutating func openIfReady(now: TimeInterval) -> [Action] {
        guard syncObserved, modeReadyAnnounced, let endpoint else { return [] }
        phase = .ready; deadline = now + Self.readyStatusGrace
        return [.event(.opened(endpoint))]
    }
}
