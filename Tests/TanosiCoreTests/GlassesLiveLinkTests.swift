import XCTest
@testable import TanosiCore

final class GlassesLiveLinkTests: XCTestCase {
    private let address = "rtsp://192.168.1.1:554/live"
    private func starting() -> GlassesLiveLinkPolicy {
        var value = GlassesLiveLinkPolicy()
        XCTAssertEqual(value.status(livingMode: false, otherBusy: false, observedAt: 0.1, now: 0.2), [.enter])
        return value
    }
    func testLiveLinkDoesNotExitAnExistingForeignTransfer() {
        var value = GlassesLiveLinkPolicy()
        XCTAssertEqual(value.status(livingMode: true, otherBusy: false, observedAt: 0, now: 0),
            [.event(.failed(.busy)), .event(.closed(confirmed: true))])
        XCTAssertTrue(value.close(now: 1).isEmpty)
    }
    func testLiveLinkOtherActivityDeniesBeforeEnter() {
        var value = GlassesLiveLinkPolicy()
        XCTAssertEqual(value.status(livingMode: false, otherBusy: true, observedAt: 0, now: 0),
            [.event(.failed(.busy)), .event(.closed(confirmed: true))])
    }
    func testLiveLinkRequiresBothModeAndValidatedAddressRegardlessOfOrder() throws {
        let endpoint = try GlassesRTSPEndpoint(address)
        var first = starting()
        XCTAssertEqual(first.streamURL(address, observedAt: 0.3, now: 0.4), [.readStatus])
        XCTAssertEqual(first.phase, .starting)
        XCTAssertEqual(first.status(livingMode: true, otherBusy: false, observedAt: 0.5, now: 0.6),
                       [.event(.hotspotReady), .event(.opened(endpoint))])
        var second = starting()
        XCTAssertEqual(second.status(livingMode: true, otherBusy: false, observedAt: 0.3, now: 0.4),
                       [.event(.hotspotReady)])
        XCTAssertTrue(second.status(livingMode: true, otherBusy: false, observedAt: 0.45, now: 0.45).isEmpty)
        XCTAssertEqual(second.streamURL(address, observedAt: 0.5, now: 0.6), [.event(.opened(endpoint))])
    }
    func testLiveLinkGenericSuccessDoesNotProveReady() {
        var value = starting()
        XCTAssertTrue(value.actionResult(code: 0, observedAt: 1, now: 1).isEmpty)
        XCTAssertEqual(value.phase, .starting)
        XCTAssertTrue(value.status(livingMode: false, otherBusy: false, observedAt: 2, now: 2).isEmpty)
        XCTAssertEqual(value.phase, .starting)
    }

