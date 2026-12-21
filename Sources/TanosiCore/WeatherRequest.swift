import Foundation

public enum WeatherDateRequest: Equatable, Sendable {
    case current, offset(Int), weekday(Int, nextWeek: Bool, thisWeek: Bool), unsupported
}
public enum WeatherDatePolicy {
    static let token = #"(?:이번\s*주|다음\s*주)?\s*[월화수목금토일]요일|글피|모레|내일|오늘|\b(?:today|tomorrow)\b"#
    public static let clarification = "원하시는 날짜를 오늘, 내일 또는 요일로 다시 말씀해 주세요. 다른 날짜의 날씨로 대신 답하지 않을게요."
    public static func parse(_ text: String) -> WeatherDateRequest {
        guard text.range(of: #"어제|그제|지난\s*주|다다음|주말|다음\s*달|\d+\s*(?:월|일|시)|이번\s*주(?!\s*[월화수목금토일]요일)|다음\s*주(?!\s*[월화수목금토일]요일)"#, options: .regularExpression) == nil else { return .unsupported }
        let regex = try! NSRegularExpression(pattern: token, options: .caseInsensitive)
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count <= 1 else { return .unsupported }
        guard let match = matches.first, let range = Range(match.range, in: text) else { return .current }
        let value = String(text[range]).replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression).lowercased()
        switch value {
        case "오늘", "today": return .offset(0)
        case "내일", "tomorrow": return .offset(1)
        case "모레": return .offset(2)
        case "글피": return .offset(3)
        default:
            guard let day = ["월", "화", "수", "목", "금", "토", "일"].firstIndex(of: String(value.suffix(3).prefix(1))) else { return .unsupported }
            return .weekday(day + 1, nextWeek: value.hasPrefix("다음주"), thisWeek: value.hasPrefix("이번주"))
        }
    }
    public static func withoutDate(_ text: String) -> String { text.replacingOccurrences(of: token, with: " ", options: [.regularExpression, .caseInsensitive]) }
    static var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value }
    public static func day(_ request: WeatherDateRequest, cityToday: Date) -> Date? {
        guard cityToday.timeIntervalSince1970.isFinite else { return nil }
        let today = calendar.startOfDay(for: cityToday), weekday = (calendar.component(.weekday, from: today) + 5) % 7 + 1
        let offset: Int
        switch request {
        case .current, .unsupported: return nil
        case .offset(let days): guard (0...15).contains(days) else { return nil }; offset = days
        case .weekday(let day, let next, let this):
            guard (1...7).contains(day), !(next && this) else { return nil }
            offset = next || this ? -(weekday - 1) + (next ? 7 : 0) + day - 1 : (day - weekday + 7) % 7
        }
        return calendar.date(byAdding: .day, value: offset, to: today)
    }
    /// Caller supplies the immediately preceding completed user/assistant pair.
    /// Tool execution history alone cannot establish that adjacency.
    public static func contextualQuestion(_ text: String, previousUser: String?, previousAssistant: String?) -> String? {
        guard previousAssistant?.isEmpty == false, let previousUser,
              parse(text) != .unsupported else { return nil }
        let detailFollowup = WeatherRequest.parse(text).metric != .summary && WeatherRequestPolicy.target(text) == .current
        guard parse(text) != .current || detailFollowup else { return nil }
        let remainder = withoutDate(text).replacingOccurrences(of: #"[\s?.!？！。]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:아니|그럼|그러면)"#, with: "", options: .regularExpression)
        guard (["", "은", "는", "어때", "은어때", "는어때", "날씨", "날씨는", "날씨어때"].contains(remainder) || detailFollowup),
              case .named(let city) = WeatherRequestPolicy.target(previousUser) else { return nil }
        return "\(city) \(WeatherRequestPolicy.hasIntent(text) ? text : "날씨 " + text)"
    }
}

