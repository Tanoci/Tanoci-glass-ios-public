@preconcurrency import CoreLocation
import Foundation
import TanosiCore

final class WeatherPrefetchCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

enum WeatherPrefetchRunResult { case refreshed, skipped, retry }

/// A background refresh uses an already observed fix. It never requests
/// authorization, starts location updates or substitutes a named-city cache.
@MainActor final class PhoneWeatherPrefetch {
    private let defaults: UserDefaults
    private let access: @MainActor () async -> Bool
    private let lastLocation: @MainActor () -> WeatherCoordinate?
    private let fetch: @MainActor (WeatherCoordinate) async throws -> WeatherBrief
    private var busy = false, cancellation: WeatherPrefetchCancellation?
    private lazy var repository = WeatherRepository(load: { [defaults] in defaults.data(forKey: PhoneWeatherLastLocation.cacheKey) },
        save: { [defaults] data in defaults.set(data, forKey: PhoneWeatherLastLocation.cacheKey) },
        fetch: { [unowned self] point in
            try checkCancellation()
            guard await access() else { throw WeatherFailure.permissionMissing }
            try checkCancellation()
            let result = try await fetch(point)
            try checkCancellation()
            guard await access() else { throw WeatherFailure.permissionMissing }
            try checkCancellation(); return result
        })
    init(defaults: UserDefaults = .standard, access: (@MainActor () async -> Bool)? = nil,
         lastLocation: (@MainActor () -> WeatherCoordinate?)? = nil,
         fetch: (@MainActor (WeatherCoordinate) async throws -> WeatherBrief)? = nil) {
        self.defaults = defaults
        self.access = access ?? { await Self.permitted() }
        self.lastLocation = lastLocation ?? { Self.lastKnown() }
        let client = MetNorwayWeatherClient()
        self.fetch = fetch ?? { try await client.fetch($0) }
    }
    func run(cancellation: WeatherPrefetchCancellation) async -> WeatherPrefetchRunResult {
        guard !busy else { return .retry }
        busy = true; self.cancellation = cancellation
        defer { busy = false; self.cancellation = nil }
        do {
            try checkCancellation()
            guard await access() else { PhoneWeatherLastLocation.clear(defaults: defaults); return .skipped }
            try checkCancellation()
            guard let point = lastLocation() else { return .skipped }
            let outcome = try await repository.prefetch(point)
            return outcome == .refreshed ? .refreshed : .skipped
        } catch WeatherFailure.permissionMissing {
            PhoneWeatherLastLocation.clear(defaults: defaults); return .skipped
        } catch { return .retry }
    }
    func cancel() { cancellation?.cancel(); repository.cancelPending() }
    private func checkCancellation() throws {
        try Task.checkCancellation(); guard cancellation?.cancelled == false else { throw CancellationError() }
    }
    private static func permitted() async -> Bool {
        guard await Task.detached(operation: { CLLocationManager.locationServicesEnabled() }).value else { return false }
        let status = CLLocationManager().authorizationStatus
        return status == .authorizedAlways || status == .authorizedWhenInUse
    }
    private static func lastKnown() -> WeatherCoordinate? {
        let manager = CLLocationManager()
        let system = manager.location.flatMap { location -> WeatherLastKnownLocation.Fix? in
            guard location.horizontalAccuracy.isFinite, location.horizontalAccuracy >= 0,
                  let point = try? WeatherCoordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude) else { return nil }
            return .init(point: point, timestamp: location.timestamp)
        }
        return PhoneWeatherLastLocation.shared.latest(system: system)?.point
    }
}
