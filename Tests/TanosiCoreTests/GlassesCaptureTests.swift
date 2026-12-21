import XCTest
@testable import TanosiCore

final class GlassesCapturePolicyTests: XCTestCase {
    private let pcm = Data([1, 0, 2, 0])
    private func starting() -> GlassesCapturePolicy {
        var p = GlassesCapturePolicy(); _ = p.begin(now: 0); _ = p.receive(.state(5), now: 10)
        XCTAssertEqual(p.advance(now: 310), [.command(.start)]); return p
    }
    private func active() -> GlassesCapturePolicy {
        var p = starting(); XCTAssertEqual(p.receive(.state(3), now: 320), [.ready])
        XCTAssertEqual(p.receive(.pcm(index: 9, data: pcm), now: 330), [.audio(pcm)]); return p
    }
    func testCaptureBaselineStopWithoutReceiptRecoversAfterQuiet() {
        var p = GlassesCapturePolicy(); XCTAssertEqual(p.begin(now: 0), [.command(.stop)])
        XCTAssertEqual(p.receive(.state(3), now: 1), [])
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 2), [])
        XCTAssertEqual(p.advance(now: 1_001), [])
        XCTAssertEqual(p.advance(now: 1_002), [.command(.start)])
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 1_003), [.ready, .audio(pcm)])
    }
    func testCaptureBaselineStopStillFailsWhenAudioNeverQuiets() {
        var p = GlassesCapturePolicy(); XCTAssertEqual(p.begin(now: 0), [.command(.stop)])
        for now in stride(from: Int64(500), through: 4_500, by: 500) {
            XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: now), [])
            XCTAssertEqual(p.advance(now: now), [])
        }
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 4_999), [])
        XCTAssertEqual(p.advance(now: 5_000), [.failed(.timeout), .closed(stopObserved: false)])
    }
    func testCaptureQuietBoundaryPCMRestartsObservationInsteadOfStarting() {
        var p = GlassesCapturePolicy(); _ = p.begin(now: 0); _ = p.receive(.state(5), now: 1)
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 301), [])
        XCTAssertEqual(p.advance(now: 301), []); XCTAssertEqual(p.advance(now: 600), [])
        XCTAssertEqual(p.advance(now: 601), [.command(.start)])
    }
    func testCaptureFirstTranslationPCMCanProveStartWhenResponseIsOmitted() {
        var p = starting()
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 311), [.ready, .audio(pcm)])
        XCTAssertEqual(p.phase, .active)
        XCTAssertEqual(p.receive(.state(3), now: 312), [])
        XCTAssertEqual(p.receive(.pcm(index: 1, data: pcm), now: 313), [.audio(pcm)])
    }
    func testCaptureStartResponseThenPCMStillStartsNormally() {
        var p = starting()
        XCTAssertEqual(p.receive(.state(3), now: 311), [.ready])
        XCTAssertEqual(p.phase, .active)
        XCTAssertEqual(p.receive(.pcm(index: 7, data: pcm), now: 312), [.audio(pcm)])
        XCTAssertEqual(p.receive(.pcm(index: 8, data: pcm), now: 313), [.audio(pcm)])
    }
    func testCaptureStartResponseWithoutPCMEventuallyFails() {
        var p = starting()
        XCTAssertEqual(p.receive(.state(3), now: 311), [.ready])
        XCTAssertEqual(p.advance(now: 10_309), [])
        XCTAssertEqual(p.advance(now: 10_310), [.failed(.timeout), .command(.stop)])
        XCTAssertEqual(p.timeoutStage, .firstAudio)
    }
    func testCaptureCancelledBaselineNeverSendsStart() {
        var p = GlassesCapturePolicy(); _ = p.begin(now: 0)
        XCTAssertEqual(p.stop(now: 1), []); _ = p.receive(.state(5), now: 2)
        XCTAssertEqual(p.advance(now: 302), [.closed(stopObserved: true)])
        XCTAssertEqual(p.receive(.state(3), now: 303), []); XCTAssertEqual(p.begin(now: 304), [])
    }
    func testCaptureCancelledStartSealsPCMAndWaitsForScopedStop() {
        var p = starting(); XCTAssertEqual(p.stop(now: 315), [.command(.stop)])
        XCTAssertEqual(p.receive(.state(3), now: 316), [])
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 317), [])
        _ = p.receive(.state(5), now: 320)
        XCTAssertEqual(p.advance(now: 620), [.closed(stopObserved: true)])
    }
    func testCaptureActiveStopDrainsObservationButNeverForwardsTailPCM() {
        var p = active(); XCTAssertEqual(p.stop(now: 340), [.command(.stop)])
        XCTAssertEqual(p.stop(now: 341), []); _ = p.receive(.state(5), now: 350)
        XCTAssertEqual(p.receive(.pcm(index: 10, data: pcm), now: 600), [])
        XCTAssertEqual(p.advance(now: 899), []); XCTAssertEqual(p.advance(now: 900), [.closed(stopObserved: true)])
    }
    func testCaptureUnendingLateAudioCannotExtendAbsoluteStopDeadline() {
        var p = active(); _ = p.stop(now: 400); _ = p.receive(.state(5), now: 401)
        for time in stride(from: Int64(500), to: 5_400, by: 200) { _ = p.receive(.otherAudio, now: time) }
        XCTAssertEqual(p.advance(now: 5_400), [.failed(.timeout), .closed(stopObserved: false)])
    }
    func testCaptureUnknownRestartInvalidatesQuietStopReceipt() {
        var p = active(); _ = p.stop(now: 400); _ = p.receive(.state(5), now: 401)
        XCTAssertEqual(p.receive(.state(3), now: 402), [.failed(.interrupted), .command(.stop), .closed(stopObserved: false)])
    }
    func testCaptureFrameGapContinuesWithoutRestartingSession() {
        var p = active()
        XCTAssertEqual(p.receive(.pcm(index: 9, data: pcm), now: 400), [])
        XCTAssertEqual(p.receive(.pcm(index: 11, data: pcm), now: 401), [.audio(pcm)])
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 402), [.audio(pcm)])
        XCTAssertEqual(p.receive(.pcm(index: 1, data: pcm), now: 403), [.audio(pcm)])
        XCTAssertEqual(p.phase, .active)
    }
    func testCaptureMalformedPCMStopsWithoutReadyOrBytes() {
        for bytes in [Data(), Data([1]), Data(repeating: 0, count: 3_202)] {
            var p = starting(); _ = p.receive(.state(3), now: 320)
            XCTAssertEqual(p.receive(.pcm(index: 0, data: bytes), now: 330), [.failed(.audioUnavailable), .command(.stop)])
        }
    }
    func testCaptureLateStartResponseCannotWinDeadline() {
        var p = starting()
        XCTAssertEqual(p.receive(.state(3), now: 10_310), [.failed(.timeout), .command(.stop)])
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 10_311), [])
    }
    func testCaptureWithoutStartRetryFailsOnFirstMissingStartResponse() {
        var p = GlassesCapturePolicy(requiresBaselineStop: false)
        XCTAssertEqual(p.begin(now: 0), [.command(.start)])
        XCTAssertEqual(p.advance(now: 10_000), [.failed(.timeout), .command(.stop)])
        XCTAssertEqual(p.timeoutStage, .startResponse)
    }
    func testCaptureStartRetryStopsAndStartsAgainAfterStopResponse() {
        var p = GlassesCapturePolicy(requiresBaselineStop: false, startRetryLimit: 2)
        XCTAssertEqual(p.begin(now: 0), [.command(.start)])
        XCTAssertEqual(p.advance(now: 9_999), [])
        XCTAssertEqual(p.advance(now: 10_000), [.command(.stop)])
        XCTAssertEqual(p.phase, .baselineStop); XCTAssertNil(p.failure); XCTAssertNil(p.timeoutStage)
        XCTAssertEqual(p.receive(.state(5), now: 10_100), [])
        XCTAssertEqual(p.advance(now: 10_399), [])
        XCTAssertEqual(p.advance(now: 10_400), [.command(.start)])
        XCTAssertEqual(p.receive(.state(3), now: 10_500), [.ready])
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 10_510), [.audio(pcm)])
        XCTAssertEqual(p.phase, .active); XCTAssertNil(p.failure)
    }
    func testCaptureStartRetryWithoutStopResponseStartsAfterQuiet() {
        var p = GlassesCapturePolicy(requiresBaselineStop: false, startRetryLimit: 1)
        _ = p.begin(now: 0)
        XCTAssertEqual(p.advance(now: 10_000), [.command(.stop)])
        XCTAssertEqual(p.advance(now: 10_999), [])
        XCTAssertEqual(p.advance(now: 11_000), [.command(.start)])
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 11_001), [.ready, .audio(pcm)])
    }
    func testCaptureLateResponseToRetriedStartIsActivityNotReady() {
        var p = GlassesCapturePolicy(requiresBaselineStop: false, startRetryLimit: 1)
        _ = p.begin(now: 0)
        XCTAssertEqual(p.receive(.state(3), now: 10_000), [.command(.stop)])
        XCTAssertEqual(p.receive(.state(3), now: 10_500), [])
        XCTAssertEqual(p.receive(.pcm(index: 0, data: pcm), now: 10_600), [])
        XCTAssertEqual(p.advance(now: 11_599), [])
        XCTAssertEqual(p.advance(now: 11_600), [.command(.start)])
    }
    func testCaptureStartRetriesExhaustedFailWithStartResponseTimeout() {
        var p = GlassesCapturePolicy(requiresBaselineStop: false, startRetryLimit: 1)
        _ = p.begin(now: 0)
        XCTAssertEqual(p.advance(now: 10_000), [.command(.stop)])
        XCTAssertEqual(p.advance(now: 11_000), [.command(.start)])
        XCTAssertEqual(p.advance(now: 20_999), [])
        XCTAssertEqual(p.advance(now: 21_000), [.failed(.timeout), .command(.stop)])
        XCTAssertEqual(p.timeoutStage, .startResponse)
    }
    func testCaptureLateStartReceiptAfterRetryStopStopsAgainAndRetries() {
        var p = GlassesCapturePolicy(requiresBaselineStop: false, startRetryLimit: 1)
        _ = p.begin(now: 0)
        XCTAssertEqual(p.advance(now: 10_000), [.command(.stop)])
        XCTAssertEqual(p.receive(.state(5), now: 10_100), [])
        XCTAssertEqual(p.receive(.state(3), now: 10_200), [.command(.stop)])
        XCTAssertEqual(p.phase, .baselineStop); XCTAssertNil(p.failure)
        XCTAssertEqual(p.receive(.state(5), now: 10_300), [])
        XCTAssertEqual(p.advance(now: 10_600), [.command(.start)])
        // Outside a retry the original rule stands: a restart during a stop's quiet interval fails.
        var q = GlassesCapturePolicy(); _ = q.begin(now: 0); _ = q.receive(.state(5), now: 1)
        XCTAssertEqual(q.receive(.state(3), now: 2), [.failed(.interrupted), .command(.stop), .closed(stopObserved: false)])
    }
    func testCaptureFaultAtTheStartDeadlineIsReportedInsteadOfRetrying() {
        var p = GlassesCapturePolicy(requiresBaselineStop: false, startRetryLimit: 1)
        _ = p.begin(now: 0)
        XCTAssertEqual(p.receive(.fault(.overloaded), now: 10_000),
                       [.failed(.overloaded), .command(.stop), .closed(stopObserved: false)])
    }
    func testCaptureStopDuringStartRetryWaitsForThatStopAndNeverRestarts() {
        var p = GlassesCapturePolicy(requiresBaselineStop: false, startRetryLimit: 2)
        _ = p.begin(now: 0)
        XCTAssertEqual(p.advance(now: 10_000), [.command(.stop)])
        XCTAssertEqual(p.stop(now: 10_050), [])
        XCTAssertEqual(p.receive(.state(5), now: 10_100), [])
        XCTAssertEqual(p.advance(now: 10_400), [.closed(stopObserved: true)])
        XCTAssertEqual(p.receive(.state(3), now: 10_500), [])
        XCTAssertEqual(p.begin(now: 10_600), []); XCTAssertNil(p.failure)
    }
    func testCaptureIgnoresUncorrelatedStopReceiptWhileStartingOrActive() {
        var startingCapture = starting()
        XCTAssertEqual(startingCapture.receive(.state(5), now: 311), [])
        XCTAssertEqual(startingCapture.receive(.pcm(index: 0, data: pcm), now: 312), [.ready, .audio(pcm)])

        var activeCapture = active()
        XCTAssertEqual(activeCapture.receive(.state(5), now: 400), [])
        XCTAssertEqual(activeCapture.receive(.pcm(index: 10, data: pcm), now: 410), [.audio(pcm)])
        XCTAssertEqual(activeCapture.phase, .active)
    }
    func testCaptureIgnoresSilenceAndGeneralAudioWhileTranslationChannelIsActive() {
        var p = active()
        XCTAssertEqual(p.receive(.otherAudio, now: 400), [])
        XCTAssertEqual(p.receive(.pcm(index: 10, data: pcm), now: 410), [.audio(pcm)])
        XCTAssertEqual(p.phase, .active)
        XCTAssertEqual(p.advance(now: 60_410), [])
        XCTAssertEqual(p.phase, .active)
    }
    func testCaptureSilenceDoesNotEndActiveCapture() {
        var p = active()
        XCTAssertEqual(p.advance(now: 60_330), [])
        XCTAssertEqual(p.phase, .active)
    }
    func testCaptureFaultReportedOnceAndLossOfCallbacksCannotConfirmStop() {
        var p = active(); XCTAssertEqual(p.receive(.fault(.network), now: 400), [.failed(.network), .command(.stop), .closed(stopObserved: false)])
        XCTAssertEqual(p.receive(.fault(.overloaded), now: 401), [])
        XCTAssertEqual(p.advance(now: 5_400), []); XCTAssertEqual(p.failure, .network)
        var q = active(); _ = q.stop(now: 400); _ = q.receive(.state(5), now: 401)
        XCTAssertEqual(q.receive(.fault(.overloaded), now: 402), [.failed(.overloaded), .closed(stopObserved: false)])
        XCTAssertEqual(q.advance(now: 800), [])
    }
    func testCommandErrorDuringActiveCaptureIsIgnoredWhileAudioContinues() {
        var p = active()
        XCTAssertEqual(p.receive(.commandError, now: 400), [])
        XCTAssertEqual(p.receive(.pcm(index: 10, data: pcm), now: 1_000), [.audio(pcm)])
        XCTAssertEqual(p.advance(now: 5_000), [])
        XCTAssertEqual(p.phase, .active); XCTAssertNil(p.failure)
    }
    func testCommandErrorDuringActiveCaptureFailsWhenAudioStops() {
        var p = active()
        XCTAssertEqual(p.receive(.commandError, now: 400), [])
        XCTAssertEqual(p.advance(now: 3_399), [])
        XCTAssertEqual(p.advance(now: 3_400), [.failed(.interrupted), .command(.stop)])
        XCTAssertEqual(p.failure, .interrupted)
    }
    func testAudioAfterCommandErrorGraceStillFailsButAudioAtTheDeadlineCounts() {
        var late = active()
        XCTAssertEqual(late.receive(.commandError, now: 400), [])
        XCTAssertEqual(late.receive(.pcm(index: 10, data: pcm), now: 3_401), [.failed(.interrupted), .command(.stop)])
        var onTime = active()
        XCTAssertEqual(onTime.receive(.commandError, now: 400), [])
        XCTAssertEqual(onTime.receive(.pcm(index: 10, data: pcm), now: 3_400), [.audio(pcm)])
        XCTAssertNil(onTime.failure)
    }
    func testCommandErrorWhileStartingKeepsFaultHandling() {
        var p = starting(), q = starting()
        XCTAssertEqual(p.receive(.commandError, now: 400), q.receive(.fault(.interrupted), now: 400))
        XCTAssertEqual(p.failure, .interrupted)
    }
    func testCaptureInboxPreservesControlPCMArrivalOrderWithOneDrain() {
        let q = GlassesCaptureInbox()
        XCTAssertTrue(q.push(.state(3))); XCTAssertFalse(q.push(.pcm(index: 0, data: pcm)))
        XCTAssertFalse(q.push(.state(5)))
        XCTAssertEqual(q.drain(), [.state(3), .pcm(index: 0, data: pcm), .state(5)])
        XCTAssertTrue(q.push(.otherAudio)); XCTAssertEqual(q.drain(), [.otherAudio])
    }
    func testCaptureInboxOverflowKeepsNewestPCMAndRemainsOpen() {
        let q = GlassesCaptureInbox()
        for index in 0..<10 { _ = q.push(.pcm(index: index, data: Data(repeating: 0, count: 3_200))) }
        _ = q.push(.pcm(index: 10, data: pcm))
        let batch = q.drain()
        XCTAssertEqual(batch.count, 10)
        XCTAssertEqual(batch.first, .pcm(index: 1, data: Data(repeating: 0, count: 3_200)))
        XCTAssertEqual(batch.last, .pcm(index: 10, data: pcm))
        XCTAssertTrue(q.push(.state(5))); XCTAssertEqual(q.drain(), [.state(5)])
    }
    func testCaptureInboxControlFloodAndCloseAlsoBoundMemory() {
        let q = GlassesCaptureInbox(); for _ in 0..<65 { _ = q.push(.state(3)) }
        XCTAssertEqual(q.drain(), [.fault(.overloaded)])
        let other = GlassesCaptureInbox(); _ = other.push(.pcm(index: 0, data: pcm)); other.close()
        XCTAssertEqual(other.drain(), []); XCTAssertFalse(other.push(.state(5)))
    }
}

