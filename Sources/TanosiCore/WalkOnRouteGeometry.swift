import Foundation

/// Swift translation of WalkOn's route_direction_arrows.dart.
public struct WalkOnDirectionArrow: Equatable, Sendable {
    public let point: NavigationPoint
    public let angleDegrees: Int
}

public enum WalkOnRouteGeometry {
    public static func completedPath(_ points: [NavigationPoint], progressMeters: Double) -> [NavigationPoint] {
        guard points.count > 1, progressMeters.isFinite, progressMeters > 0 else { return [] }
        var completed = [points[0]]
        var distanceSoFar = 0.0
        for (start, end) in zip(points, points.dropFirst()) {
            let length = distance(start, end)
            if distanceSoFar + length <= progressMeters {
                completed.append(end)
                distanceSoFar += length
                continue
            }
            let fraction = length > 0 ? (progressMeters - distanceSoFar) / length : 0
            if let boundary = try? NavigationPoint(
                latitude: start.latitude + (end.latitude - start.latitude) * fraction,
                longitude: start.longitude + (end.longitude - start.longitude) * fraction
            ) { completed.append(boundary) }
            break
        }
        return completed.count > 1 ? completed : []
    }

    public static func directionArrows(
        _ points: [NavigationPoint],
        minimumSpacingMeters: Double = 100,
        maximumCount: Int = 24
    ) -> [WalkOnDirectionArrow] {
        guard points.count >= 2, maximumCount > 0 else { return [] }
        let lengths = (1..<points.count).map { distance(points[$0 - 1], points[$0]) }
        let totalMeters = lengths.reduce(0, +)
        guard totalMeters >= minimumSpacingMeters else { return [] }
        let spacing = max(minimumSpacingMeters, totalMeters / Double(maximumCount))
        var arrows: [WalkOnDirectionArrow] = []
        var passedMeters = 0.0
        var nextMeters = spacing
        for index in 1..<points.count {
            let length = lengths[index - 1]
            guard length >= 1 else { passedMeters += length; continue }
            let start = points[index - 1], end = points[index]
            let latitudeScale = cos((start.latitude + end.latitude) * .pi / 360)
            let east = (end.longitude - start.longitude) * latitudeScale
            let north = end.latitude - start.latitude
            let angle = Int((atan2(-north, east) * 180 / .pi).rounded())
            while nextMeters < passedMeters + length && arrows.count < maximumCount {
                let fraction = (nextMeters - passedMeters) / length
                if let point = try? NavigationPoint(
                    latitude: start.latitude + (end.latitude - start.latitude) * fraction,
                    longitude: start.longitude + (end.longitude - start.longitude) * fraction
                ) {
                    arrows.append(WalkOnDirectionArrow(point: point, angleDegrees: angle))
                }
                nextMeters += spacing
            }
            passedMeters += length
        }
        return arrows
    }

    /// WalkOn uses Geolocator.distanceBetween for each segment.
    public static func distance(_ start: NavigationPoint, _ end: NavigationPoint) -> Double {
        let latitude1 = start.latitude * .pi / 180
        let latitude2 = end.latitude * .pi / 180
        let deltaLatitude = latitude2 - latitude1
        let deltaLongitude = (end.longitude - start.longitude) * .pi / 180
        let a = pow(sin(deltaLatitude / 2), 2)
            + cos(latitude1) * cos(latitude2) * pow(sin(deltaLongitude / 2), 2)
        return 6_371_000 * 2 * atan2(sqrt(a), sqrt(max(0, 1 - a)))
    }
}

/// Swift translation of WalkOn's WalkingStep classification in walking_route.dart.
public enum WalkOnManeuver: String, Sendable {
    case straight, left, right, crosswalk, stairs, arrival

    public init(guidance: String) {
        if guidance.contains("횡단보도") || guidance.contains("건널목") { self = .crosswalk }
        else if guidance.contains("계단") { self = .stairs }
        else if ["좌회전", "왼쪽", "좌측"].contains(where: guidance.contains) { self = .left }
        else if ["우회전", "오른쪽", "우측"].contains(where: guidance.contains) { self = .right }
        else { self = .straight }
    }

    public static func noticeLabel(_ guidance: String) -> String? {
        if guidance.contains("횡단보도") || guidance.contains("건널목") { return "횡단보도" }
        for (keyword, label) in [("계단", "계단"), ("육교", "육교"), ("지하도", "지하도"), ("경사", "경사로")] {
            if guidance.contains(keyword) { return label }
        }
        return nil
    }
}
