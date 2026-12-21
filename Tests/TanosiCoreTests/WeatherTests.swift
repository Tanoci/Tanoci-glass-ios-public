import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class WeatherTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 1_791_345_600)
    private func point(_ lat: Double = 37.51, _ lon: Double = 127.01) throws -> WeatherCoordinate { try .init(latitude: lat, longitude: lon) }
    private func brief(_ temp: Double = 20) throws -> WeatherBrief { try .init(temperature: temp, apparentTemperature: 19, currentCode: 0, todayMax: 23, todayMin: 15, todayRainChance: 30, tomorrowCode: 61, tomorrowMax: 21, tomorrowMin: 14, tomorrowRainChance: 80) }
    private var forecastNow: Date { ISO8601DateFormatter().date(from: "2026-10-26T00:30:00Z")! }
    private var seoul: TimeZone { TimeZone(identifier: "Asia/Seoul")! }
    private func response(_ modify: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        func step(_ date: String, _ temp: Double, _ apparent: Double, _ symbol: String, _ rain: Double) -> [String: Any] {
            ["time": date, "data": [
                "instant": ["details": ["air_temperature": temp, "apparent_air_temperature": apparent, "wind_speed": 2.0]],
                "next_6_hours": ["summary": ["symbol_code": symbol],
                                 "details": ["air_temperature_min": temp - 2, "air_temperature_max": temp + 3,
                                             "probability_of_precipitation": rain]]
            ]]
        }
        var json: [String: Any] = ["properties": ["timeseries": [
            step("2026-10-26T01:00:00Z", 20, 19, "clearsky_day", 30),
            step("2026-10-27T01:00:00Z", 19, 18, "rain", 80),
            step("2026-10-28T01:00:00Z", 18, 17, "cloudy", 0)
        ]]]
        modify(&json)
        return try JSONSerialization.data(withJSONObject: json)
    }
    func testMetNorwayURLAndCurrentForecast() async throws {
        let url = MetNorwayContract.url(try point(37.5123456, 127.0123456))
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.host, "api.met.no")
        XCTAssertEqual(parts.path, "/weatherapi/locationforecast/2.0/complete")
        XCTAssertEqual(parts.queryItems?.count, 2)
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "lat" })?.value, "37.5123")
        let value = try MetNorwayContract.decode(response(), timeZone: seoul, now: forecastNow)
        XCTAssertEqual(value.temperature, 20)
        XCTAssertEqual(value.apparentTemperature, 19)
        XCTAssertEqual(value.todayRainChance, 30)
        XCTAssertEqual(value.tomorrowCode, 61)
        XCTAssertFalse(value.spoken().contains("MET Norway"))
        XCTAssertTrue(value.spoken().contains("예보"))
    }
    func testMetNorwayDailyPrecipitationUsesNonoverlappingHoursAndReportsAvailableDetails() async throws {
        let start = ISO8601DateFormatter().date(from: "2026-10-26T01:00:00Z")!
        let formatter = ISO8601DateFormatter()
        let steps: [[String: Any]] = (0...14).map { hour in
            ["time": formatter.string(from: start.addingTimeInterval(Double(hour) * 3600)), "data": [
                "instant": ["details": ["air_temperature": 20, "apparent_air_temperature": 19,
                                          "wind_speed": 2, "relative_humidity": 65, "wind_from_direction": 90,
                                          "air_pressure_at_sea_level": 1013, "cloud_area_fraction": 40,
                                          "ultraviolet_index_clear_sky": 3.2, "dew_point_temperature": 12]],
                "next_1_hours": ["summary": ["symbol_code": "rain"], "details": ["precipitation_amount": 0.2]],
                "next_6_hours": ["summary": ["symbol_code": "rain"], "details": ["precipitation_amount": 9.0,
                                                                                  "probability_of_precipitation": 70]]
            ]]
        }
        let data = try JSONSerialization.data(withJSONObject: ["properties": ["timeseries": steps]])
        let forecast = try MetNorwayContract.decodeForecast(data, timeZone: seoul, now: forecastNow)
        XCTAssertEqual(forecast.days[0].precipitationAmount!, 2.8, accuracy: 0.0001)
        XCTAssertNil(forecast.days[1].precipitationAmount)
        XCTAssertTrue(try forecast.answer(date: .offset(0), metric: .precipitation).message.contains("2.8밀리미터"))
        XCTAssertTrue(try forecast.answer(date: .current, metric: .humidity).message.contains("65퍼센트"))
        XCTAssertTrue(try forecast.answer(date: .current, metric: .precipitationChance).message.contains("70퍼센트"))
        XCTAssertTrue(try forecast.answer(date: .offset(1), metric: .precipitation).message.contains("확인할 수 없어요"))
    }
    func testMetNorwayUsesLongerPeriodWhenHourlyCoverageEnds() async throws {
        let details: [String: Any] = ["air_temperature": 20]
        let data = try JSONSerialization.data(withJSONObject: ["properties": ["timeseries": [
            ["time": "2026-10-26T09:00:00Z", "data": ["instant": ["details": details],
                "next_1_hours": ["summary": ["symbol_code": "rain"], "details": ["precipitation_amount": 0.2]],
                "next_6_hours": ["summary": ["symbol_code": "rain"], "details": ["precipitation_amount": 1.2,
                                                                                  "probability_of_precipitation": 70]]]],
            ["time": "2026-10-26T10:00:00Z", "data": ["instant": ["details": details],
                "next_6_hours": ["summary": ["symbol_code": "rain"], "details": ["probability_of_precipitation": 95]]]]
        ]]])
        let now = ISO8601DateFormatter().date(from: "2026-10-26T08:30:00Z")!
        let forecast = try MetNorwayContract.decodeForecast(data, timeZone: seoul, now: now)
        XCTAssertEqual(forecast.days[0].precipitationAmount!, 1.2, accuracy: 0.0001)
        XCTAssertEqual(forecast.days[0].rainChance, 70)
    }
    func testWeatherWMOConditionsAndUnknownAreNotInvented() async throws {
        for (code, text) in [(0,"맑음"),(2,"대체로 맑음"),(3,"흐림"),(48,"안개"),(57,"이슬비"),(82,"비"),(86,"눈"),(99,"뇌우"),(999,"날씨 정보")] {
            XCTAssertEqual(WeatherBrief.condition(code), text)
        }
        XCTAssertEqual(WeatherBrief.rounded(-1.5), -1)
        XCTAssertEqual(WeatherBrief.rounded(1.5), 2)
        XCTAssertEqual(WeatherCacheEntry.coarsen(-1.25), -1.2)
        XCTAssertEqual(WeatherCacheEntry.coarsen(37.56), 37.6)
    }
    func testMetNorwayMissingOptionalValuesAreNotInvented() async throws {
        let data = try response { json in
            var properties = json["properties"] as! [String: Any]
            var steps = properties["timeseries"] as! [[String: Any]]
            for index in steps.indices {
                var data = steps[index]["data"] as! [String: Any]
                var instant = data["instant"] as! [String: Any]
                var details = instant["details"] as! [String: Any]
                details.removeValue(forKey: "apparent_air_temperature")
                instant["details"] = details; data["instant"] = instant
                var period = data["next_6_hours"] as! [String: Any]
                var periodDetails = period["details"] as! [String: Any]
                periodDetails.removeValue(forKey: "probability_of_precipitation")
                period["details"] = periodDetails; data["next_6_hours"] = period
                steps[index]["data"] = data
            }
            properties["timeseries"] = steps; json["properties"] = properties
        }
        let value = try MetNorwayContract.decode(data, timeZone: seoul, now: forecastNow)
        XCTAssertNil(value.apparentTemperature)
        XCTAssertNil(value.todayRainChance)
        XCTAssertFalse(value.spoken().contains("체감"))
        XCTAssertFalse(value.spoken().contains("퍼센트"))
    }
    func testMetNorwayRejectsInvalidTimesAndValues() async throws {
        XCTAssertThrowsError(try MetNorwayContract.decodeForecast(response { json in
            var properties = json["properties"] as! [String: Any]
            var steps = properties["timeseries"] as! [[String: Any]]
            steps[1]["time"] = steps[0]["time"]
            properties["timeseries"] = steps; json["properties"] = properties
        }, timeZone: seoul, now: forecastNow))
        XCTAssertThrowsError(try MetNorwayContract.decodeForecast(response { json in
            var properties = json["properties"] as! [String: Any]
            var steps = properties["timeseries"] as! [[String: Any]]
            var data = steps[0]["data"] as! [String: Any]
            var period = data["next_6_hours"] as! [String: Any]
            var details = period["details"] as! [String: Any]
            details["probability_of_precipitation"] = 101
            period["details"] = details; data["next_6_hours"] = period; steps[0]["data"] = data
            properties["timeseries"] = steps; json["properties"] = properties
        }, timeZone: seoul, now: forecastNow))
        XCTAssertThrowsError(try MetNorwayContract.decode(Data(repeating: 32, count: 256_001), timeZone: seoul, now: forecastNow))
        XCTAssertThrowsError(try brief(.nan))
        XCTAssertThrowsError(try brief(200))
        XCTAssertThrowsError(try WeatherBrief(temperature: 20, apparentTemperature: 20, currentCode: 0, todayMax: 10, todayMin: 20))
        XCTAssertThrowsError(try WeatherBrief(temperature: 20, apparentTemperature: 20, currentCode: 0, todayMax: 20, todayMin: 10, tomorrowCode: 1))
    }
    func testWeatherStaleAgeDisclosureBoundary() async throws {
        XCTAssertFalse(try brief().spoken(ageSeconds: 3600).contains("분 전에"))
        XCTAssertTrue(try brief().spoken(ageSeconds: 3660).hasPrefix("61분 전에 받아둔 정보예요. "))
        XCTAssertEqual(try brief().spoken(ageSeconds: .nan), WeatherFailure.format.message)
    }
    func testWeatherCacheFreshStaleExpiredAndFutureBoundaries() async throws {
        let entry = WeatherCacheEntry(brief: try brief(), point: try point(), fetchedAt: time)
        for (age,expected) in [(0.0,WeatherCacheVerdict.fresh),(3600,.fresh),(3600.01,.staleUsable),(21600,.staleUsable),(21600.1,.unusable),(-1,.unusable)] {
            XCTAssertEqual(entry.verdict(point: try point(), now: time.addingTimeInterval(age)), expected)
        }
    }
    func testWeatherMovingCityInvalidatesEvenFreshCache() async throws {
        let entry = WeatherCacheEntry(brief: try brief(), point: try point(), fetchedAt: time)
        XCTAssertEqual(entry.verdict(point: try point(37.52,127.04), now: time), .fresh)
        XCTAssertEqual(entry.verdict(point: try point(37.61,127.01), now: time), .unusable)
    }
    func testWeatherCacheOnlyStoresCoarsenedCoordinates() async throws {
        let data = try JSONEncoder().encode(WeatherCacheEntry(brief: brief(), point: point(37.5123456,127.0123456), fetchedAt: time))
        let text = String(decoding:data,as:UTF8.self); XCTAssertFalse(text.contains("5123456")); XCTAssertFalse(text.contains("0123456"))
        let saved = try JSONDecoder().decode(WeatherCacheEntry.self,from:data); XCTAssertEqual(saved.latitude,37.5); XCTAssertEqual(saved.longitude,127)
    }
    func testWeatherFreshRepositoryAvoidsNetwork() async throws {
        let data = try JSONEncoder().encode(WeatherCacheEntry(brief: brief(), point: point(), fetchedAt: time)); var reads = 0
        let repository = WeatherRepository(load: { data }, save: { _ in XCTFail("unneeded save") }, fetch: { _ in reads += 1; return try self.brief() }, now: { self.time })
        let result = try await repository.current(point()); XCTAssertTrue(result.fromCache); XCTAssertEqual(reads,0)
    }
    func testWeatherStaleSameCityFallbackOnlyAfterFetchFailure() async throws {
        let data = try JSONEncoder().encode(WeatherCacheEntry(brief: brief(), point: point(), fetchedAt: time)); var reads = 0
        let repository = WeatherRepository(load: { data }, save: { _ in XCTFail("failure save") }, fetch: { _ in reads += 1; throw WeatherFailure.dns }, now: { self.time.addingTimeInterval(7200) })
        let result = try await repository.current(point()); XCTAssertTrue(result.fromCache); XCTAssertEqual(result.ageSeconds,7200); XCTAssertEqual(reads,1)
        do { _ = try await repository.current(point(40,130)); XCTFail("other city cache") } catch { XCTAssertEqual(error as? WeatherFailure,.dns) }
    }
    func testWeatherFetchSuccessReplacesCacheWithReceiptTime() async throws {
        var stored: Data?, clock = time
        let repository = WeatherRepository(load: { stored }, save: { stored = $0 }, fetch: { _ in clock = clock.addingTimeInterval(5); return try self.brief(25) }, now: { clock })
        let result = try await repository.current(point()); XCTAssertFalse(result.fromCache); XCTAssertEqual(result.brief.temperature,25)
        XCTAssertEqual(try JSONDecoder().decode(WeatherCacheEntry.self,from:stored!).fetchedAt,clock)
    }
    func testWeatherNamedLookupNeverWritesWearerCache() async throws {
        let repository = WeatherRepository(load: { XCTFail("named cache read"); return nil }, save: { _ in XCTFail("named cache write") }, fetch: { _ in try self.brief() })
        _ = try await repository.named(point(35,139))
    }
    func testWeatherCorruptCacheCannotProduceWeather() async throws {
        var stored: Data? = Data("{}".utf8)
        let repository = WeatherRepository(load: { stored },save: { stored = $0 },fetch: { _ in throw WeatherFailure.connection },now: { self.time })
        XCTAssertNil(repository.cached()); stored = Data(repeating:32,count:8193); XCTAssertNil(repository.cached())
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(WeatherCacheEntry(brief: brief(), point: point(), fetchedAt: time))) as! [String:Any]
        json["latitude"] = 37.5123; stored = try JSONSerialization.data(withJSONObject: json); XCTAssertNil(repository.cached())
    }
    func testWeatherCachedAccessHasExplicitAgeCapAndNoIO() async throws {
        let stored = try JSONEncoder().encode(WeatherCacheEntry(brief: brief(), point: point(), fetchedAt: time))
        let repository = WeatherRepository(load: { stored },save: { _ in },fetch: { _ in XCTFail("network"); return try self.brief() },now: { self.time.addingTimeInterval(7200) })
        XCTAssertNil(repository.cached(maxAge:3600)); XCTAssertNotNil(repository.cached()); XCTAssertNil(repository.cached(maxAge:.infinity))
    }
    func testWeatherCancellationCannotUseStaleFallbackOrWrite() async throws {
        var waiting: CheckedContinuation<WeatherBrief,Error>?
        let stored = try JSONEncoder().encode(WeatherCacheEntry(brief: brief(), point: point(), fetchedAt: time))
        let repository = WeatherRepository(load: { stored },save: { _ in XCTFail("cancel write") },fetch: { _ in try await withCheckedThrowingContinuation { waiting = $0 } },now: { self.time.addingTimeInterval(7200) })
        let task = Task { try await repository.current(point()) }; while waiting == nil { await Task.yield() }
        task.cancel(); waiting!.resume(throwing:WeatherFailure.dns)
        do { _ = try await task.value; XCTFail("stale on cancel") } catch is CancellationError {} catch { XCTFail("wrong error") }
    }
    func testWeatherClearDuringRequestFencesLateSaveAndRetainsOwner() async throws {
        var waiting: CheckedContinuation<WeatherBrief,Error>?, stored: Data?
        let repository = WeatherRepository(load: { stored },save: { stored = $0 },fetch: { _ in try await withCheckedThrowingContinuation { waiting = $0 } },now: { self.time })
        let task = Task { try await repository.current(point()) }; while waiting == nil { await Task.yield() }; repository.clear()
        do { _ = try await repository.current(point()); XCTFail("overlap") } catch { XCTAssertEqual(error as? WeatherFailure,.failed) }
        waiting!.resume(returning:try brief()); do { _ = try await task.value; XCTFail("late save") } catch is CancellationError {} catch { XCTFail("wrong error") }
        XCTAssertNil(stored)
    }
    func testWeatherFallbackRechecksExpiryAfterNetwork() async throws {
        var clock = time.addingTimeInterval(21_599)
        let stored = try JSONEncoder().encode(WeatherCacheEntry(brief: brief(), point: point(), fetchedAt: time))
        let repository = WeatherRepository(load: { stored },save: { _ in },fetch: { _ in clock = clock.addingTimeInterval(2); throw WeatherFailure.timeout },now: { clock })
        do { _ = try await repository.current(point()); XCTFail("expired fallback") } catch { XCTAssertEqual(error as? WeatherFailure,.timeout) }
    }
    func testWeatherIntentKeepsCurrentPlaceSeparateFromNamedDatesAndOtherActions() async {
        for value in ["오늘 날씨 알려줘","현재 날씨 어때","여기 날씨 알려줘","weather here","비 와?"] { XCTAssertEqual(CurrentWeatherIntent.target(value),.current,value) }
        for value in ["서울 날씨 알려줘","도쿄 날씨","우리 집 날씨","서울 말고 부산 날씨"] { XCTAssertEqual(CurrentWeatherIntent.target(value),.namedOrUnclear,value) }
        for value in ["내일 날씨","금요일 날씨","다음 주 날씨"] { XCTAssertEqual(CurrentWeatherIntent.target(value),.otherDate,value) }
        for value in ["날씨를 영어로 번역해줘","사진 찍어줘","날씨 좋다고 문자 보내줘"] { XCTAssertEqual(CurrentWeatherIntent.target(value),.unrelated,value) }
    }
    private func facts(_ permission: MainLocationState.Permission = .precise) -> MainLocationState { .init(permission:permission,servicesEnabled:true,foreground:true,backgroundGranted:false,sessionReady:false,canRequestPermission:false) }
    private func call(_ args:String="{}", id:String="c") -> OmniToolCall { .init(responseID:"r",callID:id,name:"current_weather",arguments:args) }
    private func input(_ text:String="현재 날씨 알려줘", id:String="u") -> OmniToolInput { .init(itemID:id,transcript:text) }
    private func object(_ output:[OmniToolOutput]) throws -> [String:Any] { try JSONSerialization.jsonObject(with:Data(output[0].json.utf8)) as! [String:Any] }
    func testRecognizedWeatherSpeechActuallyReachesWeatherLookup() async throws {
    let spoken = "오늘날 시험 때."
    var request: WeatherRequest?
    let tools = try MainWeatherTools(available:{true},state:{self.facts()},read:{throw WeatherFailure.failed},lookup:{ value in
    request = value
    return .init(message:"오늘 날씨는 맑아요.",fromCache:false,ageSeconds:0)
    })
    let result = try object(await tools.execute(calls:[call()],input:input(spoken)))
    XCTAssertEqual(result["ok"] as? Bool,true)
    XCTAssertEqual(request,.init(target:.current,date:.offset(0)))
    }

    func testWeatherToolReturnsVerifiedMessageWithoutCoordinates() async throws {
        let tools = try MainWeatherTools(available:{true},state:{self.facts()},read:{.init(brief:try self.brief(),ageSeconds:7200,fromCache:true)})
        let value = try object(await tools.execute(calls:[call()],input:input())); XCTAssertEqual(value["ok"] as? Bool,true)
        XCTAssertTrue((value["message"] as! String).hasPrefix("120분 전에")); XCTAssertEqual(value["answer"] as? String,value["message"] as? String)
        XCTAssertNil(value["latitude"]); XCTAssertNil(value["longitude"]); XCTAssertEqual(value["from_cache"] as? Bool,true)
    }
    func testWeatherToolNoPermissionNeverReadsCacheOrGPS() async throws {
        let tools = try MainWeatherTools(available:{true},state:{self.facts(.notGranted)},read:{XCTFail("must not read");throw WeatherFailure.failed})
        let result = try object(await tools.execute(calls:[call()],input:input())); XCTAssertEqual(result["error"] as? String,"permission_missing")
    }
    func testWeatherToolNamedDateAndArgumentsNeverCollectWearerLocation() async throws {
        let tools = try MainWeatherTools(available:{true},state:{XCTFail("location state");return self.facts()},read:{throw WeatherFailure.failed})
        for text in ["도쿄 날씨", "내일 날씨", "사진 찍어줘"] { let result = try object(await tools.execute(calls:[call()],input:input(text))); XCTAssertEqual(result["ok"] as? Bool,false) }
        let result = try object(await tools.execute(calls:[call("{\"latitude\":\"37\"}")],input:input())); XCTAssertEqual(result["error"] as? String,"invalid_arguments")
    }
    func testWeatherToolRechecksPermissionAfterNetwork() async throws {
        var permission = MainLocationState.Permission.precise
        let tools = try MainWeatherTools(available:{true},state:{self.facts(permission)},read:{permission = .notGranted;return .init(brief:try self.brief(),ageSeconds:0,fromCache:false)})
        let result = try object(await tools.execute(calls:[call()],input:input())); XCTAssertEqual(result["error"] as? String,"permission_missing"); XCTAssertFalse((result["message"] as! String).contains("맑음"))
    }
    func testWeatherToolFailureRetainsTypedReasonWithoutRawError() async throws {
        let tools = try MainWeatherTools(available:{true},state:{self.facts()},read:{throw WeatherFailure.format})
        let result = try object(await tools.execute(calls:[call()],input:input())); XCTAssertEqual(result["error"] as? String,"weather_format"); XCTAssertTrue((result["message"] as! String).contains("권한 문제는 아니"))
    }
    func testWeatherToolHTTPStatusIsPreservedWithoutServerBody() async throws {
        let tools = try MainWeatherTools(available:{true},state:{self.facts()},read:{throw WeatherHTTPFailure(status:503)})
        let result = try object(await tools.execute(calls:[call()],input:input())); XCTAssertEqual(result["error"] as? String,"weather_http"); XCTAssertEqual(result["http_status"] as? Int,503)
    }
    func testWeatherToolDuplicateDoesNotReadAgain() async throws {
        var reads = 0
        let tools = try MainWeatherTools(available:{true},state:{self.facts()},read:{reads += 1;return .init(brief:try self.brief(),ageSeconds:0,fromCache:false)})
        _ = try await tools.execute(calls:[call()],input:input())
        _ = try await tools.execute(calls:[call(id:"next")],input:input()); XCTAssertEqual(reads,1)
    }
    func testWeatherToolResetDiscardsPendingResult() async throws {
        var waiting: CheckedContinuation<WeatherSnapshot,Error>?, cancelled = 0
        let tools = try MainWeatherTools(available:{true},state:{self.facts()},read:{try await withCheckedThrowingContinuation {waiting=$0}},cancel:{cancelled += 1})
        let work = Task {try await tools.execute(calls:[call()],input:input())}; while waiting == nil {await Task.yield()}; tools.reset()
        XCTAssertEqual(cancelled,1); let result = try object(await tools.execute(calls:[call(id:"n")],input:input(id:"n"))); XCTAssertEqual(result["error"] as? String,"busy")
        waiting!.resume(returning:.init(brief:try brief(),ageSeconds:0,fromCache:false))
        do {_ = try await work.value;XCTFail("old result")} catch is CancellationError {} catch {XCTFail("wrong error")}
    }
}
