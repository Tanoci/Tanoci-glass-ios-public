import XCTest
@testable import TanosiCore

final class LiveBroadcastPreflightTests: XCTestCase {
    func testLivePreflightNoPCMNeverOpens() {
        var gate=LiveBroadcastPreflight();gate.video(receivedAt:0,privacyReady:true,now:0)
        XCTAssertEqual(gate.tick(now:8),.waiting)
    }
    func testLivePreflightRequiresFullEightSeconds() {
        var gate=LiveBroadcastPreflight()
        for step in 0...8 {
            let now=Double(step)
            gate.audio(capturedAt:now,now:now);gate.video(receivedAt:now,privacyReady:true,now:now)
            XCTAssertEqual(gate.tick(now:now),step==8 ? .ready:.waiting)
        }
    }
    func testLivePreflightFreshAudioWithStalledVideoFails() {
        var gate=LiveBroadcastPreflight();gate.video(receivedAt:0,privacyReady:true,now:0)
        for step in 0...8 { gate.audio(capturedAt:Double(step),now:Double(step)) }
        XCTAssertEqual(gate.tick(now:8),.failed)
    }
    func testLivePreflightAudioStaleAtFourSecondsFails() {
        var gate=LiveBroadcastPreflight();gate.audio(capturedAt:0,now:0)
        XCTAssertEqual(gate.tick(now:4),.failed)
    }
    func testLivePreflightHealthyBlackVideoCannotOpenPrivacyGate() {
        var gate=LiveBroadcastPreflight()
        for step in 0...8 {
            gate.audio(capturedAt:Double(step),now:Double(step))
            gate.video(receivedAt:Double(step),privacyReady:false,now:Double(step))
        }
        XCTAssertEqual(gate.tick(now:8),.waiting)
        gate.video(receivedAt:8.1,privacyReady:true,now:8.1)
        XCTAssertEqual(gate.tick(now:8.1),.ready)
        gate.blockPrivacy();XCTAssertEqual(gate.tick(now:8.2),.waiting)
    }
    func testLivePreflightFailureLatchesUntilNewAttempt() {
        var gate=LiveBroadcastPreflight();gate.audio(capturedAt:0,now:0);_ = gate.tick(now:4)
        gate.audio(capturedAt:5,now:5);gate.video(receivedAt:5,privacyReady:true,now:5)
        XCTAssertEqual(gate.tick(now:5),.failed)
    }
    func testLivePreflightRejectsFutureAndNonfiniteCallbacks() {
        for time in [Double.nan,Double.infinity,2,-1] {
            var gate=LiveBroadcastPreflight();gate.audio(capturedAt:time,now:1)
            XCTAssertEqual(gate.tick(now:1),.failed)
        }
    }
    func testLivePreflightOutOfOrderClockOrRepeatedPCMIsRejected() {
        var gate=LiveBroadcastPreflight();gate.audio(capturedAt:1,now:1);gate.audio(capturedAt:1,now:1.01)
        XCTAssertEqual(gate.tick(now:1.01),.failed)
        var other=LiveBroadcastPreflight();other.audio(capturedAt:2,now:2)
        XCTAssertEqual(other.tick(now:1),.failed)
    }
}
