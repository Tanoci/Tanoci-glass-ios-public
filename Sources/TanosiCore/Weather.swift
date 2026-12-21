import Foundation

public struct WeatherHTTPFailure: Error, Sendable {
    public let status: Int
    public init(status: Int) { self.status = (100...599).contains(status) ? status : 0 }
}

public enum WeatherFailure: String, Error, Sendable {
    case permissionMissing = "permission_missing", locationUnavailable = "location_fix_unavailable"
    case timeout = "weather_timeout", dns = "weather_dns", connection = "weather_connection", tls = "weather_tls"
    case http = "weather_http", format = "weather_format", failed = "weather_failed"
    public var message: String {
        switch self {
        case .permissionMissing: return "현재 위치를 확인할 수 없어요. iPhone 설정 > 타노시 > 위치에서 '앱을 사용하는 동안'으로 위치 권한을 켜 주세요. 도시 이름을 말씀하시면 그 지역 날씨는 바로 알려 드려요."
        case .locationUnavailable: return "지금 위치를 받아오지 못했어요. iPhone 설정에서 위치 서비스와 타노시의 위치 권한(정확한 위치)이 켜져 있는지 확인해 주세요. 도시 이름을 말씀하시면 그 지역 날씨는 바로 알려 드려요."
        case .timeout: return "날씨 서비스의 응답이 늦어 확인하지 못했어요. 잠시 후 다시 요청해 주세요."
        case .dns, .connection, .tls: return "날씨 서비스에 연결하지 못했어요. 휴대폰 인터넷 전체가 끊긴 것으로 확인된 것은 아니에요."
        case .http: return "날씨 서버에서 정상 응답을 받지 못했어요. 잠시 후 다시 요청해 주세요."
        case .format: return "날씨 서버 응답을 해석하지 못했어요. 위치 권한 문제는 아니에요."
        case .failed: return "날씨 조회를 완료하지 못했어요. 잠시 후 다시 요청해 주세요."
        }
    }
}

/// Phone-local coordinate: never encode this object into an AI tool result.
public struct WeatherCoordinate: Equatable, Sendable {
    public let latitude: Double, longitude: Double
    public init(latitude: Double, longitude: Double) throws {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude),
              latitude != 0 || longitude != 0 else { throw WeatherFailure.locationUnavailable }
        self.latitude = latitude; self.longitude = longitude
    }
}

