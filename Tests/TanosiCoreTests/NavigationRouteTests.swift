import XCTest
@testable import TanosiCore

enum NavigationFixtures {
    static let place = PlaceCandidate(id: "synthetic", name: "시험 지점 & = /", address: "합성 주소", latitude: 37.501, longitude: 127.101)
    static func data(_ root: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: root) }
    static func step(_ kind: String = "WALKING") -> [String: Any] {
        ["properties": ["guidance": "합성 경로 안내", "type": kind, "distance": 100, "time": 80,
            "stops": [["name": "출발 정류장"], ["name": "도착 정류장"]], "vehicles": [["name": "시험 76", "type": "마을"]]],
         "path": ["points": [[127.1, 37.5], [127.101, 37.501]]]]
    }
    static func walk(steps: [[String: Any]]? = nil, properties: [String: Any]? = nil) -> [String: Any] {
        ["status": "OK", "route": ["properties": properties ?? ["totalDistance": 220, "totalTime": 180,
            "landingUrl": "https://map.kakao.com/link/to/synthetic,37.501,127.101"], "legs": [["steps": steps ?? [step()]]]]]
    }
    static func transit(times: [Int] = [1_800]) -> [String: Any] {
        ["status": "OK", "routes": times.map { time in
            ["properties": ["totalDistance": 5_000, "totalTime": time, "transfers": 2, "fare": ["value": 1_800]],
             "steps": [step(), step("BUS"), step("SUBWAY")]] as [String: Any]
        }]
    }
    static func routes(_ mode: TravelMode = .walk) throws -> [NavigationRoute] {
        try KakaoRouteContract.decode(data(mode == .walk ? walk() : transit()), mode: mode)
    }
}

