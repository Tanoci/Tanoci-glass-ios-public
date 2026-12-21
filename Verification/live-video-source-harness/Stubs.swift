import Foundation
import TanosiCore
struct GlassesDecodedFrame { let id: Int }
@MainActor final class GlassesRTSPReceiver {
    enum Event { case negotiated, retired, video(H264RTPEvent), failed(GlassesStreamFailure) }
}
@MainActor final class GlassesLiveConnection {
    static var latest: GlassesLiveConnection?
    var onFailure: (@MainActor (Error) -> Void)?
    var callback: (@MainActor (GlassesRTSPReceiver.Event) -> Void)?
    var openWaiter: CheckedContinuation<Void, Error>?
    var closes = 0
    init(port: any GlassesLiveLinkPort, activities: ActivityCoordinator) { Self.latest = self }
    func open(device: UUID, receive: @escaping @MainActor (GlassesRTSPReceiver.Event) -> Void) async throws {
        callback = receive
        try await withCheckedThrowingContinuation { openWaiter = $0 }
    }
    func ready() { let waiter = openWaiter; openWaiter = nil; callback?(.negotiated); waiter?.resume() }
    func close() async -> Bool {
        closes += 1; let waiter = openWaiter; openWaiter = nil; waiter?.resume(throwing: CancellationError()); return true
    }
}
@MainActor final class GlassesH264Decoder {
    enum Event { case frame(GlassesDecodedFrame), discontinuity, failed(GlassesStreamFailure) }
    static var latest: GlassesH264Decoder?
    let callback: @MainActor (Event) -> Void
    var inputs = 0; var closes = 0; var holdClose = false; var closeWaiter: CheckedContinuation<Void, Never>?
    init(receive: @escaping @MainActor (Event) -> Void) { callback = receive; Self.latest = self }
    func submit(_ event: H264RTPEvent) { inputs += 1 }
    func close() async { closes += 1; if holdClose { await withCheckedContinuation { closeWaiter = $0 } } }
    func release() { let waiter = closeWaiter; closeWaiter = nil; waiter?.resume() }
}
