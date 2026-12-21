import Foundation
import XCTest
@testable import TanosiCore

final class MicrophoneMailboxTests: XCTestCase {
    @MainActor func testMicrophoneMailboxSuppressionDropsQueuedAndCapturedAudio() async throws {
        let delivered = expectation(description: "fresh frame only")
        var values: [Data] = []
        let box = MicrophoneMailbox(deliver: { values.append($0); delivered.fulfill() }, fail: { _ in XCTFail() })
        let before = try XCTUnwrap(box.captureTicket())
        box.push(Data([1, 0]), capturedAt: before)
        box.suppress(true)
        XCTAssertNil(box.captureTicket())
        box.push(Data([2, 0]))
        box.suppress(false)
        box.push(Data([3, 0]), capturedAt: before) // Old converter finishes late.
        let current = try XCTUnwrap(box.captureTicket())
        box.push(Data([4, 0]), capturedAt: current)
        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(values, [Data([4, 0])]); box.close()
    }
    @MainActor func testMicrophoneMailboxSuppressionInsideDrainDropsRemainingBatch() async {
        let delivered = expectation(description: "first frame")
        var box: MicrophoneMailbox!
        var values: [Data] = []
        box = MicrophoneMailbox(deliver: { pcm in
            values.append(pcm); box.suppress(true); delivered.fulfill()
        }, fail: { _ in XCTFail() })
        box.push(Data([1, 0])); box.push(Data([2, 0]))
        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(values, [Data([1, 0])]); box.close(); box = nil
    }
    @MainActor func testMicrophoneMailboxCloseInsideDrainStopsRemainingBatch() async {
        let delivered = expectation(description: "first frame")
        var box: MicrophoneMailbox!
        var values: [Data] = []
        box = MicrophoneMailbox(deliver: { pcm in values.append(pcm); box.close(); delivered.fulfill() }, fail: { _ in XCTFail() })
        box.push(Data([1, 0])); box.push(Data([2, 0]))
        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(values, [Data([1, 0])]); XCTAssertNil(box.captureTicket()); box = nil
    }
    @MainActor func testMicrophoneMailboxOverflowDropsOldFramesAndKeepsRecentAudio() async {
        let delivered = expectation(description: "bounded queue keeps newest frames")
        delivered.expectedFulfillmentCount = 10
        var values: [Data] = []
        let box = MicrophoneMailbox(deliver: { values.append($0); delivered.fulfill() }, fail: { _ in XCTFail("temporary queue pressure must not end translation") })
        for _ in 0..<11 { box.push(Data(count: 3_200)) }
        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(values.count, 10)
        XCTAssertNotNil(box.captureTicket()); box.close()
    }
    @MainActor func testMicrophoneMailboxMuteDoesNotSwallowHardwareFailure() async {
        let failed = expectation(description: "failure during cue")
        let box = MicrophoneMailbox(deliver: { _ in XCTFail() }, fail: {
            XCTAssertEqual($0, .audioUnavailable); failed.fulfill()
        })
        box.suppress(true); box.reject(.audioUnavailable)
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertNil(box.captureTicket())
    }
    @MainActor func testMicrophoneMailboxUnchangedConsumersRetainFIFO() async {
        let delivered = expectation(description: "FIFO"); delivered.expectedFulfillmentCount = 3
        var values: [Data] = []
        let box = MicrophoneMailbox(deliver: { values.append($0); delivered.fulfill() }, fail: { _ in XCTFail() })
        for value: UInt8 in [1, 2, 3] { box.push(Data([value, 0])) }
        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(values, [Data([1, 0]), Data([2, 0]), Data([3, 0])]); box.close()
    }
    @MainActor func testTranslationBufferFlushesBeforeCaptureRebuild() async {
        var values: [UInt8] = []
        let box = MicrophoneMailbox(maxBufferedBytes: 320_000, deliver: { values.append($0[0]) }, fail: { _ in XCTFail() })
        for index in 0..<100 { box.push(Data(repeating: UInt8(index), count: 3_200)) }
        box.flush()
        box.close()
        XCTAssertEqual(values, (0..<100).map(UInt8.init))
    }
}
