import Foundation
import TanosiCore

@MainActor enum PhoneWeatherLastLocation {
    static let cacheKey = "tanoci.weather-cache.v1"
    static let locationKey = "tanoci.weather-location.v1"
    static let shared = WeatherLastKnownLocation()
    private static let maxAge: TimeInterval = 6 * 3_600

    static func record(latitude: Double, longitude: Double, accuracy: Double, timestamp: Date,
                       persist: Bool = false, defaults: UserDefaults = .standard) {
        guard accuracy.isFinite, accuracy >= 0, let point = try? WeatherCoordinate(latitude: latitude, longitude: longitude) else { return }
        let age = Date().timeIntervalSince(timestamp)
        guard age.isFinite, (0...300).contains(age) else { return }
        shared.record(.init(point: point, timestamp: timestamp))
        if persist {
            defaults.set([(latitude * 100).rounded() / 100, (longitude * 100).rounded() / 100, timestamp.timeIntervalSince1970], forKey: locationKey)
        }
    }

    static func latest(defaults: UserDefaults = .standard, now: Date = Date()) -> WeatherCoordinate? {
        if defaults === UserDefaults.standard, let fix = shared.latest(now: now),
           (0...maxAge).contains(now.timeIntervalSince(fix.timestamp)) { return fix.point }
        guard let saved = defaults.array(forKey: locationKey) as? [Double], saved.count == 3,
              (0...maxAge).contains(now.timeIntervalSince1970 - saved[2]),
              let point = try? WeatherCoordinate(latitude: saved[0], longitude: saved[1]) else {
            defaults.removeObject(forKey: locationKey)
            return nil
        }
        return point
    }

    static func clear(defaults: UserDefaults = .standard) {
        shared.clear()
        defaults.removeObject(forKey: locationKey)
    }
}
