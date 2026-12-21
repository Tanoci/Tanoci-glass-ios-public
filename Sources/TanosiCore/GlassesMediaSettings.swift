import Foundation

public struct GlassesVideoSettings: Codable, Equatable, Sendable {
    public var seconds: Int
    public var fps: Int
    /// 1–10 minutes in 1-minute steps, matching the Android settings slider.
    public static let durations = Array(stride(from: 60, through: 600, by: 60))
    public static let frameRates = [15, 24, 30]
    public var selectable: Bool { Self.durations.contains(seconds) && Self.frameRates.contains(fps) }
    public var validReadback: Bool { seconds > 0 && seconds <= Int(UInt32.max) && fps > 0 && fps <= Int(UInt32.max) }
    public var durationLabel: String { seconds % 60 == 0 ? "\(seconds / 60)분" : "\(seconds)초" }
    public init(seconds: Int = 600, fps: Int = 30) { self.seconds = seconds; self.fps = fps }
}
public enum GlassesMediaFailure: Error, Equatable, Sendable {
    case disconnected, busy, read, write, reconnectRequired
    public var message: String {
        switch self {
        case .disconnected: return "안경을 연결해 주세요."
        case .busy: return "촬영·파일 전송을 마친 뒤 설정해 주세요."
        case .read: return "설정을 읽지 못했어요."
        case .write: return "설정을 적용하지 못했어요."
        case .reconnectRequired: return "이전 안경 응답을 확인하지 못했어요. 안경을 다시 연결해 주세요."
        }
    }
}
@MainActor public protocol GlassesMediaSettingsPort: AnyObject {
    func isMediaDeviceCurrent(_ device: UUID) -> Bool
    /// Complete only with a device readback. Returning from a write is not ACK.
    func mediaSettings(device: UUID, request: UUID, desired: GlassesVideoSettings?,
        complete: @escaping @MainActor (Result<GlassesVideoSettings, GlassesMediaFailure>) -> Void) throws
    func cancelMediaSettings(request: UUID)
}
public struct GlassesMediaSettingsState: Equatable, Sendable {
    public var busy = false
    public var current: GlassesVideoSettings?
    public var message: String?
    public init() {}
}
@MainActor public final class GlassesMediaSettingsController {
    public private(set) var state = GlassesMediaSettingsState()
    public private(set) var device: UUID?
    public var onChange: (@MainActor () -> Void)?
    private let port: any GlassesMediaSettingsPort
    private let activities: ActivityCoordinator
    private let persist: @MainActor (UUID, GlassesVideoSettings) throws -> Void
    private let timeoutNanoseconds: UInt64
    private var request: UUID?
    private var lease: ActivityLease?
    private var timeout: Task<Void, Never>?
    public init(port: any GlassesMediaSettingsPort, activities: ActivityCoordinator,
                timeoutNanoseconds: UInt64 = 8_000_000_000,
                persist: @escaping @MainActor (UUID, GlassesVideoSettings) throws -> Void = { _, _ in }) {
        self.port = port; self.activities = activities; self.persist = persist
        self.timeoutNanoseconds = timeoutNanoseconds
    }
    public func setDevice(_ id: UUID?) {
        guard device != id else { return }
        device = id; reset()
    }
    public func reset() {
        let old = request; request = nil
        timeout?.cancel(); timeout = nil
        if let old { port.cancelMediaSettings(request: old) }
        if let lease { activities.release(lease); self.lease = nil }
        state = GlassesMediaSettingsState(); onChange?()
    }
    public func refresh() { begin(nil) }
    public func apply(_ desired: GlassesVideoSettings) {
        guard !state.busy else { return }
        guard desired.selectable, state.current != nil else {
            state.message = "설정값을 확인해 주세요."; onChange?(); return
        }
        begin(desired)
    }
    private func begin(_ desired: GlassesVideoSettings?) {
        guard !state.busy else { return }
        guard let device, port.isMediaDeviceCurrent(device) else {
            state.current = nil; state.message = GlassesMediaFailure.disconnected.message; onChange?(); return
        }
        do { lease = try activities.acquire(.settings, resources: [.glassesMedia]) }
        catch { state.message = GlassesMediaFailure.busy.message; onChange?(); return }
        let ticket = UUID(); request = ticket
        state.busy = true; state.message = desired == nil ? "불러오는 중" : "적용 중"
        onChange?()
        guard request == ticket, self.device == device else { return }
        timeout = Task { [weak self, timeoutNanoseconds] in
            do { try await Task.sleep(nanoseconds: timeoutNanoseconds) } catch { return }
            guard let self, self.request == ticket else { return }
            self.finish(ticket, value: nil, message: "안경의 응답을 확인하지 못했어요. 다시 불러와 주세요.")
        }
        do {
            try port.mediaSettings(device: device, request: ticket, desired: desired) { [weak self] result in
                guard let self, self.request == ticket, self.device == device else { return }
                guard self.port.isMediaDeviceCurrent(device) else {
                    self.finish(ticket, value: nil, message: GlassesMediaFailure.disconnected.message); return
                }
                switch result {
                case .failure(let failure): self.finish(ticket, value: nil, message: failure.message)
                case .success(let actual):
                    guard actual.validReadback else { self.finish(ticket, value: nil, message: GlassesMediaFailure.read.message); return }
                    if let desired, desired != actual {
                        self.finish(ticket, value: actual, message: "기기가 설정을 수락하지 않았어요. 현재 값을 표시합니다.")
                    } else {
                        if desired != nil {
                            do { try self.persist(device, actual) }
                            catch { self.finish(ticket, value: actual, message: "기기에 적용됐지만 앱 저장에 실패했어요."); return }
                        }
                        self.finish(ticket, value: actual, message: desired == nil ? "현재 안경 설정" : "적용 완료")
                    }
                }
            }
        } catch { finish(ticket, value: nil, message: (error as? GlassesMediaFailure)?.message ?? GlassesMediaFailure.read.message) }
    }
    private func finish(_ ticket: UUID, value: GlassesVideoSettings?, message: String) {
        guard request == ticket else { return }
        request = nil; timeout?.cancel(); timeout = nil
        port.cancelMediaSettings(request: ticket)
        if let lease { activities.release(lease); self.lease = nil }
        state.busy = false; state.current = value; state.message = message; onChange?()
    }
}
