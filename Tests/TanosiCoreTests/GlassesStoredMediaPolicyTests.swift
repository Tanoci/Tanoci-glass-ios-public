import XCTest
@testable import TanosiCore

final class GlassesStoredMediaPolicyTests: XCTestCase {
    func testStoredMediaConfirmationAndConfigurationHaveAndroidDeviceDeadline() {
        for tool in ["control_glasses", "read_today_schedule", "create_calendar_event", "find_contacts", "save_note", "read_recent_notes", "open_app_screen"] {
            var value = ConversationLiveness()
            value.observe(.toolCalls(responseID: "r", calls: [.init(responseID: "r", callID: "c", name: tool, arguments: "{}")]), now: 0)
            XCTAssertNil(value.poll(now: 35_000)); XCTAssertNil(value.poll(now: 64_999))
            XCTAssertEqual(value.poll(now: 65_000), .responseIdle)
        }
    }
    func testStoredMediaToolDeadlineReturnsToResponseBudgetAfterSDKResult() {
        var value = ConversationLiveness()
        value.observe(.toolCalls(responseID: "r", calls: [.init(responseID: "r", callID: "c", name: "control_glasses", arguments: "{}")]), now: 0)
        value.observe(.responseStarted("answer"), now: 40_000)
        XCTAssertNil(value.poll(now: 74_999)); XCTAssertEqual(value.poll(now: 75_000), .responseIdle)
    }
    func testStoredPhotoRequiresFreshIdleStatusThenOnlyRequests() {
        var p = GlassesStoredMediaPolicy(action: .photo)
        XCTAssertEqual(p.begin(), [.command(.readStatus)])
        XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: 0.1, now: 0.2), [.command(.photo), .result(.requested)])
        XCTAssertEqual(p.phase, .photoSettling)
    }
    func testStoredPhotoCannotReleaseBeforeTwoSecondReservation() {
        var p = GlassesStoredMediaPolicy(action: .photo); _ = p.begin()
        _ = p.status(recording: false, otherBusy: false, observedAt: 0, now: 0)
        XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: 1.99, now: 2.5), [])
        XCTAssertEqual(p.phase, .photoSettling)
        XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: 2, now: 2.5), [.released(reconnectRequired: false)])
    }
    func testStoredPhotoBusyStatusRetainsCameraAfterSettle() {
        var p = GlassesStoredMediaPolicy(action: .photo); _ = p.begin()
        _ = p.status(recording: false, otherBusy: false, observedAt: 0, now: 0)
        XCTAssertEqual(p.status(recording: false, otherBusy: true, observedAt: 3, now: 3), [])
        XCTAssertEqual(p.status(recording: true, otherBusy: false, observedAt: 4, now: 4), [])
        XCTAssertEqual(p.phase, .photoSettling)
    }
    func testStoredPhotoTimeoutCannotClaimSavedFileOrSendAnotherCapture() {
        var p = GlassesStoredMediaPolicy(action: .photo); _ = p.begin()
        _ = p.status(recording: false, otherBusy: false, observedAt: 0, now: 0)
        XCTAssertEqual(p.tick(now: 10), [.released(reconnectRequired: true)])
        XCTAssertEqual(p.tick(now: 11), []); XCTAssertEqual(p.begin(), [])
    }
    func testStoredPhotoOrStartRejectsExistingHardwareOwner() {
        for action in [GlassesControlAction.photo, .startRecording] {
            for recording in [false, true] {
                var p = GlassesStoredMediaPolicy(action: action); _ = p.begin()
                XCTAssertEqual(p.status(recording: recording, otherBusy: !recording, observedAt: 0, now: 0), [.result(.busy), .released(reconnectRequired: false)])
            }
        }
    }
    func testStoredStartMustReadBackSavedConfigurationBeforeRecording() {
        let settings = GlassesVideoSettings(seconds: 180, fps: 24)
        var p = GlassesStoredMediaPolicy(action: .startRecording, settings: settings); _ = p.begin()
        XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: 0.1, now: 0.1), [.command(.configure(settings))])
        XCTAssertEqual(p.phase, .configuring)
        XCTAssertEqual(p.configuration(settings, observedAt: 0.2, now: 0.2), [.command(.start(settings)), .result(.requested)])
        XCTAssertEqual(p.phase, .starting)
    }
    func testStoredStartNeverFallsBackFromMismatchedSavedSettings() {
        var p = GlassesStoredMediaPolicy(action: .startRecording, settings: .init(seconds: 60, fps: 24)); _ = p.begin()
        _ = p.status(recording: false, otherBusy: false, observedAt: 0, now: 0)
        XCTAssertEqual(p.configuration(.init(seconds: 600, fps: 30), observedAt: 1, now: 1), [.result(.settingsUnavailable), .released(reconnectRequired: false)])
        XCTAssertEqual(p.phase, .closed)
    }
    func testStoredStartRejectsInvalidSettingsBeforeAnySDKCommand() {
        for settings in [GlassesVideoSettings(seconds: 0, fps: 30), .init(seconds: 30, fps: 5), .init(seconds: Int.max, fps: 30)] {
            var p = GlassesStoredMediaPolicy(action: .startRecording, settings: settings)
            XCTAssertEqual(p.begin(), [.result(.settingsUnavailable), .released(reconnectRequired: false)])
        }
    }
    func testStoredConfigurationTimeoutBlocksUncorrelatedCallbackReuse() {
        var p = GlassesStoredMediaPolicy(action: .startRecording); _ = p.begin()
        _ = p.status(recording: false, otherBusy: false, observedAt: 0, now: 0)
        XCTAssertEqual(p.configuration(.init(), observedAt: 7, now: 8), [.result(.settingsUnavailable), .released(reconnectRequired: true)])
        XCTAssertEqual(p.configuration(.init(), observedAt: 9, now: 9), [])
    }
    func testStoredOtherActivityDuringConfigBlocksRecording() {
        var p = GlassesStoredMediaPolicy(action: .startRecording); _ = p.begin()
        _ = p.status(recording: false, otherBusy: false, observedAt: 0, now: 0)
        XCTAssertEqual(p.status(recording: true, otherBusy: false, observedAt: 1, now: 1), [.result(.busy), .released(reconnectRequired: true)])
        XCTAssertEqual(p.configuration(.init(), observedAt: 2, now: 2), [])
    }
    func testStoredIdleAfterStartDoesNotPrematurelyReleaseReservation() {
        var p = starting()
        XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: 1, now: 1), [])
        XCTAssertEqual(p.phase, .starting)
        XCTAssertEqual(p.tick(now: 12), [.released(reconnectRequired: true)])
    }
    func testStoredRecordingRiseThenFallRetiresWithoutCompletionReceipt() {
        var p = starting()
        XCTAssertEqual(p.status(recording: true, otherBusy: false, observedAt: 1, now: 1), [])
        XCTAssertEqual(p.phase, .recording)
        XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: 2, now: 2), [.released(reconnectRequired: false)])
    }
    func testStoredRecordingRequiresContinuingFreshObservations() {
        var p = starting(); _ = p.status(recording: true, otherBusy: false, observedAt: 1, now: 1)
        _ = p.status(recording: true, otherBusy: false, observedAt: 7, now: 7)
        XCTAssertEqual(p.tick(now: 14), [.command(.readStatus)])
        XCTAssertEqual(p.tick(now: 15), [.released(reconnectRequired: true)])
    }
    func testStoredOlderIdleCannotReleaseAfterNewerRecordingObservation() {
        var p = starting()
        _ = p.status(recording: true, otherBusy: false, observedAt: 1, now: 1)
        _ = p.status(recording: true, otherBusy: false, observedAt: 7, now: 7)
        XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: 2, now: 8), [])
        XCTAssertEqual(p.phase, .recording)
        XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: 9, now: 9), [.released(reconnectRequired: false)])
    }
    func testStoredMaximumDurationCannotExtendForeverByRepeatedStatus() {
        var p = starting(seconds: 60)
        for time in stride(from: 1.0, through: 73.0, by: 2) { _ = p.status(recording: true, otherBusy: false, observedAt: time, now: time) }
        XCTAssertEqual(p.tick(now: 75), [.released(reconnectRequired: true)])
    }
    func testStoredStopIsAllowedWithoutKnownRecordingStatus() {
        var p = GlassesStoredMediaPolicy(action: .stopRecording, settings: .init(seconds: 0, fps: 0))
        XCTAssertEqual(p.begin(), [.command(.stop), .result(.requested), .command(.readStatus)])
        XCTAssertEqual(p.status(recording: true, otherBusy: false, observedAt: 1, now: 1), [])
        XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: 2, now: 2), [.released(reconnectRequired: false)])
    }
    func testStoredStopTimeoutDoesNotRepeatStopOrClaimSuccess() {
        var p = GlassesStoredMediaPolicy(action: .stopRecording); _ = p.begin()
        XCTAssertEqual(p.tick(now: 8), [.released(reconnectRequired: true)])
        XCTAssertEqual(p.tick(now: 9), []); XCTAssertEqual(p.begin(), [])
    }
    func testStoredInvalidStaleAndFutureSamplesCannotIssueCameraCommands() {
        var p = GlassesStoredMediaPolicy(action: .photo); _ = p.begin()
        for (observed, now) in [(-1.0, 0.0), (1, 0), (.nan, 1), (1, .infinity)] {
            XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: observed, now: now), [])
        }
        XCTAssertEqual(p.phase, .checking)
    }
    func testStoredPhaseBoundaryRejectsOlderConfigurationSample() {
        var p = GlassesStoredMediaPolicy(action: .startRecording); _ = p.begin()
        _ = p.status(recording: false, otherBusy: false, observedAt: 1, now: 1)
        XCTAssertEqual(p.configuration(.init(), observedAt: 0.5, now: 1.5), [])
        XCTAssertEqual(p.phase, .configuring)
    }
    func testStoredDelayedIdleAtDeadlineCannotDefeatTimeout() {
        var p = GlassesStoredMediaPolicy(action: .photo); _ = p.begin()
        _ = p.status(recording: false, otherBusy: false, observedAt: 0, now: 0)
        XCTAssertEqual(p.status(recording: false, otherBusy: false, observedAt: 9, now: 10), [.released(reconnectRequired: true)])
    }
    func testStoredCancelBeforeAndDuringConfigurationHasDifferentReuseRules() {
        var checking = GlassesStoredMediaPolicy(action: .photo); _ = checking.begin()
        XCTAssertEqual(checking.cancel(), [.result(.unavailable), .released(reconnectRequired: false)])
        var configuring = GlassesStoredMediaPolicy(action: .startRecording); _ = configuring.begin()
        _ = configuring.status(recording: false, otherBusy: false, observedAt: 0, now: 0)
        XCTAssertEqual(configuring.cancel(), [.result(.unavailable), .released(reconnectRequired: true)])
        XCTAssertEqual(configuring.configuration(.init(), observedAt: 1, now: 1), [])
    }
    func testStoredDisconnectAfterDispatchOnlyReleasesAndNeverIssuesStop() {
        var p = starting()
        XCTAssertEqual(p.disconnected(), [.released(reconnectRequired: true)])
        XCTAssertEqual(p.disconnected(), [])
    }
    func testStoredPollingNeverCatchesUpWithBurstOfCommands() {
        var p = GlassesStoredMediaPolicy(action: .photo); _ = p.begin()
        XCTAssertEqual(p.tick(now: 4), [.command(.readStatus)])
        XCTAssertEqual(p.tick(now: 4), [])
        XCTAssertEqual(p.tick(now: 4.99), [])
        XCTAssertEqual(p.tick(now: 5), [.command(.readStatus)])
    }
    private func starting(seconds: Int = 600) -> GlassesStoredMediaPolicy {
        let settings = GlassesVideoSettings(seconds: seconds, fps: 30)
        var p = GlassesStoredMediaPolicy(action: .startRecording, settings: settings); _ = p.begin()
        _ = p.status(recording: false, otherBusy: false, observedAt: 0, now: 0)
        _ = p.configuration(settings, observedAt: 0, now: 0)
        return p
    }
}
