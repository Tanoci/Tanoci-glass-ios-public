import Foundation

public struct NamedWeatherQuery: Equatable, Sendable {
    public let city: String, countryCode: String?
    public init(city: String, countryCode: String?) { self.city = city; self.countryCode = countryCode }
}
public struct NamedWeatherPlace: Equatable, Sendable {
public let name: String, countryCode: String, latitude: Double, longitude: Double, featureCode: String, timeZoneIdentifier: String?
public init(name: String, countryCode: String, latitude: Double, longitude: Double, featureCode: String = "", timeZoneIdentifier: String? = nil) {
self.name = name; self.countryCode = countryCode; self.latitude = latitude; self.longitude = longitude; self.featureCode = featureCode; self.timeZoneIdentifier = timeZoneIdentifier
    }
    public var valid: Bool {
        WeatherRequestPolicy.safe(name) && countryCode.range(of: #"^[A-Z]{2}$"#, options: .regularExpression) != nil
            && latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
}
public enum NamedWeatherLocationPolicy {
    public static func query(_ displayName: String) -> NamedWeatherQuery? {
        let value = displayName.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WeatherRequestPolicy.safe(value) else { return nil }
        let locales = [Locale(identifier: "ko_KR"), Locale(identifier: "en_US")]
        var names: [(String, String)] = []
        for code in Locale.isoRegionCodes {
            for locale in locales {
                if let name = locale.localizedString(forRegionCode: code), name.utf16.count >= 2 { names.append((name, code)) }
            }
        }
        names.sort { lhs, rhs in
            let left = lhs.0.utf16.count, right = rhs.0.utf16.count
            return left == right ? lhs.0 < rhs.0 : left > right
        }
        for (name, code) in names {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            for pattern in ["^" + escaped + #"[,\s]+"#, #"[,\s]+"# + escaped + "$"] {
                if value.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                    let city = value.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespacesAndNewlines)
                    return WeatherRequestPolicy.safe(city) ? .init(city: city, countryCode: code) : nil
                }
            }
        }
        return .init(city: value, countryCode: nil)
    }
    public static func select(_ query: NamedWeatherQuery, results: [NamedWeatherPlace], anchor: NamedWeatherPlace? = nil) -> NamedWeatherPlace? {
        guard WeatherRequestPolicy.safe(query.city), query.countryCode.map({ $0.range(of: #"^[A-Z]{2}$"#, options: .regularExpression) != nil }) ?? true else { return nil }
        let requested = WeatherRequestPolicy.key(query.city), hangul = query.city.unicodeScalars.allSatisfy { (0xAC00...0xD7A3).contains($0.value) }
        let exact = unique(results.prefix(100).filter { candidate in
            candidate.valid && (query.countryCode == nil || candidate.countryCode == query.countryCode)
                && (WeatherRequestPolicy.key(candidate.name) == requested || (hangul && WeatherRequestPolicy.key(candidate.name) == requested + "시"))
                && (anchor.map { nearEnough($0, candidate) } ?? true)
        })
        let populated = exact.filter { $0.featureCode.hasPrefix("PPL") }, choices = populated.isEmpty ? exact : populated
        return choices.count == 1 ? choices[0] : nil
    }
    public static func nearEnough(_ first: NamedWeatherPlace, _ second: NamedWeatherPlace) -> Bool {
        guard first.valid, second.valid, first.countryCode == second.countryCode else { return false }
        let lat = (first.latitude - second.latitude) * 111.2
        let lon = (first.longitude - second.longitude) * 111.2 * cos((first.latitude + second.latitude) / 2 * .pi / 180)
        return hypot(lat, lon) <= 50
    }
    public static func uniqueAlias(_ values: [NamedWeatherPlace]) -> NamedWeatherPlace? {
        let values = unique(values.filter(\.valid)); return values.count == 1 ? values[0] : nil
    }
    private static func unique(_ values: [NamedWeatherPlace]) -> [NamedWeatherPlace] {
        var result: [NamedWeatherPlace] = []
        for value in values where !result.contains(where: { $0.countryCode == value.countryCode && $0.latitude == value.latitude && $0.longitude == value.longitude }) { result.append(value) }
        return result
    }
}
