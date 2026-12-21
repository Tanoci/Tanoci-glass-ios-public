import Foundation

public struct DeviceActionResult: Equatable, Sendable {
    public let status: String
    public let message: String
    public var ok: Bool { ["completed", "opened", "requested"].contains(status) }
    public init(_ status: String, _ message: String) { self.status = status; self.message = message }
    public func json() throws -> String { try OmniProtocol.json(["ok": ok, "status": status, "message": message]) }
}
public struct DeviceActionDetail: Equatable, Sendable {
    public let label: String, value: String
    public let sensitive: Bool
    public init(_ label: String, _ value: String, sensitive: Bool = false) { self.label = label; self.value = value; self.sensitive = sensitive }
}
public struct DeviceConfirmationState: Equatable, Sendable {
    public enum Phase: Sendable { case awaiting, executing }
    public let id: UUID
    public let title: String, description: String
    public let details: [DeviceActionDetail]
    public var phase: Phase
}

/// Confirmation is a device UI decision, never inferred from model output.
/// The owning tool retains execution and cannot overlap an unretired operation.
@MainActor public final class DeviceActionConfirmation {
    public private(set) var state: DeviceConfirmationState? { didSet { onChange?(state) } }
    public var onChange: (@MainActor (DeviceConfirmationState?) -> Void)?
    /// #377: true for a request title the app runs without the phone dialog while TANOCI is in the background
    /// (alarms, calendar, memos during a glasses conversation). The result is then sent as a notification.
    public var backgroundApproval: (@MainActor (String) -> Bool)?
    public var backgroundCompleted: (@MainActor (String, DeviceActionResult) -> Void)?
    private let available: @MainActor () -> Bool
    private let now: @MainActor () -> Double
    private let wait: @Sendable () async throws -> Void
    private var owner: UUID?
    private var epoch = UUID()
    private var deadline: Double?
    private var decision: CheckedContinuation<Bool, Never>?
    private var timeout: Task<Void, Never>?
    private var timedOut = false
    public init(available: @escaping @MainActor () -> Bool,
                now: @escaping @MainActor () -> Double = { ProcessInfo.processInfo.systemUptime },
                wait: @escaping @Sendable () async throws -> Void = { try await Task.sleep(nanoseconds:20_000_000_000) }) {
        self.available = available; self.now = now; self.wait = wait
    }
    public func confirm(id: UUID) {
        guard state?.id == id, state?.phase == .awaiting else { return }
        guard available() else { cancel(id:id); return }
        let current = now()
        guard let deadline, current.isFinite, current < deadline else { expire(id: id); return }
        state?.phase = .executing
        timeout?.cancel(); timeout = nil; let continuation = decision; decision = nil; continuation?.resume(returning: true)
    }
    public func cancel(id: UUID) {
        guard state?.id == id, state?.phase == .awaiting else { return }
        timeout?.cancel(); timeout = nil; let continuation = decision; decision = nil; state = nil; continuation?.resume(returning: false)
    }
    public func cancelSession() {
        epoch = UUID(); timeout?.cancel(); timeout = nil; state = nil
        let continuation = decision; decision = nil; continuation?.resume(returning: false)
        // owner survives until the actual execution returns.
    }
    private func expire(id: UUID) {
        guard state?.id == id, state?.phase == .awaiting else { return }
        timedOut = true; cancel(id: id)
    }
    public func run(title: String, spoken: String, sharesPrivateData: Bool, details: [DeviceActionDetail],
                    authorization: (@MainActor () -> Bool)? = nil,
                    execute: @escaping @MainActor () async throws -> DeviceActionResult) async throws -> DeviceActionResult {
        try Task.checkCancellation()
        guard owner == nil else { return .init("busy", "다른 기기 요청을 처리하고 있어요.") }
        let automatic = backgroundApproval?(title) == true
        guard automatic || available() else { return .init("foreground_required", "휴대폰의 AI 대화 화면에서 내용을 확인한 뒤 실행할 수 있어요.") }
        let id = UUID(), ticket = epoch, started = now()
        guard started.isFinite else { throw VoiceFailure.invalidProtocol }
        owner = id; timedOut = false; deadline = started + 20
        defer {
            if owner == id { timeout?.cancel(); timeout = nil; decision = nil; state = nil; deadline = nil; owner = nil }
        }
        return try await withTaskCancellationHandler(operation: {
            let confirmed: Bool
            if let authorization {
                guard authorization() else { return .init("consent_changed", "등록 허용 설정이 바뀌어 실행하지 않았어요. 다시 확인해 주세요.") }
                confirmed = true
            } else if automatic { confirmed = true
            } else { confirmed = await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning:false); return }
                decision = continuation
                state = .init(id:id, title:title + " 내용을 확인해 주세요",
                    description: sharesPrivateData ? "허용하면 조회한 내용을 AI 답변에 사용합니다." : "허용하면 표시된 작업을 실행합니다.",
                    details:[.init("사용자 요청",MeetingMemoryContext.prefix(spoken,units:500),sensitive:true)] + details, phase:.awaiting)
                let wait = self.wait
                timeout = Task { [weak self] in
                    do { try await wait() } catch { return }
                    guard !Task.isCancelled else { return }; self?.expire(id:id)
                }
            } }
            try Task.checkCancellation()
            guard epoch == ticket else { throw CancellationError() }
            guard confirmed else { return .init(timedOut ? "confirmation_timeout" : "cancelled", timedOut ? "확인 시간이 지나 실행하지 않았어요." : "사용자가 취소해 실행하지 않았어요.") }
            guard automatic || available() else { return .init("foreground_required", "앱의 AI 대화 화면을 열고 다시 요청해 주세요.") }
            if let authorization, !authorization() { return .init("consent_changed", "등록 허용 설정이 바뀌어 실행하지 않았어요. 다시 확인해 주세요.") }
            let result: DeviceActionResult
            do { result = try await execute() }
            catch is CancellationError { throw CancellationError() }
            catch { result = .init("failed", "작업을 완료하지 못했어요. 기기에서 상태를 확인해 주세요.") }
            try Task.checkCancellation(); guard epoch == ticket else { throw CancellationError() }
            if automatic { backgroundCompleted?(title, result) }
            return result
        }, onCancel: { Task { @MainActor [weak self] in if self?.owner == id { self?.cancelSession() } } })
    }
}
