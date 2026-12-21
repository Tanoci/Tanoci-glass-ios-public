import XCTest
@testable import TanosiCore

final class WalkOnRouteBriefingTests: XCTestCase {
    func testDistanceTimeAndCrosswalkCautionMatchWalkOnBriefing() throws {
        let point = try NavigationPoint(latitude: 37.5, longitude: 127.0)
        let steps = ["횡단보도 앞", "직진", "횡단보도 구간"].map {
            NavigationStep(guidance: $0, kind: .walking, distanceMeters: 200,
                           timeSeconds: 180, points: [point], stops: [], vehicles: [])
        }
        let route = NavigationRoute(mode: .walk, totalDistanceMeters: 1_100, totalTimeSeconds: 540,
                                    steps: steps, landingURL: nil, transfers: nil, fareWon: nil)
        XCTAssertEqual(WalkOnRouteBriefing.initialText(for: route, destinationName: "합성 목적지"),
            "안내를 시작합니다. " + WalkOnRouteBriefing.text(for: route, destinationName: "합성 목적지"))
        XCTAssertEqual(WalkOnRouteBriefing.text(for: route),
                       "목적지까지 일 점 일 킬로미터, 약 구 분 걸립니다. 횡단보도 앞 경로에 횡단보도 두 곳이 있습니다. 주변을 살피며 이동해 주세요.")
        XCTAssertEqual(WalkingSpeechText.guidance("1.1 km 직진하세요."), "일 점 일 km 직진하세요.")
    }
func testBriefingNamesNearbyLandmarkAndDestination() throws {
    let point = try NavigationPoint(latitude: 37.5, longitude: 127.0)
    let route = NavigationRoute(mode: .walk, totalDistanceMeters: 500, totalTimeSeconds: 300,
        steps: [NavigationStep(guidance: "우지커피 다산한강갤러리점 앞에서 우회전하세요.", kind: .walking, distanceMeters: 500,
            timeSeconds: 300, points: [point], stops: [], vehicles: [])],
        landingURL: nil, transfers: nil, fareWon: nil)
    let nearby = PlaceCandidate(id: "123", name: "우지커피 다산한강갤러리점", address: "합성 주소",
        latitude: point.latitude, longitude: point.longitude)
    let briefing = WalkOnRouteBriefing.text(for: route, destinationName: "도착 카페", landmarks: [0: nearby])
    XCTAssertTrue(briefing.contains("우지커피 다산한강갤러리점 방향으로 이동하세요."))
    XCTAssertTrue(briefing.contains("목적지인 도착 카페 방향으로 이동하세요."))
    let routeOnlyBriefing = WalkOnRouteBriefing.text(for: route, destinationName: "도착 카페")
    XCTAssertTrue(routeOnlyBriefing.contains("우지커피 다산한강갤러리점 방향으로 이동하세요."))
}
}