public enum WeatherRequestTarget: Equatable, Sendable { case current, named(String), clarification }
public enum WeatherRequestPolicy {
    public static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: #"오늘\s*날\s*시험\s*때"#, with: "오늘 날씨 어때", options: .regularExpression)
            .replacingOccurrences(of: #"모래\s*(?=날씨|나시)"#, with: "모레 ", options: .regularExpression)
            .replacingOccurrences(of: #"모레\s*나시(?=\s*(?:알려|어때|어떡|[?.!]|$))"#, with: "모레 날씨", options: .regularExpression)
            .replacingOccurrences(of: #"모레\s*날씨\s*였대"#, with: "모레 날씨 어때", options: .regularExpression)
    }
    static let cue = #"(?:날씨|기온|강수량|예상\s*강수량|비\s*올\s*확률|강수\s*확률|습도|풍속|바람\s*세기|풍향|바람\s*방향|돌풍|기압|구름량|운량|자외선\s*지수|이슬점|체감\s*온도)(?:은|는|이|가|를|을|도)?|비\s*(?:가\s*)?(?:와|오니|오나|오냐|올까)|우산|추워|더워|추운|더운|쌀쌀|몇\s*도(?:야|예요|에요|니|일까|래)|\bweather\b|天気"#
    static let privateContext = #"(?:우리|저희|내|제)\s*(?:집|회사|직장|학교)|집|회사|직장|연락처|주소록|엄마|아빠|친구|부모님|받는\s*사람|배송|수령인|주소|(?:my|our)\s+(?:home|house|office|friend)|[@:/\d]"#
    public static let clarification = "어느 지역의 날씨인지 도시나 시·군 이름으로 말씀해 주세요. 현재 위치로 임의 변경하지는 않을게요."
    public static func hasIntent(_ text: String) -> Bool { text.range(of: cue, options: [.regularExpression, .caseInsensitive]) != nil }
    static func key(_ text: String) -> String { text.precomposedStringWithCompatibilityMapping.lowercased().replacingOccurrences(of: #"[\s,.'’\-]"#, with: "", options: .regularExpression) }
    static func safe(_ text: String) -> Bool {
        (2...64).contains(text.utf16.count) && text.range(of: #"^[\p{L}\p{M}][\p{L}\p{M} ,.'’\-]{0,63}$"#, options: .regularExpression) != nil
            && text.range(of: privateContext, options: [.regularExpression, .caseInsensitive]) == nil
    }
    public static func cityAnswer(_ text: String) -> String? {
        let city = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[.!?。？！]+$"#, with: "", options: .regularExpression)
        guard city.range(of: #"^[가-힣]{2,10}$"#, options: .regularExpression) != nil,
              safe(city), city.range(of: #"안녕|고마워|감사|몰라|모르|다시|그럼|그러면"#, options: .regularExpression) == nil else { return nil }
        return city
    }
    public static func target(_ original: String) -> WeatherRequestTarget {
        guard original.utf16.count <= 200, !original.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) }) else { return .clarification }
        let text = WeatherDatePolicy.withoutDate(normalized(original.precomposedStringWithCompatibilityMapping)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: privateContext, options: [.regularExpression, .caseInsensitive]) == nil,
              text.range(of: #"말고|아니라|대신|제외|빼고|비교|\b(?:instead|except|versus|vs|and|or|not)\b|(?:하고|이랑|랑)\s+"#, options: [.regularExpression, .caseInsensitive]) == nil else { return .clarification }
        let matches = (try! NSRegularExpression(pattern: cue, options: .caseInsensitive)).matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let range = Range(matches[0].range, in: text) else { return .clarification }
        var before = clean(String(text[..<range.lowerBound])); if before.hasSuffix("の") { before.removeLast() }
        before = before.replacingOccurrences(of: #"\s*(?:최고|최저|체감)$"#, with: "", options: .regularExpression)
        let after = clean(String(text[range.upperBound...]))
            .replacingOccurrences(of: #"^(?:이|가|은|는)?\s*(?:몇\s*도(?:야|예요|인가요|인지|죠)?|얼마(?:야|예요|인가요)?)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:몇\s*(?:미리|밀리|mm|퍼센트|%|정도)(?:야|예요|인가요)?|어느\s*정도(?:야|예요|인가요)?|얼마나(?:야|예요|인가요)?)$"#, with: "", options: .regularExpression)
        let place = [before, after].filter { !$0.isEmpty }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(?:에서|지역의|지역은|지역|쪽의|쪽은|쪽|의|은|는|에)$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        let key = key(place)
        if ["", "여기", "여기는", "여기서", "이곳", "이곳은", "근처", "이근처", "내근처", "여기근처", "지금있는곳", "현재위치", "내위치", "지금계신곳", "here", "nearby", "nearme", "mylocation"].contains(key) { return .current }
        guard safe(place) else { return .clarification }
        let tokyo = ["도쿄", "토쿄", "東京", "東京都", "tokyo", "tōkyō"].contains { alias in
            let value = Self.key(alias); return [value, "일본" + value, value + "일본", "japan" + value, value + "japan"].contains(key)
        }
        return .named(tokyo ? "도쿄" : place)
    }
    private static func clean(_ original: String) -> String {
        var value = original.replacingOccurrences(of: #"[.?!。？！]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:아니|아니요|그러니까)\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*(?:아냐고|아느냐고|알아|알아요|알고\s*있어|말이야|말하는\s*거야)$"#, with: "", options: .regularExpression)
        for _ in 0..<8 {
            value = value.replacingOccurrences(of: #"^(?:(?:오늘|내일|지금(?!\s*(?:있는|계신)\s*곳)|현재(?!\s*위치)|이번|요즘|그럼|그러면|혹시|좀|많이|얼마나)\s*|(?:please|today|tomorrow|now|the)\b\s*|(?:what(?:'s| is)|how(?:'s| is))\s+)"#, with: "", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"(?:\s*(?:오늘|내일|지금|현재|좀|알려\s*(?:줘요?|주세요|줄래|줄래요)|알려|어때요?|어떡해요?|어떤가요?|어떨까|어떤지|어떻게\s*돼요?|확인해\s*줘요?|봐\s*줘요?|부탁해요?|필요해요?|필요한가요?|챙겨야\s*(?:해요?|할까|하나요?))|\s*\b(?:today|tomorrow|now|please))$"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value.replacingOccurrences(of: #"^(?:은|는|이|가|를|을|도)(?:\s+|$)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:in|at|for)\s+"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
public enum WeatherTemperatureRequest: Equatable, Sendable { case summary, maximum, minimum }
public enum WeatherMetricRequest: Equatable, Sendable {
    case summary, precipitation, precipitationChance, humidity, windSpeed, windDirection, windGust, pressure, cloudCover, ultravioletIndex, dewPoint, feelsLike
}
public struct WeatherRequest: Equatable, Sendable {
    public let target: WeatherRequestTarget, date: WeatherDateRequest, temperature: WeatherTemperatureRequest
    public let metric: WeatherMetricRequest
    public init(target: WeatherRequestTarget, date: WeatherDateRequest, temperature: WeatherTemperatureRequest = .summary, metric: WeatherMetricRequest = .summary) {
        self.target = target; self.date = date; self.temperature = temperature; self.metric = metric
    }
    public var needsPhoneLocation: Bool { target == .current }
    public static func parse(_ text: String) -> WeatherRequest {
        let value = WeatherRequestPolicy.normalized(text.precomposedStringWithCompatibilityMapping)
        let temperature: WeatherTemperatureRequest = value.range(of: #"최고\s*기온"#, options: .regularExpression) != nil ? .maximum :
            value.range(of: #"최저\s*기온"#, options: .regularExpression) != nil ? .minimum : .summary
        let metrics: [(String, WeatherMetricRequest)] = [
            (#"강수\s*확률|비\s*올\s*확률"#, .precipitationChance), (#"강수량"#, .precipitation),
            (#"습도"#, .humidity), (#"풍속|바람\s*세기"#, .windSpeed), (#"풍향|바람\s*방향"#, .windDirection),
            (#"돌풍"#, .windGust), (#"기압"#, .pressure), (#"구름량|운량"#, .cloudCover),
            (#"자외선\s*지수"#, .ultravioletIndex), (#"이슬점"#, .dewPoint), (#"체감\s*온도"#, .feelsLike)
        ]
        let metric = metrics.first { value.range(of: $0.0, options: .regularExpression) != nil }?.1 ?? .summary
        return .init(target: WeatherRequestPolicy.target(value), date: WeatherDatePolicy.parse(value), temperature: temperature, metric: metric)
    }
}

public struct WeatherDay: Equatable, Sendable {
    public let date: Date, code: Int, min: Double, max: Double, rainChance: Int?
    public let precipitationAmount: Double?
    public init(date: Date, code: Int, min: Double, max: Double, rainChance: Int?, precipitationAmount: Double? = nil) {
        self.date = date; self.code = code; self.min = min; self.max = max; self.rainChance = rainChance; self.precipitationAmount = precipitationAmount
    }
}
public struct WeatherForecast: Sendable {
    public let brief: WeatherBrief, days: [WeatherDay]
    public init(brief: WeatherBrief, days: [WeatherDay]) { self.brief = brief; self.days = days }
    public func answer(date request: WeatherDateRequest, placeName: String? = nil,
                       temperature: WeatherTemperatureRequest = .summary, metric: WeatherMetricRequest = .summary) throws -> WeatherAnswer {
        guard brief.valid else { throw WeatherFailure.format }
        if let placeName, !WeatherRequestPolicy.safe(placeName) { throw WeatherFailure.format }
        // #377: "오늘 날씨" passed as today (offset 0) gets the same briefing as now: current temperature included.
        if (request == .current || request == .offset(0)) && temperature == .summary && metric == .summary {
            return .init(message: brief.spoken(placeName: placeName), fromCache: false, ageSeconds: 0)
        }
        guard let today = days.first?.date,
              let date = request == .current ? today : WeatherDatePolicy.day(request, cityToday: today) else { throw WeatherLookupFailure.dateUnavailable }
        guard let day = days.first(where: { $0.date == date }) else { throw WeatherLookupFailure.dateOutOfRange }
        guard day.min.isFinite, day.max.isFinite, (-130...100).contains(day.min), (-130...100).contains(day.max), day.min <= day.max,
              (0...999).contains(day.code), day.rainChance.map({ (0...100).contains($0) }) ?? true else { throw WeatherFailure.format }
        let calendar = WeatherDatePolicy.calendar, month = calendar.component(.month, from: date), number = calendar.component(.day, from: date)
        if metric != .summary {
            let prefix = "\(placeName ?? "지금 계신 곳")의 \(request == .current || request == .offset(0) ? "오늘" : "\(month)월 \(number)일")"
            let value: String?
            switch metric {
            case .summary: value = nil
            case .precipitation: value = day.precipitationAmount.map { "남은 시간 예상 강수량은 \(String(format: "%.1f", $0))밀리미터예요." }
            case .precipitationChance: value = day.rainChance.map { "비 올 확률은 최대 \($0)퍼센트예요." }
            case .humidity: value = request == .current || request == .offset(0) ? brief.humidity.map { "현재 예보 습도는 \(Int($0.rounded()))퍼센트예요." } : nil
            case .windSpeed: value = request == .current || request == .offset(0) ? brief.windSpeed.map { "현재 예보 풍속은 \(Int($0.rounded()))킬로미터 매 시예요." } : nil
            case .windDirection: value = request == .current || request == .offset(0) ? brief.windDirection.map { "현재 예보 바람은 \(Int($0.rounded()))도 방향에서 불어요." } : nil
            case .windGust: value = request == .current || request == .offset(0) ? brief.windGust.map { "현재 예보 돌풍 속도는 \(Int($0.rounded()))킬로미터 매 시예요." } : nil
            case .pressure: value = request == .current || request == .offset(0) ? brief.pressure.map { "현재 예보 해면 기압은 \(Int($0.rounded()))헥토파스칼이에요." } : nil
            case .cloudCover: value = request == .current || request == .offset(0) ? brief.cloudCover.map { "현재 예보 구름량은 \(Int($0.rounded()))퍼센트예요." } : nil
            case .ultravioletIndex: value = request == .current || request == .offset(0) ? brief.ultravioletIndex.map { "현재 맑은 하늘 기준 자외선 지수는 \(String(format: "%.1f", $0))예요." } : nil
            case .dewPoint: value = request == .current || request == .offset(0) ? brief.dewPoint.map { "현재 예보 이슬점은 \(Int($0.rounded()))도예요." } : nil
            case .feelsLike: value = request == .current || request == .offset(0) ? brief.apparentTemperature.map { "현재 예보 체감온도는 \(Int($0.rounded()))도예요." } : nil
            }
            return .init(message: prefix + " " + (value ?? "요청하신 항목의 예보 값을 확인할 수 없어요."), fromCache: false, ageSeconds: 0)
        }
        if temperature != .summary {
            let high = temperature == .maximum
            let value = high ? day.max : day.min
            let label = high ? "최고기온" : "최저기온"
            return .init(message: "\(placeName ?? "지금 계신 곳")의 \(month)월 \(number)일 예보 \(label)은 \(Int(value.rounded(.toNearestOrEven)))도예요.",
                         fromCache: false, ageSeconds: 0)
        }
        let weekday = ["일", "월", "화", "수", "목", "금", "토"][calendar.component(.weekday, from: date) - 1]
        var message = "\(placeName ?? "지금 계신 곳")의 \(month)월 \(number)일 \(weekday)요일은 \(WeatherBrief.condition(day.code)) 예보예요. "
        message += "최저 기온은 \(Int(day.min.rounded(.toNearestOrEven)))도, 최고 기온은 \(Int(day.max.rounded(.toNearestOrEven)))도예요."
        if let rain = day.rainChance { message += " 비 올 확률은 최대 \(rain)퍼센트예요." }
        if let advice = WeatherBrief.advice(min: day.min, max: day.max, rainChance: day.rainChance) { message += " " + advice }
        return .init(message: message, fromCache: false, ageSeconds: 0)
    }
}
public struct WeatherAnswer: Sendable {
    public let message: String, fromCache: Bool, ageSeconds: TimeInterval
    public init(message: String, fromCache: Bool, ageSeconds: TimeInterval) { self.message = message; self.fromCache = fromCache; self.ageSeconds = ageSeconds }
    public init(snapshot: WeatherSnapshot) throws {
        guard snapshot.brief.valid, snapshot.ageSeconds.isFinite, (0...21_600).contains(snapshot.ageSeconds) else { throw WeatherFailure.format }
        self.init(message: snapshot.brief.spoken(ageSeconds: snapshot.ageSeconds), fromCache: snapshot.fromCache, ageSeconds: snapshot.ageSeconds)
    }
}
public enum WeatherLookupFailure: String, Error, Sendable {
    case placeUnclear = "weather_place_unclear", dateUnavailable = "weather_date_unavailable", dateOutOfRange = "weather_date_out_of_range"
    public var message: String {
        switch self {
        case .placeUnclear: return "요청하신 도시를 확실히 확인하지 못했어요. 도시 이름이나 지역을 더 구체적으로 말씀해 주세요."
        case .dateUnavailable: return "요청하신 날짜의 예보를 확인하지 못했어요. 잠시 후 다시 말씀해 주세요."
        case .dateOutOfRange: return "요청하신 날짜는 현재 확인할 수 있는 예보 범위를 벗어나 있어요. 날짜를 다시 말씀해 주세요."
        }
    }
}
