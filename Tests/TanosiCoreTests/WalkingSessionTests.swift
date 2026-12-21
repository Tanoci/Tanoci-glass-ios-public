import XCTest
@testable import TanosiCore

@MainActor final class WalkingSessionTests: XCTestCase {
    @MainActor private final class Clock { var time: Int64 = 1_000 }
    @MainActor private final class GPS: WalkingLocationTracking {
        var fix: (@MainActor (WalkingFix) -> Void)?
        var failure: (@MainActor (NavigationFailure) -> Void)?
        var starts = 0, stops = 0
        var denied = false
        func start(onFix: @escaping @MainActor (WalkingFix) -> Void, onFailure: @escaping @MainActor (NavigationFailure) -> Void) throws {
            starts += 1; fix = onFix; failure = onFailure; try validate()
        }
        func validate() throws { if denied { throw NavigationFailure.locationDenied } }
        // Deliberately retain callbacks to model uncooperative late native events.
        func stop() { stops += 1 }
    }
    @MainActor private final class Speaker: WalkingSpeaking {
        var onFailure: (@MainActor () -> Void)?
        var texts: [String] = []
var preparedTexts: [String] = []
var preparedPlaybackTexts: [String] = []
        var callbacks: [@MainActor () -> Void] = []
        var stops = 0, closes = 0
        var holdClose = false
        var closeContinuation: CheckedContinuation<Void, Never>?
        func speakLatest(_ text: String, completion: @escaping @MainActor () -> Void) { texts.append(text); callbacks.append(completion) }
func prepareLatest(_ text: String) { preparedTexts.append(text) }
func speakPreparedLatest(_ text: String, completion: @escaping @MainActor () -> Void) {
preparedPlaybackTexts.append(text); speakLatest(text, completion: completion)
}
        func stop() { stops += 1 }
        func close() async {
            closes += 1
            if holdClose { await withCheckedContinuation { closeContinuation = $0 } }
        }
        func release() { holdClose = false; let callback = closeContinuation; closeContinuation = nil; callback?.resume() }
    }
    @MainActor private final class LandmarkSearch: NavigationLandmarkSearching {
        var pending: CheckedContinuation<[PlaceCandidate], Error>?
        func search(anchor: NavigationPoint, category: String) async throws -> [PlaceCandidate] {
            try await withCheckedThrowingContinuation { pending = $0 }
        }
        func complete() {
            let callback = pending; pending = nil
            callback?.resume(returning: [PlaceCandidate(id: "100", name: "CU 합성지점", address: "합성 도로 1", latitude: 37.50004, longitude: 127.00004)])
        }
    }
    private struct Fixture {
        let clock: Clock, gps: GPS, speaker: Speaker, session: WalkingGuidanceSession
    }
    private func point(_ north: Double) -> NavigationPoint {
        try! NavigationPoint(latitude: 37.5 + WalkingMath.degrees(north / WalkingMath.earth), longitude: 127)
    }
    private func make(length: Double = 100, destinationGap: Double = 0, landmarkSearch: (any NavigationLandmarkSearching)? = nil) -> Fixture {
        let clock = Clock(), gps = GPS(), speaker = Speaker(), end = point(length)
        let route = NavigationRoute(mode: .walk, totalDistanceMeters: Int(length), totalTimeSeconds: 60,
            steps: [NavigationStep(guidance: landmarkSearch == nil ? "직진하세요." : "우회전하세요.", kind: .walking, distanceMeters: Int(length), timeSeconds: 60,
                points: [point(0), end], stops: [], vehicles: [])], landingURL: nil, transfers: nil, fareWon: nil)
        let destination = point(length + destinationGap)
        let place = PlaceCandidate(id: "test", name: "합성 목적지", address: "합성 주소", latitude: destination.latitude, longitude: destination.longitude)
        return Fixture(clock: clock, gps: gps, speaker: speaker,
            session: WalkingGuidanceSession(route: route, destination: place, location: gps, speaker: speaker, landmarkSearch: landmarkSearch, now: { clock.time }))
    }
    private func feed(_ f: Fixture, north: Double, time: Int64, accuracy: Double = 4) {
        f.clock.time = time; f.gps.fix?(WalkingFix(point: point(north), accuracyMeters: accuracy, elapsedMilliseconds: time))
    }
    private func arrive(_ f: Fixture) {
        feed(f, north: 0, time: 1_000)
        for north in stride(from: 10, through: 100, by: 10) { feed(f, north: Double(north), time: Int64(1_000 + north * 500)) }
        feed(f, north: 100, time: 52_000)
    }
    private func finish(_ f: Fixture) async { f.session.stop(); await f.session.waitUntilStopped() }
    func testSessionStartsOnlyOnceAndSpeaksOpeningBeforeFix() async {
        let f = make(); f.session.start(); f.session.start()
        XCTAssertEqual(f.gps.starts, 1); XCTAssertEqual(f.session.phase, .running)
        XCTAssertEqual(f.speaker.texts, ["안내를 시작합니다."])
        await finish(f); f.session.start(); XCTAssertEqual(f.gps.starts, 1)
    }
    func testPreparedGreetingPlaysBeforePreparedRouteBriefing() async {
        let f = make()
        let briefingSpeaker = Speaker()
        let session = WalkingGuidanceSession(route: f.session.route, destination: f.session.destination,
                                             location: f.gps, speaker: f.speaker,
                                             initialBriefingSpeaker: briefingSpeaker, now: { f.clock.time })
        session.start(routeBriefingAlreadyPrepared: true)
        XCTAssertEqual(f.speaker.preparedPlaybackTexts, ["안내를 시작합니다."])
        XCTAssertTrue(briefingSpeaker.texts.isEmpty)
        f.speaker.callbacks[0]()
        XCTAssertEqual(briefingSpeaker.preparedPlaybackTexts,
                       [WalkOnRouteBriefing.text(for: session.route, destinationName: session.destination.name)])
        session.stop()
        await session.waitUntilStopped()
    }
func testRouteBriefingIsPreparedWhileOpeningIsAlreadyPlaying() async {
let f = make()
        let briefing = WalkOnRouteBriefing.text(for: f.session.route, destinationName: "합성 목적지")
f.session.start(initialGreetingAlreadySpoken: true)
XCTAssertEqual(f.speaker.preparedTexts, [briefing])
XCTAssertTrue(f.speaker.texts.isEmpty)
f.session.continueInitialBriefing()
        f.session.continueInitialBriefing()
XCTAssertEqual(f.speaker.preparedPlaybackTexts, [briefing])
XCTAssertEqual(f.speaker.texts, [briefing])
await finish(f)
}
    func testExternallyPlayingCombinedBriefingIsNotSpokenTwice() async {
        let f = make()
        f.session.start(initialGreetingAlreadySpoken: true, initialBriefingAlreadyPlaying: true)
        XCTAssertTrue(f.speaker.texts.isEmpty)
        XCTAssertTrue(f.speaker.preparedTexts.isEmpty)
        f.session.completeInitialBriefing()
        XCTAssertTrue(f.speaker.texts.isEmpty)
        await finish(f)
    }
    func testOpeningCompletesBeforeRouteBriefingAndLiveDirection() async {
        let f = make()
        f.session.start()
        feed(f, north: 0, time: 1_000)
        XCTAssertEqual(f.speaker.texts, ["안내를 시작합니다."])
        f.speaker.callbacks[0]()
        XCTAssertEqual(f.speaker.texts[1], WalkOnRouteBriefing.text(for: f.session.route, destinationName: "합성 목적지"))
        f.speaker.callbacks[1]()
        XCTAssertEqual(f.speaker.texts.last, "도보 안내를 시작해요. 경로 안내: 직진하세요.")
        await finish(f)
    }
    func testFirstRouteAnnouncementWaitsForOpeningAndRouteBriefing() async {
        let f = make()
        f.session.start()
        feed(f, north: 0, time: 1_000)
        feed(f, north: 10, time: 6_000)
        XCTAssertEqual(f.speaker.texts, ["안내를 시작합니다."])
        f.speaker.callbacks[0]()
        XCTAssertEqual(f.speaker.texts[1], WalkOnRouteBriefing.text(for: f.session.route, destinationName: "합성 목적지"))
        f.speaker.callbacks[1]()
        XCTAssertEqual(f.speaker.texts.last, "도보 안내를 시작해요. 경로 안내: 직진하세요.")
        await finish(f)
    }
    func testUncertainFirstFixDoesNotInterruptOpeningBriefing() async {
        let f = make()
        f.session.start()
        feed(f, north: 0, time: 1_000, accuracy: 100)
        XCTAssertEqual(f.speaker.texts, ["안내를 시작합니다."])
        f.speaker.callbacks[0]()
        XCTAssertEqual(f.speaker.texts[1], WalkOnRouteBriefing.text(for: f.session.route, destinationName: "합성 목적지"))
        await finish(f)
    }
    func testFailedPreparedBriefingRetriesThroughGreetingSpeaker() async {
        let f = make(), briefingSpeaker = Speaker()
        let session = WalkingGuidanceSession(route: f.session.route, destination: f.session.destination,
            location: f.gps, speaker: f.speaker, initialBriefingSpeaker: briefingSpeaker,
            now: { f.clock.time })
        session.start()
        f.speaker.callbacks[0]()
        XCTAssertEqual(briefingSpeaker.preparedPlaybackTexts.count, 1)
        briefingSpeaker.onFailure?()
        XCTAssertEqual(f.speaker.texts.last,
            WalkOnRouteBriefing.text(for: session.route, destinationName: session.destination.name))
        session.stop(); await session.waitUntilStopped()
    }
    func testExternallyPrewarmedBriefingIsReusedAfterOpening() async {
        let f = make()
        let briefing = WalkOnRouteBriefing.text(for: f.session.route, destinationName: "합성 목적지")
        f.speaker.prepareLatest(briefing)
        f.session.start(initialGreetingAlreadySpoken: true, routeBriefingAlreadyPrepared: true)
        XCTAssertEqual(f.speaker.preparedTexts, [briefing])
        f.session.continueInitialBriefing()
        XCTAssertEqual(f.speaker.preparedPlaybackTexts, [briefing])
        await finish(f)
    }
    func testStoppedWalkCannotContinueOpeningBriefing() async {
        let f = make()
        f.session.start()
        await finish(f)
        f.speaker.callbacks[0]()
        XCTAssertEqual(f.speaker.texts, ["안내를 시작합니다."])
    }
    func testInvalidGeometryNeverStartsTrackingOrSpeaking() async {
        let f = make(length: 3); f.session.start(); await f.session.waitUntilStopped()
        XCTAssertEqual(f.gps.starts, 0); XCTAssertTrue(f.speaker.texts.isEmpty); XCTAssertEqual(f.session.phase, .finished)
        XCTAssertNotNil(f.session.message)
    }
    func testStartPermissionFailureRetiresAllResources() async {
        let f = make(); f.gps.denied = true; f.session.start(); await f.session.waitUntilStopped()
        XCTAssertEqual(f.session.message, NavigationFailure.locationDenied.message)
        XCTAssertEqual(f.speaker.closes, 1); XCTAssertGreaterThan(f.gps.stops, 0)
    }
    func testNoFixTimeoutUsesSixtySecondsAndNoInventedSample() async {
        let f = make(); f.session.start(); f.clock.time = 60_999; f.session.checkFreshness()
        XCTAssertEqual(f.session.phase, .running)
        f.clock.time = 61_000; f.session.checkFreshness(); await f.session.waitUntilStopped()
        XCTAssertEqual(f.session.phase, .finished); XCTAssertNil(f.session.lastFix)
        XCTAssertEqual(f.speaker.texts, ["안내를 시작합니다."])
    }
    func testStaleFixCancelsDirectionAndWarnsOnlyOnce() async {
        let f = make(); f.session.start(); feed(f, north: 0, time: 1_000)
        f.speaker.callbacks[0]()
        f.speaker.callbacks[1]()
        let previousStops = f.speaker.stops
        f.clock.time = 11_001; f.session.checkFreshness()
        XCTAssertTrue(f.session.guidance.uncertain); XCTAssertEqual(f.speaker.stops, previousStops + 1)
        XCTAssertEqual(f.speaker.texts.last, WalkingGuidanceEngine.inaccurateFix)
        let count = f.speaker.texts.count; f.clock.time = 14_001; f.session.checkFreshness()
        XCTAssertEqual(f.speaker.texts.count, count); await finish(f)
    }
    func testRepeatUsesFreshCurrentInstructionAndStaleRepeatOnlyWarns() async {
        let f = make(); f.session.start(); feed(f, north: 0, time: 1_000)
        f.session.repeatInstruction(); XCTAssertEqual(f.speaker.texts.last, f.session.guidance.instruction)
        f.clock.time = 11_001; f.session.repeatInstruction()
        XCTAssertEqual(f.speaker.texts.last, WalkingGuidanceEngine.inaccurateFix)
        let count = f.speaker.texts.count; f.session.repeatInstruction(); XCTAssertEqual(f.speaker.texts.count, count)
        await finish(f)
    }
    func testMuteStopsOutputAndPreventsRepeatWithoutStoppingGPS() async {
        let f = make(); f.session.start(); feed(f, north: 0, time: 1_000)
        f.session.setMuted(true); let count = f.speaker.texts.count
        f.session.repeatInstruction(); feed(f, north: 10, time: 6_000)
        XCTAssertEqual(f.speaker.texts.count, count); XCTAssertEqual(f.gps.stops, 0)
        f.session.setMuted(false); f.session.repeatInstruction(); XCTAssertEqual(f.speaker.texts.count, count + 1)
        await finish(f)
    }
    func testLateFixAndFailureAfterStopCannotMutateSession() async {
        let f = make(); f.session.start(); feed(f, north: 0, time: 1_000); await finish(f)
        let state = f.session.guidance, count = f.speaker.texts.count
        feed(f, north: 90, time: 5_000); f.gps.failure?(.locationDenied)
        XCTAssertEqual(f.session.guidance, state); XCTAssertNil(f.session.message); XCTAssertEqual(f.speaker.texts.count, count)
    }
    func testRevokedPermissionIsDetectedByWatchdog() async {
        let f = make(); f.session.start(); feed(f, north: 0, time: 1_000)
        f.gps.denied = true; f.session.checkFreshness(); await f.session.waitUntilStopped()
        XCTAssertEqual(f.session.phase, .finished); XCTAssertEqual(f.session.message, NavigationFailure.locationDenied.message)
    }
    func testArrivalStopsGPSBeforeTerminalSpeechAndFinishesAfterReceipt() async {
        let f = make(); f.session.start(); arrive(f)
        XCTAssertEqual(f.session.phase, .arriving); XCTAssertEqual(f.gps.stops, 1)
        XCTAssertTrue(f.speaker.texts.last!.contains("목적지 부근")); XCTAssertEqual(f.speaker.closes, 0)
        f.speaker.callbacks.last?(); await f.session.waitUntilStopped(); XCTAssertEqual(f.session.phase, .finished)
        XCTAssertTrue(f.session.guidance.arrived)
    }
    func testArrivalDeadlineFinishesWhenSpeakerNeverAcknowledges() async {
        let f = make(); f.session.start(); arrive(f)
        f.clock.time = 63_999; f.session.checkFreshness(); XCTAssertEqual(f.session.phase, .arriving)
        f.clock.time = 64_000; f.session.checkFreshness(); await f.session.waitUntilStopped()
        XCTAssertEqual(f.session.phase, .finished); XCTAssertTrue(f.session.guidance.arrived)
    }
    func testMutedArrivalFinishesWithoutTerminalSpeech() async {
        let f = make(); f.session.start(); f.session.setMuted(true); arrive(f); await f.session.waitUntilStopped()
        XCTAssertEqual(f.session.phase, .finished); XCTAssertEqual(f.speaker.texts, ["안내를 시작합니다."])
    }
    func testRouteEndRemainsDistinctFromDestinationArrival() async {
        let f = make(destinationGap: 50); f.session.start(); arrive(f)
        XCTAssertTrue(f.session.guidance.routeEndReached); XCTAssertFalse(f.session.guidance.arrived)
        XCTAssertTrue(f.speaker.texts.last!.contains("직선거리")); await finish(f)
    }
    func testAudioFailureKeepsVisualGPSButDisablesSpeechAndFinishesArrival() async {
        let f = make(); f.session.start(); f.speaker.onFailure?(); arrive(f)
        await f.session.waitUntilStopped()
        XCTAssertEqual(f.session.phase, .finished); XCTAssertTrue(f.session.guidance.arrived)
        XCTAssertEqual(f.speaker.texts, ["안내를 시작합니다."]); XCTAssertNotNil(f.session.message)
    }
    func testStoppingWaitsForPhysicalRetirementAndIsIdempotent() async {
        let f = make(); f.speaker.holdClose = true; f.session.start(); f.session.stop(); f.session.stop()
        for _ in 0..<100 where f.speaker.closeContinuation == nil { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertNotNil(f.speaker.closeContinuation); XCTAssertEqual(f.session.phase, .stopping); XCTAssertEqual(f.speaker.closes, 1)
        f.session.start(); XCTAssertEqual(f.gps.starts, 1)
        f.speaker.release(); await f.session.waitUntilStopped(); XCTAssertEqual(f.session.phase, .finished)
    }
    func testOldArrivalReceiptCannotFinishDifferentSession() async {
        let old = make(); old.session.start(); arrive(old); let callback = old.speaker.callbacks.last
        await finish(old)
        let fresh = make(); fresh.session.start(); callback?()
        XCTAssertEqual(fresh.session.phase, .running); XCTAssertEqual(fresh.gps.stops, 0); await finish(fresh)
    }
    func testCoarseNewFixDoesNotReplaceRecentPreciseFixButEventuallyPauses() async {
        let f = make(); f.session.start(); feed(f, north: 0, time: 1_000)
        feed(f, north: 80, time: 2_000, accuracy: 50); XCTAssertEqual(f.session.lastFix?.elapsedMilliseconds, 1_000)
        feed(f, north: 80, time: 7_000, accuracy: 50); XCTAssertEqual(f.session.lastFix?.elapsedMilliseconds, 7_000)
        XCTAssertEqual(f.session.displayFix?.elapsedMilliseconds, 1_000)
        XCTAssertTrue(f.session.guidance.uncertain); await finish(f)
    }
    func testLocationFailureDuringArrivalCannotReplaceTerminalMessage() async {
        let f = make(); f.session.start(); arrive(f); f.gps.failure?(.locationUnavailable)
        XCTAssertEqual(f.session.phase, .arriving); XCTAssertNil(f.session.message)
        f.session.setMuted(true); await f.session.waitUntilStopped(); XCTAssertTrue(f.session.guidance.arrived)
    }
    func testNotificationStopRequiresExactSessionIdentity() async {
        let old = make(), current = make(); old.session.start(); current.session.start()
        XCTAssertFalse(current.session.handleControl(WalkingControlAction.stop.rawValue, sessionID: old.session.id))
        XCTAssertEqual(current.session.phase, .running)
        XCTAssertTrue(current.session.handleControl(WalkingControlAction.stop.rawValue, sessionID: current.session.id))
        await current.session.waitUntilStopped(); XCTAssertEqual(current.session.phase, .finished); await finish(old)
    }
    func testNotificationControlsCannotStartIdleOrRetiredWalk() async {
        let f = make()
        for action in [WalkingControlAction.stop, .toggleMute, .repeatInstruction] {
            XCTAssertFalse(f.session.handleControl(action.rawValue, sessionID: f.session.id))
        }
        XCTAssertEqual(f.gps.starts, 0); f.session.start(); await finish(f)
        for action in [WalkingControlAction.stop, .toggleMute, .repeatInstruction] {
            XCTAssertFalse(f.session.handleControl(action.rawValue, sessionID: f.session.id))
        }
        XCTAssertEqual(f.gps.starts, 1); XCTAssertEqual(f.session.phase, .finished)
    }
    func testNotificationMuteAndRepeatRespectExistingFreshnessAndMuteRules() async {
        let f = make(); f.session.start(); feed(f, north: 0, time: 1_000)
        XCTAssertTrue(f.session.handleControl(WalkingControlAction.toggleMute.rawValue, sessionID: f.session.id))
        XCTAssertTrue(f.session.muted); let count = f.speaker.texts.count
        XCTAssertTrue(f.session.handleControl(WalkingControlAction.repeatInstruction.rawValue, sessionID: f.session.id))
        XCTAssertEqual(f.speaker.texts.count, count)
        f.session.handleControl(WalkingControlAction.toggleMute.rawValue, sessionID: f.session.id)
        f.clock.time = 11_001; f.session.handleControl(WalkingControlAction.repeatInstruction.rawValue, sessionID: f.session.id)
        XCTAssertEqual(f.speaker.texts.last, WalkingGuidanceEngine.inaccurateFix); await finish(f)
    }
    func testUnknownNotificationActionCannotAffectCurrentWalk() async {
        let f = make(); f.session.start()
        for action in ["", "stop", "tanoci.walking.start", "tanoci.walking.stop\n"] {
            XCTAssertFalse(f.session.handleControl(action, sessionID: f.session.id))
        }
        XCTAssertEqual(f.session.phase, .running); XCTAssertFalse(f.session.muted)
        XCTAssertEqual(f.speaker.texts, ["안내를 시작합니다."])
        await finish(f)
    }
    func testNotificationMuteDuringArrivalFinishesWithoutReplayingSpeech() async {
        let f = make(); f.session.start(); arrive(f); let count = f.speaker.texts.count
        XCTAssertTrue(f.session.handleControl(WalkingControlAction.toggleMute.rawValue, sessionID: f.session.id))
        await f.session.waitUntilStopped(); XCTAssertEqual(f.session.phase, .finished); XCTAssertEqual(f.speaker.texts.count, count)
    }
    func testRepeatedStopNotificationCannotBypassPhysicalRetirement() async {
        let f = make(); f.speaker.holdClose = true; f.session.start()
        XCTAssertTrue(f.session.handleControl(WalkingControlAction.stop.rawValue, sessionID: f.session.id))
        for _ in 0..<100 where f.speaker.closeContinuation == nil { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertNotNil(f.speaker.closeContinuation)
        XCTAssertFalse(f.session.handleControl(WalkingControlAction.stop.rawValue, sessionID: f.session.id))
        XCTAssertEqual(f.session.phase, .stopping); XCTAssertEqual(f.speaker.closes, 1)
        f.speaker.release(); await f.session.waitUntilStopped()
    }
    func testLandmarkLookupDoesNotDelayGPSAndCompletionDoesNotReplaySpeech() async {
        let search = LandmarkSearch(), f = make(landmarkSearch: search)
        let briefing = WalkOnRouteBriefing.text(for: f.session.route, destinationName: f.session.destination.name)
        f.session.start(initialGreetingAlreadySpoken: true); feed(f, north: 0, time: 1_000)
        XCTAssertFalse(f.session.guidance.uncertain); XCTAssertEqual(f.speaker.preparedTexts, [briefing])
        for _ in 0..<1_000 where search.pending == nil { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertNotNil(search.pending); search.complete()
        for _ in 0..<1_000 where f.session.landmarks.isEmpty { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(f.session.landmarks[0]?.name,"CU 합성지점")
        XCTAssertEqual(f.speaker.preparedTexts, [briefing]); XCTAssertTrue(f.speaker.texts.isEmpty)
        f.session.continueInitialBriefing()
        XCTAssertEqual(f.speaker.preparedPlaybackTexts, [briefing])
        XCTAssertNil(f.session.guidance.announcement); await finish(f)
    }
func testMapPlacesUseCurrentGPSWhenBrokerHasNoLandmark() async {
let f = make(); f.session.start()
feed(f, north: 0, time: 1_000)
let place = PlaceCandidate(id: "100", name: "우지커피 다산테스트점", address: "합성 도로 1",
                           latitude: 37.50004, longitude: 127.00004)
f.session.receiveMapNearbyPlaces([place], searchedAt: point(0))
XCTAssertEqual(f.session.landmarks[0], place)
await finish(f)
}
    func testStoppedSessionRejectsUncooperativeLandmarkResult() async {
        let search = LandmarkSearch(), f = make(landmarkSearch: search); f.session.start()
        feed(f, north: 0, time: 1_000)
        for _ in 0..<1_000 where search.pending == nil { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertNotNil(search.pending); await finish(f); search.complete(); try? await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertTrue(f.session.landmarks.isEmpty); XCTAssertNil(f.session.landmarkStatus); XCTAssertEqual(f.session.phase,.finished)
    }
    func testArrivalInvalidatesPendingLandmarkWithoutReplacingTerminalGuidance() async {
        let search = LandmarkSearch(), f = make(landmarkSearch: search); f.session.start()
        feed(f, north: 0, time: 1_000)
        for _ in 0..<1_000 where search.pending == nil { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertNotNil(search.pending); arrive(f); let terminal = f.session.guidance
        search.complete(); try? await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertEqual(f.session.guidance,terminal); XCTAssertTrue(f.session.landmarks.isEmpty); XCTAssertNil(f.session.landmarkStatus); await finish(f)
    }
}