    func testLiveLinkLowBatteryResultExplainsRejectedStart() {
        var value = starting()
        XCTAssertEqual(value.actionResult(code: 0x08, observedAt: 1, now: 1),
                       [.event(.failed(.lowBattery)), .exit, .readStatus])
        XCTAssertTrue(GlassesLiveLinkFailure.lowBattery.message.contains("충전"))
    }
    func testLiveLinkIgnoresPreEnterAndFutureObservations() {
        var value = starting()
        XCTAssertTrue(value.streamURL(address, observedAt: 0.1, now: 0.4).isEmpty)
        XCTAssertTrue(value.actionResult(code: 1, observedAt: 0.1, now: 0.4).isEmpty)
        XCTAssertTrue(value.status(livingMode: true, otherBusy: false, observedAt: 2, now: 1).isEmpty)
        XCTAssertTrue(value.status(livingMode: true, otherBusy: false, observedAt: .nan, now: 1).isEmpty)
    }
    func testLiveLinkInvalidOrChangedAddressRetiresItsOwnEnter() {
        var value = starting()
        XCTAssertEqual(value.streamURL("http://192.168.1.1:8080/", observedAt: 1, now: 1),
            [.event(.failed(.invalidAddress)), .exit, .readStatus])
        var changed = starting()
        _ = changed.streamURL(address, observedAt: 1, now: 1)
        XCTAssertEqual(changed.streamURL("rtsp://10.0.0.1/live", observedAt: 2, now: 2),
            [.event(.failed(.invalidAddress)), .exit, .readStatus])
    }
    func testLiveLinkDeadlineWinsEvenWhenStatusCallbackArrivesBeforeTimer() {
        var value = starting()
        _ = value.streamURL(address, observedAt: 1, now: 1)
        XCTAssertEqual(value.status(livingMode: true, otherBusy: false, observedAt: 2, now: 45),
            [.event(.failed(.timeout)), .exit, .readStatus])
        XCTAssertEqual(value.phase, .closing)
    }
    func testHotspotReadyLeavesTimeForWiFiAssociation() {
        var value = starting()
        XCTAssertEqual(value.status(livingMode: true, otherBusy: false, observedAt: 2, now: 2),
                       [.event(.hotspotReady)])
        XCTAssertEqual(value.tick(now: 31), [.readStatus])
        XCTAssertEqual(value.tick(now: 43), [.event(.failed(.timeout)), .exit, .readStatus])
    }
    func testLiveLinkCloseWaitsForFreshModeOffAndDropsLateReadiness() {
        var value = starting()
        XCTAssertEqual(value.close(now: 5), [.exit, .readStatus])
        XCTAssertTrue(value.streamURL(address, observedAt: 6, now: 6).isEmpty)
        XCTAssertTrue(value.status(livingMode: false, otherBusy: false, observedAt: 4, now: 6).isEmpty)
        XCTAssertTrue(value.status(livingMode: true, otherBusy: false, observedAt: 6, now: 6).isEmpty)
        XCTAssertEqual(value.status(livingMode: false, otherBusy: false, observedAt: 7, now: 7), [.event(.closed(confirmed: true))])
        XCTAssertTrue(value.close(now: 8).isEmpty)
        XCTAssertTrue(value.tick(now: 99).isEmpty)
    }
    func testLiveLinkCloseDeadlineDoesNotManufactureAStopReceipt() {
        var value = starting()
        _ = value.close(now: 2)
        XCTAssertEqual(value.status(livingMode: false, otherBusy: false, observedAt: 9, now: 10), [.event(.closed(confirmed: false))])
        XCTAssertEqual(value.phase, .closed)
    }
    func testLiveLinkPreflightTimeoutDoesNotSendExit() {
        var value = GlassesLiveLinkPolicy()
        XCTAssertEqual(value.tick(now: 8), [.event(.failed(.timeout)), .event(.closed(confirmed: true))])
        var cancelled = GlassesLiveLinkPolicy()
        XCTAssertEqual(cancelled.close(now: 1), [.event(.closed(confirmed: true))])
    }
    func testLiveLinkReadyModeLossAndDeviceConflictRetireTransfer() {
        var value = starting()
        _ = value.streamURL(address, observedAt: 1, now: 1)
        _ = value.status(livingMode: true, otherBusy: false, observedAt: 2, now: 2)
        XCTAssertEqual(value.phase, .ready)
        XCTAssertEqual(value.tick(now: 5), [.readStatus])
        XCTAssertEqual(value.status(livingMode: false, otherBusy: false, observedAt: 6, now: 6),
            [.event(.failed(.interrupted)), .exit, .readStatus])
        var conflict = starting()
        XCTAssertEqual(conflict.status(livingMode: true, otherBusy: true, observedAt: 1, now: 1),
            [.event(.failed(.busy)), .exit, .readStatus])
    }
    func testLiveLinkDisconnectCannotClaimRemoteModeIsOff() {
        var value = starting()
        XCTAssertEqual(value.disconnected(), [.event(.failed(.disconnected)), .event(.closed(confirmed: false))])
        XCTAssertTrue(value.disconnected().isEmpty)
        var closing = starting(); _ = closing.close(now: 1)
        XCTAssertEqual(closing.disconnected(), [.event(.closed(confirmed: false))])
    }
    func testLiveLinkRejectedActionStopsOnceAndPollDoesNotBurst() {
        var value = starting()
        XCTAssertEqual(value.tick(now: 10), [.readStatus]); XCTAssertTrue(value.tick(now: 10).isEmpty)
        XCTAssertEqual(value.actionResult(code: 7, observedAt: 11, now: 11), [.event(.failed(.rejected)), .exit, .readStatus])
        XCTAssertTrue(value.actionResult(code: 7, observedAt: 12, now: 12).isEmpty)
        XCTAssertTrue(value.close(now: 12).isEmpty)
    }
    func testLiveLinkTaskConflictLeavesAndEntersAgainThenGivesUpAsBusy() {
        var value = starting()
        XCTAssertEqual(value.actionResult(code: 9, observedAt: 1, now: 1), [.exit])
        // One retry at a time, and only after the pause.
        XCTAssertTrue(value.actionResult(code: 9, observedAt: 1.5, now: 1.5).isEmpty)
        XCTAssertEqual(value.tick(now: 2), [.readStatus])
        XCTAssertEqual(value.tick(now: 4), [.enter])
        XCTAssertEqual(value.actionResult(code: 9, observedAt: 5, now: 5), [.exit])
        XCTAssertEqual(value.tick(now: 8), [.enter])
        XCTAssertEqual(value.actionResult(code: 9, observedAt: 9, now: 9), [.exit])
        XCTAssertEqual(value.tick(now: 12), [.enter])
        XCTAssertEqual(value.actionResult(code: 9, observedAt: 13, now: 13), [.event(.failed(.busy)), .exit, .readStatus])
    }
    func testLiveLinkTaskConflictRetryIsNotLostWhenStatusArrivesFirst() {
        var value = starting()
        XCTAssertEqual(value.actionResult(code: 9, observedAt: 1, now: 1), [.exit])
        XCTAssertEqual(value.status(livingMode: false, otherBusy: false, observedAt: 4, now: 4), [.enter])
        XCTAssertEqual(value.actionResult(code: 9, observedAt: 5, now: 5), [.exit])
    }
    func testLiveLinkTaskConflictRetryCanStillOpen() throws {
        let endpoint = try GlassesRTSPEndpoint(address)
        var value = starting()
        XCTAssertEqual(value.actionResult(code: 9, observedAt: 1, now: 1), [.exit])
        XCTAssertEqual(value.tick(now: 4), [.enter])
        XCTAssertEqual(value.status(livingMode: true, otherBusy: false, observedAt: 5, now: 5), [.event(.hotspotReady)])
        XCTAssertEqual(value.streamURL(address, observedAt: 6, now: 6), [.event(.opened(endpoint))])
    }
    func testLiveLinkMissingModeStatusWhileReadyKeepsMediaAlive() {
        var value = starting()
        _ = value.streamURL(address, observedAt: 1, now: 1)
        _ = value.status(livingMode: true, otherBusy: false, observedAt: 2, now: 2)
        XCTAssertEqual(value.tick(now: 10), [.readStatus])
        XCTAssertEqual(value.tick(now: 60), [.readStatus])
        XCTAssertEqual(value.phase, .ready)
        XCTAssertEqual(value.status(livingMode: false, otherBusy: false, observedAt: 61, now: 61),
                       [.event(.failed(.interrupted)), .exit, .readStatus])
    }
}