public struct WeatherBrief: Codable, Equatable, Sendable {
    public let temperature: Double, apparentTemperature: Double?, currentCode: Int
    public let windSpeed: Double?, todayMax: Double, todayMin: Double, todayRainChance: Int?
    public let tomorrowCode: Int?, tomorrowMax: Double?, tomorrowMin: Double?, tomorrowRainChance: Int?
    public let humidity: Double?, windDirection: Double?, windGust: Double?, pressure: Double?, cloudCover: Double?, ultravioletIndex: Double?, dewPoint: Double?
    public init(temperature: Double, apparentTemperature: Double?, currentCode: Int, windSpeed: Double? = nil,
                todayMax: Double, todayMin: Double, todayRainChance: Int? = nil,
                tomorrowCode: Int? = nil, tomorrowMax: Double? = nil, tomorrowMin: Double? = nil, tomorrowRainChance: Int? = nil,
                humidity: Double? = nil, windDirection: Double? = nil, windGust: Double? = nil, pressure: Double? = nil,
                cloudCover: Double? = nil, ultravioletIndex: Double? = nil, dewPoint: Double? = nil) throws {
        self.temperature = temperature; self.apparentTemperature = apparentTemperature; self.currentCode = currentCode; self.windSpeed = windSpeed
        self.todayMax = todayMax; self.todayMin = todayMin; self.todayRainChance = todayRainChance
        self.tomorrowCode = tomorrowCode; self.tomorrowMax = tomorrowMax; self.tomorrowMin = tomorrowMin; self.tomorrowRainChance = tomorrowRainChance
        self.humidity = humidity; self.windDirection = windDirection; self.windGust = windGust; self.pressure = pressure
        self.cloudCover = cloudCover; self.ultravioletIndex = ultravioletIndex; self.dewPoint = dewPoint
        guard valid else { throw WeatherFailure.format }
    }
    public var valid: Bool {
        func temperature(_ number: Double) -> Bool { number.isFinite && (-130...100).contains(number) }
        func rain(_ number: Int?) -> Bool { number.map { (0...100).contains($0) } ?? true }
        let tomorrow = [tomorrowCode != nil, tomorrowMax != nil, tomorrowMin != nil]
        guard temperature(self.temperature), apparentTemperature.map(temperature) ?? true, temperature(todayMax), temperature(todayMin),
              todayMin <= todayMax, (0...999).contains(currentCode), rain(todayRainChance), rain(tomorrowRainChance),
              windSpeed.map({ $0.isFinite && (0...500).contains($0) }) ?? true,
              humidity.map({ $0.isFinite && (0...100).contains($0) }) ?? true,
              windDirection.map({ $0.isFinite && (0...360).contains($0) }) ?? true,
              windGust.map({ $0.isFinite && (0...500).contains($0) }) ?? true,
              pressure.map({ $0.isFinite && (800...1200).contains($0) }) ?? true,
              cloudCover.map({ $0.isFinite && (0...100).contains($0) }) ?? true,
              ultravioletIndex.map({ $0.isFinite && (0...30).contains($0) }) ?? true,
              dewPoint.map(temperature) ?? true,
              tomorrow.allSatisfy({ $0 }) || tomorrow.allSatisfy({ !$0 }) else { return false }
        if let min = tomorrowMin, let max = tomorrowMax, let code = tomorrowCode {
            return temperature(min) && temperature(max) && min <= max && (0...999).contains(code)
        }
        return tomorrowRainChance == nil
    }
    public static func condition(_ code: Int) -> String {
        switch code {
        case 0: return "맑음"
        case 1, 2: return "대체로 맑음"
        case 3: return "흐림"
        case 45, 48: return "안개"
        case 51, 53, 55, 56, 57: return "이슬비"
        case 61, 63, 65, 66, 67, 80, 81, 82: return "비"
        case 71, 73, 75, 77, 85, 86: return "눈"
        case 95, 96, 99: return "뇌우"
        default: return "날씨 정보"
        }
    }
    /// Kotlin roundToInt rounds a negative half toward positive infinity.
    public static func rounded(_ number: Double) -> Int { Int(floor(number + 0.5)) }
    /// #377: the usual weather briefing order (as weather apps and assistants say it): now (sky, temperature,
    /// feels-like), today's lowest and highest temperature, chance of rain, one piece of advice, then tomorrow.
    /// Never "N도에서 M도 사이".
    public func spoken(ageSeconds: TimeInterval = 0, placeName: String? = nil) -> String {
        guard valid, ageSeconds.isFinite, ageSeconds >= 0, ageSeconds <= 21_600 else { return WeatherFailure.format.message }
        var result = ageSeconds > 3_600 ? "\(Int(ageSeconds / 60))분 전에 받아둔 정보예요. " : ""
        let now = Self.rounded(temperature)
        result += "\(placeName ?? "지금 계신 곳")의 현재 날씨는 \(Self.condition(currentCode)), 기온은 \(now)도예요. "
        if let apparentTemperature, abs(Self.rounded(apparentTemperature) - now) >= 2 {
            result += "체감 온도는 \(Self.rounded(apparentTemperature))도예요. "
        }
        result += "오늘 최저 기온은 \(Self.rounded(todayMin))도, 최고 기온은 \(Self.rounded(todayMax))도예요."
        if let rain = todayRainChance { result += " 비 올 확률은 최대 \(rain)퍼센트예요." }
        if let advice = Self.advice(min: todayMin, max: todayMax, rainChance: todayRainChance) { result += " " + advice }
        if let code = tomorrowCode, let min = tomorrowMin, let max = tomorrowMax {
            result += " 내일은 \(Self.condition(code)), 최저 기온 \(Self.rounded(min))도, 최고 기온 \(Self.rounded(max))도예요."
            if let rain = tomorrowRainChance { result += " 비 올 확률은 최대 \(rain)퍼센트예요." }
        }
        return result
    }
    /// One short tip for the day, most useful first; nil when nothing stands out.
    public static func advice(min: Double, max: Double, rainChance: Int?) -> String? {
        if let rain = rainChance, rain >= 60 { return "우산을 꼭 챙기세요." }
        if let rain = rainChance, rain >= 30 { return "혹시 모르니 작은 우산을 챙기면 좋아요." }
        if max <= 3 { return "많이 추우니 따뜻하게 입으세요." }
        if max - min >= 10 { return "일교차가 크니 얇은 겉옷을 챙기세요." }
        if max >= 30 { return "더우니 물을 자주 드세요." }
        return nil
    }
}

public struct WeatherSnapshot: Sendable {
    public let brief: WeatherBrief, ageSeconds: TimeInterval, fromCache: Bool
    public init(brief: WeatherBrief, ageSeconds: TimeInterval, fromCache: Bool) { self.brief = brief; self.ageSeconds = ageSeconds; self.fromCache = fromCache }
}
public enum WeatherCacheVerdict: Equatable { case fresh, staleUsable, unusable }
public struct WeatherCacheEntry: Codable, Sendable {
    public let version: Int, brief: WeatherBrief, fetchedAt: Date, latitude: Double, longitude: Double
    public init(brief: WeatherBrief, point: WeatherCoordinate, fetchedAt: Date) {
        version = 2; self.brief = brief; self.fetchedAt = fetchedAt
        latitude = Self.coarsen(point.latitude); longitude = Self.coarsen(point.longitude)
    }
    public static func coarsen(_ value: Double) -> Double { floor(value * 10 + 0.5) / 10 }
    public var valid: Bool {
        version == 2 && brief.valid && fetchedAt.timeIntervalSince1970.isFinite && fetchedAt.timeIntervalSince1970 > 0
            && latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && latitude == Self.coarsen(latitude) && longitude == Self.coarsen(longitude)
    }
    public func verdict(point: WeatherCoordinate, now: Date) -> WeatherCacheVerdict {
        let age = now.timeIntervalSince(fetchedAt)
        guard valid, age.isFinite, age >= 0, age <= 21_600,
              abs(latitude - Self.coarsen(point.latitude)) <= 0.05, abs(longitude - Self.coarsen(point.longitude)) <= 0.05 else { return .unusable }
        return age <= 3_600 ? .fresh : .staleUsable
    }
}

