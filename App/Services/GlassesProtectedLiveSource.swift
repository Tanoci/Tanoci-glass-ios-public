import Foundation
import TanosiCore

/// Public live consumers receive only privacy-rendered frames. Decoding or
/// `start` success alone must never be used as the publish-ready predicate.
@MainActor final class GlassesProtectedLiveSource {
    enum Event { case frame(ProtectedLiveFrame), blocked, failed(GlassesStreamFailure) }
    private let source: GlassesLiveVideoSource
    private var processor: LivePrivacyProcessor?
    private var receive: (@MainActor (Event) -> Void)?
    private var closing: Task<Bool, Never>?
    init(port: any GlassesLiveLinkPort, activities: ActivityCoordinator, mode: BroadcastPrivacy,
         receive: @escaping @MainActor (Event) -> Void) {
        self.receive = receive; source = GlassesLiveVideoSource(port: port, activities: activities)
        processor = LivePrivacyProcessor(mode: mode) { [weak self] event in
            guard let self, self.closing == nil else { return }
            switch event {
            case .frame(let frame): self.receive?(.frame(frame))
            case .blocked: self.receive?(.blocked)
            }
        }
    }
    func start(device: UUID) async throws {
        guard closing == nil else { throw GlassesStreamFailure.lostStream }
        receive?(.blocked)
        do {
            try await source.start(device: device) { [weak self] event in
                guard let self, self.closing == nil else { return }
                switch event {
                case .frame(let frame): self.processor?.submit(frame)
                case .discontinuity: self.processor?.interruptTracking()
                case .failed(let error):
                    self.processor?.interruptTracking(); self.receive?(.failed(error))
                    Task { [weak self] in _ = await self?.close() }
                }
            }
        } catch {
            processor?.interruptTracking()
            _ = await close()
            throw error
        }
    }
    func select(_ mode: BroadcastPrivacy) { if closing == nil { processor?.select(mode) } }
    func refreshPrivacy() { if closing == nil { processor?.refreshDetection() } }
    func close() async -> Bool {
        if closing == nil {
            receive?(.blocked); receive = nil
            closing = Task { [self] in
                let retired = await source.stop()
                await processor?.close(); processor = nil
                return retired
            }
        }
        return await closing!.value
    }
}
