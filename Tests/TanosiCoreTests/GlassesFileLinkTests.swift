import XCTest
@testable import TanosiCore

final class GlassesFileLinkTests: XCTestCase {
    private let address = "http://192.168.1.1:8080/"
    private func starting() -> GlassesFileLinkPolicy {
        var value = GlassesFileLinkPolicy()
        XCTAssertEqual(value.status(fileSync: false, otherBusy: false, observedAt: 0.1, now: 0.2), [.enter])
        return value
    }
    func testFileLinkDoesNotExitAnExistingForeignTransfer() {
        var value = GlassesFileLinkPolicy()
        XCTAssertEqual(value.status(fileSync: true, otherBusy: false, observedAt: 0, now: 0),
            [.event(.failed(.busy)), .event(.closed(confirmed: true))])
        XCTAssertTrue(value.close(now: 1).isEmpty)
    }
    func testFileLinkOtherActivityDeniesBeforeEnter() {
        var value = GlassesFileLinkPolicy()
        XCTAssertEqual(value.status(fileSync: false, otherBusy: true, observedAt: 0, now: 0),
            [.event(.failed(.busy)), .event(.closed(confirmed: true))])
    }
    func testFileLinkRequiresBothModeAndValidatedAddressRegardlessOfOrder() throws {
        let endpoint = try GlassesMediaEndpoint(address)
        var first = starting()
        XCTAssertEqual(first.baseURL(address, observedAt: 0.3, now: 0.4), [.readStatus])
        XCTAssertEqual(first.phase, .starting)
        XCTAssertTrue(first.status(fileSync: true, otherBusy: false, observedAt: 0.5, now: 0.6).isEmpty)
        XCTAssertTrue(first.status(fileSync: true, otherBusy: false, observedAt: 2.4, now: 2.5).isEmpty)
        XCTAssertEqual(first.status(fileSync: true, otherBusy: false, observedAt: 2.6, now: 2.7), [.event(.modeReady), .event(.opened(endpoint))])
        var second = starting()
        XCTAssertTrue(second.status(fileSync: true, otherBusy: false, observedAt: 0.3, now: 0.4).isEmpty)
        XCTAssertEqual(second.baseURL(address, observedAt: 0.5, now: 0.6), [.readStatus])
        XCTAssertEqual(second.status(fileSync: true, otherBusy: false, observedAt: 2.5, now: 2.6), [.event(.modeReady), .event(.opened(endpoint))])
        XCTAssertTrue(second.status(fileSync: true, otherBusy: false, observedAt: 2.7, now: 2.8).isEmpty)
    }
    func testFileLinkGenericSuccessDoesNotProveReady() {
        var value = starting()
        XCTAssertTrue(value.actionResult(code: 0, observedAt: 1, now: 1).isEmpty)
        XCTAssertEqual(value.phase, .starting)
        XCTAssertTrue(value.status(fileSync: false, otherBusy: false, observedAt: 2, now: 2).isEmpty)
        XCTAssertEqual(value.phase, .starting)
    }
    func testFileLinkIgnoresPreEnterAndFutureObservations() {
        var value = starting()
        XCTAssertTrue(value.baseURL(address, observedAt: 0.1, now: 0.4).isEmpty)
        XCTAssertTrue(value.actionResult(code: 1, observedAt: 0.1, now: 0.4).isEmpty)
        XCTAssertTrue(value.status(fileSync: true, otherBusy: false, observedAt: 2, now: 1).isEmpty)
        XCTAssertTrue(value.status(fileSync: true, otherBusy: false, observedAt: .nan, now: 1).isEmpty)
    }
    func testFileLinkInvalidOrChangedAddressRetiresItsOwnEnter() {
        var value = starting()
        XCTAssertEqual(value.baseURL("https://example.com/", observedAt: 1, now: 1),
            [.event(.failed(.invalidAddress)), .exit, .readStatus])
        var changed = starting()
        _ = changed.baseURL(address, observedAt: 1, now: 1)
        XCTAssertEqual(changed.baseURL("http://10.0.0.1/", observedAt: 2, now: 2),
            [.event(.failed(.invalidAddress)), .exit, .readStatus])
    }
    func testFileLinkDeadlineWinsEvenWhenStatusCallbackArrivesBeforeTimer() {
        var value = starting()
        _ = value.baseURL(address, observedAt: 1, now: 1)
        XCTAssertEqual(value.status(fileSync: true, otherBusy: false, observedAt: 2, now: 31),
            [.event(.failed(.timeout)), .exit, .readStatus])
        XCTAssertEqual(value.phase, .closing)
    }
    func testFileLinkCloseWaitsForFreshModeOffAndDropsLateReadiness() {
        var value = starting()
        XCTAssertEqual(value.close(now: 5), [.exit, .readStatus])
        XCTAssertTrue(value.baseURL(address, observedAt: 6, now: 6).isEmpty)
        XCTAssertTrue(value.status(fileSync: false, otherBusy: false, observedAt: 4, now: 6).isEmpty)
        XCTAssertTrue(value.status(fileSync: true, otherBusy: false, observedAt: 6, now: 6).isEmpty)
        XCTAssertEqual(value.status(fileSync: false, otherBusy: false, observedAt: 7, now: 7), [.event(.closed(confirmed: true))])
        XCTAssertTrue(value.close(now: 8).isEmpty)
        XCTAssertTrue(value.tick(now: 99).isEmpty)
    }
    func testFileLinkRetriesExitUntilModeOffIsConfirmed() {
        var value = starting()
        XCTAssertEqual(value.close(now: 1), [.exit, .readStatus])
        XCTAssertEqual(value.tick(now: 2), [.exit, .readStatus])
        XCTAssertTrue(value.status(fileSync: true, otherBusy: false, observedAt: 2, now: 2).isEmpty)
        XCTAssertEqual(value.tick(now: 3), [.exit, .readStatus])
        XCTAssertEqual(value.status(fileSync: false, otherBusy: false, observedAt: 3, now: 3),
            [.event(.closed(confirmed: true))])
        XCTAssertTrue(value.tick(now: 4).isEmpty)
    }
    func testFileLinkCloseDeadlineDoesNotManufactureAStopReceipt() {
        var value = starting()
        _ = value.close(now: 2)
        XCTAssertEqual(value.status(fileSync: false, otherBusy: false, observedAt: 9, now: 10), [.event(.closed(confirmed: false))])
        XCTAssertEqual(value.phase, .closed)
    }
    func testFileLinkPreflightTimeoutDoesNotSendExit() {
        var value = GlassesFileLinkPolicy()
        XCTAssertEqual(value.tick(now: 8), [.event(.failed(.timeout)), .event(.closed(confirmed: true))])
        var cancelled = GlassesFileLinkPolicy()
        XCTAssertEqual(cancelled.close(now: 1), [.event(.closed(confirmed: true))])
    }
    func testFileLinkEnterStopsWaitingWhenDeviceNeverResponds() {
        var value = starting()
        XCTAssertEqual(value.tick(now: 10.2), [.readStatus])
        XCTAssertEqual(value.tick(now: 20.2), [.event(.failed(.timeout)), .exit, .readStatus])
    }
    func testFileLinkKeepsWaitingForAddressDuringWiFiApproval() {
        var value = starting()
        XCTAssertTrue(value.status(fileSync: true, otherBusy: false, observedAt: 2, now: 2).isEmpty)
        XCTAssertEqual(value.status(fileSync: true, otherBusy: false, observedAt: 7, now: 7), [.event(.modeReady)])
        XCTAssertEqual(value.tick(now: 32), [.readStatus])
        XCTAssertEqual(value.tick(now: 62), [.event(.failed(.timeout)), .exit, .readStatus])
    }
    func testFileLinkReadyModeLossAndDeviceConflictRetireTransfer() {
        var value = starting()
        _ = value.baseURL(address, observedAt: 1, now: 1)
        _ = value.status(fileSync: true, otherBusy: false, observedAt: 2, now: 2)
        _ = value.status(fileSync: true, otherBusy: false, observedAt: 7, now: 7)
        XCTAssertEqual(value.phase, .ready)
        XCTAssertEqual(value.tick(now: 8), [.readStatus])
        XCTAssertEqual(value.status(fileSync: false, otherBusy: false, observedAt: 9, now: 9),
            [.event(.failed(.interrupted)), .exit, .readStatus])
        var conflict = starting()
        XCTAssertEqual(conflict.status(fileSync: true, otherBusy: true, observedAt: 1, now: 1),
            [.event(.failed(.busy)), .exit, .readStatus])
    }
    func testFileLinkDisconnectCannotClaimRemoteModeIsOff() {
        var value = starting()
        XCTAssertEqual(value.disconnected(), [.event(.failed(.disconnected)), .event(.closed(confirmed: false))])
        XCTAssertTrue(value.disconnected().isEmpty)
        var closing = starting(); _ = closing.close(now: 1)
        XCTAssertEqual(closing.disconnected(), [.event(.closed(confirmed: false))])
    }
    func testUnidentifiedActionResultDoesNotRejectFileLink() throws {
        var value = starting()
        XCTAssertEqual(value.tick(now: 5), [.readStatus]); XCTAssertTrue(value.tick(now: 5).isEmpty)
        XCTAssertTrue(value.actionResult(code: 7, observedAt: 6, now: 6).isEmpty)
        XCTAssertTrue(value.status(fileSync: true, otherBusy: false, observedAt: 7, now: 7).isEmpty)
        XCTAssertEqual(value.baseURL(address, observedAt: 8, now: 8), [.readStatus])
        XCTAssertEqual(value.status(fileSync: true, otherBusy: false, observedAt: 12, now: 12),
                       [.event(.modeReady), .event(.opened(try GlassesMediaEndpoint(address)))])
    }
    func testFileLinkRetriesTaskConflictAfterPhotoFinishes() throws {
        var value = starting()
        XCTAssertTrue(value.actionResult(code: 9, observedAt: 0.3, now: 0.4).isEmpty)
        XCTAssertTrue(value.status(fileSync: false, otherBusy: false, observedAt: 3.3, now: 3.3).isEmpty)
        XCTAssertEqual(value.status(fileSync: false, otherBusy: false, observedAt: 3.4, now: 3.4), [.enter])
        XCTAssertTrue(value.status(fileSync: true, otherBusy: false, observedAt: 4, now: 4).isEmpty)
        XCTAssertEqual(value.baseURL(address, observedAt: 4.1, now: 4.1), [.readStatus])
        XCTAssertEqual(value.status(fileSync: true, otherBusy: false, observedAt: 9, now: 9),
                       [.event(.modeReady), .event(.opened(try GlassesMediaEndpoint(address)))])
    }
    func testFileLinkMissingModeStatusWhileReadyTerminatesWithoutInventingLiveness() {
        var value = starting()
        _ = value.baseURL(address, observedAt: 1, now: 1)
        _ = value.status(fileSync: true, otherBusy: false, observedAt: 2, now: 2)
        _ = value.status(fileSync: true, otherBusy: false, observedAt: 7, now: 7)
        XCTAssertEqual(value.tick(now: 26), [.readStatus])
        XCTAssertEqual(value.tick(now: 27), [.event(.failed(.timeout)), .exit, .readStatus])
    }
    func testFileLinkReadyToleratesSlowStatusDuringLongDownload() {
        var value = starting()
        _ = value.baseURL(address, observedAt: 1, now: 1)
        _ = value.status(fileSync: true, otherBusy: false, observedAt: 2, now: 2)
        _ = value.status(fileSync: true, otherBusy: false, observedAt: 7, now: 7)
        XCTAssertEqual(value.tick(now: 18), [.readStatus])
        XCTAssertTrue(value.status(fileSync: true, otherBusy: false, observedAt: 18, now: 18).isEmpty)
        XCTAssertEqual(value.phase, .ready)
    }
    func testFileLinkLowBatteryRefusalFailsAtOnce() {
        var value = starting()
        XCTAssertEqual(value.actionResult(code: 0x08, observedAt: 0.1, now: 0.2),
                       [.event(.failed(.lowBattery)), .exit, .readStatus])
        XCTAssertTrue(GlassesFileLinkFailure.lowBattery.message.contains("충전"))
    }
}
