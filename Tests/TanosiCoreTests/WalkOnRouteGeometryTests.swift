import XCTest
@testable import TanosiCore

final class WalkOnRouteGeometryTests: XCTestCase {
    private func point(_ latitude: Double, _ longitude: Double) throws -> NavigationPoint {
        try NavigationPoint(latitude: latitude, longitude: longitude)
    }

    func testArrowsFollowWalkOnSpacingAndDirection() throws {
        let arrows = WalkOnRouteGeometry.directionArrows([
            try point(37.0, 127.0), try point(37.0, 127.003)
        ])
        XCTAssertEqual(arrows.count, 2)
        XCTAssertTrue(arrows.allSatisfy { $0.angleDegrees == 0 })
        XCTAssertEqual(WalkOnRouteGeometry.directionArrows([
            try point(37.0, 127.0), try point(37.0, 127.0001)
        ]).count, 0)
    }

    func testCompletedPathEndsAtProgressBoundary() throws {
        let points = [try point(37.0, 127.0), try point(37.0, 127.001), try point(37.0, 127.002)]
        let firstLength = WalkOnRouteGeometry.distance(points[0], points[1])
        XCTAssertTrue(WalkOnRouteGeometry.completedPath(points, progressMeters: 0).isEmpty)
        let completed = WalkOnRouteGeometry.completedPath(points, progressMeters: firstLength * 1.5)
        XCTAssertEqual(completed.count, 3)
        XCTAssertEqual(completed[1], points[1])
        XCTAssertEqual(completed[2].longitude, 127.0015, accuracy: 0.000001)
        XCTAssertEqual(WalkOnRouteGeometry.completedPath(points, progressMeters: firstLength * 3), points)
    }

    func testWalkOnStepClassification() {
        XCTAssertEqual(WalkOnManeuver(guidance: "횡단보도에서 좌회전"), .crosswalk)
        XCTAssertEqual(WalkOnManeuver(guidance: "계단 이용"), .stairs)
        XCTAssertEqual(WalkOnManeuver(guidance: "좌측으로 이동"), .left)
        XCTAssertEqual(WalkOnManeuver(guidance: "오른쪽 길"), .right)
        XCTAssertEqual(WalkOnManeuver.noticeLabel("완만한 경사"), "경사로")
    }
}