/// Android WeatherRepository. Only a coarse current-position cache is persisted;
/// a named city's public coordinates are never stored in that cache.
@MainActor public final class WeatherRepository {
    private let load: @MainActor () -> Data?, save: @MainActor (Data?) -> Void
    private let fetch: @MainActor (WeatherCoordinate) async throws -> WeatherBrief
    private let now: @MainActor () -> Date
    private var epoch = UUID(), busy = false
    public init(load: @escaping @MainActor () -> Data?, save: @escaping @MainActor (Data?) -> Void,
                fetch: @escaping @MainActor (WeatherCoordinate) async throws -> WeatherBrief, now: @escaping @MainActor () -> Date = { Date() }) {
        self.load = load; self.save = save; self.fetch = fetch; self.now = now
    }
    private func entry() -> WeatherCacheEntry? {
        guard let bytes = load(), bytes.count <= 8_192, let entry = try? JSONDecoder().decode(WeatherCacheEntry.self, from: bytes), entry.valid else { return nil }
        return entry
    }
    public func cached(maxAge: TimeInterval = 21_600) -> WeatherSnapshot? {
        guard maxAge.isFinite, (0...21_600).contains(maxAge), let entry = entry() else { return nil }
        let age = now().timeIntervalSince(entry.fetchedAt)
        guard age.isFinite, age >= 0, age <= maxAge else { return nil }
        return .init(brief: entry.brief, ageSeconds: age, fromCache: true)
    }
    public func clear() { epoch = UUID(); save(nil) }
    public func cancelPending() { epoch = UUID() }
    public func current(_ point: WeatherCoordinate) async throws -> WeatherSnapshot {
        try Task.checkCancellation(); guard !busy else { throw WeatherFailure.failed }
        busy = true; defer { busy = false }
        let original = load()
        let ticket = epoch, date = now(), cached = entry(), verdict = cached?.verdict(point: point, now: date)
        func current() throws { try Task.checkCancellation(); guard ticket == epoch else { throw CancellationError() } }
        if verdict == .fresh, let cached { return .init(brief: cached.brief, ageSeconds: date.timeIntervalSince(cached.fetchedAt), fromCache: true) }
        do {
            let brief = try await fetch(point); try current()
            guard brief.valid else { throw WeatherFailure.format }
            let entry = WeatherCacheEntry(brief: brief, point: point, fetchedAt: now())
            guard entry.valid else { throw WeatherFailure.format }
            // A separate background/foreground owner may have refreshed or cleared
            // the shared cache while this fetch was suspended.
            if load() == original { save(try JSONEncoder().encode(entry)) }
            return .init(brief: brief, ageSeconds: 0, fromCache: false)
        } catch is CancellationError { throw CancellationError() }
        catch {
            try current()
            // Re-evaluate after IO so expiration or a clock rollback during the
            // request cannot turn an obsolete entry into a usable response.
            if let cached, cached.verdict(point: point, now: now()) == .staleUsable {
                return .init(brief: cached.brief, ageSeconds: now().timeIntervalSince(cached.fetchedAt), fromCache: true)
            }
            throw error
        }
    }
    /// Force refresh even when the cache is fresh; failure never re-saves stale
    /// data or moves its timestamp. Cancellation retains the physical owner.
    @discardableResult public func prefetch(_ point: WeatherCoordinate) async throws -> WeatherPrefetchOutcome {
        try Task.checkCancellation(); guard !busy else { throw WeatherFailure.failed }
        busy = true; defer { busy = false }
        let ticket = epoch, original = load()
        let brief = try await fetch(point)
        try Task.checkCancellation(); guard ticket == epoch else { throw CancellationError() }
        let entry = WeatherCacheEntry(brief: brief, point: point, fetchedAt: now())
        guard entry.valid else { throw WeatherFailure.format }
        guard load() == original else { return .cacheChanged }
        save(try JSONEncoder().encode(entry)); return .refreshed
    }
    public func named(_ point: WeatherCoordinate) async throws -> WeatherBrief {
        try Task.checkCancellation(); let ticket = epoch
        let brief = try await fetch(point); try Task.checkCancellation()
        guard ticket == epoch else { throw CancellationError() }; guard brief.valid else { throw WeatherFailure.format }; return brief
    }
}