final class NavigationRouteTests: XCTestCase {
    func testWalkRequestUsesExactBrokerContractAndLongitudeLatitudeOrder() throws {
        let data = try KakaoRouteContract.request(origin: NavigationPoint(latitude: 35, longitude: 129), destination: NavigationFixtures.place, mode: .walk)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(Set(body.keys), ["path", "query"]); XCTAssertEqual(body["path"], "/v2/routing/walk")
        let query = try XCTUnwrap(body["query"])
        let fields = try XCTUnwrap(URLComponents(string: "https://example.invalid/?" + query)?.queryItems)
        XCTAssertEqual(fields.first { $0.name == "start_x" }?.value, "129.0")
        XCTAssertEqual(fields.first { $0.name == "start_y" }?.value, "35.0")
        XCTAssertEqual(fields.first { $0.name == "e_name" }?.value, NavigationFixtures.place.name)
        XCTAssertEqual(fields.first { $0.name == "route_mode" }?.value, "BROAD_FIRST")
        XCTAssertEqual(fields.count, 9)
    }
    func testWalkingRequestUsesSelectedRouteMode() throws {
        let origin = try NavigationPoint(latitude: 35, longitude: 129)
        for mode in WalkingRouteMode.allCases {
            let data = try KakaoRouteContract.request(origin: origin, destination: NavigationFixtures.place,
                                                      mode: .walk, walkingMode: mode)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
            let query = try XCTUnwrap(body["query"])
            let fields = try XCTUnwrap(URLComponents(string: "https://example.invalid/?" + query)?.queryItems)
            XCTAssertEqual(fields.first { $0.name == "route_mode" }?.value, mode.rawValue)
        }
    }
    func testTransitRequestOmitsWalkingPolicyAndRejectsInvalidDestination() throws {
        let origin = try NavigationPoint(latitude: 35, longitude: 129)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: KakaoRouteContract.request(origin: origin, destination: NavigationFixtures.place, mode: .transit)) as? [String: String])
        XCTAssertEqual(body["path"], "/v2/routing/publictraffic"); XCTAssertFalse(body["query"]!.contains("route_mode"))
        let bad = PlaceCandidate(id: "x", name: "x", address: "", latitude: .nan, longitude: 0)
        XCTAssertThrowsError(try KakaoRouteContract.request(origin: origin, destination: bad, mode: .walk))
    }
    func testWalkingCodecRetainsProviderGuidanceCoordinatesAndTotals() throws {
        let route = try XCTUnwrap(NavigationFixtures.routes().first)
        XCTAssertEqual(route.totalDistanceMeters, 220); XCTAssertEqual(route.totalTimeSeconds, 180)
        XCTAssertEqual(route.steps[0].guidance, "합성 경로 안내")
        XCTAssertEqual(route.steps[0].points[0], try NavigationPoint(latitude: 37.5, longitude: 127.1))
        XCTAssertNotNil(route.landingURL); XCTAssertNil(route.fareWon)
    }
    func testTransitCodecPreservesKindsVehiclesStopsFareAndTransfers() throws {
        let route = try XCTUnwrap(NavigationFixtures.routes(.transit).first)
        XCTAssertEqual(route.steps.map(\.kind), [.walking, .bus, .subway])
        XCTAssertEqual(route.steps[1].vehicles.first?.name, "시험 76")
        XCTAssertEqual(route.steps[1].stops, ["출발 정류장", "도착 정류장"])
        XCTAssertEqual(route.transfers, 2); XCTAssertEqual(route.fareWon, 1_800)
    }
    func testTransitAlternativesKeepProviderOrderAndFirstThree() throws {
        let routes = try KakaoRouteContract.decode(NavigationFixtures.data(NavigationFixtures.transit(times: [1800, 1500, 1600, 1400])), mode: .transit)
        XCTAssertEqual(routes.map(\.totalTimeSeconds), [1800, 1500, 1600])
    }
    func testRouteByteStepAndSharedPointBudgetsRejectOversize() throws {
        XCTAssertThrowsError(try KakaoRouteContract.decode(Data(repeating: 32, count: 2_097_153), mode: .walk)) { XCTAssertEqual($0 as? NavigationFailure, .responseTooLarge) }
        let root = NavigationFixtures.walk(steps: Array(repeating: NavigationFixtures.step(), count: 513))
        XCTAssertThrowsError(try KakaoRouteContract.decode(NavigationFixtures.data(root), mode: .walk)) { XCTAssertEqual($0 as? NavigationFailure, .responseTooLarge) }
        var step = NavigationFixtures.step(); step["path"] = ["points": Array(repeating: [127, 37], count: 25_001)]
        XCTAssertThrowsError(try KakaoRouteContract.decode(NavigationFixtures.data(NavigationFixtures.walk(steps: [step, step])), mode: .walk)) { XCTAssertEqual($0 as? NavigationFailure, .responseTooLarge) }
    }
    func testRouteNumericFieldsRejectBooleanStringNegativeFractionAndNull() throws {
        for value: Any in [true, "180", -1, 1.5, NSNull()] {
            let root = NavigationFixtures.walk(properties: ["totalDistance": 100, "totalTime": value])
            XCTAssertThrowsError(try KakaoRouteContract.decode(NavigationFixtures.data(root), mode: .walk)) { XCTAssertEqual($0 as? NavigationFailure, .invalidResponse) }
        }
    }
    func testRouteProviderStatusesRemainDistinctAndDoNotExposeBody() throws {
        let values: [(String, NavigationFailure)] = [("NO_RESULTS", .noRoute), ("EQUAL_POINTS", .samePoint), ("STARTNODES_NULL", .originUnavailable),
            ("END_LINK_NOT_FOUND", .destinationUnavailable), ("TOO_MANY_SEARCH_LINK", .tooFar), ("INVALID_REQUEST", .invalidInput), ("unknown", .invalidResponse)]
        for (status, failure) in values {
            XCTAssertThrowsError(try KakaoRouteContract.decode(NavigationFixtures.data(["status": status, "private": "not retained"]), mode: .walk)) { XCTAssertEqual($0 as? NavigationFailure, failure) }
        }
    }
    func testRouteMissingGuidanceAndUnknownTransitKindAreNotInvented() throws {
        var step = NavigationFixtures.step(); var props = step["properties"] as! [String: Any]; props.removeValue(forKey: "guidance"); step["properties"] = props
        XCTAssertThrowsError(try KakaoRouteContract.decode(NavigationFixtures.data(NavigationFixtures.walk(steps: [step])), mode: .walk))
        var transit = NavigationFixtures.transit(); var routes = transit["routes"] as! [[String: Any]]; routes[0]["steps"] = [NavigationFixtures.step("FLYING")]; transit["routes"] = routes
        XCTAssertThrowsError(try KakaoRouteContract.decode(NavigationFixtures.data(transit), mode: .transit))
    }
    func testRoutePointsRejectBooleanNonFiniteOutOfRangeAndMalformedPairs() throws {
        for points: [Any] in [[[true, 37]], [["NaN", 37]], [[127, 91]], [[127, 37, 0]], ["bad"]] {
            var step = NavigationFixtures.step(); step["path"] = ["points": points]
            XCTAssertThrowsError(try KakaoRouteContract.decode(NavigationFixtures.data(NavigationFixtures.walk(steps: [step])), mode: .walk))
        }
    }
    func testRouteZeroDistanceTerminalKeepsOnlyItsOwnCoordinateWithoutFabricatedPath() throws {
        var step = NavigationFixtures.step(); var props = step["properties"] as! [String: Any]
        props["distance"] = 0; props["x"] = "127.102"; props["y"] = "37.502"; step["properties"] = props; step["path"] = ["points": []]
        let routes = try KakaoRouteContract.decode(NavigationFixtures.data(NavigationFixtures.walk(steps: [NavigationFixtures.step(), step])), mode: .walk)
        XCTAssertEqual(routes[0].steps[1].points, [try NavigationPoint(latitude: 37.502, longitude: 127.102)])
    }
    func testRouteLandingURLCannotInjectAlternateHostCredentialsQueryOrFragment() {
        for url in ["http://map.kakao.com/link/a", "https://map.kakao.com.evil.invalid/link/a", "https://user@map.kakao.com/link/a", "https://map.kakao.com/link/a?q=x", "https://map.kakao.com/link/a#x", "https://map.kakao.com:444/link/a"] {
            XCTAssertNil(KakaoRouteContract.trustedLandingURL(url))
        }
        XCTAssertNotNil(KakaoRouteContract.trustedLandingURL("https://map.kakao.com/link/to/point"))
    }
    func testNavigationOriginAcceptsOnlyRecentAccurateFiniteFix() throws {
        XCTAssertTrue(NavigationLocationPolicy.accepts(ageSeconds: 120, accuracyMeters: 100))
        for (age, accuracy) in [(120.001, 1.0), (-0.001, 1), (0, 100.001), (0, 0), (0, -1), (.nan, 1), (0, .infinity)] {
            XCTAssertFalse(NavigationLocationPolicy.accepts(ageSeconds: age, accuracyMeters: accuracy))
        }
        XCTAssertFalse(NavigationLocationPolicy.accepts(point: try NavigationPoint(latitude: 0, longitude: 0), ageSeconds: 0, accuracyMeters: 1))
        XCTAssertTrue(NavigationLocationPolicy.accepts(point: try NavigationPoint(latitude: 0, longitude: 1), ageSeconds: 0, accuracyMeters: 1))
    }
}

