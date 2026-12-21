import XCTest
@testable import TanosiCore

final class LiveHFPAudioTests: XCTestCase {
    private func port(_ uid: String = "m08-input", _ name: String = "M08E", hfp: Bool = true) -> LiveHFPPort {
        LiveHFPPort(uid: uid, name: name, isHFP: hfp)
    }
    private func chunk(_ count: Int = 640, at: Double = 1, value: UInt8 = 1) -> LiveCapturedPCM {
        LiveCapturedPCM(data: Data(repeating: value, count: count), capturedAt: at)
    }
    func testLiveHFPRequiresHFPAndBoundedDeviceNameToken() {
        for name in ["M08E", "m08e", "M08E Audio", "TANOCI-M08E", "M08F"] { XCTAssertTrue(LiveHFPRoutingPolicy.isM08(port("uid",name))) }
        for name in ["XM08E", "M08E2", "M08", "iPhone"] { XCTAssertFalse(LiveHFPRoutingPolicy.isM08(port("uid",name))) }
        XCTAssertFalse(LiveHFPRoutingPolicy.isM08(port(hfp: false)))
        XCTAssertFalse(LiveHFPRoutingPolicy.isM08(port("")))
    }
    func testLiveHFPSelectionNeverFallsBackToPhoneOrOtherHeadset() throws {
        XCTAssertThrowsError(try LiveHFPRoutingPolicy.select([port("phone","iPhone",hfp:false),port("buds","Earbuds")]))
        XCTAssertEqual(try LiveHFPRoutingPolicy.select([port(),port("phone","iPhone",hfp:false)]),port())
    }
    func testLiveHFPTwoMatchingDevicesAreAmbiguous() {
        XCTAssertThrowsError(try LiveHFPRoutingPolicy.select([port("one"),port("two")])) { XCTAssertEqual($0 as? LiveHFPFailure,.ambiguous) }
    }
    func testLiveHFPDuplicateUIDMustHaveConsistentFacts() throws {
        XCTAssertEqual(try LiveHFPRoutingPolicy.select([port(),port()]),port())
        XCTAssertThrowsError(try LiveHFPRoutingPolicy.select([port(),port("m08-input","M08E Audio")]))
    }
    func testLiveHFPActualRouteRequiresSelectedInputAndCorrespondingOutput() {
        XCTAssertTrue(LiveHFPRoutingPolicy.matches(expected:port(),inputs:[port()],outputs:[port("m08-output"," m08e ")]))
        XCTAssertFalse(LiveHFPRoutingPolicy.matches(expected:port(),inputs:[port("other")],outputs:[port()]))
        XCTAssertFalse(LiveHFPRoutingPolicy.matches(expected:port(),inputs:[port()],outputs:[port("speaker","iPhone",hfp:false)]))
        XCTAssertFalse(LiveHFPRoutingPolicy.matches(expected:port(),inputs:[port()],outputs:[port("out","M08E Audio")]))
        XCTAssertFalse(LiveHFPRoutingPolicy.matches(expected:port(),inputs:[port(),port()],outputs:[port()]))
    }
    func testLiveHFPPacketizerWaitsForCompleteTwentyMilliseconds() throws {
        var stream=LiveHFPPacketizer()
        XCTAssertTrue(try stream.append(chunk(320),now:1.02).isEmpty)
        let packets=try stream.append(chunk(320,at:1.01,value:2),now:1.03)
        XCTAssertEqual(packets.count,1);XCTAssertEqual(packets[0].sampleIndex,0)
        XCTAssertEqual(packets[0].pcm16k,Data(repeating:1,count:320)+Data(repeating:2,count:320))
        XCTAssertEqual(packets[0].capturedAt,1)
    }
    func testLiveHFPPacketsUseCaptureSampleClockNotDeliveryClock() throws {
        var stream=LiveHFPPacketizer()
        let packets=try stream.append(chunk(1920),now:1.2)
        XCTAssertEqual(packets.map(\.sampleIndex),[0,320,640])
        XCTAssertEqual(packets.map(\.capturedAt),[1,1.02,1.04])
        let next=try stream.append(chunk(at:1.06),now:1.3)
        XCTAssertEqual(next[0].sampleIndex,960);XCTAssertEqual(next[0].capturedAt,1.06)
    }
    func testLiveHFPInvalidPCMClosesPacketizer() {
        for count in [0,1,641,6402] {
            var stream=LiveHFPPacketizer()
            XCTAssertThrowsError(try stream.append(chunk(count),now:1.1))
            XCTAssertThrowsError(try stream.append(chunk(),now:1.1)) { XCTAssertEqual($0 as? LiveHFPFailure,.stopped) }
        }
    }
    func testLiveHFPTimestampsRejectStaleFutureAndNonfiniteInput() {
        for time in [0.1,1.2,Double.nan,Double.infinity,-1] {
            var stream=LiveHFPPacketizer();XCTAssertThrowsError(try stream.append(chunk(at:time),now:1.1))
        }
        var stream=LiveHFPPacketizer();XCTAssertThrowsError(try stream.append(chunk(),now:.nan))
    }
    func testLiveHFPGapOrRepeatedTimestampCannotCompressMissingAudio() throws {
        for next in [1.0,0.99,1.2] {
            var stream=LiveHFPPacketizer();_ = try stream.append(chunk(),now:1.02)
            XCTAssertThrowsError(try stream.append(chunk(at:next),now:1.3))
        }
    }
    func testLiveHFPConverterSmallTimingOffsetDoesNotResetSampleClock() throws {
        var stream=LiveHFPPacketizer();_ = try stream.append(chunk(),now:1.02)
        let next=try stream.append(chunk(at:1.022),now:1.1)
        XCTAssertEqual(next[0].capturedAt,1.02)
    }
    func testLiveHFPInboxSchedulesOnlyOneDrainAndRetainsCaptureTime() {
        let inbox=LiveHFPInbox();XCTAssertTrue(inbox.push(chunk()));XCTAssertFalse(inbox.push(chunk(at:1.02)))
        let batch=inbox.drain();XCTAssertNil(batch.failure);XCTAssertEqual(batch.chunks.map(\.capturedAt),[1,1.02])
        XCTAssertTrue(inbox.push(chunk(at:1.04)))
    }
    func testLiveHFPInboxOverflowDiscardsPendingAudioAndSeals() {
        let inbox=LiveHFPInbox()
        for _ in 0..<5 { _ = inbox.push(chunk(6400)) }
        _ = inbox.push(chunk(2))
        let batch=inbox.drain();XCTAssertEqual(batch.failure,.overflow);XCTAssertTrue(batch.chunks.isEmpty)
        XCTAssertFalse(inbox.push(chunk()));XCTAssertNil(inbox.drain().failure)
    }
    func testLiveHFPInboxCapsTinyCallbackCount() {
        let inbox=LiveHFPInbox();for _ in 0..<65 { _ = inbox.push(chunk(2)) }
        XCTAssertEqual(inbox.drain().failure,.overflow)
    }
    func testLiveHFPInboxRouteFailurePurgesQueuedPCM() {
        let inbox=LiveHFPInbox();_ = inbox.push(chunk());XCTAssertFalse(inbox.reject(.routeChanged))
        let batch=inbox.drain();XCTAssertEqual(batch.failure,.routeChanged);XCTAssertTrue(batch.chunks.isEmpty)
    }
    func testLiveHFPInboxCloseDropsLateCallbacksAndFailures() {
        let inbox=LiveHFPInbox();_ = inbox.push(chunk());inbox.close()
        XCTAssertFalse(inbox.push(chunk()));XCTAssertFalse(inbox.reject(.routeChanged))
        XCTAssertTrue(inbox.drain().chunks.isEmpty);XCTAssertNil(inbox.drain().failure)
    }
    func testLiveHFPInboxMalformedCallbackFailsBeforeHandoff() {
        for item in [chunk(1),chunk(6402),chunk(at:.nan)] {
            let inbox=LiveHFPInbox();XCTAssertTrue(inbox.push(item));XCTAssertEqual(inbox.drain().failure,.invalidPCM)
        }
    }
}
