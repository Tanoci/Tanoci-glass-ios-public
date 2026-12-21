import Foundation

public enum WalkingGeometryReason: Int, Sendable {
    case ready, notWalking, invalidStepCount, nonWalkingStep, tooManyPoints, emptyStep, missingMovementPath
    case disconnectedSteps, noMovementGeometry, lengthOutOfRange, destinationTooFar
    public var message: String? {
        switch self {
        case .ready: return nil
        case .notWalking: return "도보 경로가 아니어서 보행 안내를 시작하지 않았어요. 이동 방식을 확인해 주세요."
        case .invalidStepCount: return "경로의 안내 구간 정보를 확인하지 못했어요. 경로를 다시 불러오거나 카카오맵에서 확인해 주세요."
        case .nonWalkingStep: return "도보가 아닌 이동 구간이 포함되어 있어요. 카카오맵에서 경로를 확인해 주세요."
        case .tooManyPoints: return "경로 정보가 너무 커서 보행 안내를 시작하지 않았어요. 카카오맵에서 확인해 주세요."
        case .emptyStep: return "일부 안내 구간의 경로 좌표가 빠져 있어요. 경로를 다시 불러오거나 카카오맵에서 확인해 주세요."
        case .missingMovementPath: return "이동 구간의 점 위치만 있고 실제 경로선이 없어요. 카카오맵에서 경로를 확인해 주세요."
        case .disconnectedSteps: return "안내 구간 사이의 경로 좌표가 이어지지 않아요. 빈 구간을 임의로 연결하지 않고 안내를 보류했어요."
        case .noMovementGeometry: return "이동할 경로선을 확인하지 못했어요. 출발지와 목적지를 확인해 주세요."
        case .lengthOutOfRange: return "이 경로의 길이는 현재 보행 안내 범위를 벗어나요. 카카오맵에서 확인해 주세요."
        case .destinationTooFar: return "경로 끝과 선택한 가게 위치가 너무 멀리 떨어져 있어요. 가게 입구와 경로를 카카오맵에서 확인해 주세요."
        }
    }
}
public struct WalkingGeometryDiagnostic: Equatable, Sendable {
    public internal(set) var reason: WalkingGeometryReason = .ready
    public internal(set) var firstFailureStepIndex = -1
    public let stepCount: Int
    public let pointCount: Int
    public let emptyStepCount: Int
    public let singlePointMovingStepCount: Int
    public internal(set) var segmentCount = 0
    public internal(set) var gapOverLimitCount = 0
    public internal(set) var maxStepGapDecimeters = -1
    public internal(set) var endpointGapDecimeters = -1
    public internal(set) var geometryDecimeters = -1
    public var accepted: Bool { reason == .ready }
}
public enum WalkingGeometryPolicy {
    public static func inspect(_ route: NavigationRoute, destination: PlaceCandidate) -> WalkingGeometryDiagnostic {
        var result = WalkingGeometryDiagnostic(stepCount: route.steps.count,
            pointCount: route.steps.reduce(0) { $0 + $1.points.count }, emptyStepCount: route.steps.filter { $0.points.isEmpty }.count,
            singlePointMovingStepCount: route.steps.filter { $0.points.count == 1 && $0.distanceMeters > 0 }.count)
        func reject(_ reason: WalkingGeometryReason, _ index: Int = -1) {
            if result.reason == .ready { result.reason = reason; result.firstFailureStepIndex = index }
        }
        guard route.mode == .walk else { reject(.notWalking); return result }
        guard (1...512).contains(route.steps.count) else { reject(.invalidStepCount); return result }
        guard result.pointCount <= 50_000 else { reject(.tooManyPoints); return result }
        if let index = route.steps.firstIndex(where: { $0.kind != .walking }) { reject(.nonWalkingStep, index); return result }
        guard let destinationPoint = try? NavigationPoint(latitude: destination.latitude, longitude: destination.longitude) else { reject(.destinationTooFar); return result }
        var length = 0.0; var maximumGap = 0.0
        for (index, step) in route.steps.enumerated() {
            if step.points.isEmpty { reject(.emptyStep, index) }
            else if step.points.count < 2 && step.distanceMeters > 0 { reject(.missingMovementPath, index) }
            if index > 0, let previous = route.steps[index - 1].points.last, let first = step.points.first {
                let gap = WalkingMath.distance(previous, first); maximumGap = max(maximumGap, gap)
                if gap > 5 { result.gapOverLimitCount += 1; reject(.disconnectedSteps, index) }
                else if gap > 0.05 { result.segmentCount += 1; length += gap }
            }
            for (from, to) in zip(step.points, step.points.dropFirst()) {
                let distance = WalkingMath.distance(from, to)
                if distance > 0.05 { result.segmentCount += 1; length += distance }
            }
        }
        let endpoint = route.steps.last?.points.last.map { WalkingMath.distance($0, destinationPoint) }
        if result.segmentCount == 0 { reject(.noMovementGeometry) }
        else if !(5...100_000).contains(length) { reject(.lengthOutOfRange) }
        if let endpoint, endpoint > 250.000001 { reject(.destinationTooFar, route.steps.count - 1) }
        result.maxStepGapDecimeters = WalkingMath.decimeters(maximumGap)
        result.endpointGapDecimeters = endpoint.map(WalkingMath.decimeters) ?? -1
        result.geometryDecimeters = WalkingMath.decimeters(length)
        return result
    }
}
enum WalkingMath {
    static let earth = 6_371_000.0
    static func radians(_ value: Double) -> Double { value * .pi / 180 }
    static func degrees(_ value: Double) -> Double { value * 180 / .pi }
    static func longitude(_ value: Double) -> Double { (value + 540).truncatingRemainder(dividingBy: 360) - 180 }
    static func distance(_ a: NavigationPoint, _ b: NavigationPoint) -> Double {
        let lat = radians(b.latitude - a.latitude), lon = radians(longitude(b.longitude - a.longitude))
        let value = pow(sin(lat / 2), 2) + cos(radians(a.latitude)) * cos(radians(b.latitude)) * pow(sin(lon / 2), 2)
        return 2 * earth * asin(sqrt(min(1, max(0, value))))
    }
    static func bearing(_ a: NavigationPoint, _ b: NavigationPoint) -> Double {
        let delta = radians(longitude(b.longitude - a.longitude)), latA = radians(a.latitude), latB = radians(b.latitude)
        return (degrees(atan2(sin(delta) * cos(latB), cos(latA) * sin(latB) - sin(latA) * cos(latB) * cos(delta))) + 360).truncatingRemainder(dividingBy: 360)
    }
    static func decimeters(_ value: Double) -> Int { Int(min(Double(Int32.max), max(0, value * 10)).rounded()) }
    static func roundedDistance(_ value: Double) -> Int { max(5, Int((value / 5).rounded()) * 5) }
}
struct WalkingProjection { let segmentIndex: Int; let progress: Double; let distance: Double; let bearing: Double }
struct WalkingGeometry {
    struct Segment { let from: NavigationPoint; let to: NavigationPoint; let start: Double; let length: Double; var end: Double { start + length } }
    let segments: [Segment]
    let stepStarts: [Double]
    let length: Double
    let start: NavigationPoint
    let end: NavigationPoint
    init?(_ route: NavigationRoute, diagnostic: WalkingGeometryDiagnostic) {
        guard diagnostic.accepted else { return nil }
        var segments: [Segment] = []; var starts: [Double] = []; var cumulative = 0.0; var previous: NavigationPoint?
        for step in route.steps {
            guard let first = step.points.first else { return nil }
            if let previous {
                let gap = WalkingMath.distance(previous, first)
                if gap > 0.05 { segments.append(Segment(from: previous, to: first, start: cumulative, length: gap)); cumulative += gap }
            }
            starts.append(cumulative)
            for (from, to) in zip(step.points, step.points.dropFirst()) {
                let length = WalkingMath.distance(from, to)
                if length > 0.05 { segments.append(Segment(from: from, to: to, start: cumulative, length: length)); cumulative += length }
            }
            previous = step.points.last
        }
        guard let start = segments.first?.from, let end = previous else { return nil }
        self.segments = segments; stepStarts = starts; length = cumulative; self.start = start; self.end = end
    }
    func projections(_ point: NavigationPoint, lower: Double, upper: Double) -> [WalkingProjection] {
        var left = 0, right = segments.count
        while left < right { let middle = (left + right) / 2; if segments[middle].end < lower { left = middle + 1 } else { right = middle } }
        var results: [WalkingProjection] = []
        for index in left..<segments.count {
            let s = segments[index]; if s.start > upper { break }
            let scale = cos(WalkingMath.radians((s.from.latitude + s.to.latitude) / 2))
            let dx = WalkingMath.radians(WalkingMath.longitude(s.to.longitude - s.from.longitude)) * WalkingMath.earth * scale
            let dy = WalkingMath.radians(s.to.latitude - s.from.latitude) * WalkingMath.earth
            let px = WalkingMath.radians(WalkingMath.longitude(point.longitude - s.from.longitude)) * WalkingMath.earth * scale
            let py = WalkingMath.radians(point.latitude - s.from.latitude) * WalkingMath.earth
            let minimum = min(1, max(0, (lower - s.start) / s.length)), maximum = min(1, max(0, (upper - s.start) / s.length))
            let fraction = min(maximum, max(minimum, (px * dx + py * dy) / (dx * dx + dy * dy)))
            guard let projected = try? NavigationPoint(latitude: s.from.latitude + (s.to.latitude - s.from.latitude) * fraction,
                longitude: WalkingMath.longitude(s.from.longitude + WalkingMath.longitude(s.to.longitude - s.from.longitude) * fraction)) else { continue }
            results.append(WalkingProjection(segmentIndex: index, progress: s.start + s.length * fraction,
                distance: WalkingMath.distance(point, projected), bearing: WalkingMath.bearing(s.from, s.to)))
        }
        return results
    }
}