@MainActor final class NavigationRoutePlannerTests: XCTestCase {
    private final class Location: NavigationLocating {
        var pending: [CheckedContinuation<NavigationPoint, Error>] = []
        func currentPoint() async throws -> NavigationPoint { try await withCheckedThrowingContinuation { pending.append($0) } }
        func cancel() {} // Intentionally non-cooperative to test the generation fence.
        func resolve(_ index: Int) { pending[index].resume(returning: try! NavigationPoint(latitude: 35, longitude: 129)) }
    }
    @MainActor private final class Provider: NavigationRouteProviding {
        var pending: [CheckedContinuation<[NavigationRoute], Error>] = []
        var requests: [(NavigationPoint, PlaceCandidate, TravelMode)] = []
        func routes(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode) async throws -> [NavigationRoute] {
            requests.append((origin, destination, mode))
            return try await withCheckedThrowingContinuation { pending.append($0) }
        }
        func resolve(_ index: Int) throws { pending[index].resume(returning: try NavigationFixtures.routes(requests[index].2)) }
    }
    @MainActor private final class ModeProvider: NavigationRouteProviding {
var modes: [WalkingRouteMode] = []
var failFirstShortest = false
        var slowAccessible = false
        var delayAll = false
        var activeRequests = 0
        var maximumConcurrentRequests = 0
func routes(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode) async throws -> [NavigationRoute] {
try NavigationFixtures.routes(mode)
}
func routes(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode,
walkingMode: WalkingRouteMode) async throws -> [NavigationRoute] {
modes.append(walkingMode)
            activeRequests += 1
            maximumConcurrentRequests = max(maximumConcurrentRequests, activeRequests)
            defer { activeRequests -= 1 }
            if delayAll { try await Task.sleep(for: .milliseconds(20)) }
            if slowAccessible && walkingMode == .accessible {
                try await Task.sleep(for: .milliseconds(300))
            }
if failFirstShortest && walkingMode == .shortest && modes.filter({ $0 == .shortest }).count == 1 {
    throw NavigationFailure.timeout
}
return try NavigationFixtures.routes(mode)
}
}
private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<1_000 { if condition() { return }; try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("Expected route state")
    }
    func testRoutePlannerRequiresSeparateConsentBeforeReadingLocation() async {
        let location = Location(); let provider = Provider(); let consent = NavigationConsentGate()
        let planner = NavigationRoutePlanner(location: location, provider: provider, consent: consent)
        planner.preview(NavigationFixtures.place, mode: .walk)
        XCTAssertEqual(planner.failure, .routeConsentRequired); XCTAssertTrue(location.pending.isEmpty); XCTAssertTrue(provider.requests.isEmpty)
    }
    func testWalkOnPreviewLoadsAllModesAndSwitchesCachedRoute() async throws {
XCTAssertEqual(WalkingRouteMode.allCases.map(\.label), ["추천", "최단", "넓은 길"])
let location = Location(); let provider = ModeProvider(); provider.delayAll = true
let consent = NavigationConsentGate(granted: true)
let planner = NavigationRoutePlanner(location: location, provider: provider, consent: consent)
let selected = try NavigationPoint(latitude: 37.5, longitude: 127.0)
planner.preview(NavigationFixtures.place, mode: .walk, manualOrigin: selected, allWalkingModes: true)
await eventually { planner.phase == .ready }
        await eventually { planner.walkingRoutesByMode.count == 3 }
XCTAssertTrue(location.pending.isEmpty)
XCTAssertEqual(Set(provider.modes), Set(WalkingRouteMode.allCases))
XCTAssertEqual(planner.walkingRoutesByMode.count, 3)
XCTAssertTrue(planner.selectWalkingMode(.shortest))
XCTAssertEqual(provider.modes.count, 3)
XCTAssertEqual(provider.maximumConcurrentRequests, 1)
}
func testTransientWalkingModeFailureRetriesWithoutDiscardingRecommendedRoute() async throws {
let location = Location(); let provider = ModeProvider(); provider.failFirstShortest = true
let planner = NavigationRoutePlanner(location: location, provider: provider,
                                     consent: NavigationConsentGate(granted: true))
let origin = try NavigationPoint(latitude: 37.5, longitude: 127.0)
planner.preview(NavigationFixtures.place, mode: .walk, manualOrigin: origin, allWalkingModes: true)
await eventually { planner.phase == .ready }
        await eventually { planner.walkingRoutesByMode.count == 3 }
XCTAssertNotNil(planner.walkingRoutesByMode[.broadFirst])
XCTAssertNotNil(planner.walkingRoutesByMode[.shortest])
XCTAssertNil(planner.walkingModeFailures[.shortest])
XCTAssertTrue(planner.selectWalkingMode(.shortest))
XCTAssertEqual(provider.modes.filter { $0 == .shortest }.count, 2)
XCTAssertEqual(provider.modes.filter { $0 == .broadFirst }.count, 1)
}
func testRequestedWalkingModeWinsAfterSerialPreviewUnlessUserChangesIt() async throws {
    let provider = ModeProvider(); provider.delayAll = true
    let planner = NavigationRoutePlanner(location: Location(), provider: provider,
                                         consent: NavigationConsentGate(granted: true))
    let origin = try NavigationPoint(latitude: 37.5, longitude: 127)
    planner.preview(NavigationFixtures.place, mode: .walk, walkingMode: .shortest,
                    manualOrigin: origin, allWalkingModes: true)
    await eventually { planner.walkingRoutesByMode.count == 3 && planner.loadingWalkingMode == nil }
    XCTAssertEqual(planner.selectedWalkingMode, .shortest)
    planner.preview(NavigationFixtures.place, mode: .walk, walkingMode: .shortest,
                    manualOrigin: origin, allWalkingModes: true)
    await eventually { planner.walkingRoutesByMode[.broadFirst] != nil }
    XCTAssertTrue(planner.selectWalkingMode(.broadFirst))
    await eventually { planner.walkingRoutesByMode.count == 3 && planner.loadingWalkingMode == nil }
    XCTAssertEqual(planner.selectedWalkingMode, .broadFirst)
    XCTAssertEqual(provider.maximumConcurrentRequests, 1)
}
func testManualOriginUsesSelectedCoordinateWithoutGPSRequest() async throws {
let location = Location(); let provider = Provider(); let consent = NavigationConsentGate(granted: true)
let planner = NavigationRoutePlanner(location: location, provider: provider, consent: consent)
let selected = try NavigationPoint(latitude: 37.5, longitude: 127.0)
planner.preview(NavigationFixtures.place, mode: .walk, manualOrigin: selected)
await eventually { provider.pending.count == 1 }
XCTAssertTrue(location.pending.isEmpty)
XCTAssertEqual(provider.requests[0].0, selected)
try provider.resolve(0)
await eventually { planner.phase == .ready }
XCTAssertEqual(planner.origin, selected)
}
func testRoutePlannerConnectsExplicitLocationAndProviderRequest() async throws {
        let location = Location(); let provider = Provider(); let consent = NavigationConsentGate(granted: true)
        let planner = NavigationRoutePlanner(location: location, provider: provider, consent: consent)
        planner.preview(NavigationFixtures.place, mode: .walk); await eventually { location.pending.count == 1 }
        location.resolve(0); await eventually { provider.pending.count == 1 }
        XCTAssertEqual(planner.phase, .loading); XCTAssertEqual(provider.requests[0].0.longitude, 129)
        XCTAssertEqual(planner.origin, try NavigationPoint(latitude: 35, longitude: 129))
        try provider.resolve(0); await eventually { planner.phase == .ready }
        XCTAssertEqual(planner.routes.count, 1); XCTAssertEqual(planner.destination, NavigationFixtures.place)
    }
    func testWalkOnPreviewBecomesReadyBeforeSlowAlternative() async throws {
        let provider = ModeProvider()
        provider.slowAccessible = true
        let planner = NavigationRoutePlanner(location: Location(), provider: provider,
                                             consent: NavigationConsentGate(granted: true))
        let origin = try NavigationPoint(latitude: 37.5, longitude: 127.0)
        planner.preview(NavigationFixtures.place, mode: .walk, manualOrigin: origin, allWalkingModes: true)
        await eventually { planner.phase == .ready }
        XCTAssertNotNil(planner.routes.first)
        XCTAssertNil(planner.walkingRoutesByMode[.accessible])
        await eventually { planner.walkingRoutesByMode[.accessible] != nil }
    }
    func testRoutePlannerReplacedChoiceCannotSendRetiredLocation() async throws {
        let location = Location(); let provider = Provider(); let consent = NavigationConsentGate(granted: true)
        let planner = NavigationRoutePlanner(location: location, provider: provider, consent: consent)
        planner.preview(NavigationFixtures.place, mode: .walk); await eventually { location.pending.count == 1 }
        planner.preview(NavigationFixtures.place, mode: .transit); await eventually { location.pending.count == 2 }
        location.resolve(0); location.resolve(1); await eventually { provider.pending.count == 1 }
        XCTAssertEqual(provider.requests[0].2, .transit); try provider.resolve(0); await eventually { planner.phase == .ready }
        XCTAssertEqual(planner.routes.first?.mode, .transit)
    }
    func testRoutePlannerRevokeAndRegrantCannotAdmitOldProviderResult() async throws {
        let location = Location(); let provider = Provider(); let consent = NavigationConsentGate(granted: true)
        let planner = NavigationRoutePlanner(location: location, provider: provider, consent: consent)
        planner.preview(NavigationFixtures.place, mode: .walk); await eventually { location.pending.count == 1 }
        location.resolve(0); await eventually { provider.pending.count == 1 }; consent.revoke(); consent.grant()
        try provider.resolve(0); await eventually { planner.phase == .failed }; XCTAssertTrue(planner.routes.isEmpty)
    }
    func testRoutePlannerLeaveCannotPublishLateProviderResult() async throws {
        let location = Location(); let provider = Provider(); let consent = NavigationConsentGate(granted: true)
        let planner = NavigationRoutePlanner(location: location, provider: provider, consent: consent)
        planner.preview(NavigationFixtures.place, mode: .walk); await eventually { location.pending.count == 1 }
        location.resolve(0); await eventually { provider.pending.count == 1 }; planner.cancel(); try provider.resolve(0)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(planner.phase, .idle); XCTAssertTrue(planner.routes.isEmpty); XCTAssertNil(planner.destination)
        XCTAssertNil(planner.origin)
    }
    func testRoutePlannerLocationFailureCannotFallBackToInventedOrigin() async {
        let location = Location(); let provider = Provider(); let consent = NavigationConsentGate(granted: true)
        let planner = NavigationRoutePlanner(location: location, provider: provider, consent: consent)
        planner.preview(NavigationFixtures.place, mode: .walk); await eventually { location.pending.count == 1 }
        location.pending[0].resume(throwing: NavigationFailure.locationDenied); await eventually { planner.phase == .failed }
        XCTAssertEqual(planner.failure, .locationDenied); XCTAssertTrue(provider.requests.isEmpty)
    }
    func testRoutePlannerGuidanceHandoffRequiresNewLocationAndProviderResult() async throws {
        let location = Location(), provider = Provider(), consent = NavigationConsentGate(granted: true)
        let planner = NavigationRoutePlanner(location: location, provider: provider, consent: consent)
        planner.preview(NavigationFixtures.place, mode: .walk); await eventually { location.pending.count == 1 }
        location.resolve(0); await eventually { provider.pending.count == 1 }; try provider.resolve(0)
        await eventually { planner.phase == .ready }
        var handedOff = false
        planner.preview(NavigationFixtures.place, mode: .walk) { _ in handedOff = true }
        await eventually { location.pending.count == 2 }; XCTAssertFalse(handedOff)
        location.resolve(1); await eventually { provider.pending.count == 2 }; XCTAssertFalse(handedOff)
        try provider.resolve(1); await eventually { handedOff }; XCTAssertEqual(provider.requests.count, 2)
    }
    func testRoutePlannerObserverCancellationPreventsGuidanceHandoff() async throws {
        let location = Location(), provider = Provider(), consent = NavigationConsentGate(granted: true)
        let planner = NavigationRoutePlanner(location: location, provider: provider, consent: consent)
        var handedOff = false, observedReady = false
        planner.onChange = { [weak planner] in
            if planner?.phase == .ready { observedReady = true; planner?.cancel() }
        }
        planner.preview(NavigationFixtures.place, mode: .walk) { _ in handedOff = true }
        await eventually { location.pending.count == 1 }; location.resolve(0)
        await eventually { provider.pending.count == 1 }; try provider.resolve(0)
        await eventually { observedReady }; XCTAssertFalse(handedOff); XCTAssertEqual(planner.phase, .idle)
    }
}
