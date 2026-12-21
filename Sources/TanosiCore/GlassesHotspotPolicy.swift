import Foundation

public enum GlassesHotspotFailure: Error, Equatable, Sendable {
    /// iOS는 앱이 화면에 없을 때 Wi-Fi 연결 요청(NEHotspotConfiguration apply)을 처리하지 않는다 (#365).
    case busy, denied, configuration, timeout, lost, background
    public var message: String {
        switch self {
        case .background: return "앱을 열면 안경 사진을 이어서 가져와요."
        case .busy: return "이전 안경 Wi-Fi 연결을 정리하고 있어요. 잠시 뒤 다시 시도해 주세요."
        case .denied: return "안경 Wi-Fi 연결을 허용해야 파일을 가져올 수 있어요."
        case .configuration: return "안경 Wi-Fi 연결 설정을 적용하지 못했어요."
        case .timeout: return "안경 Wi-Fi에 연결하지 못했어요. 안경을 가까이 두고 다시 시도해 주세요."
        case .lost: return "안경 Wi-Fi 연결이 끊겼어요."
        }
    }
}

/// A remove request alone never releases the singleton apply slot. Even after
/// cancellation, wait for apply's callback, remove again, then observe absence
/// from the app's configured SSIDs. This is a configuration receipt, not proof
/// that iOS restored the user's previous network or internet connectivity.
public struct GlassesHotspotPolicy: Sendable {
    public enum Phase: Equatable, Sendable { case applying, verifying, ready, retiring, closed }
    public enum Action: Equatable, Sendable {
        case checkAssociation, removeConfiguration, checkConfigurations, joined
        case failed(GlassesHotspotFailure), retired
    }
    public private(set) var phase: Phase = .applying
    private let preserveConfiguration: Bool
    private var applySettled = false
    private var deadline: TimeInterval = 30
    private var nextCheck: TimeInterval = 0
    private var removeIssued = false
    public init(preserveConfiguration: Bool = false) { self.preserveConfiguration = preserveConfiguration }

    public mutating func applied(failure: GlassesHotspotFailure?, now: TimeInterval) -> [Action] {
        guard !applySettled, phase != .closed else { return [] }
        applySettled = true
        if phase == .retiring {
            if preserveConfiguration { phase = .closed; return [.retired] }
            removeIssued = true; return [.removeConfiguration, .checkConfigurations]
        }
        if let failure { return fail(failure) }
        if now >= deadline { return fail(.timeout) }
        phase = .verifying; nextCheck = now + 1
        return [.checkAssociation]
    }
    public mutating func association(matches: Bool, now: TimeInterval) -> [Action] {
        guard phase == .verifying || phase == .ready else { return [] }
        if now >= deadline { return fail(phase == .ready ? .lost : .timeout) }
        if matches {
            let announce = phase == .verifying
            // iOS can briefly return no current SSID while routes settle,
            // even while the glasses HTTP connection remains usable.
            phase = .ready; deadline = now + 15
            return announce ? [.joined] : []
        }
        // fetchCurrent can briefly return nil while iOS changes routes.
        // Keep the verified association until the bounded grace period expires.
        return []
    }
    /// 백그라운드에서 iOS가 연결 요청에 답하지 않을 때 (#422). 앱이 다시 열려 연결을 요청할 때까지 기다린다.
    /// 응답 없는 요청은 끝난 것으로 보지 않고, 다음 요청의 응답을 받는다.
    public mutating func waitForForeground(now: TimeInterval, seconds: TimeInterval = 90) -> [Action] {
        guard phase == .applying, !applySettled else { return [] }
        deadline = max(deadline, now + seconds)
        return []
    }
    public mutating func configurationPresent(_ present: Bool) -> [Action] {
        guard phase == .retiring, applySettled, removeIssued else { return [] }
        if present { return [.removeConfiguration] }
        phase = .closed; return [.retired]
    }
    public mutating func tick(now: TimeInterval) -> [Action] {
        guard now.isFinite, now >= 0, phase != .closed else { return [] }
        if phase != .retiring, now >= deadline { return fail(phase == .ready ? .lost : .timeout) }
        guard now >= nextCheck else { return [] }
        nextCheck = now + 1
        switch phase {
        case .verifying, .ready: return [.checkAssociation]
        case .retiring: return applySettled && !preserveConfiguration ? [.checkConfigurations] : []
        case .applying, .closed: return []
        }
    }
    public mutating func close() -> [Action] {
        guard phase != .retiring, phase != .closed else { return [] }
        phase = .retiring
        if preserveConfiguration {
            if applySettled { phase = .closed; return [.retired] }
            return []
        }
        removeIssued = true
        return applySettled ? [.removeConfiguration, .checkConfigurations] : [.removeConfiguration]
    }
    private mutating func fail(_ failure: GlassesHotspotFailure) -> [Action] {
        let cleanup = close()
        return preserveConfiguration ? [.failed(failure)] + cleanup : cleanup + [.failed(failure)]
    }
}
