import Foundation
import XCTest
@testable import TanosiCore

final class ConversationInputWatchdogTests: XCTestCase {
    func testConversationInputRetriesOnceAfterEightSecondsThenFailsOnce() {
        var value = ConversationInputWatchdog(now: 1_000)
        let first = value.captureID
        XCTAssertNil(value.poll(now: 8_999, enabled: true))
        XCTAssertEqual(value.poll(now: 9_000, enabled: true), .restartCapture)
        XCTAssertNotEqual(value.captureID, first); XCTAssertTrue(value.retrying)
        XCTAssertNil(value.poll(now: 16_999, enabled: true))
        XCTAssertEqual(value.poll(now: 17_000, enabled: true), .microphoneMissing)
        XCTAssertTrue(value.closed); XCTAssertNil(value.poll(now: 25_000, enabled: true))
    }
    func testConversationInputActualSilentFrameCountsAsContinuity() throws {
        var value = ConversationInputWatchdog(now: 0)
        var queue = VoiceSendQueue()
        try queue.append(OmniProtocol.appendAudio(Data(count: 3_200)), captureID: value.captureID)
        // Enqueue alone is not proof. The adapter calls sentFrame after send.
        let capture = try XCTUnwrap(queue.firstCaptureID)
        queue.removeFirst(); XCTAssertTrue(value.sentFrame(captureID: capture))
        XCTAssertNil(value.poll(now: 8_000, enabled: true)); XCTAssertFalse(value.retrying)
        XCTAssertEqual(value.poll(now: 16_000, enabled: true), .restartCapture)
    }
    func testConversationInputLateOldCaptureCannotProveRecovery() {
        var value = ConversationInputWatchdog(now: 0)
        let old = value.captureID
        XCTAssertEqual(value.poll(now: 8_000, enabled: true), .restartCapture)
        XCTAssertFalse(value.sentFrame(captureID: old))
        XCTAssertEqual(value.poll(now: 16_000, enabled: true), .microphoneMissing)
    }
    func testConversationInputRecoveredCaptureResetsRetryAllowance() {
        var value = ConversationInputWatchdog(now: 0)
        XCTAssertEqual(value.poll(now: 8_000, enabled: true), .restartCapture)
        XCTAssertTrue(value.sentFrame(captureID: value.captureID))
        XCTAssertNil(value.poll(now: 16_000, enabled: true)); XCTAssertFalse(value.retrying)
        XCTAssertEqual(value.poll(now: 24_000, enabled: true), .restartCapture)
        XCTAssertEqual(value.poll(now: 32_000, enabled: true), .microphoneMissing)
    }
    func testConversationInputIntentionalMuteDiscardsOldEvidenceAndRestartsWholeWindow() {
        var value = ConversationInputWatchdog(now: 0)
        XCTAssertTrue(value.sentFrame(captureID: value.captureID))
        XCTAssertNil(value.poll(now: 7_999, enabled: false))
        XCTAssertNil(value.poll(now: 40_000, enabled: false))
        XCTAssertNil(value.poll(now: 47_999, enabled: true))
        XCTAssertEqual(value.poll(now: 48_000, enabled: true), .restartCapture)
        XCTAssertNil(value.poll(now: 49_000, enabled: false))
        XCTAssertEqual(value.poll(now: 57_000, enabled: true), .restartCapture)
    }
    func testConversationInputDelayedTimerDoesNotConsumeBothAttemptsInOneTick() {
        var value = ConversationInputWatchdog(now: 0)
        XCTAssertEqual(value.poll(now: 100_000, enabled: true), .restartCapture)
        XCTAssertNil(value.poll(now: 100_000, enabled: true))
        XCTAssertNil(value.poll(now: 107_999, enabled: true))
        XCTAssertEqual(value.poll(now: 108_000, enabled: true), .microphoneMissing)
    }
    func testConversationInputCloseIgnoresAllLateFramesAndTimers() {
        var value = ConversationInputWatchdog(now: 0)
        let capture = value.captureID; value.close()
        XCTAssertFalse(value.sentFrame(captureID: capture))
        XCTAssertNil(value.poll(now: 20_000, enabled: true)); XCTAssertNil(value.poll(now: 30_000, enabled: false))
        XCTAssertTrue(value.closed)
    }
    func testConversationInputResetForNewTransportKeepsCaptureButDiscardsProof() {
        var old = ConversationInputWatchdog(now: 0)
        XCTAssertTrue(old.sentFrame(captureID: old.captureID))
        var next = ConversationInputWatchdog(now: 10_000, captureID: old.captureID)
        XCTAssertEqual(next.captureID, old.captureID)
        XCTAssertEqual(next.poll(now: 18_000, enabled: true), .restartCapture)
        // The socket adapter additionally rejects callbacks from old transport IDs.
    }
    func testConversationInputQueuePreservesReceiptMetadataAcrossControlAndRejectedAppend() throws {
        var queue = VoiceSendQueue(limit: 8)
        let first = UUID(), next = UUID()
        try queue.append("cfg")
        try queue.append("pcm", captureID: first)
        XCTAssertThrowsError(try queue.append("too big", captureID: next))
        XCTAssertNil(queue.firstCaptureID); XCTAssertEqual(queue.first, "cfg")
        queue.removeFirst(); XCTAssertEqual(queue.firstCaptureID, first); XCTAssertEqual(queue.first, "pcm")
        try queue.append("new", captureID: next)
        queue.removeFirst(); XCTAssertEqual(queue.firstCaptureID, next)
        queue.removeFirst(); XCTAssertNil(queue.firstCaptureID); XCTAssertNil(queue.first); XCTAssertEqual(queue.byteCount, 0)
    }
    func testConversationInputLivenessSuspendsWatchDuringAnswerAndConnectionRecovery() {
        var value = ConversationLiveness()
        XCTAssertTrue(value.expectsMicrophoneFrames)
        value.observe(.speechStarted, now: 0); XCTAssertTrue(value.expectsMicrophoneFrames)
        value.observe(.speechStopped, now: 1); XCTAssertFalse(value.expectsMicrophoneFrames)
        value.observe(.responseStarted("r"), now: 2); XCTAssertFalse(value.expectsMicrophoneFrames)
        value.observe(.responseEnded("r"), now: 3); XCTAssertTrue(value.expectsMicrophoneFrames)
        XCTAssertTrue(value.beginIdleRecovery(now: 1_000, quiet: true, playing: false, cueBusy: false, ownsResources: true))
        XCTAssertFalse(value.expectsMicrophoneFrames)
        value.recovered(); XCTAssertTrue(value.expectsMicrophoneFrames)
        value.close(); XCTAssertFalse(value.expectsMicrophoneFrames)
    }
}
