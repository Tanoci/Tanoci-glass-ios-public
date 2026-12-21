import XCTest
@testable import TanosiCore

private enum LandmarkFixture {
    static func point(_ east: Double = 0, _ north: Double = 0) -> NavigationPoint {
        try! NavigationPoint(latitude: 37.5 + north / 111_195, longitude: 127 + east / 88_216)
    }
    static func place(_ id: String = "10", _ name: String = "CU 다산테스트점", east: Double = 10, north: Double = 4, address: String = "합성 도로 1") -> PlaceCandidate {
        let p = point(east, north); return PlaceCandidate(id: id, name: name, address: address, latitude: p.latitude, longitude: p.longitude)
    }
    static func step(_ text: String = "우회전하세요", points: [NavigationPoint] = [point(), point(60)], kind: NavigationStepKind = .walking) -> NavigationStep {
        NavigationStep(guidance: text, kind: kind, distanceMeters: 100, timeSeconds: 90, points: points, stops: [], vehicles: [])
    }
    static func route(_ steps: [NavigationStep]) -> NavigationRoute {
        NavigationRoute(mode: .walk, totalDistanceMeters: 1_000, totalTimeSeconds: 600, steps: steps, landingURL: nil, transfers: nil, fareWon: nil)
    }
    static var reference: NavigationLandmarkAnchor { NavigationLandmarkAnchor(stepIndex: 0, point: point(), localPath: [point(0,-60), point(), point(60)]) }
    static func multi(_ count: Int) -> NavigationRoute {
        route((0..<count).map { step(points: [point(0, Double($0 * 100)), point(60, Double($0 * 100))]) })
    }
}
final class NavigationLandmarkTests: XCTestCase {
    func testLandmarkAnchorsRequireWalkingCueAndMovingGeometry() {
        XCTAssertEqual(NavigationLandmarks.anchors(LandmarkFixture.route([LandmarkFixture.step("직진하세요")])).first?.stepIndex, 0)
        for step in [LandmarkFixture.step("안내 없음"), LandmarkFixture.step(points: []), LandmarkFixture.step(points: [LandmarkFixture.point()]),
                     LandmarkFixture.step(kind: .bus), LandmarkFixture.step(kind: .subway), LandmarkFixture.step(points: [LandmarkFixture.point(), LandmarkFixture.point(0.1)])] {
            XCTAssertTrue(NavigationLandmarks.anchors(LandmarkFixture.route([step])).isEmpty)
        }
    }
    func testLandmarkTurnUsesStartAndRejectsFutureEndpointInstruction() {
        let start = LandmarkFixture.point(0,20), end = LandmarkFixture.point(300)
        let anchors = NavigationLandmarks.anchors(LandmarkFixture.route([LandmarkFixture.step("우회전 후 이동하세요", points: [start,end])]))
        XCTAssertEqual(anchors.first?.point, start); XCTAssertEqual(anchors.first?.stepIndex, 0)
        for text in ["100m 이동 후 우회전", "50미터 뒤 좌회전", "건물을 지나 오른쪽"] {
            XCTAssertTrue(NavigationLandmarks.anchors(LandmarkFixture.route([LandmarkFixture.step(text)])).isEmpty)
        }
    }
    func testLandmarkAnchorsDeduplicateAndBoundRequestsToSix() {
        XCTAssertEqual(NavigationLandmarks.anchors(LandmarkFixture.multi(10)).count, 6)
        XCTAssertEqual(NavigationLandmarks.anchors(LandmarkFixture.route([LandmarkFixture.step(),LandmarkFixture.step("좌회전")])).count, 1)
    }
    func testLandmarkLocalPathIncludesOnlyAdjacentConnectedIncomingStep() {
        let incoming = LandmarkFixture.point(0,-60), origin = LandmarkFixture.point(), outgoing = LandmarkFixture.point(60)
        let connected = LandmarkFixture.route([LandmarkFixture.step("직진", points: [incoming,origin]), LandmarkFixture.step(points: [origin,outgoing])])
        XCTAssertEqual(NavigationLandmarks.anchors(connected).last?.localPath, [incoming,origin,outgoing])
        let separate = LandmarkFixture.route([LandmarkFixture.step("직진", points: [incoming,LandmarkFixture.point(50)]), LandmarkFixture.step(points: [origin,outgoing])])
        XCTAssertEqual(NavigationLandmarks.anchors(separate).last?.localPath, [origin,outgoing])
    }
    func testLandmarkCandidateMustBeNearAnchorAndRouteCorridor() {
        let good = LandmarkFixture.place("2", east: 20, north: 3)
        let results = NavigationLandmarks.eligible(LandmarkFixture.reference, candidates: [LandmarkFixture.place("1", east: -24), LandmarkFixture.place("3", east: 60, north: 0),good])
        XCTAssertEqual(results, [good])
    }
    func testLandmarkGenericChainATMAndBadMetadataAreRejected() {
        for name in ["CU", "GS25", "KB국민은행", "건물", "은행", "이름 없음", "NULL", "테스트365코너", "신한은행 ATM", "GS25\n테스트점"] {
            XCTAssertTrue(NavigationLandmarks.eligible(LandmarkFixture.reference, candidates: [LandmarkFixture.place("1", name)]).isEmpty, name)
        }
        for place in [LandmarkFixture.place("fake-id"),LandmarkFixture.place("1\n"),LandmarkFixture.place(address: ""),LandmarkFixture.place(address: "주소\u{0000}")] {
            XCTAssertTrue(NavigationLandmarks.eligible(LandmarkFixture.reference, candidates: [place]).isEmpty)
        }
    }
    func testLandmarkSameNamePlacesKeepNearestCandidate() {
        let chosen = LandmarkFixture.place("3", "신한은행 다산테스트지점", east: 15)
        let result = NavigationLandmarks.eligible(LandmarkFixture.reference, candidates: [LandmarkFixture.place("1", east: 5),LandmarkFixture.place("2", east: 12),chosen])
        XCTAssertEqual(result.map(\.id), ["1", "2", "3"])
    }
    func testLandmarkSelectionIsStepOrderedAndDoesNotReuseNameOrID() {
        let first = LandmarkFixture.reference, second = NavigationLandmarkAnchor(stepIndex: 1, point: first.point, localPath: first.localPath)
        let shared = LandmarkFixture.place("1"), other = LandmarkFixture.place("2", "우리은행 테스트지점", east: 15)
        let result = NavigationLandmarks.select([second,first], candidates: [1:[shared,other],0:[shared]])
        XCTAssertEqual(result[0], shared); XCTAssertEqual(result[1], other)
    }
    func testLandmarkProviderHintRequiresExplicitNamedLocation() {
        XCTAssertEqual(NavigationLandmarks.providerNamedHint(LandmarkFixture.step("한강테스트빌딩 앞에서 우회전하세요")), "지도 기준 · 한강테스트빌딩 부근")
        for text in ["은행 앞에서 우회전", "한강빌딩 방향으로 100m 이동", "우회전 후 한강빌딩까지 이동", "오른쪽 한강빌딩 앞에서 우회전"] {
            XCTAssertNil(NavigationLandmarks.providerNamedHint(LandmarkFixture.step(text)))
        }
        XCTAssertEqual(NavigationLandmarks.label(LandmarkFixture.place()), "지도 기준 · CU 다산테스트점 부근")
    }
    func testLandmarkURLUsesOnlyBoundedCategoryAndTurnCoordinate() throws {
let cafeURL = try NavigationLandmarks.url(anchor: LandmarkFixture.point(), category: "CE7")
XCTAssertEqual(URLComponents(url: cafeURL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "category_group_code" })?.value, "CE7")
        let url = try NavigationLandmarks.url(anchor: LandmarkFixture.point(), category: "CS2")
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(parts.host, "dapi.kakao.com"); XCTAssertEqual(parts.path, "/v2/local/search/category.json")
        let fields = Dictionary(uniqueKeysWithValues: parts.queryItems!.map { ($0.name,$0.value!) })
        XCTAssertEqual(fields, ["category_group_code":"CS2","x":"127.0","y":"37.5","radius":"60","size":"1","sort":"distance"])
let nearbyURL = try NavigationLandmarks.url(anchor: LandmarkFixture.point(), category: "CE7", radiusMeters: 500, size: 3)
let nearbyFields = Dictionary(uniqueKeysWithValues: try XCTUnwrap(URLComponents(url: nearbyURL, resolvingAgainstBaseURL: false)?.queryItems).map { ($0.name, $0.value ?? "") })
XCTAssertEqual(nearbyFields["radius"], "500"); XCTAssertEqual(nearbyFields["size"], "3")
        XCTAssertEqual(NavigationLandmarks.categories, ["CE7", "CS2", "FD6", "BK9", "MT1", "PS3", "SC4", "AC5", "PK6", "OL7", "SW8", "CT1", "AG2", "PO3", "AT4", "AD5", "HP8", "PM9"])
        XCTAssertEqual(NavigationLandmarks.nearbyCategories, ["CE7", "CS2", "FD6", "BK9"])
        XCTAssertThrowsError(try NavigationLandmarks.url(anchor: LandmarkFixture.point(), category: "ZZZ"))
    }
}

