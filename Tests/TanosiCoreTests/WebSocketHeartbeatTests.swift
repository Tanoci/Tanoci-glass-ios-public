import XCTest
@testable import TanosiCore

final class WebSocketHeartbeatTests: XCTestCase {
    func testHeartbeatFirstPingWaitsWholeTwentySeconds() {
        var p = WebSocketHeartbeat(nowMilliseconds: 500)
        XCTAssertNil(p.poll(nowMilliseconds: 20_499))
        guard case .ping? = p.poll(nowMilliseconds: 20_500) else { return XCTFail("ping absent") }
        XCTAssertNil(p.poll(nowMilliseconds: 20_500))
    }
    func testHeartbeatMissingPongTerminatesInsteadOfStackingPings() {
        var p = WebSocketHeartbeat(nowMilliseconds: 0)
        guard case .ping? = p.poll(nowMilliseconds: 20_000) else { return XCTFail("ping absent") }
        XCTAssertNil(p.poll(nowMilliseconds: 39_999))
        XCTAssertEqual(p.poll(nowMilliseconds: 40_000), .timeout)
        XCTAssertTrue(p.closed); XCTAssertNil(p.poll(nowMilliseconds: 90_000))
    }
    func testHeartbeatPongAllowsNextPingAtFixedCadence() {
        var p = WebSocketHeartbeat(nowMilliseconds: 0)
        guard case .ping(let id)? = p.poll(nowMilliseconds: 20_000) else { return XCTFail("ping absent") }
        XCTAssertNil(p.pong(id: id, succeeded: true, nowMilliseconds: 21_000))
        XCTAssertNil(p.poll(nowMilliseconds: 39_999))
        guard case .ping(let next)? = p.poll(nowMilliseconds: 40_000) else { return XCTFail("next ping absent") }
        XCTAssertNotEqual(id, next)
    }
    func testHeartbeatOldOrUnknownPongCannotSatisfyNextPing() {
        var p = WebSocketHeartbeat(nowMilliseconds: 0)
        guard case .ping(let old)? = p.poll(nowMilliseconds: 20_000) else { return XCTFail("ping absent") }
        _ = p.pong(id: old, succeeded: true, nowMilliseconds: 20_001)
        _ = p.poll(nowMilliseconds: 40_000)
        XCTAssertNil(p.pong(id: old, succeeded: true, nowMilliseconds: 41_000))
        XCTAssertNil(p.pong(id: UUID(), succeeded: true, nowMilliseconds: 42_000))
        XCTAssertEqual(p.poll(nowMilliseconds: 60_000), .timeout)
    }
    func testHeartbeatLatePongCannotWinDelayedTimerRace() {
        var p = WebSocketHeartbeat(nowMilliseconds: 0)
        guard case .ping(let id)? = p.poll(nowMilliseconds: 20_000) else { return XCTFail("ping absent") }
        XCTAssertEqual(p.pong(id: id, succeeded: true, nowMilliseconds: 40_000), .timeout)
        XCTAssertNil(p.poll(nowMilliseconds: 40_001))
    }
    func testHeartbeatCallbackFailureClosesExactlyOnce() {
        var p = WebSocketHeartbeat(nowMilliseconds: 0)
        guard case .ping(let id)? = p.poll(nowMilliseconds: 20_000) else { return XCTFail("ping absent") }
        XCTAssertEqual(p.pong(id: id, succeeded: false, nowMilliseconds: 20_001), .connectionFailure)
        XCTAssertNil(p.pong(id: id, succeeded: false, nowMilliseconds: 20_002)); XCTAssertTrue(p.closed)
    }
    func testHeartbeatCloseDropsOutstandingCallbackAndTimer() {
        var p = WebSocketHeartbeat(nowMilliseconds: 0)
        guard case .ping(let id)? = p.poll(nowMilliseconds: 20_000) else { return XCTFail("ping absent") }
        p.close(); p.close()
        XCTAssertNil(p.pong(id: id, succeeded: false, nowMilliseconds: 20_001))
        XCTAssertNil(p.poll(nowMilliseconds: Int64.max))
    }
    func testHeartbeatDelayedTimerSendsOnePingWithoutCatchupFlood() {
        var p = WebSocketHeartbeat(nowMilliseconds: 0)
        guard case .ping(let id)? = p.poll(nowMilliseconds: 100_000) else { return XCTFail("ping absent") }
        XCTAssertNil(p.poll(nowMilliseconds: 100_001))
        XCTAssertNil(p.pong(id: id, succeeded: true, nowMilliseconds: 100_002))
        XCTAssertNil(p.poll(nowMilliseconds: 119_999))
        guard case .ping? = p.poll(nowMilliseconds: 120_000) else { return XCTFail("next ping absent") }
    }
}
