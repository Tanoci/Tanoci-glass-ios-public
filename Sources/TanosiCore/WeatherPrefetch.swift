import Foundation

public enum WeatherPrefetchOutcome: Equatable, Sendable { case refreshed, cacheChanged }

/// Passive, process-local observation. No GPS request or precise-coordinate
/// disk persistence. A cold process may have no usable last location and must skip.
@MainActor public final class WeatherLastKnownLocation {
    public struct Fix: Sendable {
        public let point: WeatherCoordinate, timestamp: Date
        public init(point: WeatherCoordinate, timestamp: Date) { self.point = point; self.timestamp = timestamp }
    }
    private var fix: Fix?
    public init() {}
    public func record(_ candidate: Fix, now: Date = Date()) {
        guard Self.valid(candidate, now: now), fix.map({ candidate.timestamp >= $0.timestamp }) ?? true else { return }
        // Match Android lastKnownLocation: retain the already granted precision
        // only in memory. WeatherCacheEntry alone coarsens the durable cache.
        fix = candidate
    }
    public func latest(system: Fix? = nil, now: Date = Date()) -> Fix? {
        if let system { record(system, now: now) }
        guard let fix, Self.valid(fix, now: now) else { return nil }; return fix
    }
    public func clear() { fix = nil }
    private static func valid(_ fix: Fix, now: Date) -> Bool {
        fix.timestamp.timeIntervalSince1970.isFinite && fix.timestamp.timeIntervalSince1970 > 0
            && now.timeIntervalSince1970.isFinite && now >= fix.timestamp
    }
}
