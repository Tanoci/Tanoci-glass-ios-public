import Foundation

public enum GlassesVoiceWakeFailure: Error, Equatable, Sendable {
    case disconnected, busy, read, write, reconnectRequired
    public var message: String {
        switch self {
        case .disconnected: return "안경을 연결해 주세요."
        case .busy: return "안경 설정 확인 중"
        case .read: return "안경 설정을 확인하지 못했어요."
        case .write: return "안경에 설정을 보내지 못했어요."
        case .reconnectRequired: return "이전 안경 응답을 확인하지 못했어요. 안경을 다시 연결해 주세요."
        }
    }
}
@MainActor public protocol GlassesVoiceWakePort: AnyObject {
    func isVoiceWakeTargetCurrent(_ target: GlassesControlTarget) -> Bool
    func readVoiceWake(target: GlassesControlTarget, request: UUID,
        complete: @escaping @MainActor (Result<Bool, GlassesVoiceWakeFailure>) -> Void) throws
    func writeVoiceWake(target: GlassesControlTarget, enabled: Bool) throws
    /// An unanswered SDK callback slot must not be reused on the same link.
    func cancelVoiceWake(request: UUID)
}
public struct GlassesVoiceWakeState: Equatable, Sendable {
    public var desired = false
    public var actual: Bool?
    public var busy = false
    public var error: String?
    public init() {}
}
/// Firmware switch only: never starts capture or filters button/dialogue events.
@MainActor public final class GlassesVoiceWakeController {
    public private(set) var state = GlassesVoiceWakeState()
    public private(set) var target: GlassesControlTarget?
    public var onChange: (@MainActor () -> Void)?
    private let port: any GlassesVoiceWakePort
    private let load: @MainActor (UUID) throws -> Bool
    private let save: @MainActor (UUID, Bool) throws -> Void
    private let schedule: @MainActor (UInt64, @escaping @MainActor () -> Void) -> Void
    private var generation = UUID()
    private var readID: UUID?

    public init(port: any GlassesVoiceWakePort, load: @escaping @MainActor (UUID) throws -> Bool,
                save: @escaping @MainActor (UUID, Bool) throws -> Void,
                schedule: @escaping @MainActor (UInt64, @escaping @MainActor () -> Void) -> Void = { milliseconds, action in
                    Task { try? await Task.sleep(nanoseconds: milliseconds * 1_000_000); action() }
                }) {
        self.port = port; self.load = load; self.save = save; self.schedule = schedule
    }
    public func setTarget(_ next: GlassesControlTarget?) {
        guard target != next else { return }
        generation = UUID(); let pending = readID; readID = nil
        target = next; state = .init()
        if let pending { port.cancelVoiceWake(request: pending) }
        onChange?()
        if let next, target == next { restore() }
    }
    public func restore() {
        guard !state.busy, let target, port.isVoiceWakeTargetCurrent(target) else { return }
        do {
            let desired = try load(target.device)
            guard self.target == target else { return }
            begin(desired, target: target)
        } catch { guard self.target == target else { return }; state.error = "저장된 설정을 읽지 못했어요."; onChange?() }
    }
    public func apply(_ desired: Bool) {
        guard !state.busy, let target, port.isVoiceWakeTargetCurrent(target) else { return }
        do { try save(target.device, desired) }
        catch { guard self.target == target else { return }; state.error = "설정을 저장하지 못했어요."; onChange?(); return }
        guard self.target == target else { return }
        // Persist intent even when a later OFF write fails, matching Android.
        begin(desired, target: target)
    }
    private func begin(_ desired: Bool, target: GlassesControlTarget) {
        generation = UUID(); let token = generation
        state = .init(); state.desired = desired; state.busy = true; onChange?()
        guard current(token, target) else { return }
        schedule(8_000) { [weak self] in
            guard let self, self.generation == token, self.state.busy else { return }
            self.finish(token, actual: nil, error: "안경의 응답을 확인하지 못했어요. 다시 적용해 주세요.")
        }
        read(token, target: target, attempt: 0)
    }
    private func current(_ token: UUID, _ target: GlassesControlTarget) -> Bool {
        generation == token && self.target == target && state.busy && port.isVoiceWakeTargetCurrent(target)
    }
    private func read(_ token: UUID, target: GlassesControlTarget, attempt: Int) {
        guard current(token, target) else { return }
        let request = UUID(); readID = request
        do {
            try port.readVoiceWake(target: target, request: request) { [weak self] result in
                guard let self, self.current(token, target), self.readID == request else { return }
                self.readID = nil
                switch result {
                case .failure(let failure): self.finish(token, actual: nil, error: failure.message)
                case .success(let actual):
                    if actual == self.state.desired { self.finish(token, actual: actual, error: nil); return }
                    if attempt == 0 {
                        do { try self.port.writeVoiceWake(target: target, enabled: self.state.desired) }
                        catch { self.finish(token, actual: nil, error: (error as? GlassesVoiceWakeFailure)?.message ?? GlassesVoiceWakeFailure.write.message); return }
                    } else if attempt >= 3 {
                        self.finish(token, actual: actual, error: "안경에 설정이 반영되지 않았어요. 다시 적용해 주세요."); return
                    }
                    guard self.current(token, target) else { return }
                    self.schedule(500) { [weak self] in self?.read(token, target: target, attempt: attempt + 1) }
                }
            }
        } catch { finish(token, actual: nil, error: (error as? GlassesVoiceWakeFailure)?.message ?? GlassesVoiceWakeFailure.read.message) }
    }
    private func finish(_ token: UUID, actual: Bool?, error: String?) {
        guard generation == token else { return }
        generation = UUID(); let pending = readID; readID = nil
        state.actual = actual; state.busy = false; state.error = error
        if let pending { port.cancelVoiceWake(request: pending) }
        onChange?()
    }
}
