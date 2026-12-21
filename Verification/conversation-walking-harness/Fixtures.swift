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

