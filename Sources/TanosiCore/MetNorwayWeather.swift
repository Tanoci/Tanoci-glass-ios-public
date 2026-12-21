import Foundation

public enum MetNorwayContract {
    public static let maximumBytes = 256_000

    public static func url(_ point: WeatherCoordinate) -> URL {
        var parts = URLComponents(string: "https://api.met.no/weatherapi/locationforecast/2.0/complete")!
        // MET Norway asks clients to use at most four coordinate decimals for effective caching.
        parts.queryItems = [
            .init(name: "lat", value: String((point.latitude * 10_000).rounded() / 10_000)),
            .init(name: "lon", value: String((point.longitude * 10_000).rounded() / 10_000))
        ]
        return parts.url!
    }

    public static func decode(_ data: Data, timeZone: TimeZone = .current, now: Date = Date()) throws -> WeatherBrief {
        try decodeForecast(data, timeZone: timeZone, now: now).brief
    }

    public static func decodeForecast(_ data: Data, timeZone: TimeZone = .current, now: Date = Date()) throws -> WeatherForecast {
        struct Root: Decodable {
            struct Properties: Decodable { let timeseries: [Step] }
            let properties: Properties
        }
        struct Day {
            var min: Double, max: Double, code: Int, codeDistance: TimeInterval, rainChance: Int?
        }
        guard !data.isEmpty, data.count <= maximumBytes, now.timeIntervalSince1970.isFinite else { throw WeatherFailure.format }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let steps = try decoder.decode(Root.self, from: data).properties.timeseries
            guard (2...300).contains(steps.count),
                  steps[0].time >= now.addingTimeInterval(-3_600),
                  steps[0].time <= now.addingTimeInterval(3_600) else { throw WeatherFailure.format }

            var local = Calendar(identifier: .gregorian); local.timeZone = timeZone
            var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
            var previous: Date?, buckets: [Date: Day] = [:]
            for step in steps {
                guard previous.map({ step.time > $0 }) ?? true,
                      step.time < now.addingTimeInterval(11 * 86_400),
                      (-130...100).contains(step.data.instant.details.air_temperature) else { throw WeatherFailure.format }
                previous = step.time
                let components = local.dateComponents([.year, .month, .day], from: step.time)
                guard let date = utc.date(from: components),
                      let noon = local.date(bySettingHour: 12, minute: 0, second: 0, of: step.time) else { throw WeatherFailure.format }
                let temperature = step.data.instant.details.air_temperature
                let distance = abs(step.time.timeIntervalSince(noon))
                let period = step.data.next_1_hours ?? step.data.next_6_hours ?? step.data.next_12_hours
                let code = symbolCode(period?.summary.symbol_code)
                var day = buckets[date] ?? Day(min: temperature, max: temperature, code: code, codeDistance: distance, rainChance: nil)
                day.min = min(day.min, temperature); day.max = max(day.max, temperature)
                if code != 999 && (distance < day.codeDistance || day.code == 999) {
                    day.code = code; day.codeDistance = distance
                }
                if let six = step.data.next_6_hours?.details,
                   local.isDate(step.time, inSameDayAs: step.time.addingTimeInterval(6 * 3_600 - 1)) {
                    if let minimum = six.air_temperature_min { day.min = min(day.min, minimum) }
                    if let maximum = six.air_temperature_max { day.max = max(day.max, maximum) }
                }
                guard let dayEnd = local.date(byAdding: .day, value: 1, to: local.startOfDay(for: step.time)) else { throw WeatherFailure.format }
                for (hours, value) in [(1, step.data.next_1_hours?.details.probability_of_precipitation),
                                       (6, step.data.next_6_hours?.details.probability_of_precipitation),
                                       (12, step.data.next_12_hours?.details.probability_of_precipitation)] {
                    guard let chance = value else { continue }
                    guard chance.isFinite, (0...100).contains(chance) else { throw WeatherFailure.format }
                    if step.time.addingTimeInterval(Double(hours) * 3_600) <= dayEnd {
                        day.rainChance = max(day.rainChance ?? 0, Int(chance.rounded()))
                    }
                }
                for amount in [step.data.next_1_hours?.details.precipitation_amount,
                               step.data.next_6_hours?.details.precipitation_amount,
                               step.data.next_12_hours?.details.precipitation_amount].compactMap({ $0 }) {
                    guard amount.isFinite, (0...1000).contains(amount) else { throw WeatherFailure.format }
                }
                buckets[date] = day
            }
            let dates = buckets.keys.sorted()
            guard let first = dates.first, first == utc.date(from: local.dateComponents([.year, .month, .day], from: now)),
                  dates.count <= 11 else { throw WeatherFailure.format }
            let days = dates.compactMap { date -> WeatherDay? in
                guard let day = buckets[date] else { return nil }
                // Use one non-overlapping period at a time; a partial day has no daily total.
                guard let midnight = local.date(from: utc.dateComponents([.year, .month, .day], from: date)) else { return nil }
                let start = date == first ? steps[0].time : midnight
                let end = local.date(byAdding: .day, value: 1, to: local.startOfDay(for: start)) ?? start
                var totals: [Date: Double] = [end: 0]
                for step in steps.reversed() where step.time >= start && step.time < end {
                    for (hours, period) in [(1, step.data.next_1_hours), (6, step.data.next_6_hours), (12, step.data.next_12_hours)] {
                        let next = step.time.addingTimeInterval(Double(hours) * 3_600)
                        if next <= end, let amount = period?.details.precipitation_amount, let remaining = totals[next] {
                            totals[step.time] = amount + remaining
                            break
                        }
                    }
                }
                return .init(date: date, code: day.code, min: day.min, max: day.max, rainChance: day.rainChance,
                             precipitationAmount: totals[start])
            }
            let current = steps[0].data
            let today = days[0], tomorrow = days.count > 1 ? days[1] : nil
            let brief = try WeatherBrief(
                temperature: current.instant.details.air_temperature,
                apparentTemperature: current.instant.details.apparent_air_temperature,
                currentCode: symbolCode((current.next_1_hours ?? current.next_6_hours ?? current.next_12_hours)?.summary.symbol_code),
                windSpeed: current.instant.details.wind_speed.map { $0 * 3.6 },
                todayMax: today.max, todayMin: today.min, todayRainChance: today.rainChance,
                tomorrowCode: tomorrow?.code, tomorrowMax: tomorrow?.max, tomorrowMin: tomorrow?.min,
                tomorrowRainChance: tomorrow?.rainChance,
                humidity: current.instant.details.relative_humidity,
                windDirection: current.instant.details.wind_from_direction,
                windGust: current.instant.details.wind_speed_of_gust.map { $0 * 3.6 },
                pressure: current.instant.details.air_pressure_at_sea_level,
                cloudCover: current.instant.details.cloud_area_fraction,
                ultravioletIndex: current.instant.details.ultraviolet_index_clear_sky,
                dewPoint: current.instant.details.dew_point_temperature)
            return .init(brief: brief, days: days)
        } catch { throw WeatherFailure.format }
    }

    private struct Step: Decodable {
        struct Payload: Decodable {
            struct Instant: Decodable {
                struct Details: Decodable {
                    let air_temperature: Double, apparent_air_temperature: Double?, wind_speed: Double?
                    let relative_humidity: Double?, wind_from_direction: Double?, wind_speed_of_gust: Double?
                    let air_pressure_at_sea_level: Double?, cloud_area_fraction: Double?, ultraviolet_index_clear_sky: Double?, dew_point_temperature: Double?
                }
                let details: Details
            }
            struct Period: Decodable {
                struct Summary: Decodable { let symbol_code: String }
                struct Details: Decodable {
                    let air_temperature_min: Double?, air_temperature_max: Double?, probability_of_precipitation: Double?, precipitation_amount: Double?
                }
                let summary: Summary, details: Details
            }
            let instant: Instant
            let next_1_hours: Period?, next_6_hours: Period?, next_12_hours: Period?
        }
        let time: Date, data: Payload
    }

    private static func symbolCode(_ raw: String?) -> Int {
        guard let raw else { return 999 }
        let symbol = raw.replacingOccurrences(of: #"_(day|night|polartwilight)$"#, with: "", options: .regularExpression)
        if symbol.contains("thunder") { return 95 }
        if symbol.contains("snow") { return 71 }
        if symbol.contains("sleet") { return 61 }
        if symbol.contains("rain") { return 61 }
        switch symbol {
        case "clearsky": return 0
        case "fair", "partlycloudy": return 2
        case "cloudy": return 3
        case "fog": return 45
        default: return 999
        }
    }
}
