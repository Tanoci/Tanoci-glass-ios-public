import XCTest
@testable import TanosiCore

final class GlassesHotspotPolicyTests: XCTestCase {
    func testReusableFileHotspotRequiresAssociationButKeepsApprovedConfiguration() {
        var value = GlassesHotspotPolicy(preserveConfiguration: true)
        XCTAssertEqual(value.applied(failure: nil, now: 1), [.checkAssociation])
        XCTAssertTrue(value.association(matches: false, now: 2).isEmpty)
        XCTAssertEqual(value.association(matches: true, now: 3), [.joined])
        XCTAssertEqual(value.close(), [.retired])
        XCTAssertEqual(value.phase, .closed)
    }
    func testReusableFileHotspotWaitsForPendingApplyBeforeRetirement() {
        var value = GlassesHotspotPolicy(preserveConfiguration: true)
        XCTAssertTrue(value.close().isEmpty)
        XCTAssertEqual(value.applied(failure: nil, now: 1), [.retired])
        XCTAssertEqual(value.phase, .closed)
    }
    func testHotspotAppliedConfigurationDoesNotProveAssociation() {
        var value = GlassesHotspotPolicy()
        XCTAssertEqual(value.applied(failure: nil, now: 1), [.checkAssociation])
        XCTAssertEqual(value.phase, .verifying)
        XCTAssertTrue(value.association(matches: false, now: 2).isEmpty)
        XCTAssertEqual(value.association(matches: true, now: 3), [.joined])
        XCTAssertEqual(value.phase, .ready)
        XCTAssertTrue(value.association(matches: true, now: 4).isEmpty)
    }
    func testHotspotCancellationBeforeApplyWaitsForLateCallbackAndRemovesAgain() {
        var value = GlassesHotspotPolicy()
        XCTAssertEqual(value.close(), [.removeConfiguration])
        XCTAssertTrue(value.configurationPresent(false).isEmpty)
        XCTAssertTrue(value.tick(now: 90).isEmpty)
        XCTAssertEqual(value.applied(failure: nil, now: 100), [.removeConfiguration, .checkConfigurations])
        XCTAssertEqual(value.configurationPresent(false), [.retired])
    }
    func testHotspotTimeoutCannotReleasePendingSystemApplySlot() {
        var value = GlassesHotspotPolicy()
        XCTAssertEqual(value.tick(now: 30), [.removeConfiguration, .failed(.timeout)])
        XCTAssertEqual(value.phase, .retiring)
        XCTAssertTrue(value.configurationPresent(false).isEmpty)
        XCTAssertTrue(value.tick(now: 1000).isEmpty)
        XCTAssertEqual(value.applied(failure: .denied, now: 1001), [.removeConfiguration, .checkConfigurations])
        XCTAssertEqual(value.configurationPresent(false), [.retired])
    }
    func testHotspotDeniedAndConfigurationFailureAreSanitizedAndRetired() {
        for failure in [GlassesHotspotFailure.denied, .configuration] {
            var value = GlassesHotspotPolicy()
            XCTAssertEqual(value.applied(failure: failure, now: 1), [.removeConfiguration, .checkConfigurations, .failed(failure)])
            XCTAssertEqual(value.configurationPresent(false), [.retired])
        }
    }
    func testHotspotRemovalNeedsObservedAbsenceAndNeverClaimsPreviousNetworkRestored() {
        var value = GlassesHotspotPolicy()
        _ = value.applied(failure: nil, now: 1); _ = value.association(matches: true, now: 2)
        XCTAssertEqual(value.close(), [.removeConfiguration, .checkConfigurations])
        XCTAssertEqual(value.configurationPresent(true), [.removeConfiguration])
        XCTAssertEqual(value.phase, .retiring)
        XCTAssertEqual(value.tick(now: 4), [.checkConfigurations])
        XCTAssertEqual(value.configurationPresent(false), [.retired])
        XCTAssertEqual(value.phase, .closed)
    }
    func testHotspotReadyToleratesTransientMissingAssociation() {
        var value = GlassesHotspotPolicy()
        _ = value.applied(failure: nil, now: 1); _ = value.association(matches: true, now: 2)
        XCTAssertTrue(value.association(matches: false, now: 3).isEmpty)
        XCTAssertEqual(value.phase, .ready)
        XCTAssertTrue(value.association(matches: true, now: 4).isEmpty)
        XCTAssertTrue(value.association(matches: false, now: 7).isEmpty)
        XCTAssertEqual(value.tick(now: 8), [.removeConfiguration, .checkConfigurations, .failed(.lost)])
        XCTAssertEqual(value.phase, .retiring)
    }
    func testHotspotMissingAssociationCallbacksWhileReadyFailClosed() {
        var value = GlassesHotspotPolicy()
        _ = value.applied(failure: nil, now: 1); _ = value.association(matches: true, now: 2)
        XCTAssertEqual(value.tick(now: 6), [.removeConfiguration, .checkConfigurations, .failed(.lost)])
    }
    func testHotspotDeadlineWinsOverLateApplyOrAssociationSuccess() {
        var lateApply = GlassesHotspotPolicy()
        XCTAssertEqual(lateApply.applied(failure: nil, now: 30), [.removeConfiguration, .checkConfigurations, .failed(.timeout)])
        var lateSSID = GlassesHotspotPolicy()
        _ = lateSSID.applied(failure: nil, now: 1)
        XCTAssertEqual(lateSSID.association(matches: true, now: 30), [.removeConfiguration, .checkConfigurations, .failed(.timeout)])
    }
    func testHotspotDuplicateCallbacksAndRepeatedCloseCannotEmitSecondReceipt() {
        var value = GlassesHotspotPolicy()
        _ = value.applied(failure: nil, now: 1)
        XCTAssertTrue(value.applied(failure: .configuration, now: 2).isEmpty)
        _ = value.close()
        XCTAssertTrue(value.close().isEmpty)
        _ = value.configurationPresent(false)
        XCTAssertTrue(value.configurationPresent(false).isEmpty)
        XCTAssertTrue(value.association(matches: true, now: 3).isEmpty)
        XCTAssertTrue(value.tick(now: 90).isEmpty)
    }
    func testHotspotStatusChecksAreBoundedWithoutTimerCatchupBurst() {
        var value = GlassesHotspotPolicy()
        _ = value.applied(failure: nil, now: 1)
        XCTAssertEqual(value.tick(now: 20), [.checkAssociation])
        XCTAssertTrue(value.tick(now: 20).isEmpty)
        XCTAssertTrue(value.tick(now: .nan).isEmpty)
        XCTAssertTrue(value.tick(now: -.infinity).isEmpty)
    }
}
