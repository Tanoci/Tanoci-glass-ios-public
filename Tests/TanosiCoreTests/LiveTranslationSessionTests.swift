import XCTest
@testable import TanosiCore

@MainActor final class LiveTranslationSessionTests: XCTestCase {
    @MainActor private final class Barrier {
        var open = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async { if !open { await withCheckedContinuation { waiters.append($0) } } }
        func release() { open = true; let pending = waiters; waiters = []; pending.forEach { $0.resume() } }
    }
    private final class Socket: TranslationConnection {
        var config: TranslationConfiguration?
        var installation = ""
        var onEvent: (@MainActor (TranslationEvent) -> Void)?
        var onFailure: (@MainActor (VoiceFailure) -> Void)?
        var sent: [Data] = []
        var cancelled = false
        var finishes = 0
        var failStart = false
        var startBarrier: Barrier?
        var finishBarrier: Barrier?
        var tail: (() -> Void)?
        func start(configuration: TranslationConfiguration, installationID: String,
                   onEvent: @escaping @MainActor (TranslationEvent) -> Void,
                   onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws {
            config = configuration; installation = installationID; self.onEvent = onEvent; self.onFailure = onFailure
            await startBarrier?.wait()
            if cancelled || failStart { throw VoiceFailure.network }
            onEvent(.ready)
        }
        func send(_ data: Data) throws { if cancelled { throw VoiceFailure.network }; sent.append(data) }
        func finish() async throws {
            finishes += 1; await finishBarrier?.wait()
            if cancelled { throw VoiceFailure.network }
            tail?(); onEvent?(.finished)
        }
        func cancel() { cancelled = true; startBarrier?.release(); finishBarrier?.release() }
        func emit(_ event: TranslationEvent) { onEvent?(event) } // Deliberately permits stale mock callbacks.
    }
    private final class Speaker: TranslationPhysicalSpeaker {
        var playedPCMBytes = 0
        var onPlayback: (@MainActor (Bool) -> Void)?
        var frames: [Data] = []
        var stopped = false
        var render = true
        var releaseBarrier: Barrier?
        var releaseEntered = false
        func begin(responseID: String) async throws { if stopped { throw VoiceFailure.interrupted } }
        func append(responseID: String, pcm: Data) -> Bool {
            guard !stopped else { return false }; frames.append(pcm); playedPCMBytes += pcm.count
            if render { onPlayback?(true) }; return true
        }
        func finish(responseID: String) async throws {}
        var muted = false
        func mute(_ value: Bool) { muted = value }
        func stop() { stopped = true; onPlayback?(false) }
        func release() async { releaseEntered = true; await releaseBarrier?.wait(); onPlayback?(false) }
    }
    private final class Audio: TranslationAudioIO {
        var onPCM: (@MainActor (Data) -> Void)?
        var onFailure: (@MainActor (VoiceFailure) -> Void)?
        var starts = 0
        var outputUID = ""
        var seals = 0
        var stops = 0
        var startBarrier: Barrier?
        var stopBarrier: Barrier?
        var render = true
        var speakerRelease: Barrier?
        var speakers: [(TranslationOutputRoute, Speaker)] = []
        func start(glassesOutputUID: String, onPCM: @escaping @MainActor (Data) -> Void,
                   onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws {
            starts += 1; outputUID = glassesOutputUID; self.onPCM = onPCM; self.onFailure = onFailure; await startBarrier?.wait()
            if stops > 0 { throw VoiceFailure.interrupted }
        }
        func makeSpeaker(route: TranslationOutputRoute) throws -> any TranslationPhysicalSpeaker {
            let speaker = Speaker(); speaker.render = render; speaker.releaseBarrier = speakerRelease
            speakers.append((route, speaker)); return speaker
        }
        func sealInput() { seals += 1 }
        func stop() async { stops += 1; startBarrier?.release(); await stopBarrier?.wait() }
    }
    private final class Glasses: TranslationGlassesInput {
        var onPCM: (@MainActor (Data) -> Void)?
        var onFailure: (@MainActor (VoiceFailure) -> Void)?
        var starts = 0
        var stops = 0
        var startBarrier: Barrier?
        var stopBarrier: Barrier?
        func start(onPCM: @escaping @MainActor (Data) -> Void, onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws {
            starts += 1; self.onPCM = onPCM; self.onFailure = onFailure; await startBarrier?.wait()
            if stops > 0 { throw VoiceFailure.interrupted }
        }
        func stop() async { stops += 1; startBarrier?.release(); await stopBarrier?.wait() }
    }
    @MainActor private final class Rig {
        let activities: ActivityCoordinator
        let audio = Audio()
        let glasses = Glasses()
        var sockets: [Socket] = []
        var warnings: [TranslationRoutingWarning] = []
        var now: Int64 = 0
        var configure: ((Socket) -> Void)?
        var session: LiveTranslationSession!
        init(wearer: Bool = true, drainTimeout: UInt64 = 25_000_000_000, withNotices: Bool = false, phoneNotices: Bool = false,
             consumption: TranslationNoticeConsumption? = nil, activities: ActivityCoordinator? = nil) throws {
            self.activities = activities ?? ActivityCoordinator()
            let noticeAudio = audio
            let phoneSpeaker: (@MainActor () throws -> any TranslationPhysicalSpeaker)? =
                phoneNotices ? { try noticeAudio.makeSpeaker(route: .phone) } : nil
            let notices = withNotices ? TranslationStartupNotices(load: { _ in Data([0, 0]) },
                makeSpeaker: { try noticeAudio.makeSpeaker(route: .glasses) }, makePhoneSpeaker: phoneSpeaker,
                consumption: consumption, tailNanoseconds: 0) : nil
            session = try LiveTranslationSession(partnerLanguage: "en", installationID: "synthetic-installation", initiallyWearerEnabled: wearer,
                audio: audio, glasses: glasses, activities: self.activities,
                connectionFactory: { [unowned self] in let socket = Socket(); configure?(socket); sockets.append(socket); return socket },
                startupNotices: notices,
                clock: { [unowned self] in now }, drainTimeoutNanoseconds: drainTimeout, outputTailNanoseconds: 0)
            session.onWarning = { [weak self] in self?.warnings.append($0) }
        }
        var wearer: Socket { sockets.last { $0.config?.targetLanguage == "en" }! }
        var partner: Socket { sockets.last { $0.config?.targetLanguage == "ko" }! }
        func start(cue: (@MainActor () async throws -> Void)? = nil) async throws {
            try await session.start(glassesOutputUID: "verified-test-route", audible: true, readyCue: cue)
        }
        func turn(_ wearer: Bool, id: String = "r", source: String? = nil, translated: String? = nil, done: Bool = true, finalText: Bool = true) {
            let socket = wearer ? self.wearer : partner
            socket.emit(.source(itemID: "s"+id, text: source ?? (wearer ? "안녕하세요" : "Please tell me the way"), final: true, language: wearer ? "ko" : "en", speakerID: nil))
            socket.emit(.sourceLinked(sourceID: "s"+id, outputID: "o"+id))
            socket.emit(.responseLinked(responseID: id, outputID: "o"+id))
            socket.emit(.audio(responseID: id, itemID: "o"+id, pcm24k: Data([wearer ? 1 : 2, 0])))
            socket.emit(.translated(responseID: id, itemID: "o"+id, text: translated ?? (wearer ? "Hello there" : "안녕하세요"), final: finalText, audioTranscript: true, speakerID: nil))
            if done { socket.emit(.responseDone(responseID: id, status: .completed)) }
        }
    }
    private func eventually(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1_000 { if condition() { return }; try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("Expected explicit session state", file: file, line: line)
    }
    func testSecondManualRunStartsAfterFirstPhysicalTeardown() async throws {
        let activities = ActivityCoordinator()
        var rigs: [Rig] = []
        func makeRun() -> LiveTranslationRun {
            LiveTranslationRun(factory: { wearer, consumption, _ in
                let rig = try Rig(wearer: wearer, consumption: consumption, activities: activities)
                rigs.append(rig)
                return rig.session
            })
        }
        let first = makeRun()
        first.begin(glassesOutputUID: "confirmed-route", audible: true)
        await eventually { first.phase == .active }
        rigs[0].turn(false)
        await first.stop(drain: false)
        XCTAssertEqual(first.phase, .closed)
        XCTAssertEqual(rigs[0].audio.stops, 1)
        XCTAssertEqual(rigs[0].glasses.stops, 1)
        let second = makeRun()
        second.begin(glassesOutputUID: "confirmed-route", audible: true)
        await eventually { second.phase == .active }
        XCTAssertEqual(rigs.count, 2)
        XCTAssertEqual(rigs[1].audio.starts, 1)
        XCTAssertTrue(second.turns.isEmpty)
        await second.stop(drain: false)
    }
    func testRecoveryRunRetiresPhysicalOwnerBeforeReplacementAndDoesNotReplayPCM() async throws {
        var rigs: [Rig] = []; let activities = ActivityCoordinator(); let gate = Barrier()
        let run = LiveTranslationRun(factory: { wearer, consumption, _ in
            let r = try Rig(wearer: wearer, consumption: consumption, activities: activities); rigs.append(r); return r.session
        }, sleep: { _ in })
        run.begin(glassesOutputUID: "confirmed-route", audible: false)
        await eventually { run.phase == .active }; let old = rigs[0]
        old.audio.onPCM?(Data([9, 0])); old.audio.stopBarrier = gate; old.audio.onFailure?(.interrupted)
        await eventually { old.audio.stops == 1 }
        XCTAssertEqual(rigs.count, 1); XCTAssertThrowsError(try activities.acquire(.conversation, resources: [.speaker]))
        gate.release(); await eventually { rigs.count == 2 && run.phase == .active }
        XCTAssertEqual(rigs[1].audio.outputUID, "confirmed-route")
        XCTAssertTrue(rigs[1].sockets.allSatisfy { $0.sent.isEmpty })
        old.partner.onFailure?(.network); old.audio.onPCM?(Data([8, 0]))
        XCTAssertEqual(run.phase, .active); XCTAssertEqual(rigs.count, 2)
        await run.stop(drain: false)
    }
    func testWearerSocketFailureRetriesOnlyThatLaneAndKeepsPartnerTranslationAlive() async throws {
        let rig = try Rig(); try await rig.start()
        let failedWearer = rig.wearer
        failedWearer.onFailure?(.network)
        XCTAssertEqual(rig.session.phase, .active)
        XCTAssertFalse(rig.partner.cancelled)
        rig.turn(false, id: "partner-after-wearer-drop", source: "Where is the station?", translated: "역이 어디에 있나요?")
        XCTAssertTrue(rig.session.router.turns.contains { $0.sourceText == "Where is the station?" })
        for _ in 0..<1_500 where rig.sockets.count < 3 {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(rig.sockets.count, 3, "wearer lane should be recreated while partner lane stays open")
        XCTAssertFalse(rig.partner.cancelled)
        await rig.session.stop(drain: false)
    }
    func testPartnerSocketFailureKeepsCaptureSessionActiveAndReconnectsWithoutRunRestart() async throws {
        let rig = try Rig(); try await rig.start()
        let failedPartner = rig.partner
        failedPartner.onFailure?(.network)
        XCTAssertEqual(rig.session.phase, .active)
        XCTAssertEqual(rig.audio.stops, 0)
        XCTAssertEqual(rig.glasses.stops, 0)
        for _ in 0..<3_000 where rig.sockets.count < 3 {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(rig.sockets.count, 3, "partner socket should reconnect without recreating audio or glasses capture")
        XCTAssertEqual(rig.session.phase, .active)
        XCTAssertEqual(rig.audio.starts, 1)
        XCTAssertFalse(rig.partner.cancelled)
        rig.turn(false, id: "after-partner-reconnect", source: "Where is the station?", translated: "역이 어디에 있나요?")
        XCTAssertTrue(rig.session.router.turns.contains { $0.sourceText == "Where is the station?" })
        await rig.session.stop(drain: false)
    }
    func testRecoveryRunPreservesCaptionsWithReusedProviderIDsAndClearDoesNotRestoreThem() async throws {
        var rigs: [Rig] = []
        let run = LiveTranslationRun(factory: { wearer, _, _ in let r = try Rig(wearer: wearer); rigs.append(r); return r.session }, sleep: { _ in })
        run.begin(glassesOutputUID: "route", audible: false); await eventually { run.phase == .active }
        rigs[0].turn(true, source: "첫 번째", translated: "First"); rigs[0].glasses.onFailure?(.timeout)
        await eventually { rigs.count == 2 && run.phase == .active }
        rigs[1].turn(true, source: "두 번째", translated: "Second")
        XCTAssertEqual(run.turns.map(\.sourceText), ["첫 번째", "두 번째"])
        run.clearHistory(); rigs[1].glasses.onFailure?(.timeout)
        await eventually { rigs.count == 3 && run.phase == .active }
        XCTAssertTrue(run.turns.isEmpty); await run.stop(drain: false)
    }
    func testRecoveryRunStopDuringBackoffPreventsFreshSockets() async throws {
        var rigs: [Rig] = []; var sleeping = false
        let run = LiveTranslationRun(factory: { _, _, _ in let r = try Rig(); rigs.append(r); return r.session },
            sleep: { _ in sleeping = true; try await Task.sleep(nanoseconds: 30_000_000_000) })
        run.begin(glassesOutputUID: "route", audible: true); await eventually { run.phase == .active }
        rigs[0].glasses.onFailure?(.timeout); await eventually { sleeping }
        await run.stop(drain: false)
        XCTAssertEqual(run.phase, .closed); XCTAssertEqual(rigs.count, 1); XCTAssertNil(run.failure)
    }
    func testRecoveryRunCarriesMuteAndWearerSwitchThroughBackoff() async throws {
        var rigs: [Rig] = []; let gate = Barrier(); var sleeping = false
        let run = LiveTranslationRun(factory: { wearer, consumption, _ in
            let r = try Rig(wearer: wearer, withNotices: true, consumption: consumption); rigs.append(r); return r.session
        }, sleep: { _ in sleeping = true; await gate.wait() })
        run.begin(glassesOutputUID: "route", audible: true); await eventually { run.phase == .active }
        rigs[0].glasses.onFailure?(.timeout); await eventually { sleeping }
        run.setWearerEnabled(false); run.setAudible(false); gate.release()
        await eventually { rigs.count == 2 && run.phase == .active }
        XCTAssertFalse(run.wearerEnabled); XCTAssertEqual(rigs[1].sockets.count, 1)
        rigs[1].turn(false); await run.stop(drain: true)
        XCTAssertEqual(rigs[1].audio.speakers.count, 1)
        XCTAssertTrue(rigs[1].audio.speakers.allSatisfy { $0.1.muted })
    }
    func testRecoveryRunNoticesAreConsumedOnceAcrossFreshAudioAttempts() async throws {
        var rigs: [Rig] = []
        let run = LiveTranslationRun(factory: { _, consumption, _ in
            let r = try Rig(withNotices: true, consumption: consumption); rigs.append(r); return r.session
        }, sleep: { _ in })
        run.begin(glassesOutputUID: "route", audible: true); await eventually { run.phase == .active }
        XCTAssertEqual(rigs[0].audio.speakers.count, 1); rigs[0].glasses.onFailure?(.timeout)
        await eventually { rigs.count == 2 && run.phase == .active }
        XCTAssertTrue(rigs[1].audio.speakers.isEmpty); await run.stop(drain: false)
    }
    func testRecoveryRunRetriesTransientCaptureFailureUntilUserStops() async throws {
        var rigs: [Rig] = []
        let run = LiveTranslationRun(factory: { _, _, _ in let r = try Rig(); rigs.append(r); return r.session }, sleep: { _ in })
        run.begin(glassesOutputUID: "route", audible: false); await eventually { run.phase == .active }
        rigs[0].glasses.onFailure?(.timeout)
        await eventually { rigs.count == 2 && run.phase == .active }
        XCTAssertNil(run.failure); XCTAssertEqual(rigs[0].session.failureOrigin, .glassesCapture)
        await run.stop(drain: false); XCTAssertEqual(run.phase, .closed)
    }
    func testRecoveryRunDoesNotRetryUnclassifiedAudioRouteFailure() async throws {
        var rigs: [Rig] = []
        let run = LiveTranslationRun(factory: { _, _, _ in let r = try Rig(); rigs.append(r); return r.session }, sleep: { _ in XCTFail("must not retry") })
        run.begin(glassesOutputUID: "route", audible: false); await eventually { run.phase == .active }
        rigs[0].audio.onFailure?(.network)
        await eventually { run.phase == .closed }
        XCTAssertEqual(rigs.count, 1); XCTAssertEqual(run.failure, .network)
        XCTAssertEqual(rigs[0].session.failureOrigin, .audioRoute)
    }
    func testRecoveryRunBusyStartupTerminatesWithoutWaitingForClosedCallback() async throws {
        let r = try Rig(); let lease = try r.activities.acquire(.conversation, resources: [.microphone])
        let run = LiveTranslationRun(factory: { _, _, _ in r.session }, sleep: { _ in XCTFail() })
        run.begin(glassesOutputUID: "route", audible: false); await eventually { run.phase == .closed }
        XCTAssertEqual(run.failure, .busy); XCTAssertEqual(r.audio.starts, 0); r.activities.release(lease)
    }
    func testRecoveryRunStopDuringRetirementDisallowsNewAttemptAndPreservesClearedHistory() async throws {
        var rigs: [Rig] = []; let gate = Barrier()
        let run = LiveTranslationRun(factory: { _, _, _ in let r = try Rig(); rigs.append(r); return r.session }, sleep: { _ in })
        run.begin(glassesOutputUID: "route", audible: false); await eventually { run.phase == .active }
        rigs[0].turn(true); rigs[0].glasses.stopBarrier = gate; rigs[0].glasses.onFailure?(.timeout)
        await eventually { rigs[0].glasses.stops == 1 }
        run.clearHistory(); let stop = Task { await run.stop(drain: false) }
        await eventually { run.phase == .stopping }; gate.release(); await stop.value
        XCTAssertEqual(rigs.count, 1); XCTAssertTrue(run.turns.isEmpty); XCTAssertNil(run.failure)
    }
    func testRecoveryRunWearerChangeDuringNegotiationAppliesOnActivation() async throws {
        var rigs: [Rig] = []; let gate = Barrier()
        let run = LiveTranslationRun(factory: { wearer, _, _ in
            let r = try Rig(wearer: wearer)
            if !rigs.isEmpty { r.configure = { $0.startBarrier = gate } }
            rigs.append(r); return r.session
        }, sleep: { _ in })
        run.begin(glassesOutputUID: "route", audible: false); await eventually { run.phase == .active }
        rigs[0].glasses.onFailure?(.timeout)
        await eventually { rigs.count == 2 && rigs[1].sockets.count == 2 }
        run.setWearerEnabled(false); gate.release(); await eventually { run.phase == .active }
        XCTAssertFalse(run.wearerEnabled); XCTAssertFalse(rigs[1].session.router.wearerEpoch.enabled)
        XCTAssertTrue(rigs[1].wearer.cancelled); XCTAssertFalse(rigs[1].partner.cancelled)
        await run.stop(drain: false)
    }
    func testRecoveryRunCleanupTimeDoesNotResetAuthenticationBudget() async throws {
        var rigs: [Rig] = []; var now: Int64 = 0; let gate = Barrier()
        let run = LiveTranslationRun(factory: { _, _, _ in let r = try Rig(); rigs.append(r); return r.session },
            clock: { now }, sleep: { _ in })
        run.begin(glassesOutputUID: "route", audible: false); await eventually { run.phase == .active }
        rigs[0].partner.onFailure?(.accessDenied); await eventually { rigs.count == 2 && run.phase == .active }
        now = 59_999; rigs[1].audio.stopBarrier = gate; rigs[1].partner.onFailure?(.accessDenied)
        await eventually { rigs[1].audio.stops == 1 }; now = 120_000; gate.release()
        await eventually { run.phase == .closed }
        XCTAssertEqual(rigs.count, 2); XCTAssertEqual(run.failure, .accessDenied)
    }
    func testDualSessionNegotiatesBothDirectionsAndKeepsPhysicalInputsSeparate() async throws {
        let r = try Rig(); try await r.start()
        XCTAssertEqual(r.session.phase, .active); XCTAssertEqual(r.sockets.count, 2)
        XCTAssertEqual(Set(r.sockets.compactMap { $0.config?.targetLanguage }), ["en", "ko"])
XCTAssertEqual(r.wearer.config?.sourceLanguage, "ko")
XCTAssertEqual(r.partner.config?.sourceLanguage, "en")
        XCTAssertTrue(r.sockets.allSatisfy { $0.installation == "synthetic-installation" })
        r.audio.onPCM?(Data([2, 0])); r.glasses.onPCM?(Data([1, 0]))
        XCTAssertEqual(r.partner.sent, [Data([2, 0])]); XCTAssertEqual(r.wearer.sent, [Data([1, 0])])
        XCTAssertThrowsError(try r.activities.acquire(.conversation, resources: [.microphone]))
        await r.session.stop(drain: false)
    }
    func testBundledNoticesKeepInputsClosedUntilReadyAndPhoneClockSilent() async throws {
        let r = try Rig(withNotices: true, phoneNotices: true)
        let preparing = Barrier(); let guide = Barrier(); let partnerStart = Barrier()
        r.audio.speakerRelease = preparing
        let start = Task { try await r.start() }
        await eventually { r.audio.speakers.count == 1 && r.audio.speakers[0].1.releaseEntered }
        // The glasses microphone starts during the preparing notice, but the
        // session stays preparing and drops its PCM until input admission.
        await eventually { r.glasses.starts == 1 }
        XCTAssertEqual(r.session.phase, .preparing)
        let wearerSent = r.wearer.sent.count
        r.glasses.onPCM?(Data([5, 0])); XCTAssertEqual(r.wearer.sent.count, wearerSent)
        XCTAssertFalse(r.session.startupAnnouncementFinished)
        // Both iPhone notices keep the glasses input closed and the phone clock silent.
        for (index, (current, next)) in [(preparing, guide), (guide, partnerStart)].enumerated() {
            r.audio.speakerRelease = next; current.release()
            await eventually { r.audio.speakers.count == index + 2 && r.audio.speakers[index + 1].1.releaseEntered }
            XCTAssertEqual(r.session.phase, .active); XCTAssertFalse(r.session.startupAnnouncementFinished)
            let sent = r.wearer.sent.count
            r.glasses.onPCM?(Data([5, 0])); XCTAssertEqual(r.wearer.sent.count, sent)
            r.audio.onPCM?(Data([1, 2])); XCTAssertEqual(r.partner.sent.last, Data([0, 0]))
        }
        partnerStart.release(); try await start.value
        // One glasses notice, then the two iPhone notices; no separate ready notice.
        XCTAssertEqual(r.sockets.count, 2); XCTAssertEqual(r.glasses.starts, 1)
        XCTAssertEqual(r.audio.speakers.map { $0.0 }, [.glasses, .phone, .phone])
        XCTAssertTrue(r.session.startupAnnouncementFinished)
        await r.session.stop(drain: false)
    }
    func testStopDuringNoticeRetainsLeaseUntilNoticeReleaseWithoutFalseFailure() async throws {
        let r = try Rig(withNotices: true); let gate = Barrier(); r.audio.speakerRelease = gate
        let start = Task { try await r.start() }
        await eventually { r.audio.speakers.first?.1.releaseEntered == true }
        let stop = Task { await r.session.stop(drain: false) }
        await eventually { r.session.phase == .stopping }
        XCTAssertThrowsError(try r.activities.acquire(.conversation, resources: [.speaker]))
        XCTAssertEqual(r.audio.stops, 0)
        gate.release(); await stop.value
        do { try await start.value; XCTFail() } catch {}
        XCTAssertNil(r.session.failure); XCTAssertEqual(r.session.phase, .closed)
        let lease = try r.activities.acquire(.conversation, resources: [.speaker]); r.activities.release(lease)
    }
    func testStartupCueKeepsPhoneClockWithZerosAndDoesNotOpenGlassesEarly() async throws {
        let r = try Rig(); let cue = Barrier(); var cueEntered = false
        let start = Task { try await r.start { cueEntered = true; await cue.wait() } }
        await eventually { cueEntered }; XCTAssertEqual(r.glasses.starts, 1); XCTAssertEqual(r.session.phase, .active)
        r.audio.onPCM?(Data([3, 1, 4, 2])); XCTAssertEqual(r.partner.sent, [Data(repeating: 0, count: 4)])
        cue.release(); try await start.value; XCTAssertEqual(r.glasses.starts, 1)
        r.audio.onPCM?(Data([3, 1])); XCTAssertEqual(r.partner.sent.last, Data([3, 1]))
        await r.session.stop(drain: false)
    }
    func testCancelDuringCueNeverReopensSDKOrSocketOnLateReady() async throws {
        let r = try Rig(); let cue = Barrier(); var entered = false
        let start = Task { try await r.start { entered = true; await cue.wait() } }
        await eventually { entered }; await r.session.stop(drain: false); cue.release()
        do { try await start.value; XCTFail("cancelled startup succeeded") } catch {}
        XCTAssertEqual(r.glasses.starts, 1); XCTAssertEqual(r.session.phase, .closed)
        XCTAssertTrue(r.sockets.allSatisfy(\.cancelled)); XCTAssertEqual(r.audio.stops, 1)
    }
    func testInitialSocketFailureClosesBothInputsAndReleasesLease() async throws {
        let r = try Rig(); r.configure = { $0.failStart = true }
        do { try await r.start(); XCTFail("failed negotiation succeeded") } catch {}
        XCTAssertEqual(r.session.phase, .closed); XCTAssertEqual(r.glasses.starts, 0)
        XCTAssertTrue(r.sockets.allSatisfy(\.cancelled)); XCTAssertEqual(r.audio.stops, 1)
        let lease = try r.activities.acquire(.conversation, resources: [.microphone, .speaker]); r.activities.release(lease)
    }
    func testPartnerOnlyStartupDoesNotCreateWearerSocket() async throws {
        let r = try Rig(wearer: false); try await r.start()
        XCTAssertEqual(r.sockets.count, 1); XCTAssertEqual(r.partner.config?.targetLanguage, "ko")
        r.glasses.onPCM?(Data([1, 0])); XCTAssertTrue(r.partner.sent.isEmpty)
        r.audio.onPCM?(Data([2, 0])); XCTAssertEqual(r.partner.sent.count, 1)
        await r.session.stop(drain: false)
    }
    func testWearerOffOnKeepsPartnerCaptureAndRejectsRetiredEvents() async throws {
        let r = try Rig(); try await r.start(); let old = r.wearer; let partner = r.partner
        r.session.setWearerEnabled(false); XCTAssertTrue(old.cancelled)
        r.session.setWearerEnabled(true); await eventually { !r.session.wearerConnecting }
        XCTAssertFalse(old === r.wearer); XCTAssertTrue(partner === r.partner)
        XCTAssertEqual(r.audio.starts, 1); XCTAssertEqual(r.glasses.starts, 1)
        old.emit(.source(itemID: "stale", text: "지난 말", final: true, language: "ko", speakerID: nil))
        old.onFailure?(.network)
        XCTAssertEqual(r.session.router.wearerText.heard, ""); XCTAssertNil(r.session.failure)
        r.audio.onPCM?(Data([2, 0])); XCTAssertEqual(partner.sent.count, 1)
        await r.session.stop(drain: false)
    }
    func testWearerTransientRestartFailureRetriesOnlyThatLane() async throws {
        let r = try Rig(); try await r.start(); let partner = r.partner
        r.session.setWearerEnabled(false); r.configure = { $0.failStart = true }; r.session.setWearerEnabled(true)
        await eventually { r.sockets.count >= 4 }
        XCTAssertEqual(r.session.phase, .active); XCTAssertFalse(partner.cancelled); XCTAssertNil(r.session.failure)
        XCTAssertTrue(r.session.router.wearerEpoch.enabled); XCTAssertTrue(r.session.wearerConnecting)
        XCTAssertEqual(r.warnings, []); XCTAssertEqual(r.audio.stops, 0); XCTAssertEqual(r.glasses.stops, 0)
        await r.session.stop(drain: false)
    }
    func testProviderIDReuseAfterWearerRestartCannotJoinOrSuppressOldTurn() async throws {
        let r = try Rig(); try await r.start(); r.turn(true, source: "첫 번째", translated: "First")
        await eventually { r.audio.speakers.count == 1 && r.audio.speakers[0].1.releaseEntered }
        r.session.setWearerEnabled(false); r.session.setWearerEnabled(true)
        await eventually { !r.session.wearerConnecting }
        r.turn(true, source: "두 번째", translated: "Second")
        XCTAssertEqual(r.session.router.turns.map(\.sourceText), ["첫 번째", "두 번째"])
        XCTAssertEqual(r.session.router.turns.map(\.translatedText), ["First", "Second"])
        await r.session.stop(drain: true)
        XCTAssertEqual(r.audio.speakers.count, 2)
    }
    func testBothLanesWithSameProviderIDsKeepFIFOAndHistoryDirections() async throws {
        let r = try Rig(); try await r.start(); r.turn(true); r.turn(false)
        XCTAssertEqual(r.session.router.turns.map(\.fromWearer), [true, false])
        XCTAssertEqual(r.session.router.turns.map(\.audioPCM), [Data([1, 0]), Data([2, 0])])
        XCTAssertEqual(try PropertyListDecoder().decode([RoutedTranslationTurn].self,
            from: PropertyListEncoder().encode(r.session.router.turns)), r.session.router.turns)
        await r.session.stop(drain: true)
        XCTAssertEqual(r.audio.speakers.map(\.0), [.phone, .glasses])
        XCTAssertEqual(r.audio.speakers[0].1.frames, [Data([1, 0])]); XCTAssertEqual(r.audio.speakers[1].1.frames, [Data([2, 0])])
        XCTAssertNil(r.session.failure)
    }
    func testSelectedEnglishPartnerLaneRejectsChineseSource() async throws {
        let r = try Rig(); try await r.start()
        r.turn(false, id: "wrong-language", source: "你好", translated: "안녕하세요")
        XCTAssertFalse(r.session.router.turns.contains { !$0.fromWearer })
        await r.session.stop(drain: true)
        XCTAssertFalse(r.audio.speakers.contains { $0.0 == .glasses })
    }
    func testPartnerPartialCaptionPrecedesApprovedFinalHistory() async throws {
        let r = try Rig(); try await r.start()
        r.partner.emit(.source(itemID: "sr", text: "Please tell me the way", final: true, language: "en", speakerID: nil))
        r.partner.emit(.sourceLinked(sourceID: "sr", outputID: "or"))
        r.partner.emit(.responseLinked(responseID: "r", outputID: "or"))
        r.partner.emit(.translated(responseID: "r", itemID: "or", text: "안녕하세요", final: false, audioTranscript: false, speakerID: nil))
        XCTAssertEqual(r.session.router.turns.first?.translatedText, "안녕하세요")
        XCTAssertNil(r.session.router.turns.first?.audioPCM)
        XCTAssertEqual(r.session.router.partnerText.draft, "안녕하세요")
        r.partner.emit(.translated(responseID: "r", itemID: "or", text: "길을 알려 주세요", final: true, audioTranscript: false, speakerID: nil))
        XCTAssertEqual(r.session.router.turns.first?.translatedText, "길을 알려 주세요")
        r.partner.emit(.responseDone(responseID: "r", status: .completed))
        XCTAssertEqual(r.session.router.turns.first?.translatedText, "길을 알려 주세요")
        await r.session.stop(drain: true)
    }
    func testPartnerCaptionSurvivesCompletedResponseWithoutSynthesizedAudio() async throws {
        let r = try Rig(); try await r.start()
        r.partner.emit(.source(itemID: "sr", text: "Please tell me the way", final: true, language: "en", speakerID: nil))
        r.partner.emit(.sourceLinked(sourceID: "sr", outputID: "or"))
        r.partner.emit(.responseLinked(responseID: "r", outputID: "or"))
        r.partner.emit(.translated(responseID: "r", itemID: "or", text: "길을 알려 주세요", final: true, audioTranscript: false, speakerID: nil))
        r.partner.emit(.responseDone(responseID: "r", status: .completed))
        XCTAssertEqual(r.session.router.turns.first?.translatedText, "길을 알려 주세요")
        XCTAssertNil(r.session.router.turns.first?.audioPCM)
        await r.session.stop(drain: true)
    }
    func testLateSpeechTranscriptDoesNotReplaceLiveTranslationCaption() async throws {
        let r = try Rig(); try await r.start(); r.turn(false, done: false, finalText: false)
        r.partner.emit(.translated(responseID: "r", itemID: "or", text: "누군가 그리고 그 주변에", final: true, audioTranscript: false, speakerID: nil))
        r.partner.emit(.translated(responseID: "r", itemID: "or", text: "누군가", final: true, audioTranscript: true, speakerID: nil))
        r.partner.emit(.responseDone(responseID: "r", status: .completed))
        XCTAssertEqual(r.session.router.turns.first?.translatedText, "누군가 그리고 그 주변에")
        await r.session.stop(drain: true)
    }
    func testPartnerCaptionContinuesWhileWearerSpeechIsPlayed() async throws {
        let r = try Rig(); try await r.start()
        r.turn(false, translated: "기본적인 것부터 먼저", done: false)
        r.turn(true, id: "wearer-overlap", translated: "Let's begin the test", done: true)
        r.partner.emit(.translated(responseID: "r", itemID: "or", text: "기본적인 것부터 먼저 진행합니다", final: false, audioTranscript: false, speakerID: nil))
        XCTAssertEqual(r.session.router.turns.first(where: { !$0.fromWearer })?.translatedText, "기본적인 것부터 먼저 진행합니다")
        XCTAssertTrue(r.session.router.turns.contains(where: { $0.fromWearer }))
        await r.session.stop(drain: false)
    }
    func testNonKoreanPartnerOutputRevokesQueuedAudioAndCaption() async throws {
        let r = try Rig(); try await r.start(); r.turn(false, translated: "Hello, how are you?")
        XCTAssertTrue(r.session.router.turns.isEmpty); XCTAssertTrue(r.warnings.contains(.suppressedNonKorean))
        await r.session.stop(drain: true)
        XCTAssertTrue(r.audio.speakers.allSatisfy { $0.1.frames.isEmpty })
    }
    func testPhonePlaybackEchoCannotBecomePartnerKoreanOutput() async throws {
        let r = try Rig(); try await r.start(); r.turn(true, translated: "Please tell me the way", done: false)
        await eventually { r.audio.speakers.first?.1.frames.count == 1 }
        r.partner.emit(.speechStarted(itemID: "sr", speakerID: nil)); r.turn(false)
        XCTAssertFalse(r.session.router.turns.contains { !$0.fromWearer })
        r.wearer.emit(.responseDone(responseID: "r", status: .completed))
        await r.session.stop(drain: true)
        XCTAssertEqual(r.audio.speakers.map(\.0), [.phone])
    }
    func testQueuedButUnrenderedOutputDoesNotPretendToBeEcho() async throws {
        let r = try Rig(); r.audio.render = false; try await r.start()
        r.turn(true, translated: "Please tell me the way", done: false)
        await eventually { r.audio.speakers.first?.1.frames.count == 1 }
        r.partner.emit(.speechStarted(itemID: "sr", speakerID: nil)); r.turn(false)
        XCTAssertEqual(r.session.router.turns.last?.fromWearer, false)
        r.wearer.emit(.responseDone(responseID: "r", status: .completed)); await r.session.stop(drain: true)
        XCTAssertEqual(r.audio.speakers.map(\.0), [.phone, .glasses, .phone])
    }
    func testNormalStopSealsBothInputsBeforeTailAndWaitsForAudioRelease() async throws {
        let r = try Rig(); try await r.start(); let barrier = Barrier(); r.audio.stopBarrier = barrier
        r.partner.tail = { r.turn(false) }
        let stopping = Task { await r.session.stop(drain: true) }
        await eventually { r.audio.stops == 1 }
        XCTAssertGreaterThan(r.audio.seals, 0); XCTAssertEqual(r.glasses.stops, 1)
        r.audio.onPCM?(Data([3, 0])); r.glasses.onPCM?(Data([4, 0]))
        XCTAssertTrue(r.partner.sent.isEmpty); XCTAssertTrue(r.wearer.sent.isEmpty)
        XCTAssertEqual(r.session.router.turns.count, 1)
        XCTAssertThrowsError(try r.activities.acquire(.conversation, resources: [.speaker]))
        barrier.release(); await stopping.value
        let lease = try r.activities.acquire(.conversation, resources: [.speaker]); r.activities.release(lease)
        XCTAssertEqual(r.session.phase, .closed)
    }
    func testNormalStopWaitsForSDKStopBeforeReleasingHardwareLease() async throws {
        let r = try Rig(); try await r.start(); let barrier = Barrier(); r.glasses.stopBarrier = barrier
        let stopping = Task { await r.session.stop(drain: false) }; await eventually { r.glasses.stops == 1 }
        XCTAssertEqual(r.audio.stops, 0); XCTAssertThrowsError(try r.activities.acquire(.camera, resources: [.glassesMedia]))
        barrier.release(); await stopping.value; XCTAssertEqual(r.audio.stops, 1)
    }
    func testDrainTimeoutCancelsHungSocketsAndCompletesCleanup() async throws {
        let r = try Rig(drainTimeout: 10_000_000); try await r.start()
        r.partner.finishBarrier = Barrier(); r.wearer.finishBarrier = Barrier()
        await r.session.stop(drain: true)
        XCTAssertEqual(r.session.failure, .timeout); XCTAssertEqual(r.session.phase, .closed)
        XCTAssertTrue(r.sockets.allSatisfy(\.cancelled)); XCTAssertEqual(r.audio.stops, 1)
    }
    func testMalformedPhonePCMStopsInsteadOfUploadingInvalidSamples() async throws {
        let r = try Rig(); try await r.start(); r.audio.onPCM?(Data([1]))
        await eventually { r.session.phase == .closed }
        XCTAssertTrue(r.partner.sent.isEmpty); XCTAssertEqual(r.session.failure, .audioUnavailable)
    }
    func testPhoneInputSilenceDoesNotCloseTranslationSession() async throws {
        let r = try Rig(); try await r.start(); r.now = 60_000
        await Task.yield()
        XCTAssertEqual(r.session.phase, .active); XCTAssertNil(r.session.failure)
        XCTAssertEqual(r.sockets.count, 2); XCTAssertEqual(r.audio.starts, 1)
        await r.session.stop(drain: false)
    }
    func testUnexpectedPartnerFinishReconnectsLaneAndKeepsTranslationRunActive() async throws {
        let r = try Rig(); try await r.start(); let originalPartner = r.partner
        r.partner.emit(.finished)
        await eventually { r.sockets.count == 3 && !r.session.partnerConnecting }
        XCTAssertEqual(r.session.phase, .active); XCTAssertNil(r.session.failure)
        XCTAssertTrue(originalPartner.cancelled); XCTAssertEqual(r.audio.starts, 1); XCTAssertEqual(r.glasses.starts, 1)
        r.audio.onPCM?(Data([2, 0])); XCTAssertEqual(r.partner.sent.count, 1)
        await r.session.stop(drain: false)
    }
    func testResourceConflictDoesNotStartOrStopAnotherOwnersAdapters() async throws {
        let r = try Rig(); let lease = try r.activities.acquire(.conversation, resources: [.microphone])
        do { try await r.start(); XCTFail("busy start succeeded") } catch { XCTAssertEqual(error as? VoiceFailure, .busy) }
        XCTAssertEqual(r.audio.starts, 0); XCTAssertEqual(r.audio.stops, 0); XCTAssertEqual(r.glasses.stops, 0)
        XCTAssertTrue(r.activities.owns(lease)); r.activities.release(lease)
    }
    func testImmediateAbortStopsPlaybackBeforeSlowSDKStopBarrier() async throws {
        let r = try Rig(); try await r.start(); r.turn(true, done: false)
        await eventually { r.audio.speakers.first?.1.frames.count == 1 }
        let barrier = Barrier(); r.glasses.stopBarrier = barrier
        let stopping = Task { await r.session.stop(drain: false) }; await eventually { r.glasses.stops == 1 }
        XCTAssertTrue(r.audio.speakers[0].1.stopped); XCTAssertTrue(r.sockets.allSatisfy(\.cancelled))
        r.partner.emit(.source(itemID: "late", text: "Please tell me the way", final: true, language: "en", speakerID: nil))
        XCTAssertEqual(r.session.router.partnerText.heard, "")
        barrier.release(); await stopping.value
    }
    func testImmediateAbortCanEscalateAnAlreadyDrainingStop() async throws {
        let r = try Rig(); try await r.start(); r.partner.finishBarrier = Barrier(); r.wearer.finishBarrier = Barrier()
        let draining = Task { await r.session.stop(drain: true) }; await eventually { r.partner.finishes == 1 }
        await r.session.stop(drain: false); await draining.value
        XCTAssertEqual(r.session.phase, .closed); XCTAssertNil(r.session.failure)
        XCTAssertTrue(r.sockets.allSatisfy(\.cancelled)); XCTAssertEqual(r.audio.stops, 1)
    }
    func testSourceWarningRecoversOnlyWhenSameLaneAdmitsPCM() async throws {
        let r = try Rig(); try await r.start()
        r.wearer.emit(.audio(responseID: "lost", itemID: "oLost", pcm24k: Data([1, 0])))
        r.now = 12_000; r.session.router.advance()
        XCTAssertEqual(r.warnings, [.source(.identityUnresolved)])
        r.turn(false)
        XCTAssertEqual(r.warnings, [.source(.identityUnresolved)])
        r.wearer.emit(.source(itemID: "sGood", text: "안녕하세요", final: true, language: "ko", speakerID: nil))
        XCTAssertEqual(r.warnings.count, 1)
        r.turn(true, id: "good")
        XCTAssertEqual(r.warnings, [.source(.identityUnresolved), .source(.identityRecovered)])
        XCTAssertEqual(r.session.phase, .active)
        await r.session.stop(drain: false)
    }
    func testTwoLaneWarningsKeepRemainingReasonAfterOneRecovers() async throws {
        let r = try Rig(); try await r.start()
        r.wearer.emit(.audio(responseID: "lost", itemID: "oLost", pcm24k: Data([1, 0])))
        r.now = 12_000; r.session.router.advance()
        r.partner.emit(.audio(responseID: "large", itemID: "oLarge", pcm24k: Data(repeating: 0, count: 1_440_002)))
        XCTAssertEqual(r.warnings, [.source(.identityUnresolved), .source(.audioCapacity)])
        r.turn(true, id: "wearerGood")
        XCTAssertEqual(r.warnings.last, .source(.audioCapacity))
        r.turn(false, id: "partnerGood")
        XCTAssertEqual(r.warnings.last, .source(.identityRecovered))
        await r.session.stop(drain: false)
    }
    func testWearerOffRetiresItsWarningWithoutClearingPartnerWarning() async throws {
        let r = try Rig(); try await r.start()
        for socket in [r.partner, r.wearer] {
            socket.emit(.audio(responseID: "large", itemID: "oLarge", pcm24k: Data(repeating: 0, count: 1_440_002)))
        }
        r.session.setWearerEnabled(false)
        XCTAssertEqual(r.warnings, [.source(.audioCapacity), .source(.audioCapacity), .source(.audioCapacity)])
        r.turn(false, id: "newPartner")
        XCTAssertEqual(r.warnings.last, .source(.identityRecovered))
        XCTAssertEqual(r.audio.starts, 1); XCTAssertEqual(r.glasses.starts, 1)
        await r.session.stop(drain: false)
    }
    func testWearerOffReportsRetiredAndOldSocketCannotClearFreshWarning() async throws {
        let r = try Rig(); try await r.start(); let old = r.wearer
        old.emit(.audio(responseID: "large", itemID: "oLarge", pcm24k: Data(repeating: 0, count: 1_440_002)))
        r.session.setWearerEnabled(false)
        XCTAssertEqual(r.warnings.last, .source(.identityRetired))
        r.session.setWearerEnabled(true)
        await eventually { !r.session.wearerConnecting && r.sockets.count == 3 }
        r.wearer.emit(.audio(responseID: "large", itemID: "oLarge", pcm24k: Data(repeating: 0, count: 1_440_002)))
        let count = r.warnings.count
        old.emit(.source(itemID: "s", text: "안녕하세요", final: true, language: "ko", speakerID: nil))
        old.emit(.sourceLinked(sourceID: "s", outputID: "o"))
        old.emit(.audio(responseID: "r", itemID: "o", pcm24k: Data([1, 0])))
        XCTAssertEqual(r.warnings.count, count); XCTAssertEqual(r.warnings.last, .source(.audioCapacity))
        r.turn(true, id: "fresh")
        XCTAssertEqual(r.warnings.last, .source(.identityRecovered))
        await r.session.stop(drain: false)
    }
    func testReentrantLaneSwitchDuringSourceDeliveryDiscardsOldRecovery() async throws {
        let r = try Rig(); try await r.start()
        let router = r.session.router; let old = router.wearerEpoch.token
        router.receive(wearer: true, token: old, event: .sourceLinked(sourceID: "s", outputID: "o"))
        router.receive(wearer: true, token: old, event: .audio(responseID: "r", itemID: "o", pcm24k: Data([1, 0])))
        var switched = false
        r.session.onChange = {
            guard !switched else { return }; switched = true
            _ = router.setWearerEnabled(false); _ = router.setWearerEnabled(true)
            router.receive(wearer: true, token: router.wearerEpoch.token,
                event: .audio(responseID: "large", itemID: "oLarge", pcm24k: Data(repeating: 0, count: 1_440_002)))
        }
        router.receive(wearer: true, token: old, event: .source(itemID: "s", text: "안녕하세요", final: true, language: "ko", speakerID: nil))
        XCTAssertTrue(switched); XCTAssertEqual(r.warnings, [.source(.audioCapacity)])
        XCTAssertTrue(r.audio.speakers.isEmpty)
        r.session.onChange = nil; await r.session.stop(drain: false)
    }
    func testStoppedSessionDropsLateWarningsAndRecovery() async throws {
        let r = try Rig(); try await r.start()
        r.partner.emit(.audio(responseID: "lost", itemID: "oLost", pcm24k: Data([1, 0])))
        await r.session.stop(drain: false)
        r.now = 12_000; r.session.router.advance()
        r.turn(false, id: "late")
        r.wearer.emit(.audio(responseID: "large", itemID: "oLarge", pcm24k: Data(repeating: 0, count: 1_440_002)))
        XCTAssertTrue(r.warnings.isEmpty)
    }
    func testGracefulDrainDoesNotPublishNewSourceWarningsOrRecovery() async throws {
        let r = try Rig(); try await r.start()
        r.partner.emit(.audio(responseID: "large", itemID: "oLarge", pcm24k: Data(repeating: 0, count: 1_440_002)))
        XCTAssertEqual(r.warnings, [.source(.audioCapacity)])
        let barrier = Barrier(); r.partner.finishBarrier = barrier
        let stopping = Task { await r.session.stop(drain: true) }
        await eventually { r.partner.finishes == 1 }
        r.turn(false, id: "drained")
        r.partner.emit(.audio(responseID: "tooLarge", itemID: "oTooLarge", pcm24k: Data(repeating: 0, count: 1_440_002)))
        XCTAssertEqual(r.warnings, [.source(.audioCapacity)])
        barrier.release(); await stopping.value
        XCTAssertEqual(r.session.phase, .closed); XCTAssertNil(r.session.failure)
    }
    func testReentrantRetirementReenableKeepsNewestPartnerAdmissionPolicy() async throws {
        let r = try Rig(); try await r.start(); let router = r.session.router
        r.wearer.emit(.audio(responseID: "large", itemID: "oLarge", pcm24k: Data(repeating: 0, count: 1_440_002)))
        r.session.onWarning = { warning in
            r.warnings.append(warning)
            if warning == .source(.identityRetired) { _ = router.setWearerEnabled(true) }
        }
        _ = router.setWearerEnabled(false)
        XCTAssertTrue(router.wearerEpoch.enabled)
        r.partner.emit(.source(itemID: "s", text: "Please help me", final: false, language: nil, speakerID: nil))
        r.partner.emit(.sourceLinked(sourceID: "s", outputID: "o"))
        r.partner.emit(.audio(responseID: "r", itemID: "o", pcm24k: Data([2, 0])))
        r.partner.emit(.translated(responseID: "r", itemID: "o", text: "안녕하세요", final: true, audioTranscript: true, speakerID: nil))
        r.partner.emit(.responseDone(responseID: "r", status: .completed))
        await eventually { r.audio.speakers.contains { $0.0 == .glasses && $0.1.frames.count == 1 } }
        r.session.onWarning = nil; await r.session.stop(drain: false)
    }
}
