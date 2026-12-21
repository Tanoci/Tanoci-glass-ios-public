import XCTest
@testable import TanosiCore

@MainActor final class TranslationStartupNoticesTests: XCTestCase {
    @MainActor private final class Barrier {
        var open = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async { if !open { await withCheckedContinuation { waiters.append($0) } } }
        func release() { open = true; let pending = waiters; waiters = []; pending.forEach { $0.resume() } }
    }
    private final class Speaker: TranslationPhysicalSpeaker {
        var playedPCMBytes = 0
        var onPlayback: (@MainActor (Bool) -> Void)?
        var frames: [Data] = []
        var begins = 0
        var stopped = false
        var released = false
        var finishing = false
        var releasing = false
        var render = true
        var reject = false
        var beginGate: Barrier?
        var finishGate: Barrier?
        var releaseGate: Barrier?
        func begin(responseID: String) async throws {
            begins += 1; await beginGate?.wait(); if stopped { throw TranslationOutputFailure.closed }
        }
        func append(responseID: String, pcm: Data) -> Bool {
            guard !stopped, !reject else { return false }; frames.append(pcm)
            if render { playedPCMBytes += pcm.count }; return true
        }
        func finish(responseID: String) async throws {
            finishing = true; await finishGate?.wait(); if stopped { throw TranslationOutputFailure.closed }
        }
        func mute(_ value: Bool) {}
        func stop() { stopped = true; beginGate?.release(); finishGate?.release() }
        func release() async { releasing = true; await releaseGate?.wait(); released = true }
    }
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<1_000 { if condition() { return }; try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("Expected notice transition")
    }
    func testNoticeUsesExactPCMInBoundedChunksAndWaitsForPhysicalRelease() async {
        let speaker = Speaker(); let gate = Barrier(); speaker.releaseGate = gate
        let pcm = Data(repeating: 3, count: 19_202)
        let notices = TranslationStartupNotices(load: { _ in pcm }, makeSpeaker: { speaker }, tailNanoseconds: 0)
        var finished = false
        let play = Task { let result = await notices.play(.ready); finished = true; return result }
        await eventually { speaker.releasing }; XCTAssertFalse(finished)
        XCTAssertEqual(speaker.frames.map(\.count), [9_600, 9_600, 2]); XCTAssertEqual(speaker.frames.reduce(Data(), +), pcm)
        gate.release(); let result = await play.value; XCTAssertTrue(result); XCTAssertTrue(speaker.released)
    }
    func testNoticeMutedKindIsConsumedWithoutReadingOrCreatingSpeaker() async {
        var loads = 0; let speaker = Speaker()
        let notices = TranslationStartupNotices(load: { _ in loads += 1; return Data([0, 0]) }, makeSpeaker: { speaker }, tailNanoseconds: 0)
        notices.setAudible(false); let muted = await notices.play(.preparing); XCTAssertFalse(muted); XCTAssertEqual(loads, 0)
        notices.setAudible(true); let repeated = await notices.play(.preparing); XCTAssertFalse(repeated); XCTAssertEqual(loads, 0)
        let ready = await notices.play(.ready); XCTAssertTrue(ready); XCTAssertEqual(loads, 1)
    }
    func testNoticeMuteDuringPlaybackStopsImmediatelyButStillAwaitsRelease() async {
        let speaker = Speaker(); speaker.finishGate = Barrier(); let release = Barrier(); speaker.releaseGate = release
        let notices = TranslationStartupNotices(load: { _ in Data([0, 0]) }, makeSpeaker: { speaker }, tailNanoseconds: 0)
        let play = Task { await notices.play(.ready) }; await eventually { speaker.finishing }
        notices.setAudible(false); XCTAssertTrue(speaker.stopped)
        await eventually { speaker.releasing }; XCTAssertFalse(speaker.released)
        release.release(); let result = await play.value; XCTAssertFalse(result)
    }
    func testNoticeCancelDuringBeginPreventsAppendAndFutureNotice() async {
        let speaker = Speaker(); speaker.beginGate = Barrier()
        let notices = TranslationStartupNotices(load: { _ in Data([0, 0]) }, makeSpeaker: { speaker }, tailNanoseconds: 0)
        let play = Task { await notices.play(.preparing) }; await eventually { speaker.begins == 1 }
        notices.cancel(); await notices.release(); let result = await play.value
        XCTAssertFalse(result); XCTAssertTrue(speaker.frames.isEmpty); XCTAssertTrue(speaker.released)
        let ready = await notices.play(.ready); XCTAssertFalse(ready); XCTAssertEqual(speaker.begins, 1)
    }
    func testNoticeTimeoutStopsBlockedFinishAndReleases() async {
        let speaker = Speaker(); speaker.finishGate = Barrier()
        let notices = TranslationStartupNotices(load: { _ in Data([0, 0]) }, makeSpeaker: { speaker }, timeoutNanoseconds: 5_000_000, tailNanoseconds: 0)
        let result = await notices.play(.ready); XCTAssertFalse(result); XCTAssertTrue(speaker.stopped); XCTAssertTrue(speaker.released)
    }
    func testNoticeInvalidAssetsNeverReachSpeaker() async {
        for data in [Data(), Data([0]), Data(repeating: 0, count: 336_002)] {
            var created = false
            let notices = TranslationStartupNotices(load: { _ in data }, makeSpeaker: { created = true; return Speaker() }, tailNanoseconds: 0)
            let result = await notices.play(.ready); XCTAssertFalse(result); XCTAssertFalse(created)
        }
    }
    func testNoticeSecondKindCannotOverlapFirstRelease() async {
        let first = Speaker(); let second = Speaker(); let gate = Barrier(); first.releaseGate = gate
        var made = 0
        let notices = TranslationStartupNotices(load: { _ in Data([0, 0]) }, makeSpeaker: { made += 1; return made == 1 ? first : second }, tailNanoseconds: 0)
        let preparing = Task { await notices.play(.preparing) }; await eventually { first.releasing }
        let ready = Task { await notices.play(.ready) }; await Task.yield(); XCTAssertEqual(made, 1)
        gate.release(); let a = await preparing.value; let b = await ready.value
        XCTAssertTrue(a); XCTAssertTrue(b); XCTAssertTrue(first.released); XCTAssertTrue(second.released)
    }
    func testNoticeQueuedBytesAloneDoNotCountAsCompletedPlayback() async {
        let speaker = Speaker(); speaker.render = false
        let notices = TranslationStartupNotices(load: { _ in Data([0, 0]) }, makeSpeaker: { speaker }, tailNanoseconds: 0)
        let result = await notices.play(.ready); XCTAssertFalse(result); XCTAssertFalse(speaker.frames.isEmpty)
    }
    func testNoticeRejectedAppendDoesNotRetryOrSwitchSpeaker() async {
        let speaker = Speaker(); speaker.reject = true; var created = 0
        let notices = TranslationStartupNotices(load: { _ in Data([0, 0]) }, makeSpeaker: { created += 1; return speaker }, tailNanoseconds: 0)
        let result = await notices.play(.ready); XCTAssertFalse(result); XCTAssertEqual(created, 1); XCTAssertTrue(speaker.released)
        let again = await notices.play(.ready); XCTAssertFalse(again); XCTAssertEqual(created, 1)
    }
    func testNoticeCancelledCallerStillWaitsForRelease() async {
        let speaker = Speaker(); speaker.finishGate = Barrier(); let gate = Barrier(); speaker.releaseGate = gate
        let notices = TranslationStartupNotices(load: { _ in Data([0, 0]) }, makeSpeaker: { speaker }, tailNanoseconds: 0)
        var returned = false
        let play = Task { let result = await notices.play(.ready); returned = true; return result }
        await eventually { speaker.finishing }; play.cancel(); await eventually { speaker.releasing }
        XCTAssertFalse(returned); gate.release(); let result = await play.value; XCTAssertFalse(result); XCTAssertTrue(speaker.released)
    }
    func testGlassesNoticesPrecedePartnerNoticesWithOneOutputSwitch() async {
        let preparingSpeaker = Speaker(); let readySpeaker = Speaker()
        let guideSpeaker = Speaker(); let startSpeaker = Speaker(); var routes: [String] = []
        var loads: [TranslationStartupNotice: Int] = [:]
        let notices = TranslationStartupNotices(load: { notice in
            loads[notice, default: 0] += 1
            return notice == .partnerGuide ? Data(repeating: 0, count: 336_002) : Data([0, 0])
        },
            makeSpeaker: { routes.append("glasses"); return routes.count == 1 ? preparingSpeaker : readySpeaker },
            makePhoneSpeaker: { routes.append("phone"); return routes.count == 3 ? guideSpeaker : startSpeaker }, tailNanoseconds: 0)
        notices.prepare([.preparing, .ready, .partnerGuide, .partnerStart])
        await eventually { loads.count == 4 }
        let preparing = await notices.play(.preparing)
        let ready = await notices.play(.ready)
        let guide = await notices.play(.partnerGuide)
        let duplicate = await notices.play(.partnerGuide)
        let start = await notices.play(.partnerStart)
        XCTAssertTrue(preparing); XCTAssertTrue(ready); XCTAssertTrue(guide); XCTAssertFalse(duplicate); XCTAssertTrue(start)
        XCTAssertEqual(routes, ["glasses", "glasses", "phone", "phone"])
        XCTAssertEqual(loads, [.preparing: 1, .ready: 1, .partnerGuide: 1, .partnerStart: 1])
        XCTAssertTrue(guideSpeaker.released); XCTAssertTrue(startSpeaker.released)
    }
    func testPrepareSkipsConsumedNoticesAndFailedPrefetchLoadsAgain() async {
        let consumption = TranslationNoticeConsumption()
        var loads: [TranslationStartupNotice: Int] = [:]
        let first = TranslationStartupNotices(load: { notice in loads[notice, default: 0] += 1; return Data([0, 0]) },
            makeSpeaker: { Speaker() }, consumption: consumption, tailNanoseconds: 0)
        let preparing = await first.play(.preparing); XCTAssertTrue(preparing)
        first.cancel()
        loads = [:]
        let second = TranslationStartupNotices(load: { notice in
            loads[notice, default: 0] += 1
            if notice == .ready, loads[notice] == 1 { throw VoiceFailure.network }
            return Data([0, 0])
        }, makeSpeaker: { Speaker() }, consumption: consumption, tailNanoseconds: 0)
        second.prepare([.preparing, .ready])
        await eventually { loads[.ready] == 1 }
        XCTAssertNil(loads[.preparing])
        let ready = await second.play(.ready)
        XCTAssertTrue(ready); XCTAssertEqual(loads[.ready], 2)
    }
    func testMutingCancelsPreparedNoticeWithoutWaitingForTheLoad() async {
        let speaker = Speaker(); let gate = Barrier(); var entered = false; var cancelled = false
        let notices = TranslationStartupNotices(load: { _ in
            entered = true; await gate.wait()
            if Task.isCancelled { cancelled = true; throw CancellationError() }; return Data([0, 0])
        }, makeSpeaker: { speaker }, tailNanoseconds: 0)
        notices.prepare([.ready])
        await eventually { entered }
        let play = Task { await notices.play(.ready) }
        try? await Task.sleep(nanoseconds: 10_000_000)
        notices.setAudible(false)
        // Returns while the load is still blocked on the gate.
        let result = await play.value
        XCTAssertFalse(result); XCTAssertEqual(speaker.begins, 0)
        gate.release(); await eventually { cancelled }
    }
    func testMutingCancelsInPlaceRetryWithoutWaitingForTheLoad() async {
        let speaker = Speaker(); let gate = Barrier(); var loads = 0; var retrying = false; var cancelled = false
        let notices = TranslationStartupNotices(load: { _ in
            loads += 1
            if loads == 1 { throw VoiceFailure.network }
            retrying = true; await gate.wait()
            if Task.isCancelled { cancelled = true; throw CancellationError() }; return Data([0, 0])
        }, makeSpeaker: { speaker }, tailNanoseconds: 0)
        notices.prepare([.ready])
        await eventually { loads == 1 }
        let play = Task { await notices.play(.ready) }
        await eventually { retrying }
        notices.setAudible(false)
        let result = await play.value
        XCTAssertFalse(result); XCTAssertEqual(speaker.begins, 0); XCTAssertEqual(loads, 2)
        gate.release(); await eventually { cancelled }
    }
    func testPartnerGuideOwesFullTailOnlyWhenPartnerStartDoesNotPlay() async {
        func run(startFails: Bool) async -> Duration {
            let notices = TranslationStartupNotices(load: { notice in
                if startFails, notice == .partnerStart { throw VoiceFailure.network }
                return Data([0, 0])
            }, makeSpeaker: { Speaker() }, makePhoneSpeaker: { Speaker() }, tailNanoseconds: 250_000_000)
            let guide = await notices.play(.partnerGuide); XCTAssertTrue(guide)
            let start = await notices.play(.partnerStart); XCTAssertEqual(start, !startFails)
            let clock = ContinuousClock(); let began = clock.now
            await notices.settleTail()
            return clock.now - began
        }
        // Guide's 120 ms gap plus the owed 130 ms keeps the 250 ms boundary.
        let owed = await run(startFails: true); XCTAssertGreaterThanOrEqual(owed, .milliseconds(120))
        let none = await run(startFails: false); XCTAssertLessThan(none, .milliseconds(100))
    }
}
