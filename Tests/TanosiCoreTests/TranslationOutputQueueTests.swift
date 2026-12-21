import XCTest
@testable import TanosiCore

@MainActor final class TranslationOutputQueueTests: XCTestCase {
    @MainActor private final class Barrier {
        var open = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async { if !open { await withCheckedContinuation { waiters.append($0) } } }
        func release() { open = true; let pending = waiters; waiters = []; pending.forEach { $0.resume() } }
    }
    private final class Speaker: TranslationPhysicalSpeaker {
        var playedPCMBytes = 0
        var onPlayback: (@MainActor (Bool) -> Void)?
        var accepts = true
        var begins = 0
        var finishes = 0
        var stops = 0
        var releases = 0
        var releaseEntered = false
        var muted = false
        var physicallyRendering = false
        var automaticRenderReceipt = true
        var failBegin = false
        var failFinish = false
        var beginBarrier: Barrier?
        var finishBarrier: Barrier?
        var releaseBarrier: Barrier?
        var frames: [(String, Data)] = []
        func begin(responseID: String) async throws {
            begins += 1; await beginBarrier?.wait()
            if failBegin || stops > 0 { throw TranslationOutputFailure.routeOrPlayback }
        }
        func append(responseID: String, pcm: Data) -> Bool {
            guard accepts else { return false }; frames.append((responseID, pcm))
            if automaticRenderReceipt { render(true) }; return true
        }
        func render(_ value: Bool) { physicallyRendering = value; onPlayback?(value) }
        func finish(responseID: String) async throws {
            finishes += 1; await finishBarrier?.wait()
            if failFinish { throw TranslationOutputFailure.routeOrPlayback }
        }
        func mute(_ value: Bool) { muted = value }
        func stop() { stops += 1; render(false); beginBarrier?.release(); finishBarrier?.release() }
        func release() async { releaseEntered = true; await releaseBarrier?.wait(); releases += 1; render(false) }
    }
    @MainActor private final class Rig {
        var queue: TranslationOutputQueue!
        var speakers: [(TranslationOutputRoute, Speaker)] = []
        var failures: [TranslationOutputFailure] = []
        var receipts: [(TranslationOutputRoute, String, Bool)] = []
        var configure: ((TranslationOutputRoute, Speaker) -> Void)?
        init(wait: UInt64 = 15_000_000_000, total: UInt64 = 180_000_000_000) {
            queue = TranslationOutputQueue(factory: { [unowned self] route in
                let speaker = Speaker(); self.configure?(route, speaker); self.speakers.append((route, speaker)); return speaker
            }, onFailure: { [unowned self] in self.failures.append($0) }, onPlayback: { [unowned self] in self.receipts.append(($0, $1, $2)) }, waitNanoseconds: wait, turnNanoseconds: total, tailNanoseconds: 0)
        }
        @discardableResult func append(_ route: TranslationOutputRoute = .phone, _ id: String = "r", _ data: Data = Data([1, 0])) -> Bool { queue.append(route: route, responseID: id, pcm: data) }
        func done(_ route: TranslationOutputRoute = .phone, _ id: String = "r", _ status: TranslationResponseStatus = .completed) { queue.responseDone(route: route, responseID: id, status: status) }
    }
    private func eventually(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1_000 {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Timed out waiting for explicit queue/speaker state", file: file, line: line)
    }
    func testIdleQueueNeverCreatesPhysicalSpeaker() async {
        let h = Rig(); await Task.yield(); XCTAssertTrue(h.speakers.isEmpty); XCTAssertFalse(h.queue.active); await h.queue.close()
    }
    func testOtherDirectionWaitsForPhysicalReleaseBarrierAfterFinish() async throws {
        let h = Rig(); let barrier = Barrier(); h.configure = { route, speaker in if route == .phone { speaker.releaseBarrier = barrier } }
        XCTAssertTrue(h.append()); h.done(); await eventually { h.speakers.first?.1.releaseEntered == true }
        XCTAssertTrue(h.append(.glasses)); h.done(.glasses); await Task.yield()
        XCTAssertEqual(h.speakers.count, 1); XCTAssertTrue(h.queue.active)
        barrier.release(); try await h.queue.drain(); XCTAssertEqual(h.speakers.map(\.0), [.phone, .glasses]); XCTAssertFalse(h.queue.active)
        XCTAssertGreaterThan(h.speakers[0].1.releases, 0); await h.queue.close()
    }
    func testPhoneInterruptsGlassesThenResumesOnlyUnplayedAndNewPCM() async throws {
        let h = Rig(); let release = Barrier()
        h.configure = { route, speaker in
            if route == .glasses && h.speakers.isEmpty { speaker.releaseBarrier = release }
        }
        XCTAssertTrue(h.append(.glasses, "partner", Data([1, 0, 2, 0, 3, 0, 4, 0])))
        await eventually { h.speakers.first?.1.frames.count == 1 }
        h.speakers[0].1.playedPCMBytes = 4
        XCTAssertTrue(h.append(.phone, "wearer", Data([9, 0])))
        XCTAssertTrue(h.append(.glasses, "partner", Data([5, 0])))
        h.done(.phone, "wearer"); h.done(.glasses, "partner")
        await eventually { h.speakers[0].1.releaseEntered }
        XCTAssertEqual(h.speakers.count, 1)
        release.release(); try await h.queue.drain()
        XCTAssertEqual(h.speakers.map(\.0), [.glasses, .phone, .glasses])
        XCTAssertEqual(h.speakers[2].1.frames.map(\.1), [Data([3, 0, 4, 0]), Data([5, 0])])
        XCTAssertTrue(h.failures.isEmpty)
        await h.queue.close()
    }
    func testPhoneInterruptsCompletedButStillPlayingPartnerSpeech() async throws {
        let h = Rig(); let release = Barrier()
        h.configure = { route, speaker in
            if route == .glasses && h.speakers.isEmpty { speaker.finishBarrier = release }
        }
        XCTAssertTrue(h.append(.glasses, "partner", Data([1, 0, 2, 0, 3, 0, 4, 0])))
        h.done(.glasses, "partner")
        await eventually { h.speakers.first?.1.finishes == 1 }
        h.speakers[0].1.playedPCMBytes = 4
        XCTAssertTrue(h.append(.phone, "wearer", Data([9, 0])))
        h.done(.phone, "wearer")
        release.release()
        try await h.queue.drain()
        XCTAssertEqual(h.speakers.map(\.0), [.glasses, .phone, .glasses])
        XCTAssertEqual(h.speakers[2].1.frames.map(\.1), [Data([3, 0, 4, 0])])
        XCTAssertTrue(h.failures.isEmpty)
        await h.queue.close()
    }
func testGlassesInterruptsPhoneThenResumesOnlyUnplayedPCM() async throws {
    let h = Rig(); let release = Barrier()
    h.configure = { route, speaker in
        if route == .phone && h.speakers.isEmpty { speaker.releaseBarrier = release }
    }
    XCTAssertTrue(h.append(.phone, "wearer", Data([1, 0, 2, 0, 3, 0, 4, 0])))
    await eventually { h.speakers.first?.1.frames.count == 1 }
    h.speakers[0].1.playedPCMBytes = 4
    XCTAssertTrue(h.append(.glasses, "partner", Data([9, 0])))
    XCTAssertTrue(h.append(.phone, "wearer", Data([5, 0])))
    h.done(.glasses, "partner"); h.done(.phone, "wearer")
    await eventually { h.speakers[0].1.releaseEntered }
    XCTAssertEqual(h.speakers.count, 1)
    release.release(); try await h.queue.drain()
    XCTAssertEqual(h.speakers.map(\.0), [.phone, .glasses, .phone])
    XCTAssertEqual(h.speakers[2].1.frames.map(\.1), [Data([3, 0, 4, 0]), Data([5, 0])])
    XCTAssertTrue(h.failures.isEmpty)
    await h.queue.close()
}
func testCancelledPartnerResponseKeepsUnplayedAudioAfterWearerSpeech() async throws {
let h = Rig()
XCTAssertTrue(h.append(.glasses, "partner", Data([1, 0, 2, 0, 3, 0])))
await eventually { h.speakers.first?.1.frames.count == 1 }
h.speakers[0].1.playedPCMBytes = 2
h.queue.holdGlasses()
h.done(.glasses, "partner", .cancelled)
XCTAssertTrue(h.append(.phone, "wearer", Data([9, 0])))
h.done(.phone, "wearer")
h.queue.releaseGlasses()
try await h.queue.drain()
XCTAssertEqual(h.speakers.map(\.0), [.glasses, .phone, .glasses])
XCTAssertEqual(h.speakers[2].1.frames.map(\.1), [Data([2, 0, 3, 0])])
await h.queue.close()
}
func testSameResponseIDOnTwoDirectionsKeepsPCMSeparate() async throws {
        let h = Rig(); h.append(.phone, "same", Data([1, 0])); h.append(.glasses, "same", Data([2, 0])); h.done(.phone, "same"); h.done(.glasses, "same")
        try await h.queue.drain(); XCTAssertEqual(h.speakers.map(\.0), [.phone, .glasses])
        XCTAssertEqual(h.speakers[0].1.frames.first?.1, Data([1, 0])); XCTAssertEqual(h.speakers[1].1.frames.first?.1, Data([2, 0])); await h.queue.close()
    }
    func testPCMStreamsBeforeProviderDoneAndLatePCMIsConsumedWithoutReplay() async throws {
        let h = Rig(); h.append(); await eventually { h.speakers.first?.1.frames.count == 1 }
        XCTAssertEqual(h.speakers[0].1.finishes, 0); h.done(); XCTAssertTrue(h.append()); h.done()
        try await h.queue.drain(); XCTAssertEqual(h.speakers[0].1.frames.count, 1); await h.queue.close()
    }
    func testByteBudgetIsSharedAndMalformedOrClosedInputRejected() async {
        let h = Rig(); XCTAssertTrue(h.append(.phone, "r", Data(repeating: 0, count: 1_440_000)))
        // The budget is held by speech that has not started: the oldest waiting speech gives way.
        XCTAssertTrue(h.append(.glasses)); XCTAssertEqual(h.queue.outstandingPCMBytes, 2)
        XCTAssertTrue(h.append(.phone, "r")); XCTAssertEqual(h.queue.outstandingPCMBytes, 2)
        XCTAssertFalse(h.append(.phone, "", Data([1, 0])))
        XCTAssertFalse(h.append(.phone, "odd", Data([1]))); XCTAssertFalse(h.append(.phone, "empty", Data()))
        await h.queue.close(); XCTAssertFalse(h.append()); XCTAssertFalse(h.queue.active)
    }
    func testWaitingSpeechBeyondFifteenSecondsDropsTheOldestSentenceInsteadOfFailing() async throws {
        let h = Rig(); let barrier = Barrier(); h.configure = { route, speaker in if route == .phone { speaker.beginBarrier = barrier } }
        h.append(.phone, "wearer"); await eventually { h.speakers.first?.1.begins == 1 }
        let sentence = Data(repeating: 0, count: 300_000)
        XCTAssertTrue(h.append(.glasses, "a", sentence)); XCTAssertTrue(h.append(.glasses, "b", sentence))
        XCTAssertTrue(h.append(.glasses, "c", sentence))
        XCTAssertEqual(h.queue.outstandingPCMBytes, 2 + 600_000)
        // Later audio of a dropped sentence is consumed without being queued again.
        XCTAssertTrue(h.append(.glasses, "a", Data([1, 0]))); XCTAssertEqual(h.queue.outstandingPCMBytes, 2 + 600_000)
        for id in ["a", "b", "c"] { h.done(.glasses, id) }
        h.done(); barrier.release(); try await h.queue.drain()
        XCTAssertEqual(h.speakers.filter { $0.0 == .glasses }.compactMap { $0.1.frames.first?.0 }, ["b", "c"])
        XCTAssertTrue(h.failures.isEmpty); await h.queue.close()
    }
    func testOneWaitingResponseCannotGrowPastTheRouteLimit() async throws {
        let h = Rig(); let barrier = Barrier(); h.configure = { route, speaker in if route == .phone { speaker.beginBarrier = barrier } }
        h.append(.phone, "wearer"); await eventually { h.speakers.first?.1.begins == 1 }
        let sentence = Data(repeating: 0, count: 300_000)
        XCTAssertTrue(h.append(.glasses, "a", sentence)); XCTAssertTrue(h.append(.glasses, "a", sentence))
        XCTAssertFalse(h.append(.glasses, "a", sentence))
        XCTAssertEqual(h.queue.outstandingPCMBytes, 2 + 600_000)
        h.done(.glasses, "a"); h.done(); barrier.release(); try await h.queue.drain()
        XCTAssertTrue(h.failures.isEmpty); await h.queue.close()
    }
    func testSentenceCutOffByWearerSpeechIsNotDroppedForNewerSpeech() async throws {
        let h = Rig()
        XCTAssertTrue(h.append(.glasses, "a", Data(repeating: 1, count: 700_000)))
        await eventually { h.speakers.first?.1.frames.count == 1 }
        h.speakers[0].1.playedPCMBytes = 100_000
        // The wearer starts talking mid-sentence: the unheard rest waits for them to stop.
        h.queue.holdGlasses(); h.done(.glasses, "a")
        XCTAssertTrue(h.append(.glasses, "b", Data(repeating: 2, count: 300_000))); h.done(.glasses, "b")
        h.queue.releaseGlasses(); try await h.queue.drain()
        let resumed = h.speakers.dropFirst().filter { $0.0 == .glasses }.compactMap { $0.1.frames.first?.0 }
        XCTAssertEqual(resumed, ["a", "b"])
        XCTAssertTrue(h.failures.isEmpty); await h.queue.close()
    }
    func testSmallChunksAreBoundedByBytesRatherThanFortyEightPackets() async throws {
        let h = Rig(); for _ in 0..<200 { XCTAssertTrue(h.append(.phone, "r", Data([1, 0]))) }
        h.done(); try await h.queue.drain(); XCTAssertEqual(h.speakers[0].1.frames.count, 200); await h.queue.close()
    }
    func testRenderedByteReceiptsReleaseCapacityButQueuedBytesDoNot() async {
        let h = Rig(); h.append(.phone, "r", Data(repeating: 0, count: 1_440_000))
        await eventually { h.speakers.first?.1.frames.count == 1 }
        XCTAssertFalse(h.append(.glasses)); h.speakers[0].1.playedPCMBytes = 48_000
        XCTAssertTrue(h.append(.glasses, "g", Data(repeating: 0, count: 48_000))); XCTAssertFalse(h.append(.glasses, "g"))
        XCTAssertEqual(h.queue.outstandingPCMBytes, 1_440_000); await h.queue.close()
    }
    func testCancelledCurrentPlayedBytesCannotDiscountWaitingLaneBacklog() async {
        let h = Rig(); let barrier = Barrier(); h.configure = { route, speaker in if route == .phone { speaker.releaseBarrier = barrier } }
        h.append(.phone, "old", Data(repeating: 0, count: 48_000)); await eventually { h.speakers.first?.1.frames.count == 1 }
        h.speakers[0].1.playedPCMBytes = 48_000
        XCTAssertTrue(h.append(.glasses, "new", Data(repeating: 0, count: 1_440_000))); h.done(.phone, "old", .cancelled)
        XCTAssertFalse(h.append(.glasses, "new")); XCTAssertEqual(h.queue.outstandingPCMBytes, 1_440_000)
        barrier.release(); await h.queue.close()
    }
    func testDisableWearerCancelsOnlyPhoneDirectionAndKeepsPartnerAlive() async throws {
        let h = Rig(); h.append(.phone, "old"); h.queue.cancelLane(.phone); XCTAssertTrue(h.append(.phone, "old"))
        h.append(.glasses, "partner"); h.done(.glasses, "partner"); try await h.queue.drain()
        XCTAssertEqual(h.speakers.map(\.0), [.glasses]); XCTAssertTrue(h.failures.isEmpty); await h.queue.close()
    }
    func testActiveCancellationStopsItsSpeakerBeforeNextDirectionStarts() async throws {
        let h = Rig(); h.append(.phone, "wrong"); await eventually { h.speakers.first?.1.frames.count == 1 }
        h.append(.glasses, "valid"); h.done(.glasses, "valid"); h.done(.phone, "wrong", .cancelled)
        try await h.queue.drain(); XCTAssertGreaterThan(h.speakers[0].1.stops, 0); XCTAssertGreaterThan(h.speakers[0].1.releases, 0)
        XCTAssertEqual(h.speakers.map(\.0), [.phone, .glasses]); XCTAssertTrue(h.failures.isEmpty); await h.queue.close()
    }
    func testRepeatedWaitingCancellationsFreeSlotsWithoutInstantiatingSpeakers() async throws {
        let h = Rig(); let barrier = Barrier(); h.configure = { route, speaker in if route == .phone { speaker.releaseBarrier = barrier } }
        h.append(); h.done(); await eventually { h.speakers.first?.1.releaseEntered == true }
        for n in 0..<16 { XCTAssertTrue(h.append(.glasses, "drop\(n)")); h.done(.glasses, "drop\(n)", .cancelled) }
        XCTAssertTrue(h.append(.glasses, "valid")); h.done(.glasses, "valid"); XCTAssertEqual(h.speakers.count, 1)
        barrier.release(); try await h.queue.drain(); XCTAssertEqual(h.speakers.count, 2); XCTAssertEqual(h.speakers[1].1.frames.first?.0, "valid")
        await h.queue.close()
    }
    func testLateCancellationAfterCompletedStillStopsActiveOutputOnly() async throws {
        let h = Rig(); let barrier = Barrier(); h.configure = { route, speaker in if route == .phone { speaker.releaseBarrier = barrier } }
        h.append(); h.done(); await eventually { h.speakers.first?.1.releaseEntered == true }
        h.append(.glasses, "valid"); h.done(.glasses, "valid"); h.done(.phone, "r", .cancelled)
        XCTAssertGreaterThan(h.speakers[0].1.stops, 0); barrier.release(); try await h.queue.drain()
        XCTAssertEqual(h.speakers.count, 2); XCTAssertTrue(h.failures.isEmpty); await h.queue.close()
    }
    func testCloseAwaitsPhysicalReleaseAndNeverStartsWaitingDirection() async {
        let h = Rig(); let barrier = Barrier(); h.configure = { _, speaker in speaker.releaseBarrier = barrier }
        h.append(); await eventually { h.speakers.first?.1.frames.count == 1 }; h.append(.glasses)
        var returned = false
        let closing = Task { await h.queue.close(); returned = true }
        await eventually { h.speakers[0].1.releaseEntered }; XCTAssertFalse(returned); XCTAssertTrue(h.queue.active)
        barrier.release(); await closing.value
        XCTAssertTrue(returned); XCTAssertFalse(h.queue.active); XCTAssertEqual(h.speakers.count, 1)
    }
    func testMuteFollowsRenderReceiptsAndNeverMarksQueuedAudioAudible() async throws {
        let h = Rig(); h.configure = { _, speaker in speaker.automaticRenderReceipt = false }; h.queue.mute(true)
        h.append(); await eventually { h.speakers.first?.1.frames.count == 1 }
        let speaker = h.speakers[0].1; XCTAssertTrue(speaker.muted); XCTAssertFalse(h.queue.audible(on: .phone))
        h.queue.mute(false); XCTAssertFalse(h.queue.audible(on: .phone))
        speaker.render(true); XCTAssertTrue(h.queue.audible(on: .phone)); XCTAssertFalse(h.queue.audible(on: .glasses))
        h.queue.mute(true); XCTAssertFalse(h.queue.audible(on: .phone)); h.queue.mute(false); XCTAssertTrue(h.queue.audible(on: .phone))
        h.done(); try await h.queue.drain(); XCTAssertEqual(h.receipts.last?.2, false); await h.queue.close()
    }
    func testIdleStreamTimeoutRetiresOnlyStalledTurnAndAllowsNextOutput() async throws {
        let h = Rig(wait: 20_000_000); h.append(); h.append(.glasses)
        try await h.queue.drain()
        XCTAssertTrue(h.failures.isEmpty); XCTAssertNil(h.queue.failure)
        XCTAssertEqual(h.speakers.count, 2)
        XCTAssertTrue(h.speakers.allSatisfy { $0.1.stops > 0 && $0.1.releases > 0 })
        await h.queue.close()
    }
    func testWholeTurnDeadlineStopsBlockedBeginAndReleasesResources() async {
        let h = Rig(total: 20_000_000); let begin = Barrier(); h.configure = { _, speaker in speaker.beginBarrier = begin }
        h.append(); h.done(); await eventually { h.queue.failure != nil }
        await h.queue.close(); XCTAssertEqual(h.failures, [.timeout]); XCTAssertGreaterThan(h.speakers[0].1.releases, 0)
    }
    func testOneSpeakerFailureSkipsOnlyThatSentence() async throws {
        for beginFailure in [true, false] {
            let h = Rig(); var skipped: [TranslationOutputRoute] = []
            h.queue.onTurnFailure = { route, _ in skipped.append(route) }
            h.configure = { route, speaker in if route == .phone { speaker.failBegin = beginFailure; speaker.accepts = false } }
            h.append(); h.done(); h.append(.glasses); h.done(.glasses)
            try await h.queue.drain()
            XCTAssertTrue(h.failures.isEmpty); XCTAssertNil(h.queue.failure); XCTAssertEqual(skipped, [.phone])
            XCTAssertEqual(h.speakers.count, 2); XCTAssertGreaterThan(h.speakers[0].1.releases, 0)
            await h.queue.close()
        }
    }
    /// #408: while the glasses' audio is gone every glasses sentence fails; interpretation must keep going.
    func testRepeatedSpeakerFailuresKeepQueueRunning() async throws {
        let h = Rig(); var skipped = 0
        h.queue.onTurnFailure = { _, _ in skipped += 1 }
        h.configure = { route, speaker in if route == .glasses { speaker.failBegin = true } }
        for n in 0..<5 { h.append(.glasses, "s\(n)"); h.done(.glasses, "s\(n)") }
        h.append(.phone, "after"); h.done(.phone, "after")
        try await h.queue.drain()
        XCTAssertTrue(h.failures.isEmpty); XCTAssertNil(h.queue.failure); XCTAssertEqual(skipped, 5)
        XCTAssertEqual(h.speakers.last?.1.frames.count, 1); await h.queue.close()
    }
    func testDrainRejectsNewPCMAndEmptyCompletedResponseNeverOpensRoute() async throws {
        let h = Rig(); h.done(); XCTAssertTrue(h.append()); XCTAssertTrue(h.speakers.isEmpty)
        try await h.queue.drain(); XCTAssertFalse(h.append(.glasses)); XCTAssertFalse(h.queue.active); await h.queue.close()
    }
    func testEightTurnLimitAndRetiredFramesCannotReopenAHealthyLane() async throws {
        let h = Rig()
        for n in 0..<8 { XCTAssertTrue(h.append(.glasses, "valid\(n)")); h.done(.glasses, "valid\(n)"); XCTAssertTrue(h.append(.glasses, "valid\(n)")) }
        XCTAssertFalse(h.append(.phone, "ninth")); try await h.queue.drain()
        XCTAssertEqual(h.speakers.count, 8); XCTAssertEqual(h.speakers.flatMap { $0.1.frames }.count, 8); await h.queue.close()
    }
    func testCancellationDuringBeginDoesNotEmitPCMOrPreventNextDirection() async throws {
        let h = Rig(); let beginning = Barrier(); h.configure = { route, speaker in if route == .phone { speaker.beginBarrier = beginning } }
        h.append(); await eventually { h.speakers.first?.1.begins == 1 }
        h.append(.glasses, "next"); h.done(.glasses, "next"); h.done(.phone, "r", .cancelled)
        try await h.queue.drain(); XCTAssertTrue(h.speakers[0].1.frames.isEmpty); XCTAssertEqual(h.speakers[1].1.frames.count, 1)
        XCTAssertTrue(h.failures.isEmpty); await h.queue.close()
    }
    func testOldPlaybackCallbackCannotMarkNewDirectionAudible() async throws {
        let h = Rig(); h.append(); await eventually { h.speakers.first?.1.frames.count == 1 }
        let stale = h.speakers[0].1.onPlayback; h.done(); h.append(.glasses)
        await eventually { h.speakers.count == 2 && h.speakers[1].1.frames.count == 1 }
        XCTAssertTrue(h.queue.audible(on: .glasses)); stale?(true); stale?(false)
        XCTAssertTrue(h.queue.audible(on: .glasses)); XCTAssertFalse(h.queue.audible(on: .phone))
        h.done(.glasses); try await h.queue.drain(); stale?(true)
        XCTAssertFalse(h.queue.audible(on: .phone)); await h.queue.close()
    }
}