@MainActor final class GlassesTranslationCaptureTests: XCTestCase {
    private final class Port: GlassesCapturePort {
        let id = UUID()
        var callback: (@MainActor (GlassesCaptureEvent) -> Void)?
        var commands: [GlassesCaptureCommand] = []
        var closes: [Bool] = []
        var failSend = false
        func openCapture(receive: @escaping @MainActor (GlassesCaptureEvent) -> Void) throws -> UUID { callback = receive; return id }
        func sendCapture(_ command: GlassesCaptureCommand, owner: UUID) throws {
            XCTAssertEqual(owner, id); commands.append(command)
            if failSend { throw VoiceFailure.interrupted }
        }
        func closeCapture(owner: UUID, stopObserved: Bool) { XCTAssertEqual(owner, id); closes.append(stopObserved) }
    }
    private final class Time { var now: Int64 = 0 }
    private func waitFor(_ predicate: () -> Bool) async {
        for _ in 0..<100 { if predicate() { return }; await Task.yield() }
        XCTFail("Expected asynchronous capture transition")
    }
    func testCaptureAdapterWaitsForBothReceiptsAndClosesOnlyAfterStopObservation() async throws {
        let p = Port(); let time = Time(); let c = GlassesTranslationCapture(port: p, clock: { time.now }, quietMilliseconds: 0)
        var received: [Data] = []; var errors: [VoiceFailure] = []
        let start = Task { try await c.start(onPCM: { received.append($0) }, onFailure: { errors.append($0) }) }
        await waitFor { p.commands == [.stop] }; p.callback?(.state(5)); c.advance()
        XCTAssertEqual(p.commands, [.stop, .start]); p.callback?(.state(3))
        let bytes = Data([1, 0]); p.callback?(.pcm(index: 4, data: bytes)); try await start.value
        XCTAssertEqual(received, [bytes]); XCTAssertTrue(p.closes.isEmpty)
        let stop = Task { await c.stop() }; await waitFor { p.commands.count == 3 }
        p.callback?(.pcm(index: 5, data: bytes)); XCTAssertEqual(received, [bytes])
        p.callback?(.state(5)); c.advance(); await stop.value
        XCTAssertEqual(p.closes, [true]); XCTAssertEqual(c.stopObserved, true); XCTAssertTrue(errors.isEmpty)
        p.callback?(.pcm(index: 6, data: bytes)); XCTAssertEqual(received, [bytes])
    }
    func testCaptureAdapterResendsUnansweredStartWithoutFailingTheOwner() async throws {
        let p = Port(); let time = Time()
        let c = GlassesTranslationCapture(port: p, clock: { time.now }, quietMilliseconds: 0,
                                          requiresBaselineStop: false, startRetryLimit: 1)
        var received: [Data] = []; var errors: [VoiceFailure] = []
        let start = Task { try await c.start(onPCM: { received.append($0) }, onFailure: { errors.append($0) }) }
        await waitFor { p.commands == [.start] }
        time.now = 10_000; c.advance()
        XCTAssertEqual(p.commands, [.start, .stop])
        p.callback?(.state(5)); c.advance()
        XCTAssertEqual(p.commands, [.start, .stop, .start])
        let bytes = Data([1, 0]); p.callback?(.pcm(index: 0, data: bytes)); try await start.value
        XCTAssertEqual(received, [bytes]); XCTAssertTrue(errors.isEmpty); XCTAssertTrue(p.closes.isEmpty)
        XCTAssertNil(c.failure)
    }
    func testCaptureAdapterCancelWhileStartingSendsNoLaterStartAndReleasesWaiters() async {
        let p = Port(); let c = GlassesTranslationCapture(port: p, quietMilliseconds: 0)
        let start = Task { try await c.start(onPCM: { _ in XCTFail() }, onFailure: { _ in }) }
        await waitFor { p.commands == [.stop] }; start.cancel()
        let stop = Task { await c.stop() }; await Task.yield()
        p.callback?(.state(5)); c.advance(); await stop.value
        do { try await start.value; XCTFail() } catch {}
        XCTAssertEqual(p.commands, [.stop]); XCTAssertEqual(p.closes, [true])
    }
    func testCaptureAdapterSendFailureClosesUnconfirmedOnce() async {
        let p = Port(); p.failSend = true; let c = GlassesTranslationCapture(port: p)
        var errors: [VoiceFailure] = []
        do { try await c.start(onPCM: { _ in XCTFail() }, onFailure: { errors.append($0) }); XCTFail() } catch {}
        await c.stop(); await c.stop()
        XCTAssertEqual(errors, [.interrupted]); XCTAssertEqual(p.closes, [false])
    }
    func testCaptureAdapterTimeoutCannotBeRescuedByLateCallbackOrReused() async {
        let p = Port(); let time = Time(); let c = GlassesTranslationCapture(port: p, clock: { time.now })
        let start = Task { try await c.start(onPCM: { _ in XCTFail() }, onFailure: { _ in }) }
        await waitFor { p.commands == [.stop] }; time.now = 5_000; c.advance()
        p.callback?(.state(5)); p.callback?(.state(3)); p.callback?(.pcm(index: 0, data: Data([0, 0])))
        do { try await start.value; XCTFail() } catch { XCTAssertEqual(error as? VoiceFailure, .timeout) }
        do { try await c.start(onPCM: { _ in }, onFailure: { _ in }); XCTFail() } catch { XCTAssertEqual(error as? VoiceFailure, .busy) }
        XCTAssertEqual(p.closes, [false]); XCTAssertEqual(p.commands, [.stop])
    }
}
