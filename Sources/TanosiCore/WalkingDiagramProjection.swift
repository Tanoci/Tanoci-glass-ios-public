import Foundation

/// Exact Android north-up diagram projection, distinct from the Kakao street map.
public struct WalkingDiagramProjection: Sendable {
    private let maximumLatitude: Double
    private let minimumLongitude: Double
    private let longitudeScale: Double
    public let width: Double
    public let height: Double
    public init?(points: [NavigationPoint]) {
        guard points.count >= 2, let minimumLatitude = points.map(\.latitude).min(), let maximumLatitude = points.map(\.latitude).max(),
              let minimumLongitude = points.map(\.longitude).min(), let maximumLongitude = points.map(\.longitude).max() else { return nil }
        self.maximumLatitude = maximumLatitude; self.minimumLongitude = minimumLongitude
        longitudeScale = max(0.01, cos(WalkingMath.radians((minimumLatitude + maximumLatitude) / 2))) * 111_320
        width = max(20, (maximumLongitude - minimumLongitude) * longitudeScale)
        height = max(20, (maximumLatitude - minimumLatitude) * 111_320)
    }
    public func project(_ point: NavigationPoint) -> (x: Double, y: Double) {
        ((point.longitude - minimumLongitude) * longitudeScale, (maximumLatitude - point.latitude) * 111_320)
    }
}
