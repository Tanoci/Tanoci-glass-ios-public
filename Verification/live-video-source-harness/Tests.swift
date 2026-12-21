import Foundation
import XCTest
import TanosiCore
@testable import LiveVideoSourceHarness

@MainActor private final class DummyLivePort: GlassesLiveLinkPort {
    func isLiveDeviceCurrent(_ device: UUID) -> Bool { true }
    func openLiveLink(device: UUID, owner: UUID, ssid: String, password: String, receive: @escaping @MainActor (GlassesLiveLinkEvent) -> Void) throws {}
    func closeLiveLink(owner: UUID) {}
}
final class LiveVideoSourceTests: XCTestCase {
    @MainActor private func settle() async { try? await Task.sleep(nanoseconds: 15_000_000) }
    @MainActor private func source() -> GlassesLiveVideoSource { GlassesLiveVideoSource(port: DummyLivePort(), activities: ActivityCoordinator()) }
    @MainActor func testVideoSourceWaitsForDecodedFrameAfterProtocolNegotiation() async throws {
        let source = source(); var ready = false; var frames = 0
        let start = Task { try await source.start(device: UUID()) { if case .frame = $0 { frames += 1 } }; ready = true }
        await settle(); let connection = GlassesLiveConnection.latest!; let decoder = GlassesH264Decoder.latest!
        connection.ready(); await settle(); XCTAssertFalse(ready)
        connection.callback?(.video(.discontinuity)); XCTAssertEqual(decoder.inputs, 1)
        decoder.callback(.frame(GlassesDecodedFrame(id: 1))); try await start.value
        XCTAssertTrue(ready); XCTAssertEqual(frames, 1); _ = await source.stop()
    }
    @MainActor func testVideoSourceFirstFrameBeforeOpenContinuationIsRetained() async throws {
        let source = source(); let start = Task { try await source.start(device: UUID()) { _ in } }
        await settle(); let connection = GlassesLiveConnection.latest!; let decoder = GlassesH264Decoder.latest!
        connection.ready(); decoder.callback(.frame(GlassesDecodedFrame(id: 1)))
        try await start.value; _ = await source.stop()
    }
    @MainActor func testVideoSourceDecoderFailureBeforeReadinessFailsStart() async throws {
        let source = source(); var errors = 0
        let start = Task { try await source.start(device: UUID()) { if case .failed = $0 { errors += 1 } } }
        await settle(); GlassesLiveConnection.latest!.ready(); await settle()
        GlassesH264Decoder.latest!.callback(.failed(.unsupportedVideo))
        do { try await start.value; XCTFail("Expected failure") } catch {}
        _ = await source.stop(); XCTAssertEqual(errors, 1)
    }
    @MainActor func testVideoSourceCancellationWhileWaitingForFirstFrameRetiresInput() async throws {
        let source = source(); let start = Task { try await source.start(device: UUID()) { _ in } }
        await settle(); let connection = GlassesLiveConnection.latest!; connection.ready(); await settle(); start.cancel()
        do { try await start.value; XCTFail("Expected cancellation") } catch {}
        let result = await source.stop(); XCTAssertTrue(result); XCTAssertEqual(connection.closes, 1)
    }
    @MainActor func testVideoSourceDrainsDecoderBeforeReleasingConnectionAndDropsLateFrames() async throws {
        let source = source(); var frames = 0
        let start = Task { try await source.start(device: UUID()) { if case .frame = $0 { frames += 1 } } }
        await settle(); let connection = GlassesLiveConnection.latest!; let decoder = GlassesH264Decoder.latest!
        connection.ready(); decoder.callback(.frame(GlassesDecodedFrame(id: 1))); try await start.value
        decoder.holdClose = true; let stop = Task { await source.stop() }; await settle()
        XCTAssertEqual(connection.closes, 0); XCTAssertEqual(decoder.closes, 1)
        decoder.callback(.frame(GlassesDecodedFrame(id: 2))); connection.callback?(.video(.discontinuity))
        XCTAssertEqual(frames, 1); XCTAssertEqual(decoder.inputs, 0)
        decoder.release(); let result = await stop.value; XCTAssertTrue(result); XCTAssertEqual(connection.closes, 1)
    }
    @MainActor func testVideoSourceConnectionLossAfterReadinessNotifiesOnce() async throws {
        let source = source(); var errors = 0
        let start = Task { try await source.start(device: UUID()) { if case .failed = $0 { errors += 1 } } }
        await settle(); let connection = GlassesLiveConnection.latest!; connection.ready()
        GlassesH264Decoder.latest!.callback(.frame(GlassesDecodedFrame(id: 1))); try await start.value
        connection.onFailure?(GlassesStreamFailure.lostStream); connection.onFailure?(GlassesStreamFailure.lostStream)
        _ = await source.stop(); XCTAssertEqual(errors, 1); XCTAssertEqual(connection.closes, 1)
    }
}
