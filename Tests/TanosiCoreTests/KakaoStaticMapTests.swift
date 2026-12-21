import XCTest
@testable import TanosiCore

private enum MapFixture {
    static func point(_ latitude: Double = 37.5, _ longitude: Double = 127) -> NavigationPoint { try! NavigationPoint(latitude: latitude, longitude: longitude) }
    static func viewport(_ level: Int = 3) -> KakaoMapViewport { try! KakaoMapViewport(center: point(), level: level, markers: [point(), point(37.6, 127.1)]) }
    static var header: Data {
        Data([137,80,78,71,13,10,26,10, 0,0,0,13, 73,72,68,82, 0,0,3,32, 0,0,2,48, 8,2,0,0,0, 0,0,0,0])
    }
}
final class KakaoStaticMapTests: XCTestCase {
    func testMapURLPreservesWGS84SizeLogoScaleAndDuplicateMarkerParameters() throws {
        let url = KakaoStaticMapPolicy.url(MapFixture.viewport()), parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https"); XCTAssertEqual(parts.host, "dapi.kakao.com"); XCTAssertEqual(parts.path, "/v2/maps/staticmap")
        let fields = parts.queryItems!
        for (key, value) in [("center","127.0,37.5"),("size","800x560"),("format","png"),("logo_pos","BOTTOM_RIGHT"),("scale","1"),("lv","3"),("coord","WGS84")] {
            XCTAssertEqual(fields.first { $0.name == key }?.value, value)
        }
        XCTAssertEqual(fields.filter { $0.name == "markers" }.map(\.value), ["location:127.0,37.5|option:true", "location:127.1,37.6|option:true"])
        XCTAssertNil(parts.user); XCTAssertNil(parts.password); XCTAssertNil(parts.fragment)
        XCTAssertFalse(url.absoluteString.contains("KakaoAK"))
    }
    func testMapViewportRejectsInvalidLevelAndTooManyMarkers() {
        for level in [Int.min, 0, 16, Int.max] { XCTAssertThrowsError(try KakaoMapViewport(center: MapFixture.point(), level: level, markers: [])) }
        XCTAssertThrowsError(try KakaoMapViewport(center: MapFixture.point(), level: 3, markers: Array(repeating: MapFixture.point(), count: 6)))
    }
    func testMapZoomClampsExtremeDeltasWithoutOverflowOrMovingMarkers() {
        let original = MapFixture.viewport()
        XCTAssertEqual(KakaoStaticMapPolicy.zoom(original, delta: Int.min).level, 1)
        XCTAssertEqual(KakaoStaticMapPolicy.zoom(original, delta: Int.max).level, 15)
        XCTAssertEqual(KakaoStaticMapPolicy.zoom(original, delta: -1).center, original.center)
        XCTAssertEqual(KakaoStaticMapPolicy.zoom(original, delta: 1).markers, original.markers)
    }
    func testMapRecenterKeepsMarkerIdentityAndLevel() {
        let original = MapFixture.viewport(7), point = MapFixture.point(35, 129)
        let moved = KakaoStaticMapPolicy.centered(original, on: point)
        XCTAssertEqual(moved.center, point); XCTAssertEqual(moved.level, 7); XCTAssertEqual(moved.markers, original.markers)
    }
    func testMapInitialBoundsUseRealOriginAndRouteExtent() {
        let start = MapFixture.point(37.5, 127), middle = MapFixture.point(37.6, 127.1), destination = MapFixture.point(37.51, 127.01)
        let route = NavigationRoute(mode: .walk, totalDistanceMeters: 10, totalTimeSeconds: 5,
            steps: [NavigationStep(guidance: "합성", kind: .walking, distanceMeters: 10, timeSeconds: 5, points: [middle, destination], stops: [], vehicles: [])],
            landingURL: nil, transfers: nil, fareWon: nil)
        let initial = KakaoStaticMapPolicy.initial(route: route, destination: destination, origin: start)
        XCTAssertEqual(initial.markers, [start, destination]); XCTAssertEqual(initial.center.latitude, 37.55, accuracy: 0.000001)
        XCTAssertEqual(initial.center.longitude, 127.05, accuracy: 0.000001); XCTAssertGreaterThan(initial.level, 3)
    }
    func testMapInitialDatelineExtentDoesNotCenterAtGreenwich() {
        let initial = KakaoStaticMapPolicy.initial(route: nil, destination: MapFixture.point(10, -179.999), origin: MapFixture.point(10, 179.999))
        XCTAssertEqual(abs(initial.center.longitude), 180, accuracy: 0.000001); XCTAssertEqual(initial.level, 3)
    }
    func testMapSinglePointDeduplicatesMarkersAndRetainsDefaultLevel() throws {
        let point = MapFixture.point()
        let initial = KakaoStaticMapPolicy.initial(route: nil, destination: point, origin: point)
        XCTAssertEqual(initial.markers, [point]); XCTAssertEqual(initial.center, point); XCTAssertEqual(initial.level, 3)
        let duplicate = try KakaoMapViewport(center: point, level: 3, markers: [point, point])
        let fields = URLComponents(url: KakaoStaticMapPolicy.url(duplicate), resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(fields.filter { $0.name == "markers" }.count, 1)
    }
    func testMapKeyValidationRejectsBlankUnicodeControlsAndOversize() throws {
        XCTAssertEqual(try KakaoStaticMapPolicy.key(" synthetic-key "), "synthetic-key")
        for key in [nil, "", "\n", "two words", "bad\r\nheader", "한글", "bad\u{007F}", String(repeating: "a", count: 513)] {
            XCTAssertThrowsError(try KakaoStaticMapPolicy.key(key)) { XCTAssertEqual($0 as? KakaoMapFailure, .missingKey) }
        }
    }
    func testMapImageHeaderChecksSignatureChunkLengthAndExactOutputDimensions() throws {
        try KakaoStaticMapPolicy.validateImageHeader(MapFixture.header)
        for offset in [0, 11, 12, 18, 22] {
            var invalid = MapFixture.header; invalid[offset] ^= 1
            XCTAssertThrowsError(try KakaoStaticMapPolicy.validateImageHeader(invalid))
        }
        XCTAssertThrowsError(try KakaoStaticMapPolicy.validateImageHeader(Data()))
        XCTAssertThrowsError(try KakaoStaticMapPolicy.validateImageHeader(MapFixture.header.prefix(32)))
    }
    func testMapImageByteLimitPrecedesNativeDecode() {
        var oversized = MapFixture.header; oversized.append(Data(repeating: 0, count: KakaoStaticMapPolicy.maximumBytes))
        XCTAssertThrowsError(try KakaoStaticMapPolicy.validateImageHeader(oversized))
    }
}

@MainActor final class KakaoMapControllerTests: XCTestCase {
    @MainActor private final class Provider: KakaoMapProviding {
        var requests: [KakaoMapViewport] = []
        var pending: [CheckedContinuation<Data, Error>] = []
        func image(_ viewport: KakaoMapViewport) async throws -> Data {
            requests.append(viewport); return try await withCheckedThrowingContinuation { pending.append($0) }
        }
        func complete(_ index: Int, data: Data = MapFixture.header) { pending[index].resume(returning: data) }
    }
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<1_000 { if condition() { return }; try? await Task.sleep(nanoseconds: 1_000_000) }; XCTFail("Map state did not settle")
    }
    private func make(_ provider: Provider, delay: UInt64 = 0) -> KakaoMapController {
        KakaoMapController(initial: MapFixture.viewport(), provider: provider, debounceNanoseconds: delay)
    }
    func testHiddenMapCannotSendEvenAfterManualViewportChanges() async {
        let provider = Provider()
        let actual = make(provider); actual.zoom(1); actual.center(on: MapFixture.point(35, 129)); actual.reload()
        XCTAssertTrue(provider.requests.isEmpty); XCTAssertFalse(actual.loading); XCTAssertNil(actual.image)
    }
    func testVisibleMapLoadsOnlySelectedViewportAndSameVisibilityDoesNotRefetch() async {
        let provider = Provider(), map = make(provider)
        map.setVisible(true); await eventually { provider.pending.count == 1 }; provider.complete(0)
        await eventually { map.image != nil }; map.setVisible(true); XCTAssertEqual(provider.requests.count, 1)
        XCTAssertEqual(provider.requests[0], map.initial); XCTAssertFalse(map.loading); map.setVisible(false)
    }
    func testRapidZoomButtonsCoalesceIntoLatestViewport() async {
        let provider = Provider(), map = make(provider, delay: 20_000_000)
        map.setVisible(true); map.zoom(1); map.zoom(1); map.zoom(-1)
        await eventually { provider.pending.count == 1 }; XCTAssertEqual(provider.requests[0].level, 4)
        provider.complete(0); await eventually { !map.loading }; XCTAssertEqual(provider.requests.count, 1); map.setVisible(false)
    }
    func testLateOldMapCannotReplaceNewViewport() async {
        let provider = Provider(), map = make(provider)
        map.setVisible(true); await eventually { provider.pending.count == 1 }
        map.zoom(1); await eventually { provider.pending.count == 2 }
        var fresh = MapFixture.header; fresh.append(9)
        provider.complete(1, data: fresh); await eventually { map.image == fresh }
        provider.complete(0); try? await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertEqual(map.image, fresh); XCTAssertEqual(map.viewport.level, 4); map.setVisible(false)
    }
    func testLeavingMapInvalidatesInFlightImageAndNextAppearanceReloads() async {
        let provider = Provider(), map = make(provider)
        map.setVisible(true); await eventually { provider.pending.count == 1 }; map.setVisible(false); provider.complete(0)
        try? await Task.sleep(nanoseconds: 5_000_000); XCTAssertNil(map.image); XCTAssertFalse(map.loading)
        map.setVisible(true); await eventually { provider.pending.count == 2 }; provider.complete(1)
        await eventually { map.image != nil }; map.setVisible(false)
    }
    func testMapInvalidPNGAndRetryDoNotDisplayUntrustedData() async {
        let provider = Provider(), map = make(provider)
        map.setVisible(true); await eventually { provider.pending.count == 1 }; provider.complete(0, data: Data("not png".utf8))
        await eventually { map.failure != nil }; XCTAssertNil(map.image); XCTAssertEqual(map.failure, .invalidImage)
        map.reload(); await eventually { provider.pending.count == 2 }; provider.complete(1)
        await eventually { map.image != nil }; XCTAssertNil(map.failure); map.setVisible(false)
    }
    func testMapUnsolicitedProviderCancellationDoesNotLeaveSpinnerForever() async {
        let provider = Provider(), map = make(provider)
        map.setVisible(true); await eventually { provider.pending.count == 1 }; provider.pending[0].resume(throwing: CancellationError())
        await eventually { !map.loading }; XCTAssertEqual(map.failure, .unavailable); map.setVisible(false)
    }
    func testMapResetRestoresInitialBoundsAndExplicitlyRefreshes() async {
        let provider = Provider(), map = make(provider)
        map.setVisible(true); await eventually { provider.pending.count == 1 }; provider.complete(0); await eventually { !map.loading }
        map.center(on: MapFixture.point(35, 129)); await eventually { provider.pending.count == 2 }; provider.complete(1); await eventually { !map.loading }
        map.reset(); await eventually { provider.pending.count == 3 }; XCTAssertEqual(provider.requests[2], map.initial)
        provider.complete(2); await eventually { !map.loading }; map.setVisible(false)
    }
}
