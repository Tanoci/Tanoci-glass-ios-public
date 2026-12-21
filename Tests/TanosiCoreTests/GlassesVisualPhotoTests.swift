import XCTest
@testable import TanosiCore

final class GlassesVisualPhotoTests: XCTestCase {
    private func capturing(_ time: Double = 0.1) -> GlassesVisualPhotoPolicy {
        var policy = GlassesVisualPhotoPolicy(); _ = policy.begin()
        _ = policy.status(cameraBusy:false,otherBusy:false,observedAt:time,now:time); return policy
    }
    func testVisualPhotoChecksStatusBeforeOnlyOneCommand() {
        var policy = GlassesVisualPhotoPolicy()
        XCTAssertEqual(policy.begin(),[.command(.readStatus)]); XCTAssertTrue(policy.begin().isEmpty)
        XCTAssertEqual(policy.status(cameraBusy:false,otherBusy:false,observedAt:0.1,now:0.1),[.command(.capture)])
        XCTAssertTrue(policy.status(cameraBusy:false,otherBusy:false,observedAt:0.2,now:0.2).isEmpty)
        XCTAssertEqual(policy.phase,.capturing)
    }
func testVisualPhotoBusyCameraOrOtherOperationWaitsWithoutCapturing() {
        for busy in [true,false] {
            var policy = GlassesVisualPhotoPolicy(); _ = policy.begin()
XCTAssertTrue(policy.status(cameraBusy:busy,otherBusy:!busy,observedAt:0.1,now:0.1).isEmpty)
XCTAssertEqual(policy.phase,.checking)
        }
    }
    func testVisualPhotoCannotAcceptUnrequestedOrDuplicateImage() {
        var policy = GlassesVisualPhotoPolicy(); XCTAssertTrue(policy.image(byteCount:100,observedAt:0,now:0).isEmpty)
        _ = policy.begin(); XCTAssertTrue(policy.image(byteCount:100,observedAt:0,now:0).isEmpty)
        policy = capturing(); XCTAssertEqual(policy.image(byteCount:100,observedAt:0.2,now:0.2),[.imageAccepted,.command(.readStatus)])
        XCTAssertTrue(policy.image(byteCount:100,observedAt:0.3,now:0.3).isEmpty)
    }
    func testVisualPhotoInputByteLimitsAreInclusive() {
        for count in [4,12_000_000] {
            var policy = capturing(); XCTAssertEqual(policy.image(byteCount:count,observedAt:0.2,now:0.2),[.imageAccepted,.command(.readStatus)])
        }
        for count in [-1,0,3,12_000_001,Int.max] {
            var policy = capturing(); XCTAssertEqual(policy.image(byteCount:count,observedAt:0.2,now:0.2),[.failure(.invalidImage),.command(.readStatus)])
            XCTAssertEqual(policy.phase,.settling)
        }
    }
    func testVisualPhotoStatusPreflightAndCaptureHaveSeparateDeadlines() {
        var policy = GlassesVisualPhotoPolicy(); _ = policy.begin()
        XCTAssertEqual(policy.tick(now:3),[.failure(.timeout),.released(reconnectRequired:false)])
        policy = capturing(2.9)
        XCTAssertEqual(policy.image(byteCount:100,observedAt:17.8,now:17.8),[.imageAccepted,.command(.readStatus)])
        policy = capturing(2.9)
        XCTAssertEqual(policy.image(byteCount:100,observedAt:17.9,now:17.9),[.failure(.timeout),.released(reconnectRequired:true)])
    }
    func testVisualPhotoPollsOncePerSecondAndStopsAfterClose() {
        var policy = capturing()
        XCTAssertTrue(policy.tick(now:1).isEmpty); XCTAssertEqual(policy.tick(now:1.1),[.command(.readStatus)])
        XCTAssertTrue(policy.tick(now:1.2).isEmpty); _ = policy.cancel()
        XCTAssertTrue(policy.tick(now:50).isEmpty); XCTAssertTrue(policy.begin().isEmpty)
    }
    func testVisualPhotoRetainsReservationUntilFreshIdleAfterSettle() {
        var policy = capturing(); _ = policy.image(byteCount:100,observedAt:0.2,now:0.2)
        XCTAssertTrue(policy.status(cameraBusy:false,otherBusy:false,observedAt:2,now:2).isEmpty)
        XCTAssertTrue(policy.status(cameraBusy:true,otherBusy:false,observedAt:2.1,now:2.1).isEmpty)
        XCTAssertEqual(policy.status(cameraBusy:false,otherBusy:false,observedAt:2.2,now:2.2),[.released(reconnectRequired:false)])
    }
    func testVisualPhotoReleasesAfterImageWhenOtherActivityResumes() {
        var policy = capturing()
        _ = policy.image(byteCount: 100, observedAt: 0.2, now: 0.2)
        XCTAssertEqual(policy.status(cameraBusy: false, otherBusy: true, observedAt: 2.2, now: 2.2),
                       [.released(reconnectRequired: false)])
    }
    func testVisualPhotoIdleBeforeImageCannotReleaseCamera() {
        var policy = capturing()
        XCTAssertTrue(policy.status(cameraBusy:false,otherBusy:false,observedAt:5,now:5).isEmpty)
        XCTAssertEqual(policy.phase,.capturing)
        _ = policy.image(byteCount:100,observedAt:6,now:6)
        XCTAssertTrue(policy.status(cameraBusy:false,otherBusy:false,observedAt:5.5,now:6).isEmpty)
        XCTAssertEqual(policy.status(cameraBusy:false,otherBusy:false,observedAt:6.1,now:6.1),[.released(reconnectRequired:false)])
    }
    func testVisualPhotoRejectsInvalidOrPreCommandTimestamps() {
        for (observed,now) in [(-1.0,1.0),(2,1),(Double.nan,1),(1,Double.infinity),(0,1)] {
            var policy = capturing(); XCTAssertTrue(policy.image(byteCount:100,observedAt:observed,now:now).isEmpty)
        }
    }
    func testVisualPhotoCancelBeforeCommandDoesNotQuarantineUnusedChannel() {
        var policy = GlassesVisualPhotoPolicy(); _ = policy.begin()
        XCTAssertEqual(policy.cancel(),[.failure(.cancelled),.released(reconnectRequired:false)])
        XCTAssertTrue(policy.cancel().isEmpty)
    }
    func testVisualPhotoCancelAfterCommandRequiresReconnectAndDropsLateImage() {
        var policy = capturing()
        XCTAssertEqual(policy.cancel(),[.failure(.cancelled),.released(reconnectRequired:true)])
        XCTAssertTrue(policy.image(byteCount:100,observedAt:0.5,now:0.5).isEmpty)
    }
    func testVisualPhotoLossAfterReturnedImageDoesNotReturnSecondResult() {
        var policy = capturing(); _ = policy.image(byteCount:100,observedAt:0.2,now:0.2)
        XCTAssertEqual(policy.cancel(.disconnected),[.released(reconnectRequired:true)])
    }
    func testVisualPhotoMissingIdleAfterImageQuarantinesPhysicalReservation() {
        var policy = capturing(); _ = policy.image(byteCount:100,observedAt:0.2,now:0.2)
        XCTAssertEqual(policy.tick(now:5.2),[.released(reconnectRequired:true)])
    }
    func testVisualPhotoUnexpectedOtherActivityCannotBecomeSuccessfulCapture() {
        var policy = capturing()
        XCTAssertEqual(policy.status(cameraBusy:true,otherBusy:true,observedAt:0.2,now:0.2),[.failure(.busy),.released(reconnectRequired:true)])
    }
func testVisualPhotoWaitsForTransientBusyStateBeforeCapturing() {
var policy = GlassesVisualPhotoPolicy(); _ = policy.begin()
XCTAssertTrue(policy.status(cameraBusy:false,otherBusy:true,observedAt:0.1,now:0.1).isEmpty)
XCTAssertEqual(policy.tick(now:1),[.command(.readStatus)])
XCTAssertEqual(policy.status(cameraBusy:false,otherBusy:false,observedAt:1.1,now:1.1),[.command(.capture)])
}
}