@MainActor final class WalkingLandmarkEnrichmentTests: XCTestCase {
    @MainActor private final class Deadline {
        var pending: CheckedContinuation<Void, Error>?
        func wait() async throws { try await withCheckedThrowingContinuation { pending = $0 } }
        func fire() { let callback = pending; pending = nil; callback?.resume() }
    }
    @MainActor private final class Search: NavigationLandmarkSearching {
        var requests: [(NavigationPoint, String)] = []
        var pending: [CheckedContinuation<[PlaceCandidate], Error>] = []
        var reverseResult: PlaceCandidate?
        var returnsImmediately = false
        func search(anchor: NavigationPoint, category: String) async throws -> [PlaceCandidate] {
            if returnsImmediately { requests.append((anchor, category)); return [] }
            requests.append((anchor,category)); return try await withCheckedThrowingContinuation { pending.append($0) }
        }
        func reverseGeocode(anchor: NavigationPoint) async throws -> PlaceCandidate? { reverseResult }
        func complete(_ index: Int, _ places: [PlaceCandidate] = []) { pending[index].resume(returning: places) }
    }
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<1_000 { if condition() { return }; try? await Task.sleep(nanoseconds: 1_000_000) }; XCTFail("Landmark state did not settle")
    }
    func testLandmarkStartReturnsBeforeLookupAndOnlyTwoAnchorsRunTogether() async {
        let search = Search(), helper = WalkingLandmarkEnrichment(provider: search)
        helper.start(route: LandmarkFixture.multi(3)) { _ in XCTFail("Cancelled lookup must not publish") }
        XCTAssertTrue(search.requests.isEmpty); await eventually { search.pending.count == NavigationLandmarks.categories.count * 2 }
        let queriedPoints = Set(search.requests.map { "\($0.0.latitude),\($0.0.longitude)" })
        let expectedPoints = Set(NavigationLandmarks.anchors(LandmarkFixture.multi(3)).prefix(2).map { "\($0.point.latitude),\($0.point.longitude)" })
        XCTAssertEqual(queriedPoints, expectedPoints)
        helper.cancel()
        for index in search.pending.indices { search.complete(index) }
    }
