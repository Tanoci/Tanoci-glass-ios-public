import XCTest
@testable import TanosiCore

final class RollingVideoBufferTests: XCTestCase {
    private func frame(_ time: Int64, key: Bool = false, size: Int = 10) -> EncodedVideoFrame {
        EncodedVideoFrame(data: Data(repeating: 7, count: size), presentationTimeMicroseconds: time, isKeyFrame: key)
    }
    func testNoSnapshotUntilEncoderEmitsKeyFrame() throws {
        var b = try RollingVideoBuffer()
        XCTAssertNil(b.snapshot()); XCTAssertFalse(try b.append(frame(0)).accepted)
        XCTAssertTrue(try b.append(frame(100, key: true)).accepted)
        XCTAssertEqual(b.snapshot()?.originMicroseconds, 100); XCTAssertFalse(b.awaitingKeyFrame)
    }
    func testFifteenSecondWindowRetainsPrecedingKeyframe() throws {
        var b = try RollingVideoBuffer()
        for i in 0...20 { try b.append(frame(Int64(i) * 1_000_000, key: i % 3 == 0)) }
        XCTAssertEqual(b.snapshot()?.originMicroseconds, 3_000_000)
        XCTAssertEqual(b.durationMicroseconds, 17_000_000)
        try b.append(frame(21_000_000, key: true))
        XCTAssertEqual(b.snapshot()?.originMicroseconds, 6_000_000)
        XCTAssertEqual(b.durationMicroseconds, 15_000_000)
    }
    func testSnapshotIsRebasedAndIndependentOfSubsequentMutation() throws {
        var b = try RollingVideoBuffer()
        try b.append(frame(123_000, key: true)); try b.append(frame(223_000))
        let saved = try XCTUnwrap(b.snapshot())
        b.reset(); try b.append(frame(1_000_000, key: true))
        XCTAssertEqual(saved.originMicroseconds, 123_000)
        XCTAssertEqual(saved.frames.map(\.presentationTimeMicroseconds), [0, 100_000])
        XCTAssertEqual(saved.durationMicroseconds, 100_000); XCTAssertEqual(saved.frames[0].data.count, 10)
    }
    func testByteBudgetTrimsToNextKeyframe() throws {
        var b = try RollingVideoBuffer(maximumBytes: 40, maximumFrameBytes: 20)
        for i in 0...4 { try b.append(frame(Int64(i), key: i == 0 || i == 2)) }
        XCTAssertEqual(b.byteCount, 30); XCTAssertEqual(b.frameCount, 3)
        XCTAssertEqual(b.snapshot()?.originMicroseconds, 2)
    }
    func testLongGOPExceedingByteBudgetDropsUntilNewKeyframe() throws {
        var b = try RollingVideoBuffer(maximumBytes: 20, maximumFrameBytes: 20)
        try b.append(frame(0, key: true)); try b.append(frame(1))
        XCTAssertEqual(try b.append(frame(2)), RollingVideoAppendResult(accepted: false, discontinuity: true))
        XCTAssertEqual(b.byteCount, 0); XCTAssertNil(b.snapshot())
        XCTAssertFalse(try b.append(frame(3)).accepted)
        XCTAssertTrue(try b.append(frame(4, key: true)).accepted)
    }
    func testFrameCountBudgetTrimsOrResetsWithoutExceedingLimit() throws {
        var b = try RollingVideoBuffer(maximumFrames: 2)
        try b.append(frame(0, key: true)); try b.append(frame(1, key: true)); try b.append(frame(2))
        XCTAssertEqual(b.frameCount, 2); XCTAssertEqual(b.snapshot()?.originMicroseconds, 1)
        XCTAssertFalse(try b.append(frame(3)).accepted); XCTAssertEqual(b.frameCount, 0)
    }
    func testTwoSecondGapBoundaryAndLargerGapRecovery() throws {
        var b = try RollingVideoBuffer()
        try b.append(frame(0, key: true))
        XCTAssertFalse(try b.append(frame(2_000_000)).discontinuity)
        XCTAssertEqual(try b.append(frame(4_000_001)), RollingVideoAppendResult(accepted: false, discontinuity: true))
        XCTAssertNil(b.snapshot()); try b.append(frame(4_000_002, key: true))
        XCTAssertEqual(b.snapshot()?.originMicroseconds, 4_000_002)
    }
    func testGapAtKeyframeCanBeginNewBufferButSignalsClipDiscontinuity() throws {
        var b = try RollingVideoBuffer()
        try b.append(frame(0, key: true))
        XCTAssertEqual(try b.append(frame(3_000_000, key: true)), RollingVideoAppendResult(accepted: true, discontinuity: true))
        XCTAssertEqual(b.frameCount, 1)
    }
    func testDuplicateOrRegressiveEncoderPTSResetsRatherThanCreatingInvalidMP4() throws {
        for time: Int64 in [100, 99] {
            var b = try RollingVideoBuffer(); try b.append(frame(100, key: true))
            XCTAssertTrue(try b.append(frame(time)).discontinuity); XCTAssertNil(b.snapshot())
        }
    }
    func testInvalidFramesClearPreviousBuffer() throws {
        for invalid in [frame(-1), frame(1, size: 0), frame(1, size: 21)] {
            var b = try RollingVideoBuffer(maximumBytes: 40, maximumFrameBytes: 20)
            try b.append(frame(0, key: true))
            XCTAssertThrowsError(try b.append(invalid)); XCTAssertNil(b.snapshot()); XCTAssertEqual(b.byteCount, 0)
        }
    }
    func testExtremeNonnegativeTimestampsDoNotOverflow() throws {
        var b = try RollingVideoBuffer()
        try b.append(frame(.max - 1, key: true)); try b.append(frame(.max))
        XCTAssertEqual(b.snapshot()?.durationMicroseconds, 1)
        XCTAssertTrue(try b.append(frame(0, key: true)).discontinuity)
        XCTAssertEqual(b.snapshot()?.originMicroseconds, 0)
    }
    func testConfigurationRejectsUnboundedOrInvalidBudgets() {
        XCTAssertThrowsError(try RollingVideoBuffer(windowMicroseconds: 0))
        XCTAssertThrowsError(try RollingVideoBuffer(maximumGapMicroseconds: .max))
        XCTAssertThrowsError(try RollingVideoBuffer(maximumBytes: 0))
        XCTAssertThrowsError(try RollingVideoBuffer(maximumBytes: 10, maximumFrameBytes: 11))
        XCTAssertThrowsError(try RollingVideoBuffer(maximumFrames: 1))
    }
}
