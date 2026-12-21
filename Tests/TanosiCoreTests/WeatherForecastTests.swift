import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class WeatherForecastTests: XCTestCase {
    private func date(_ text: String) -> Date { let f = DateFormatter();f.locale=Locale(identifier:"en_US_POSIX");f.timeZone=TimeZone(secondsFromGMT:0);f.dateFormat="yyyy-MM-dd";return f.date(from:text)! }
    private func place(_ name:String="Paris",_ country:String="FR",_ lat:Double=48.85,_ lon:Double=2.35,_ feature:String="PPL") -> NamedWeatherPlace { .init(name:name,countryCode:country,latitude:lat,longitude:lon,featureCode:feature) }
    private func forecast() throws -> WeatherForecast {
        let brief=try WeatherBrief(temperature:20,apparentTemperature:19,currentCode:0,todayMax:23,todayMin:15)
        let start=date("2026-10-07")
        return .init(brief:brief,days:(0..<16).map { .init(date:start.addingTimeInterval(Double($0)*86400),code:61,min:14.5,max:21.5,rainChance:80) })
    }
    func testCorrectsCommonWeatherSpeechRecognitionErrorAndRequiresLookup() {
        let spoken = "오늘날 시험 때."
        let query = WeatherRequestPolicy.normalized(spoken)
        XCTAssertEqual(query, "오늘 날씨 어때.")
        XCTAssertTrue(WeatherRequestPolicy.hasIntent(query))
        XCTAssertEqual(WeatherRequest.parse(query), .init(target: .current, date: .offset(0)))
        XCTAssertEqual(MainToolEvidence.required(spoken, declared: ["current_weather"]), "current_weather")
    }

    func testForecastRequestSeparatesTokyoAliasesDatesAndLocalPlace() async {
        for text in ["일본 도쿄 내일 날씨 알려줘","Tokyo tomorrow weather","東京都の天気"] { XCTAssertEqual(WeatherRequestPolicy.target(text),.named("도쿄"),text) }
        XCTAssertEqual(WeatherRequestPolicy.target("여기 금요일 날씨 알려줘"),.current)
        XCTAssertEqual(WeatherRequestPolicy.target("부산 오늘 날씨 알려줘"),.named("부산"))
    }
    func testTemperatureFollowupsUseCurrentOrExplicitCity() async {
        XCTAssertEqual(WeatherRequestPolicy.target("오늘 최고기온 몇도야."), .current)
        XCTAssertEqual(WeatherRequestPolicy.target("남양주 최고기온 몇도야."), .named("남양주"))
        XCTAssertEqual(WeatherRequestPolicy.target("오늘 최저기온 몇 도예요?"), .current)
        XCTAssertEqual(WeatherRequest.parse("오늘 최고기온 몇도야.").temperature, .maximum)
        XCTAssertEqual(WeatherRequest.parse("최저기온 몇 도예요?").temperature, .minimum)
    }
    func testTomorrowWeatherColloquialQuestionUsesCurrentLocation() async throws {
        for question in ["내일 날씨 어떡해.", "내일 날씨 어떡해요?"] {
            XCTAssertEqual(WeatherRequest.parse(question), .init(target: .current, date: .offset(1)), question)
        }
        XCTAssertEqual(WeatherRequestPolicy.target("남양주 내일 날씨 어떡해."), .named("남양주"))
        var requested: WeatherRequest?
        let tools = try MainWeatherTools(available: { true }, state: { self.state() },
            read: { XCTFail("tomorrow needs forecast"); throw WeatherFailure.failed },
            lookup: { request in requested = request; return try self.forecast().answer(date: request.date) })
        let result = try object(await tools.execute(calls: [toolCall()], input: input("내일 날씨 어떡해.")))
        XCTAssertEqual(requested, .init(target: .current, date: .offset(1)))
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertTrue((result["message"] as? String)?.contains("10월 8일") == true)
    }
    func testSpeechRecognitionVariantStillRunsForecastLookup() async throws {
        XCTAssertEqual(WeatherRequest.parse("모래나시알려줘."), .init(target: .current, date: .offset(2)))
        XCTAssertEqual(WeatherRequest.parse("모래 날씨 어때"), .init(target: .current, date: .offset(2)))
        XCTAssertEqual(WeatherRequest.parse("모래 날씨였대."), .init(target: .current, date: .offset(2)))
        var requested: WeatherRequest?
        let tools = try MainWeatherTools(available: { true }, state: { self.state() },
            read: { XCTFail("day forecast needs lookup"); throw WeatherFailure.failed },
            lookup: { request in requested = request; return .init(message: "모레 날씨 예보예요.", fromCache: false, ageSeconds: 0) })
        let result = try object(await tools.execute(calls: [toolCall()], input: input("모래 날씨였대.")))
        XCTAssertEqual(requested, .init(target: .current, date: .offset(2)))
        XCTAssertEqual(result["ok"] as? Bool, true)
    }
    func testWeatherDetailQuestionsUseCurrentLocationOrNamedCity() async {
        for (question, metric) in [("강수량은.", WeatherMetricRequest.precipitation), ("오늘 강수량은 어때.", .precipitation),
                                   ("습도 몇 퍼센트야", .humidity), ("풍속은", .windSpeed), ("기압은", .pressure),
                                   ("구름량은", .cloudCover), ("자외선 지수는", .ultravioletIndex)] {
            let request = WeatherRequest.parse(question)
            XCTAssertEqual(request.target, .current, question)
            XCTAssertEqual(request.metric, metric, question)
            XCTAssertEqual(MainSearchPolicy.route(question), .weather, question)
        }
        XCTAssertEqual(WeatherRequest.parse("남양주 오늘 강수량은 어때").target, .named("남양주"))
    }
    func testPrecipitationQuestionUsesForecastLookup() async throws {
        var requested: WeatherRequest?
        let tools = try MainWeatherTools(available: { true }, state: { self.state() },
            read: { XCTFail("amount needs forecast periods"); throw WeatherFailure.failed },
            lookup: { request in requested = request; return .init(message: "오늘 남은 시간 예상 강수량은 2.8밀리미터예요.", fromCache: false, ageSeconds: 0) })
        let result = try object(await tools.execute(calls: [toolCall()], input: input("오늘 강수량은 어때")))
        XCTAssertEqual(requested?.metric, .precipitation)
        XCTAssertEqual(result["ok"] as? Bool, true)
    }
    func testTemperatureQuestionAnswersRequestedValue() async throws {
        let value = try forecast()
        let high = try value.answer(date: .offset(1), placeName: "도쿄", temperature: .maximum)
        XCTAssertEqual(high.message, "도쿄의 10월 8일 예보 최고기온은 22도예요.")
        let low = try value.answer(date: .current, temperature: .minimum)
        XCTAssertEqual(low.message, "지금 계신 곳의 10월 7일 예보 최저기온은 14도예요.")
    }
    func testCurrentMaximumUsesForecastLookup() async throws {
        var requested: WeatherRequest?
        let tools = try MainWeatherTools(available: { true }, state: { self.state() },
            read: { XCTFail("maximum needs forecast"); throw WeatherFailure.failed },
            lookup: { request in
                requested = request
                return try self.forecast().answer(date: request.date, temperature: request.temperature)
            })
        let result = try object(await tools.execute(calls: [toolCall()], input: input("최고기온 몇도야")))
        XCTAssertEqual(requested?.temperature, .maximum)
        XCTAssertTrue((result["message"] as? String)?.contains("최고기온은 22도") == true)
    }
    func testForecastRequestRejectsPrivateMultipleAndChangedCities() async {
        for text in ["우리 집 날씨","my office weather","서울 말고 부산 날씨","서울하고 부산 날씨","날씨와 기온 알려줘","서울 123번지 날씨","내 주소 날씨","날씨\u{0} 알려줘"] { XCTAssertEqual(WeatherRequestPolicy.target(text),.clarification,text) }
    }
    func testForecastDateTokensAreNotPublicCityQueryText() async {
        XCTAssertEqual(WeatherRequest.parse("부산 다음 주 금요일 날씨"),.init(target:.named("부산"),date:.weekday(5,nextWeek:true,thisWeek:false)))
        XCTAssertEqual(WeatherDatePolicy.parse("모레 날씨"),.offset(2));XCTAssertEqual(WeatherDatePolicy.parse("글피 날씨"),.offset(3))
    }
    func testForecastUnsupportedDatesAndMultipleDatesNeedClarification() async {
        for text in ["어제 날씨","다음 주 날씨","10월 9일 날씨","내일 모레 날씨","주말 날씨","다다음 주 화요일 날씨"] { XCTAssertEqual(WeatherDatePolicy.parse(text),.unsupported,text) }
    }
    func testForecastWeekdayUsesCityCalendarAndThisWeekCanBePast() async {
        let today=date("2026-10-07")
        XCTAssertEqual(WeatherDatePolicy.day(.weekday(1,nextWeek:false,thisWeek:false),cityToday:today),date("2026-10-12"))
        XCTAssertEqual(WeatherDatePolicy.day(.weekday(1,nextWeek:false,thisWeek:true),cityToday:today),date("2026-10-05"))
        XCTAssertEqual(WeatherDatePolicy.day(.weekday(5,nextWeek:true,thisWeek:false),cityToday:today),date("2026-10-16"))
        XCTAssertEqual(WeatherDatePolicy.day(.offset(1),cityToday:today),date("2026-10-08"))
    }
    func testForecastDateComputationCrossesYearAndRejectsInvalidEnumValues() async {
        XCTAssertEqual(WeatherDatePolicy.day(.offset(1),cityToday:date("2026-12-31")),date("2027-01-01"))
        XCTAssertNil(WeatherDatePolicy.day(.weekday(0,nextWeek:false,thisWeek:false),cityToday:date("2026-01-01")))
        XCTAssertNil(WeatherDatePolicy.day(.offset(Int.max),cityToday:date("2026-01-01")))
        XCTAssertNil(WeatherDatePolicy.day(.offset(1),cityToday:Date(timeIntervalSince1970:.nan)))
    }
    func testForecastSpokenDateUsesCityDayAndTiesToEvenRounding() async throws {
        let answer=try forecast().answer(date:.offset(1),placeName:"도쿄")
        XCTAssertEqual(answer.message,"도쿄의 10월 8일 목요일은 비 예보예요. 최저 기온은 14도, 최고 기온은 22도예요. 비 올 확률은 최대 80퍼센트예요. 우산을 꼭 챙기세요.")
        XCTAssertFalse(answer.fromCache)
    }
    func testForecastCurrentNamedCityNeverSaysWearersPosition() async throws {
        let message=try forecast().answer(date:.current,placeName:"도쿄").message
        XCTAssertTrue(message.hasPrefix("도쿄의 현재 날씨는 맑음"));XCTAssertFalse(message.contains("지금 계신 곳"))
    }
    func testForecastMissingAndOutOfRangeDaysAreNotToday() async throws {
        let value=try forecast()
        XCTAssertThrowsError(try value.answer(date:.weekday(1,nextWeek:false,thisWeek:true))) {XCTAssertEqual($0 as? WeatherLookupFailure,.dateOutOfRange)}
        XCTAssertThrowsError(try WeatherForecast(brief:value.brief,days:[]).answer(date:.offset(1))) {XCTAssertEqual($0 as? WeatherLookupFailure,.dateUnavailable)}
    }
    func testForecastShortFollowupOnlyUsesImmediateCompletedNamedWeatherPair() async {
        XCTAssertEqual(WeatherDatePolicy.contextualQuestion("그럼 내일은?",previousUser:"도쿄 날씨 알려줘",previousAssistant:"도쿄는 맑아요"),"도쿄 날씨 그럼 내일은?")
        XCTAssertNil(WeatherDatePolicy.contextualQuestion("내일은?",previousUser:"여기 날씨",previousAssistant:"맑음"))
        XCTAssertEqual(WeatherDatePolicy.contextualQuestion("강수량은?",previousUser:"도쿄 날씨",previousAssistant:"도쿄는 맑아요"), "도쿄 강수량은?")
        XCTAssertNil(WeatherDatePolicy.contextualQuestion("강수량은?",previousUser:"여기 날씨",previousAssistant:"맑음"))
        XCTAssertNil(WeatherDatePolicy.contextualQuestion("내일은?",previousUser:"도쿄 날씨",previousAssistant:nil))
        XCTAssertNil(WeatherDatePolicy.contextualQuestion("내일 회의 메모 읽어줘",previousUser:"도쿄 날씨",previousAssistant:"맑음"))
        XCTAssertNil(WeatherDatePolicy.contextualQuestion("내일은?",previousUser:"도쿄 여행 준비",previousAssistant:"준비물"))
    }
    func testNamedWeatherQuerySplitsPublicCountryPrefixOrSuffix() async {
        XCTAssertEqual(NamedWeatherLocationPolicy.query("France Paris"),.init(city:"Paris",countryCode:"FR"))
        XCTAssertEqual(NamedWeatherLocationPolicy.query("Paris, France"),.init(city:"Paris",countryCode:"FR"))
        XCTAssertEqual(NamedWeatherLocationPolicy.query("일본 도쿄"),.init(city:"도쿄",countryCode:"JP"))
        XCTAssertNil(NamedWeatherLocationPolicy.query("우리 집"));XCTAssertNil(NamedWeatherLocationPolicy.query("Paris 123"))
    }
    func testNamedWeatherExactSelectionNeverChoosesMostPopulousAmbiguity() async {
        let query=NamedWeatherQuery(city:"Paris",countryCode:nil)
        XCTAssertNil(NamedWeatherLocationPolicy.select(query,results:[place(),place("Paris","US",33,-95)]))
        XCTAssertEqual(NamedWeatherLocationPolicy.select(.init(city:"Paris",countryCode:"FR"),results:[place(),place("Paris","US",33,-95)]),place())
        XCTAssertNil(NamedWeatherLocationPolicy.select(query,results:[place("Parish")]))
    }
    func testNamedWeatherHangulCitySuffixAndPopulatedPreference() async {
        let query=NamedWeatherQuery(city:"서울",countryCode:"KR"),city=place("서울시","KR",37.5,127)
        XCTAssertEqual(NamedWeatherLocationPolicy.select(query,results:[city,place("서울","KR",37.6,127,"ADM1")]),city)
    }
    func testNamedWeatherDuplicateCoordinatesAreOneButDifferentLocationsStayAmbiguous() async {
        XCTAssertEqual(NamedWeatherLocationPolicy.uniqueAlias([place(),place()]),place())
        XCTAssertNil(NamedWeatherLocationPolicy.uniqueAlias([place(),place("Paris","FR",49,2)]))
        XCTAssertEqual(NamedWeatherLocationPolicy.select(.init(city:"Paris",countryCode:nil),results:[place(),place()]),place())
    }
    func testNamedWeatherAnchorMustMatchCountryAnd50KilometerArea() async {
        XCTAssertTrue(NamedWeatherLocationPolicy.nearEnough(place(),place("Paris","FR",48.9,2.4)))
        XCTAssertFalse(NamedWeatherLocationPolicy.nearEnough(place(),place("Paris","US",48.85,2.35)))
        XCTAssertFalse(NamedWeatherLocationPolicy.nearEnough(place(),place("Paris","FR",49.85,2.35)))
        XCTAssertNil(NamedWeatherLocationPolicy.select(.init(city:"Paris",countryCode:"FR"),results:[place("Paris","FR",49.85,2.35)],anchor:place()))
    }
    func testNamedWeatherInvalidProviderPlacesCannotWinSelection() async {
        for bad in [place("Paris","FRA"),place("Paris","FR",.nan),place("Paris","FR",91),place("우리 집","FR")] {XCTAssertFalse(bad.valid)}
    }
    private func toolCall() -> OmniToolCall {.init(responseID:"r",callID:"c",name:"current_weather",arguments:"{}")}
    private func input(_ text:String) -> OmniToolInput {.init(itemID:"u",transcript:text)}
    private func state() -> MainLocationState {.init(permission:.precise,servicesEnabled:true,foreground:true,backgroundGranted:false,sessionReady:false,canRequestPermission:false)}
    private func object(_ values:[OmniToolOutput]) throws -> [String:Any] {try JSONSerialization.jsonObject(with:Data(values[0].json.utf8)) as! [String:Any]}
    func testNamedWeatherToolDoesNotReadPhonePermissionsOrCurrentCache() async throws {
        var request:WeatherRequest?
        let tools=try MainWeatherTools(available:{true},state:{XCTFail("GPS state");return self.state()},read:{XCTFail("wearer weather");throw WeatherFailure.failed},lookup:{request=$0;return try self.forecast().answer(date:$0.date,placeName:"도쿄")})
        let result=try object(await tools.execute(calls:[toolCall()],input:input("도쿄 내일 날씨")))
        XCTAssertEqual(request,.init(target:.named("도쿄"),date:.offset(1)));XCTAssertEqual(result["ok"] as? Bool,true);XCTAssertNil(result["device_location_state"])
        XCTAssertTrue((result["message"] as! String).contains("10월 8일"));XCTAssertNil(result["latitude"])
    }
    func testLocalForecastToolUsesPermissionAndFreshDateLookupRatherThanBriefCache() async throws {
        var states=0,lookups=0
        let tools=try MainWeatherTools(available:{true},state:{states += 1;return self.state()},read:{XCTFail("brief is not day forecast");throw WeatherFailure.failed},lookup:{lookups += 1;return try self.forecast().answer(date:$0.date)})
        let result=try object(await tools.execute(calls:[toolCall()],input:input("여기 내일 날씨")))
        XCTAssertEqual(result["ok"] as? Bool,true);XCTAssertEqual(states,2);XCTAssertEqual(lookups,1)
    }
    func testForecastToolUnclearUnsupportedDateDoesNoIO() async throws {
        let tools=try MainWeatherTools(available:{true},state:{XCTFail("state");return self.state()},read:{throw WeatherFailure.failed},lookup:{_ in XCTFail("lookup");throw WeatherFailure.failed})
        for text in ["우리 집 날씨","서울 어제 날씨","서울하고 부산 날씨"] {let result=try object(await tools.execute(calls:[toolCall()],input:input(text)));XCTAssertEqual(result["ok"] as? Bool,false)}
    }
    func testNamedForecastFailureCannotFallBackToWearerOrInventSuccess() async throws {
        let tools=try MainWeatherTools(available:{true},state:{XCTFail("phone state");return self.state()},read:{XCTFail("phone fallback");throw WeatherFailure.failed},lookup:{_ in throw WeatherLookupFailure.placeUnclear})
        let result=try object(await tools.execute(calls:[toolCall()],input:input("Paris 날씨")));XCTAssertEqual(result["error"] as? String,"weather_place_unclear")
    }
}

/// #377: the briefing says the lowest and highest temperature, never "N도에서 M도 사이".
final class WeatherBriefingFormatTests: XCTestCase {
    func testAdvicePicksTheMostUsefulTip() {
        XCTAssertEqual(WeatherBrief.advice(min: 9, max: 15, rainChance: 70), "우산을 꼭 챙기세요.")
        XCTAssertEqual(WeatherBrief.advice(min: 5, max: 18, rainChance: 10), "일교차가 크니 얇은 겉옷을 챙기세요.")
        XCTAssertEqual(WeatherBrief.advice(min: -6, max: 1, rainChance: nil), "많이 추우니 따뜻하게 입으세요.")
        XCTAssertNil(WeatherBrief.advice(min: 12, max: 18, rainChance: 0))
    }
}
