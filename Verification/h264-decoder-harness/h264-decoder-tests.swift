import Foundation
import XCTest
import VideoToolbox
@testable import TanosiCore
@testable import H264DecoderHarness

final class H264DecoderTests: XCTestCase {
    private let parameters: [Data] = [Data([0x67,0x42,0,0x1e]), Data([0x68,0xce,6,0xe2])]
    private func unit(_ timestamp: UInt32 = 0, key: Bool = true) -> H264RTPEvent {
        .accessUnit(H264AccessUnit(timestamp: timestamp, nalUnits: [Data([key ? 0x65 : 0x61, 1, 2])]))
    }
    @MainActor private func settle(until condition: () -> Bool) async {
        for _ in 0..<200 { if condition() { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("Callback did not arrive")
    }
    @MainActor func testDecoderWaitsForParametersAndKeyframe() async {
        MockCodec.reset(); var frames = 0
        let decoder = GlassesH264Decoder { if case .frame = $0 { frames += 1 } }
        decoder.submit(unit()); decoder.submit(.parameterSets(parameters)); decoder.submit(unit(1, key: false)); decoder.submit(unit(2))
        await settle { frames == 1 }; XCTAssertEqual(MockCodec.counts().decodes, 1)
        await decoder.close(); XCTAssertEqual(MockCodec.counts().invalidates, 1)
    }
    @MainActor func testDecoderUnwrapsRTPClockAcross32BitBoundary() async {
        MockCodec.reset(); var times: [Int64] = []
        let decoder = GlassesH264Decoder { if case .frame(let frame) = $0 { times.append(frame.presentationTime.value) } }
        decoder.submit(.parameterSets(parameters)); decoder.submit(unit(UInt32.max - 9)); decoder.submit(unit(20, key: false))
        await settle { times.count == 2 }; XCTAssertEqual(times, [0,30]); await decoder.close()
    }
    @MainActor func testDecoderDiscontinuityRecreatesCodecAndRequiresNewKeyframe() async {
        MockCodec.reset(); var frames = 0; var resets = 0
        let decoder = GlassesH264Decoder { event in if case .frame = event { frames += 1 }; if case .discontinuity = event { resets += 1 } }
        decoder.submit(.parameterSets(parameters)); decoder.submit(unit()); await settle { frames == 1 }
        decoder.submit(.discontinuity); decoder.submit(unit(1, key: false)); decoder.submit(unit(2)); await settle { frames == 2 }
        XCTAssertEqual(MockCodec.counts().creates, 2); XCTAssertEqual(MockCodec.counts().decodes, 2); XCTAssertEqual(resets, 2)
        await decoder.close()
    }
    @MainActor func testDecoderRepeatedParameterSetsDoNotRebuildCodec() async {
        MockCodec.reset(); var frames = 0
        let decoder = GlassesH264Decoder { if case .frame = $0 { frames += 1 } }
        decoder.submit(.parameterSets(parameters)); decoder.submit(unit()); await settle { frames == 1 }
        decoder.submit(.parameterSets(parameters)); decoder.submit(unit(3, key: false)); await settle { frames == 2 }
        XCTAssertEqual(MockCodec.counts().creates, 1); await decoder.close()
    }
    @MainActor func testDecoderChangedParameterSetInvalidatesPreviousFormat() async {
        MockCodec.reset(); var frames = 0; var resets = 0
        let decoder = GlassesH264Decoder { event in if case .frame = event { frames += 1 }; if case .discontinuity = event { resets += 1 } }
        decoder.submit(.parameterSets(parameters)); decoder.submit(unit()); await settle { frames == 1 }
        decoder.submit(.parameterSets([Data([0x67,0x42,0,0x20])])); decoder.submit(unit(4, key: false)); decoder.submit(unit(5))
        await settle { frames == 2 }; XCTAssertEqual(resets, 2); XCTAssertEqual(MockCodec.counts().creates, 2); await decoder.close()
    }
    @MainActor func testDecoderMissingOutputDoesNotInventDecodedFrame() async {
        MockCodec.reset(missing: true); var frames = 0; var failures = 0
        let decoder = GlassesH264Decoder { event in if case .frame = event { frames += 1 }; if case .failed = event { failures += 1 } }
        decoder.submit(.parameterSets(parameters)); decoder.submit(unit()); await settle { failures == 1 }
        decoder.submit(unit(3)); await decoder.close(); XCTAssertEqual(frames, 0); XCTAssertEqual(MockCodec.counts().decodes, 1)
    }
    @MainActor func testDecoderNativeErrorIsTerminalAndReportedOnce() async {
        MockCodec.reset(fail: true); var failures = 0
        let decoder = GlassesH264Decoder { if case .failed = $0 { failures += 1 } }
        decoder.submit(.parameterSets(parameters)); decoder.submit(unit()); decoder.submit(unit(3))
        await settle { failures == 1 }; await decoder.close(); XCTAssertEqual(failures, 1); XCTAssertEqual(MockCodec.counts().decodes, 1)
    }
    @MainActor func testDecoderCloseWaitsForInFlightDecodeAndDropsItsCallback() async {
        let hold = DispatchSemaphore(value: 0); MockCodec.reset(blocker: hold); var frames = 0
        let decoder = GlassesH264Decoder { if case .frame = $0 { frames += 1 } }
        decoder.submit(.parameterSets(parameters)); decoder.submit(unit()); await settle { MockCodec.counts().decodes == 1 }
        var retired = false; let close = Task { await decoder.close(); retired = true }
        try? await Task.sleep(nanoseconds: 30_000_000); XCTAssertFalse(retired)
        hold.signal(); await close.value; XCTAssertEqual(frames, 0); XCTAssertEqual(MockCodec.counts().invalidates, 1)
        await decoder.close(); XCTAssertEqual(MockCodec.counts().invalidates, 1)
    }
    @MainActor func testDecoderQueueOverloadFailsInsteadOfGrowingUnbounded() async {
        let hold = DispatchSemaphore(value: 0); MockCodec.reset(blocker: hold); var failures = 0; var frames = 0
        let decoder = GlassesH264Decoder { event in if case .failed = event { failures += 1 }; if case .frame = event { frames += 1 } }
        decoder.submit(.parameterSets(parameters)); decoder.submit(unit()); await settle { MockCodec.counts().decodes == 1 }
        for time in 1...20 { decoder.submit(unit(UInt32(time), key: false)) }
        XCTAssertEqual(failures, 1)
        for _ in 0..<20 { hold.signal() }; await decoder.close()
        XCTAssertLessThanOrEqual(MockCodec.counts().decodes, 8); XCTAssertEqual(frames, 0)
    }
    @MainActor func testDecoderDroppedFrameClosesPrivacyAndWaitsForKeyframe() async {
        MockCodec.reset(dropped: true); var frames = 0; var resets = 0
        let decoder = GlassesH264Decoder { event in if case .frame = event { frames += 1 }; if case .discontinuity = event { resets += 1 } }
        decoder.submit(.parameterSets(parameters)); decoder.submit(unit()); decoder.submit(unit(3, key: false))
        await settle { resets == 2 }; XCTAssertEqual(frames, 0); XCTAssertEqual(MockCodec.counts().decodes, 1)
        await decoder.close()
    }
}
