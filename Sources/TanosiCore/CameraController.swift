import Foundation

public enum CameraOrientation: Sendable { case portrait, portraitUpsideDown, landscapeLeft, landscapeRight }
public enum CameraPhase: Equatable, Sendable { case idle, preparing, preview, capturing, stopping, failed }
public enum CameraFailure: Error, Equatable, Sendable {
    case denied, unavailable, capture, interrupted, timeout, invalidImage, busy
    public var message: String {
        switch self {
        case .denied: return "촬영하려면 iPhone 설정에서 카메라 권한을 허용해 주세요."
        case .unavailable: return "이 기기에서 카메라를 시작하지 못했어요."
        case .capture: return "사진 촬영에 실패했어요. 다시 시도해 주세요."
        case .interrupted: return "카메라 사용이 중단됐어요. 다시 열어 주세요."
        case .timeout: return "카메라 응답 시간이 초과됐어요. 다시 열어 주세요."
        case .invalidImage: return "촬영한 사진을 읽지 못했어요. 다시 촬영해 주세요."
        case .busy: return "다른 기능이 카메라를 사용하고 있어요."
        }
    }
}

@MainActor public protocol CameraHardware: AnyObject {
    var onFailure: (@MainActor (CameraFailure) -> Void)? { get set }
    func prepare() async throws
    func capture(orientation: CameraOrientation) async throws -> Data
    /// Returns only after capture callbacks are cancelled and hardware stops.
    func stop() async
}

/// Owns one camera lease until the hardware stop barrier completes. Generation
/// checks prevent a permission result or late photo from reviving a closed view.
@MainActor public final class CameraController {
    public private(set) var phase: CameraPhase = .idle
    public private(set) var message = "촬영할 장면을 확인해 주세요."
    public var onChange: (@MainActor () -> Void)?
    public var onPhoto: (@MainActor (Data) -> Void)?
    private let hardware: any CameraHardware
    private let activities: ActivityCoordinator
    private let timeoutNanoseconds: UInt64
    private var lease: ActivityLease?
    private var generation = UUID()
    private var operation: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var stopping: Task<Void, Never>?

    public init(hardware: any CameraHardware, activities: ActivityCoordinator, timeoutNanoseconds: UInt64 = 20_000_000_000) {
        self.hardware = hardware; self.activities = activities; self.timeoutNanoseconds = timeoutNanoseconds
    }
    public func start() {
        guard phase == .idle || phase == .failed, stopping == nil else { return }
        do { lease = try activities.acquire(.camera, resources: [.camera]) }
        catch { phase = .failed; message = CameraFailure.busy.message; onChange?(); return }
        generation = UUID(); let ticket = generation
        phase = .preparing; message = "카메라를 준비하고 있어요."; onChange?()
        hardware.onFailure = { [weak self] failure in
            guard let self, self.generation == ticket else { return }; self.stop(failure: failure)
        }
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.hardware.prepare()
                guard self.generation == ticket, !Task.isCancelled else { return }
                self.phase = .preview; self.message = "촬영할 장면을 확인해 주세요."; self.onChange?()
            } catch {
                if self.generation == ticket { self.stop(failure: error as? CameraFailure ?? .unavailable) }
            }
        }
    }
    public func capture(orientation: CameraOrientation = .portrait) {
        guard phase == .preview else { return }
        let ticket = generation
        phase = .capturing; message = "사진을 촬영하고 있어요."; onChange?()
        deadline = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(nanoseconds: self.timeoutNanoseconds) } catch { return }
            if self.generation == ticket, self.phase == .capturing { self.stop(failure: .timeout) }
        }
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                let image = try await self.hardware.capture(orientation: orientation)
                guard self.generation == ticket, !Task.isCancelled else { return }
                guard image.count >= 4, image.count <= 20 * 1_024 * 1_024,
                      image.prefix(2) == Data([0xff, 0xd8]), image.suffix(2) == Data([0xff, 0xd9]) else { throw CameraFailure.invalidImage }
                self.deadline?.cancel(); self.deadline = nil
                self.phase = .preview; self.message = "사진을 가져오고 있어요."; self.onChange?()
                self.onPhoto?(image)
                self.stop()
            } catch {
                if self.generation == ticket { self.stop(failure: error as? CameraFailure ?? .capture) }
            }
        }
    }
    public func stop(failure: CameraFailure? = nil) {
        guard stopping == nil else { return }
        generation = UUID(); operation?.cancel(); operation = nil; deadline?.cancel(); deadline = nil
        hardware.onFailure = nil
        guard let owned = lease else {
            phase = failure == nil ? .idle : .failed
            message = failure?.message ?? "카메라를 닫았어요."; onChange?(); return
        }
        phase = .stopping; message = "카메라를 닫고 있어요."; onChange?()
        stopping = Task { [weak self] in
            guard let self else { return }
            await self.hardware.stop()
            self.activities.release(owned); self.lease = nil; self.stopping = nil
            self.phase = failure == nil ? .idle : .failed
            self.message = failure?.message ?? "카메라를 닫았어요."; self.onChange?()
        }
    }
}
