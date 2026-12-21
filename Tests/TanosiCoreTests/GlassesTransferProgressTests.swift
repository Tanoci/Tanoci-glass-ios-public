import XCTest
@testable import TanosiCore

final class GlassesTransferProgressTests: XCTestCase {
    func testTransferMeterReportsCurrentFilePercentAndMeasuredSpeed() throws {
        var meter = GlassesTransferMeter()
        let start = try XCTUnwrap(meter.sample(received: 0, expected: 8_192, now: 10))
        XCTAssertEqual(start.percent, 0); XCTAssertEqual(start.bytesPerSecond, 0)
        let next = try XCTUnwrap(meter.sample(received: 4_096, expected: 8_192, now: 10.5))
        XCTAssertEqual(next.percent, 50); XCTAssertEqual(next.bytesPerSecond, 8_192)
        XCTAssertEqual(next.label, "50% · 8 KB/s")
    }
    func testTransferMeterUnknownContentLengthRemainsIndeterminate() throws {
        var meter = GlassesTransferMeter()
        _ = meter.sample(received: 0, expected: -1, now: 0)
        let next = try XCTUnwrap(meter.sample(received: 2_097_152, expected: -1, now: 1))
        XCTAssertNil(next.percent); XCTAssertNil(next.expectedBytes); XCTAssertEqual(next.label, "2.0 MB/s")
    }
    func testTransferMeterThrottlesWithoutLosingBytesBetweenEmittedSamples() throws {
        var meter = GlassesTransferMeter()
        _ = meter.sample(received: 0, expected: 10_000, now: 0)
        XCTAssertNil(meter.sample(received: 1_000, expected: 10_000, now: 0.1))
        let next = try XCTUnwrap(meter.sample(received: 2_000, expected: 10_000, now: 0.25))
        XCTAssertEqual(next.bytesPerSecond, 8_000); XCTAssertEqual(next.percent, 20)
        let end = try XCTUnwrap(meter.sample(received: 10_000, expected: 10_000, now: 0.3, force: true))
        XCTAssertEqual(end.percent, 100)
    }
    func testTransferMeterRejectsInvalidOrRegressiveSamplesWithoutPoisoningNextUpdate() throws {
        var meter = GlassesTransferMeter()
        _ = meter.sample(received: 100, expected: 1_000, now: 1)
        XCTAssertNil(meter.sample(received: 99, expected: 1_000, now: 2))
        XCTAssertNil(meter.sample(received: 200, expected: 1_000, now: 0))
        XCTAssertNil(meter.sample(received: 1_001, expected: 1_000, now: 2))
        XCTAssertNil(meter.sample(received: 200, expected: 1_000, now: .nan))
        let next = try XCTUnwrap(meter.sample(received: 300, expected: 1_000, now: 2))
        XCTAssertEqual(next.bytesPerSecond, 200); XCTAssertEqual(next.percent, 30)
    }
    func testTransferMeterZeroDurationForcedSampleDoesNotInventInfiniteSpeed() throws {
        var meter = GlassesTransferMeter()
        _ = meter.sample(received: 0, expected: 1, now: 5)
        let end = try XCTUnwrap(meter.sample(received: 1, expected: 1, now: 5, force: true))
        XCTAssertEqual(end.bytesPerSecond, 0); XCTAssertEqual(end.percent, 100)
    }
}
