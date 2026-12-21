import XCTest
@testable import TanosiCore

final class LiveFacePrivacyTests: XCTestCase {
    private func face(_ id: Int? = 1, x: Double = 0.4, y: Double = 0.2, w: Double = 0.2, h: Double = 0.6, movement: Double = 0) -> LiveDetectedFace {
        LiveDetectedFace(left: x, top: y, right: x+w, bottom: y+h, trackingID: id, movement: movement)
    }
    private func locked() -> LiveFacePrivacyPolicy {
        var policy = LiveFacePrivacyPolicy()
        for time in [0.0,0.25,0.5] { _ = policy.update([face()], observedAt: time, now: time) }
        XCTAssertEqual(policy.presenterID, 1); return policy
    }
    func testLivePrivacyStartsFullyBlocked() {
        var policy = LiveFacePrivacyPolicy(); XCTAssertTrue(policy.plan(now: 0).blockFrame)
    }
    func testLivePrivacyOnlyThirdStableSampleOpensPresenter() {
        var policy = LiveFacePrivacyPolicy(); let faces = [face(),face(2,x:0.02)]
        for time in [0.0,0.25] {
            let plan = policy.update(faces, observedAt: time, now: time)
            XCTAssertFalse(plan.blockFrame); XCTAssertEqual(plan.blurred.count, 2); XCTAssertNil(plan.presenterID)
        }
        let plan = policy.update(faces, observedAt: 0.5, now: 0.5)
        XCTAssertEqual(plan.presenterID, 1); XCTAssertEqual(plan.blurred.map(\.trackingID), [2])
    }
    func testLivePrivacyCandidateChangeRestartsStability() {
        var policy = LiveFacePrivacyPolicy()
        _ = policy.update([face()], observedAt: 0, now: 0); _ = policy.update([face()], observedAt: 0.25, now: 0.25)
        _ = policy.update([face(2)], observedAt: 0.5, now: 0.5)
        XCTAssertEqual(policy.stableSamples, 1); XCTAssertNil(policy.presenterID)
    }
    func testLivePrivacyAmbiguousCenterNeverUsesArrayOrder() {
        let faces = [face(1,x:0.34,y:0.25,w:0.2,h:0.5),face(2,x:0.46,y:0.25,w:0.2,h:0.5)]
        for input in [faces,Array(faces.reversed())] {
            var policy = LiveFacePrivacyPolicy()
            for time in [0.0,0.25,0.5,0.75] { _ = policy.update(input, observedAt: time, now: time) }
            XCTAssertNil(policy.presenterID); XCTAssertEqual(policy.plan(now: 0.75).blurred.count, 2)
        }
    }
    func testLivePrivacySmallOffCenterAndUntrackedFacesStayBlurred() {
        for sample in [face(1,x:0.48,y:0.48,w:0.04,h:0.04),face(1,x:0.01),face(nil)] {
            var policy = LiveFacePrivacyPolicy()
            for time in [0.0,0.25,0.5] { _ = policy.update([sample], observedAt: time, now: time) }
            XCTAssertNil(policy.presenterID); XCTAssertEqual(policy.plan(now: 0.5).blurred.count, 1)
        }
    }
    func testLivePrivacyInitialHealthyEmptyDetectionMatchesAndroid() {
        var policy = LiveFacePrivacyPolicy(); let plan = policy.update([], observedAt: 0, now: 0)
        XCTAssertFalse(plan.blockFrame); XCTAssertEqual(plan.phase, .awaitingPresenter); XCTAssertTrue(plan.blurred.isEmpty)
    }
    func testLivePrivacyPresenterLossCannotAutomaticallyReacquire() {
        var policy = locked()
        XCTAssertTrue(policy.update([face(2)], observedAt: 0.75, now: 0.75).blockFrame)
        for time in [1.0,1.25,1.5] {
            XCTAssertEqual(policy.update([face()], observedAt: time, now: time).phase, .reacquisitionRequired)
        }
    }
    func testLivePrivacyLockedEmptyDetectionRequiresExplicitRelock() {
        var policy = locked(); XCTAssertEqual(policy.update([], observedAt: 1, now: 1).phase, .reacquisitionRequired)
    }
    func testLivePrivacyDuplicatePresenterIDBlocksWholeFrame() {
        var policy = locked()
        XCTAssertTrue(policy.update([face(),face(1,x:0.05)], observedAt: 1, now: 1).blockFrame)
        XCTAssertTrue(policy.needsReacquisition)
    }
    func testLivePrivacyIDSwapAndLargeCenterShiftLatchClosed() {
        var policy = locked()
        let plan = policy.update([face(1,x:0.05),face(2)], observedAt: 1, now: 1)
        XCTAssertEqual(plan.phase, .reacquisitionRequired); XCTAssertTrue(plan.blockFrame)
    }
    func testLivePrivacySuddenAreaChangeAndNonOverlapLatchClosed() {
        for sample in [face(1,x:0.46,y:0.4,w:0.08,h:0.2),face(1,x:0.4,y:0.05,w:0.2,h:0.1)] {
            var policy = locked(); XCTAssertTrue(policy.update([sample], observedAt: 1, now: 1).blockFrame)
        }
    }
    func testLivePrivacySmallMovementPreservesIDAndBlursNewBystander() {
        var policy = locked()
        let plan = policy.update([face(1,x:0.41),face(3,x:0.03)], observedAt: 1, now: 1)
        XCTAssertFalse(plan.blockFrame); XCTAssertEqual(plan.presenterID, 1); XCTAssertEqual(plan.blurred.map(\.trackingID), [3])
    }
    func testLivePrivacyExplicitSameModeSelectionAllowsNewLock() {
        var policy = locked(); _ = policy.update([], observedAt: 1, now: 1)
        policy.select(.centerPresenter); XCTAssertTrue(policy.plan(now: 1).blockFrame)
        for time in [1.25,1.5,1.75] { _ = policy.update([face(2)], observedAt: time, now: time) }
        XCTAssertEqual(policy.presenterID, 2); XCTAssertFalse(policy.needsReacquisition)
    }
    func testLivePrivacyAllFacesModeNeverCreatesPresenterException() {
        var policy = LiveFacePrivacyPolicy(mode: .allFaces)
        for time in [0.0,0.25,0.5] {
            let plan = policy.update([face()], observedAt: time, now: time)
            XCTAssertNil(plan.presenterID); XCTAssertEqual(plan.blurred.count, 1)
        }
    }
    func testLivePrivacyHeldDetectionBlocksOnlyPresenterExceptionMode() {
        var policy = locked()
        XCTAssertTrue(policy.update([face()], observedAt: 1, now: 1, heldFromPreviousFrame: true).blockFrame)
        XCTAssertFalse(policy.update([face()], observedAt: 1.25, now: 1.25).blockFrame)
        var all = LiveFacePrivacyPolicy(mode: .allFaces)
        XCTAssertFalse(all.update([face()], observedAt: 0, now: 0, heldFromPreviousFrame: true).blockFrame)
    }
    func testLivePrivacyStaleDetectionBlocksAndResetsInitialSamples() {
        var policy = LiveFacePrivacyPolicy(); _ = policy.update([face()], observedAt: 0, now: 0)
        XCTAssertFalse(policy.plan(now: 1.5).blockFrame); XCTAssertTrue(policy.plan(now: 1.501).blockFrame)
        _ = policy.update([face()], observedAt: 2, now: 2); XCTAssertEqual(policy.stableSamples, 1)
    }
    func testLivePrivacyDuplicateAndOldObservationsCannotLockPresenter() {
        var policy = LiveFacePrivacyPolicy(); _ = policy.update([face()], observedAt: 1, now: 1)
        for _ in 0..<10 { _ = policy.update([face()], observedAt: 1, now: 1.1) }
        _ = policy.update([face(2)], observedAt: 0.5, now: 1.2)
        XCTAssertEqual(policy.stableSamples, 1); XCTAssertNil(policy.presenterID)
    }
    func testLivePrivacyNonfiniteFutureAndInvalidGeometryCannotOpen() {
        var policy = LiveFacePrivacyPolicy(mode: .allFaces)
        XCTAssertTrue(policy.update([face()], observedAt: .nan, now: 1).blockFrame)
        XCTAssertTrue(policy.update([face()], observedAt: 2, now: 1).blockFrame)
        XCTAssertTrue(policy.update([face(x: -.infinity)], observedAt: 3, now: 3).blockFrame)
        XCTAssertTrue(policy.update([face(movement: -1)], observedAt: 4, now: 4).blockFrame)
    }
    func testLivePrivacyRegionLimitDoesNotSilentlyDropCrowdFaces() {
        var policy = LiveFacePrivacyPolicy(mode: .allFaces)
        XCTAssertEqual(policy.update(Array(repeating: face(), count: 9), observedAt: 0, now: 0).phase, .tooManyFaces)
        XCTAssertFalse(policy.update(Array(repeating: face(), count: 8), observedAt: 1, now: 1).blockFrame)
    }
    func testLivePrivacyPaddingMatchesAndroidMovementAndClipsEdges() {
        let value = face(movement: 0.05).padded
        XCTAssertEqual(value.left, 0.275, accuracy: 0.00001); XCTAssertEqual(value.right, 0.725, accuracy: 0.00001)
        XCTAssertEqual(value.top, 0, accuracy: 0.00001); XCTAssertEqual(value.bottom, 1, accuracy: 0.00001)
        let capped = face(movement: 1).padded; XCTAssertEqual(capped.left, 0.2, accuracy: 0.00001)
    }
    func testLivePrivacyTrackingDiscontinuityCannotReuseOldPresenterID() {
        var policy = locked(); policy.interruptTracking()
        XCTAssertTrue(policy.update([face()], observedAt: 1, now: 1).blockFrame)
        XCTAssertTrue(policy.needsReacquisition)
    }
    func testLivePrivacyDetectionFailureResetsCandidateWithoutInventingLossOfLockedID() {
        var policy = LiveFacePrivacyPolicy(); _ = policy.update([face()], observedAt: 0, now: 0)
        policy.invalidateDetection(); _ = policy.update([face()], observedAt: 1, now: 1)
        XCTAssertEqual(policy.stableSamples, 1)
        var locked = locked(); locked.invalidateDetection(); XCTAssertFalse(locked.update([face()], observedAt: 1, now: 1).blockFrame)
    }
}