func testLandmarkSearchUsesCurrentGPSFixForActiveStep() async {
let search = Search(), helper = WalkingLandmarkEnrichment(provider: search)
        let currentLocation = LandmarkFixture.point(20)
        let place = LandmarkFixture.place("9", "우지커피 다산테스트점", east: 20, north: 50)
var result: [Int:PlaceCandidate]?
helper.start(route: LandmarkFixture.multi(1), currentLocation: currentLocation, currentStepIndex: 0) { result = $0 }
        await eventually { search.pending.count == NavigationLandmarks.nearbyCategories.count }
XCTAssertEqual(search.requests[0].0, currentLocation)
        for index in search.pending.indices { search.complete(index, index == 0 ? [place] : []) }
        await eventually { result != nil }
XCTAssertEqual(result?[0], place)
helper.cancel()
}
func testNearbyPlacePublishesBeforeOtherCategoriesFinish() async {
let search = Search(), helper = WalkingLandmarkEnrichment(provider: search)
let current = LandmarkFixture.point(20)
let place = LandmarkFixture.place("9", "우지커피 다산테스트점", east: 20, north: 50)
var results: [[Int: PlaceCandidate]] = []
helper.start(route: LandmarkFixture.multi(1), currentLocation: current, currentStepIndex: 0) { results.append($0) }
await eventually { search.pending.count == NavigationLandmarks.nearbyCategories.count }
search.complete(0, [place])
await eventually { results.first?[0] == place }
helper.cancel()
for index in 1..<search.pending.count { search.complete(index) }
}
func testCurrentGPSUsesReverseGeocodedBuildingWhenNoNearbyPlaceMatches() async {
let search = Search(), helper = WalkingLandmarkEnrichment(provider: search)
let current = LandmarkFixture.point(20)
search.returnsImmediately = true
let building = PlaceCandidate(id: "0", name: "다산한강갤러리", address: "경기 남양주시 합성로",
    latitude: current.latitude, longitude: current.longitude)
search.reverseResult = building
var result: [Int:PlaceCandidate]?
helper.start(route: LandmarkFixture.multi(1), currentLocation: current, currentStepIndex: 0) { result = $0 }
await eventually { result != nil }
XCTAssertEqual(result?[0], building)
        XCTAssertEqual(search.requests.count, NavigationLandmarks.nearbyCategories.count)
helper.cancel()
}
    func testRouteTurnSearchRequestsEveryKakaoCategoryTogether() async {
        let search = Search(), helper = WalkingLandmarkEnrichment(provider: search); var result: [Int:PlaceCandidate]?
        helper.start(route: LandmarkFixture.multi(1)) { result = $0 }
        await eventually { search.pending.count == NavigationLandmarks.categories.count }
        XCTAssertEqual(Set(search.requests.map { $0.1 }), Set(NavigationLandmarks.categories))
        let place = LandmarkFixture.place("2", "우리은행 테스트지점")
        for index in search.pending.indices { search.complete(index, search.requests[index].1 == "BK9" ? [place] : []) }
        await eventually { result != nil }
        XCTAssertEqual(result?[0], place)
    }
    func testCurrentGPSPrefersNearbyBusinessOverReverseGeocodedAddress() {
        let current = LandmarkFixture.point(20)
        let anchor = NavigationLandmarkAnchor(stepIndex: 0, point: current, localPath: [current])
        let address = PlaceCandidate(id: "0", name: "다산동 도로명", address: "다산동 도로명", latitude: current.latitude, longitude: current.longitude)
        let shop = LandmarkFixture.place("7", "우지커피 다산테스트점", east: 24)
        XCTAssertEqual(NavigationLandmarks.select([anchor], candidates: [0: [address, shop]])[0], shop)
    }
    func testLandmarkDeadlinePublishesWithoutWaitingForUncooperativeProvider() async {
        let search = Search(), helper = WalkingLandmarkEnrichment(provider: search, timeoutNanoseconds: 30_000_000); var results: [[Int:PlaceCandidate]] = []
        helper.start(route: LandmarkFixture.multi(1)) { results.append($0) }
        await eventually { search.pending.count == NavigationLandmarks.categories.count }; await eventually { results.count == 1 }
        XCTAssertTrue(results[0].isEmpty)
        for index in search.pending.indices { search.complete(index, [LandmarkFixture.place()]) }
        try? await Task.sleep(nanoseconds: 5_000_000); XCTAssertEqual(results.count,1)
    }
    func testLandmarkReplacementRejectsOldResponseWithoutChangingNewResult() async {
        let search = Search(), helper = WalkingLandmarkEnrichment(provider: search); var results: [[Int:PlaceCandidate]] = []
        helper.start(route: LandmarkFixture.multi(1)) { results.append($0) }; await eventually { search.pending.count == NavigationLandmarks.categories.count }
        helper.start(route: LandmarkFixture.multi(1)) { results.append($0) }; await eventually { search.pending.count == NavigationLandmarks.categories.count * 2 }
        let fresh = LandmarkFixture.place("2", "새로운 테스트점")
        for index in NavigationLandmarks.categories.count..<search.pending.count {
            search.complete(index, index == NavigationLandmarks.categories.count ? [fresh] : [])
        }
        await eventually { results.count == 1 }
        for index in 0..<NavigationLandmarks.categories.count { search.complete(index,[LandmarkFixture.place()]) }
        try? await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertEqual(results,[ [0:fresh] ])
    }
    func testLandmarkCancelBeforeQueuedStartPreventsAnyRequestOrCallback() async {
        let search = Search(), helper = WalkingLandmarkEnrichment(provider: search)
        helper.start(route: LandmarkFixture.multi(1)) { _ in XCTFail("Retired") }; helper.cancel()
        try? await Task.sleep(nanoseconds: 5_000_000); XCTAssertTrue(search.requests.isEmpty)
    }
    func testLandmarkFailuresStillCompleteWithEmptyResultWithoutRetrying() async {
        let search = Search(), helper = WalkingLandmarkEnrichment(provider: search); var result: [Int:PlaceCandidate]?
        helper.start(route: LandmarkFixture.multi(1)) { result = $0 }; await eventually { search.pending.count == NavigationLandmarks.categories.count }
        for continuation in search.pending { continuation.resume(throwing: NavigationFailure.network) }
        await eventually { result != nil }
        XCTAssertTrue(result!.isEmpty); XCTAssertEqual(search.requests.count, NavigationLandmarks.categories.count)
    }
    func testLandmarkProviderCancellationDoesNotPublishEmptySuccess() async {
        let search = Search(), helper = WalkingLandmarkEnrichment(provider: search)
        helper.start(route: LandmarkFixture.multi(1)) { _ in XCTFail("Cancellation is not an empty success") }; await eventually { search.pending.count == NavigationLandmarks.categories.count }
        helper.cancel()
        for continuation in search.pending { continuation.resume(throwing: CancellationError()) }
        try? await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertEqual(search.requests.count, NavigationLandmarks.categories.count)
    }
    func testLandmarkDeadlineKeepsOnlyCompletedEligibleAnchors() async {
        let search = Search(), deadline = Deadline()
        let helper = WalkingLandmarkEnrichment(provider: search, waitForDeadline: { _ in try await deadline.wait() })
        var result: [Int:PlaceCandidate]?
        helper.start(route: LandmarkFixture.multi(3)) { result = $0 }
        await eventually { search.pending.count == NavigationLandmarks.categories.count * 2 && deadline.pending != nil }
        let firstAnchor = LandmarkFixture.point()
        for index in search.requests.indices where search.requests[index].0 == firstAnchor {
            search.complete(index, [LandmarkFixture.place()])
        }
        await eventually { search.pending.count == NavigationLandmarks.categories.count * 3 }
        deadline.fire(); await eventually { result != nil }
        XCTAssertEqual(result?[0],LandmarkFixture.place()); XCTAssertNil(result?[1]); XCTAssertNil(result?[2])
        for index in search.pending.indices where search.requests[index].0 != firstAnchor { search.complete(index) }
    }
}
