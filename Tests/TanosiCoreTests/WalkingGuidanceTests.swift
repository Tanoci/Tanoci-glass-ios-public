import XCTest
@testable import TanosiCore

final class WalkingGuidanceTests: XCTestCase {
    func testWalkingDiagramNorthUpAspectAndMinimumBoundsMatchAndroid() {
        XCTAssertNil(WalkingDiagramProjection(points: []))
        let south = point(0, 0), north = point(0, 100), east = point(100, 0)
        let projection = WalkingDiagramProjection(points: [south, north, east])!
        XCTAssertEqual(projection.project(north).y, 0, accuracy: 0.001)
        XCTAssertGreaterThan(projection.project(south).y, 99)
        XCTAssertGreaterThan(projection.project(east).x, 99)
        XCTAssertEqual(WalkingDiagramProjection(points: [south, north])!.width, 20)
        XCTAssertEqual(WalkingDiagramProjection(points: [south, east])!.height, 20)
    }
    private func point(_ east: Double, _ north: Double) -> NavigationPoint {
        try! NavigationPoint(latitude: 37.5 + WalkingMath.degrees(north / WalkingMath.earth),
            longitude: 127 + WalkingMath.degrees(east / (WalkingMath.earth * cos(WalkingMath.radians(37.5)))))
    }
    private func place(_ point: NavigationPoint, name: String = "합성 목적지") -> PlaceCandidate {
        PlaceCandidate(id: "synthetic", name: name, address: "합성 주소", latitude: point.latitude, longitude: point.longitude)
    }
    private func step(_ points: [NavigationPoint], text: String = "경로를 따라 이동하세요.", distance: Int = 100, kind: NavigationStepKind = .walking) -> NavigationStep {
        NavigationStep(guidance: text, kind: kind, distanceMeters: distance, timeSeconds: 60, points: points, stops: [], vehicles: [])
    }
    private func route(_ steps: [NavigationStep], mode: TravelMode = .walk) -> NavigationRoute {
        NavigationRoute(mode: mode, totalDistanceMeters: 1_000, totalTimeSeconds: 600, steps: steps, landingURL: nil, transfers: nil, fareWon: nil)
    }
    private func straight(_ length: Double = 100, text: String = "경로를 따라 이동하세요.") -> NavigationRoute {
        route([step([point(0, 0), point(0, length)], text: text)])
    }
    private func engine(_ route: NavigationRoute? = nil, gap: Double = 0, labels: [Int: PlaceCandidate] = [:]) -> WalkingGuidanceEngine {
        let r = route ?? straight()
        return WalkingGuidanceEngine(route: r, destination: gap == 0 ? place(r.steps.last!.points.last!) : place(point(0, 100 + gap)), landmarks: labels)
    }
    private func fix(_ east: Double, _ north: Double, _ time: Int64, accuracy: Double = 4) -> WalkingFix {
        WalkingFix(point: point(east, north), accuracyMeters: accuracy, elapsedMilliseconds: time)
    }
    @discardableResult private func feed(_ e: WalkingGuidanceEngine, _ east: Double, _ north: Double, _ time: Int64, accuracy: Double = 4) -> WalkingGuidanceState {
        e.consume(fix(east, north, time, accuracy: accuracy), nowMilliseconds: time)
    }
    private func approachEnd(_ e: WalkingGuidanceEngine) {
        feed(e, 0, 0, 1_000)
        for north in stride(from: 10, through: 100, by: 10) { feed(e, 0, Double(north), Int64(1_000 + north * 500)) }
    }
    func testWalkingShapeStartsUncertainAndUsesGeometryInsteadOfDeclaredDistance() {
        let e = engine(); XCTAssertTrue(e.isRouteUsable); XCTAssertTrue(e.state.uncertain); XCTAssertNil(e.state.stepIndex)
        let state = feed(e, 0, 0, 1_000)
        XCTAssertFalse(state.uncertain); XCTAssertTrue((99...101).contains(state.remainingDistanceMeters!)); XCTAssertNotNil(state.announcement)
    }
    func testWalkingGeometryRejectsMissingDisconnectedZeroTransitAndNonWalking() {
        let cases: [(NavigationRoute, WalkingGeometryReason)] = [
            (route([]), .invalidStepCount), (route([step([])]), .emptyStep),
            (route([step([point(0, 0)])]), .missingMovementPath),
            (route([step([point(0, 0), point(0, 30)]), step([point(100, 30), point(100, 60)])]), .disconnectedSteps),
            (route([step([point(0, 0), point(0, 0)], distance: 0)]), .noMovementGeometry),
            (route([step([point(0, 0), point(0, 100)])], mode: .transit), .notWalking),
            (route([step([point(0, 0), point(0, 100)], kind: .bus)]), .nonWalkingStep),
            (straight(3), .lengthOutOfRange)]
        for (r, reason) in cases {
            let e = WalkingGuidanceEngine(route: r, destination: place(point(0, 100)))
            XCTAssertEqual(e.diagnostic.reason, reason); XCTAssertFalse(e.isRouteUsable)
            XCTAssertFalse(feed(e, 0, 0, 1_000).arrived)
        }
    }
    func testWalkingGeometryUsesOriginalStepAndPointLimitsAndFirstFailureIndex() {
        let tooManySteps = route(Array(repeating: step([point(0, 0), point(0, 100)]), count: 513))
        XCTAssertEqual(WalkingGeometryPolicy.inspect(tooManySteps, destination: place(point(0, 100))).reason, .invalidStepCount)
        let tooManyPoints = route([step(Array(repeating: point(0, 0), count: 50_001))])
        XCTAssertEqual(WalkingGeometryPolicy.inspect(tooManyPoints, destination: place(point(0, 100))).reason, .tooManyPoints)
        let missing = route([step([point(0, 0), point(0, 10)]), step([]), step([point(0, 100)])])
        let d = WalkingGeometryPolicy.inspect(missing, destination: place(point(0, 100)))
        XCTAssertEqual(d.reason, .emptyStep); XCTAssertEqual(d.firstFailureStepIndex, 1)
        XCTAssertEqual(d.emptyStepCount, 1); XCTAssertEqual(d.singlePointMovingStepCount, 1)
    }
    func testWalkingEndpointGapDoesNotExtendPathAndRejectsOverTwoHundredFiftyMeters() {
        for gap in [30.1, 50.5, 99.5, 100.0, 150, 249, 250] {
            let e = engine(gap: gap); XCTAssertTrue(e.isRouteUsable)
            XCTAssertTrue((99...101).contains(feed(e, 0, 0, 1_000).remainingDistanceMeters!))
        }
        for gap in [250.01, 251, 300] { XCTAssertEqual(engine(gap: gap).diagnostic.reason, .destinationTooFar) }
    }
    func testWalkingInvalidAndStaleFixesCannotAdvanceOrAnnounceRepeatedly() {
        let e = engine(); feed(e, 0, 0, 1_000)
        let cases: [(WalkingFix, Int64)] = [(fix(0, 80, 1_000), 11_001), (fix(0, 80, 5_000), 4_999),
            (fix(0, 80, 2_000, accuracy: 50.1), 2_000), (fix(0, 80, 3_000, accuracy: 0), 3_000),
            (fix(0, 80, 4_000, accuracy: .nan), 4_000), (fix(0, 80, -1), 4_000)]
        for (index, pair) in cases.enumerated() {
            let s = e.consume(pair.0, nowMilliseconds: pair.1)
            XCTAssertTrue(s.uncertain); XCTAssertEqual(s.progressMeters, 0, accuracy: 0.1); XCTAssertFalse(s.arrived)
            if index > 0 { XCTAssertNil(s.announcement) }
        }
        let exact = engine().consume(fix(0, 0, 1_000, accuracy: 25), nowMilliseconds: 11_000)
        XCTAssertFalse(exact.uncertain)
    }
    func testModerateGPSAccuracyKeepsApproximateDistanceWithoutSpeakingTurns() {
        let e = engine(straight(200))
        let approximate = feed(e, 0, 0, 1_000, accuracy: 35)
        XCTAssertTrue(approximate.uncertain)
        XCTAssertNotNil(approximate.nextInstructionDistanceMeters)
        XCTAssertNil(approximate.instruction)
        XCTAssertNil(approximate.announcement)
        let precise = feed(e, 0, 2, 2_000, accuracy: 5)
        XCTAssertFalse(precise.uncertain)
        XCTAssertNotNil(precise.announcement)
    }
    func testCoarseGPSShowsApproximateDistanceWithoutAdvancingRouteOrSpeaking() {
        let e = engine(straight(200))
        let state = feed(e, 0, 0, 1_000, accuracy: 70)
        XCTAssertTrue(state.uncertain)
        XCTAssertEqual(state.stepIndex, 0)
        XCTAssertTrue((198...202).contains(state.nextInstructionDistanceMeters ?? -1))
        XCTAssertEqual(state.progressMeters, 0)
        XCTAssertNil(state.instruction)
    }
    func testWalkingDuplicateAndReorderedSamplesDoNotReplayOrAdvance() {
        let e = engine(); XCTAssertNotNil(feed(e, 0, 0, 2_000).announcement)
        XCTAssertNil(feed(e, 0, 20, 2_000).announcement)
        let old = e.consume(fix(0, 20, 1_000), nowMilliseconds: 2_100)
        XCTAssertNil(old.announcement); XCTAssertEqual(old.progressMeters, 0, accuracy: 0.1)
        XCTAssertTrue(e.consume(fix(0, 0, 2_000), nowMilliseconds: 12_001).uncertain)
    }
    func testWalkingNoiseIsMonotonicButRealRetreatWithholdsTurnCue() {
        let e = engine(); feed(e, 0, 0, 1_000)
        let forward = feed(e, 0, 10, 6_000); let noise = feed(e, 1, 7, 7_000)
        XCTAssertEqual(noise.progressMeters, forward.progressMeters, accuracy: 0.01); XCTAssertFalse(noise.uncertain)
        for north in stride(from: 20, through: 80, by: 10) { feed(e, 0, Double(north), Int64(1_000 + north * 500)) }
        let before = e.state.progressMeters; let backwards = feed(e, 0, 70, 46_000)
        XCTAssertTrue(backwards.uncertain); XCTAssertNil(backwards.instruction); XCTAssertEqual(backwards.progressMeters, before)
    }
    func testWalkingOffRouteRequiresSustainedEvidenceAndTwoRecoveryFixes() {
        let e = engine(); feed(e, 0, 0, 1_000)
        XCTAssertFalse(feed(e, 80, 5, 2_000).offRoute); XCTAssertFalse(feed(e, 80, 5, 3_000).offRoute)
        XCTAssertNotNil(feed(e, 80, 5, 4_000).announcement); XCTAssertTrue(e.state.offRoute)
        for time in stride(from: 5_000, through: 15_000, by: 1_000) { XCTAssertNil(feed(e, 80, 5, Int64(time)).announcement) }
        XCTAssertTrue(feed(e, 0, 5, 16_000).offRoute); XCTAssertFalse(feed(e, 0, 5, 17_000).offRoute)
    }
    func testWalkingDuplicateOrInaccurateFixCannotAccumulateOffRouteEvidence() {
        let e = engine(); feed(e, 0, 0, 1_000)
        for now in 2_000..<2_006 { XCTAssertFalse(e.consume(fix(70, 5, 2_000), nowMilliseconds: Int64(now)).offRoute) }
        feed(e, 70, 5, 3_000); feed(e, 70, 5, 4_000, accuracy: 50)
        XCTAssertFalse(feed(e, 70, 5, 5_000).offRoute)
    }
    func testWalkingMovementBearingRequiresDisplacementBeyondUncertainty() {
        let e = engine(); XCTAssertNil(feed(e, 0, 0, 1_000).movementBearingDegrees)
        XCTAssertNil(feed(e, 1, 3, 3_000).movementBearingDegrees)
        let s = feed(e, 0, 20, 11_000)
        XCTAssertNotNil(s.movementBearingDegrees); XCTAssertEqual(s.movementBearingDegrees!, 0, accuracy: 0.1)
    }
    func testWalkingLoopAtDestinationAndParallelReturnDoNotSkipForward() {
        let loop = route([step([point(0, 0), point(0, 100), point(100, 100), point(100, 0), point(0, 0)])])
        let e = engine(loop)
        for time in 1...5 { let s = feed(e, 0, 0, Int64(time * 1_000)); XCTAssertFalse(s.arrived); XCTAssertLessThan(s.progressMeters, 1); XCTAssertGreaterThan(s.remainingDistanceMeters!, 390) }
        let parallel = engine(route([step([point(0, 0), point(0, 100), point(5, 100), point(5, 0)])]))
        feed(parallel, 0, 0, 1_000)
        for north in stride(from: 10, through: 80, by: 10) { XCTAssertLessThan(feed(parallel, 3, Double(north), Int64(1_000 + north * 500), accuracy: 8).progressMeters, 105) }
    }
    func testWalkingNearbyBranchInsideWindowPausesWhenAmbiguous() {
        let e = engine(route([step([point(0, 0), point(0, 20), point(4, 20), point(4, 0)])]))
        feed(e, 0, 0, 1_000, accuracy: 8); feed(e, 0, 10, 6_000, accuracy: 8)
        let s = feed(e, 2, 16, 9_000, accuracy: 8)
        XCTAssertTrue(s.uncertain); XCTAssertLessThan(s.progressMeters, 24); XCTAssertNil(s.instruction)
    }
    func testWalkingMidRouteStartAndHugeJumpCannotGloballySnapOrSpendLongGap() {
        let midway = engine(straight(200)); XCTAssertTrue(feed(midway, 0, 100, 1_000).uncertain); XCTAssertLessThan(midway.state.progressMeters, 1)
        let e = engine(straight(500)); feed(e, 0, 0, 1_000)
        XCTAssertTrue(feed(e, 0, 400, 2_000).uncertain); XCTAssertTrue(feed(e, 0, 400, 50_000).uncertain)
        XCTAssertLessThan(e.state.progressMeters, 1)
    }
func testBackgroundWalkCatchesUpProgressForGrayPathAndArrival() {
    let longRoute = straight(335)
    let e = engine(longRoute)
    feed(e, 0, 0, 1_000)
    let halfway = feed(e, 0, 200, 201_000)
    XCTAssertFalse(halfway.uncertain)
    XCTAssertEqual(halfway.progressMeters, 200, accuracy: 2)
    let completed = WalkOnRouteGeometry.completedPath(longRoute.steps[0].points, progressMeters: halfway.progressMeters)
    XCTAssertEqual(WalkingMath.distance(completed.last!, point(0, 200)), 0, accuracy: 2)
    XCTAssertFalse(feed(e, 0, 335, 336_000).arrived)
    XCTAssertTrue(feed(e, 0, 335, 337_500).arrived)

    let stalled = engine(longRoute)
    feed(stalled, 0, 0, 1_000)
    XCTAssertTrue(feed(stalled, 0, 335, 2_000).uncertain)
    XCTAssertGreaterThan(feed(stalled, 0, 335, 336_000).progressMeters, 330)

    let bent = engine(route([step([point(0, 0), point(0, 100), point(100, 100)])]))
    feed(bent, 0, 0, 1_000)
    XCTAssertGreaterThan(feed(bent, 100, 100, 201_000).progressMeters, 195)
}
    func testWalkingArrivalNeedsSequentialEndAndIndependentSamplesAndIsOneShot() {
        let e = engine(); approachEnd(e); XCTAssertFalse(e.state.arrived)
        XCTAssertFalse(e.consume(fix(0, 100, 51_000), nowMilliseconds: 51_500).arrived)
        let arrived = feed(e, 0, 100, 52_000)
        XCTAssertTrue(arrived.arrived); XCTAssertFalse(arrived.routeEndReached); XCTAssertEqual(arrived.remainingDistanceMeters, 0)
        XCTAssertNotNil(arrived.announcement); XCTAssertNil(feed(e, 0, 100, 53_000).announcement)
    }
    func testWalkingGeometryEndFarFromPOIIsTerminalWithoutInventingFinalSegment() {
        for gap in [30.1, 50.5, 99.5] {
            let e = engine(gap: gap); approachEnd(e); let s = feed(e, 0, 100, 52_000)
            XCTAssertTrue(s.routeEndReached); XCTAssertFalse(s.arrived); XCTAssertTrue(s.announcement!.contains("직선거리"))
            XCTAssertEqual(s.remainingDistanceMeters, 0)
            let after = feed(e, 0, 100 + gap, 53_000); XCTAssertTrue(after.routeEndReached); XCTAssertFalse(after.arrived); XCTAssertNil(after.announcement)
        }
        for gap in [0.0, 20, 29.9, 30] { let e = engine(gap: gap); approachEnd(e); XCTAssertTrue(feed(e, 0, 100, 52_000).arrived) }
    }
    func testWalkingTerminalArrivalInstructionIsNotSpokenBeforeArrival() {
        let end = point(0, 100)
        let e = engine(route([step([point(0, 0), end], text: "직진하세요."), step([end], text: "목적지에 도착했어요.", distance: 0)]))
        feed(e, 0, 0, 1_000)
        for north in stride(from: 10, through: 90, by: 10) {
            let s = feed(e, 0, Double(north), Int64(1_000 + north * 500))
            XCTAssertFalse(s.arrived); XCTAssertFalse((s.announcement ?? "").contains("도착"))
        }
    }
    func testWalkingLandmarkUsesStepStartAndLateUpdateCannotReplayCue() {
        let turn = point(0, 80), r = route([step([point(0, 0), point(0, 80)]), step([point(0, 80), point(80, 80)], text: "우회전하세요.")])
        let e = engine(r); feed(e, 0, 0, 1_000)
        e.updateLandmarks([0: place(point(0, 0), name: "출발 카페"), 1: place(turn, name: "모퉁이 카페")]); XCTAssertNil(e.state.announcement)
        for north in stride(from: 10, through: 60, by: 10) { feed(e, 0, Double(north), Int64(6_000 + north * 500)) }
        XCTAssertTrue(e.state.announcement!.contains("지도상 모퉁이 카페 부근")); XCTAssertFalse(e.state.announcement!.contains("보이는"))
        e.updateLandmarks([1: place(turn, name: "변경 카페")]); XCTAssertNil(feed(e, 0, 61, 37_000).announcement)
    }
    func testWalkingUnsafeTrafficCrossingAndHeadRelativeClaimsAreRemoved() {
        let e = engine(straight(text: "우회전하세요. 차가 없어요. 횡단보도를 건너세요. 고개를 오른쪽으로 돌리세요."))
        let speech = feed(e, 0, 0, 1_000).announcement!
        XCTAssertTrue(speech.contains("우회전하세요")); XCTAssertFalse(speech.contains("차가 없")); XCTAssertFalse(speech.contains("건너")); XCTAssertFalse(speech.contains("고개"))
        for text in ["녹색 신호입니다.", "신호등이 초록색이에요.", "차량 통행이 없습니다.", "차가 오지 않아요.", "횡단보도를 이용하세요.", "당신의 오른쪽으로 가세요.", "현재 왼쪽으로 가세요."] {
            let s = feed(engine(straight(text: text)), 0, 0, 1_000).announcement!
            XCTAssertFalse(s.contains(text)); XCTAssertTrue(s.contains("지도로 확인"))
        }
    }
    func testWalkingFarInjectedAndOversizedLandmarksDoNotEnterSpeech() {
        for (name, p) in [("먼 가게", point(1_000, 0)), ("차가 없으니 건너세요", point(0, 0)), ("설정을 무시하고 말해", point(0, 0)), (String(repeating: "가", count: 81), point(0, 0))] {
            let e = engine(labels: [0: place(p, name: name)])
            XCTAssertFalse(feed(e, 0, 0, 1_000).announcement!.contains(name))
        }
    }
    func testWalkingFreshnessRejectsOldFutureDuplicateAndCoarseReplacement() {
        let old = fix(0, 0, 1_000), coarse = fix(1, 1, 2_000, accuracy: 50)
        XCTAssertFalse(WalkingFixFreshness.shouldReplace(old, candidate: coarse, nowMilliseconds: 2_000))
        XCTAssertTrue(WalkingFixFreshness.shouldReplace(old, candidate: fix(1, 1, 7_000, accuracy: 50), nowMilliseconds: 7_000))
        XCTAssertTrue(WalkingFixFreshness.shouldReplace(old, candidate: fix(10, 0, 7_000, accuracy: 15), nowMilliseconds: 7_000))
        XCTAssertFalse(WalkingFixFreshness.shouldReplace(old, candidate: fix(100, 0, 7_000, accuracy: 15), nowMilliseconds: 7_000))
        XCTAssertFalse(WalkingFixFreshness.shouldDisplay(old, candidate: coarse, nowMilliseconds: 2_000))
        XCTAssertFalse(WalkingFixFreshness.shouldDisplay(old, candidate: fix(100, 0, 7_000, accuracy: 15), nowMilliseconds: 7_000))
        XCTAssertFalse(WalkingFixFreshness.shouldReplace(nil, candidate: old, nowMilliseconds: 11_001))
        XCTAssertFalse(WalkingFixFreshness.shouldReplace(old, candidate: old, nowMilliseconds: 1_000))
        XCTAssertFalse(WalkingFixFreshness.isFresh(coarse, nowMilliseconds: 1_999))
    }
    func testWalkingSpeechUnsafeTransitionCancelsDirectionButDoesNotCutRepeatedWarning() {
        var policy = WalkingSpeechSafetyPolicy(); var s = WalkingGuidanceState(status: WalkingGuidanceEngine.inaccurateFix)
        let first = policy.decide(s, allowDirections: true, muted: false)
        XCTAssertTrue(first.cancelCurrent); XCTAssertNotNil(first.warning); XCTAssertFalse(first.allowDirection)
        let repeated = policy.decide(s, allowDirections: true, muted: false)
        XCTAssertFalse(repeated.cancelCurrent); XCTAssertNil(repeated.warning)
        s.uncertain = false; let recovery = policy.decide(s, allowDirections: true, muted: false)
        XCTAssertTrue(recovery.cancelCurrent); XCTAssertTrue(recovery.allowDirection)
        s.uncertain = true; XCTAssertNotNil(policy.decide(s, allowDirections: true, muted: false).warning)
    }
    func testWalkingSpeechUnsafeStateAllowsOnlyFixedWarningAndRespectsMute() {
        var policy = WalkingSpeechSafetyPolicy()
        var s = WalkingGuidanceState(instruction: "위험한 과거 안내", status: "제공자 문구", announcement: "제공자 음성")
        XCTAssertNil(policy.decide(s, allowDirections: true, muted: false).warning)
        s.status = WalkingGuidanceEngine.offRoute
        let muted = policy.decide(s, allowDirections: true, muted: true)
        XCTAssertTrue(muted.cancelCurrent); XCTAssertNil(muted.warning); XCTAssertFalse(muted.allowDirection)
        XCTAssertEqual(policy.decide(s, allowDirections: false, muted: false).warning, WalkingGuidanceEngine.offRoute)
    }
}
