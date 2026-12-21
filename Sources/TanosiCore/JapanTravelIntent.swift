import Foundation

/// Literal Android travel routing vocabulary. A destination is public reference
/// text, never a corrected transcript, GPS position or permission to search.
public enum JapanTravelIntent {
    public enum Domain: String, Sendable { case place, travel }
    public static func isJapanRelated(_ text: String) -> Bool {
        let lower = text.lowercased()
        return JAPAN_MARKERS.contains { lower.contains($0.lowercased()) } || SearchPattern.has(text,JAPANESE_ADMINISTRATIVE_NAME)
    }
    public static func requiresLookup(_ text: String, hasQuestionMarker: Bool) -> Bool {
        let value = text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        guard isJapanRelated(value), !SearchPattern.full(value,CURRENT_LOCATION_STATEMENT), !SearchPattern.has(value,NON_LOOKUP_CONVERSATION) else { return false }
        let target = SearchPattern.has(value,IMPLICIT_LOOKUP_TARGET) || SearchPattern.has(value,JAPAN_PLACE_TARGET)
        let request = SearchPattern.has(value,EXPLICIT_LOOKUP_REQUEST) || isTransportQuestion(value)
        return request || hasQuestionMarker && target || target && !SearchPattern.has(value,NARRATIVE_ENDING)
    }
    public static func domain(_ text: String) -> Domain {
        !isTransportQuestion(text) && SearchPattern.has(text.lowercased(),JAPAN_PLACE_TARGET) ? .place : .travel
    }
    public static func regionPrefix(_ text: String) -> String? {
        let trimmed = SearchPattern.replace(text.trimmingCharacters(in:.whitespacesAndNewlines),#"^(?:그럼|아니)\s+"#)
        let lower = trimmed.lowercased()
        let markers = JAPAN_MARKERS.enumerated().sorted { a,b in a.element.utf16.count == b.element.utf16.count ? a.offset < b.offset : a.element.utf16.count > b.element.utf16.count }
        if let marker = markers.first(where:{ lower.hasPrefix($0.element.lowercased()) })?.element {
            if marker == "일본" && lower.dropFirst(marker.count).hasPrefix("어") { return nil }
            return (trimmed as NSString).substring(to:marker.utf16.count)
        }
        guard let match = PlaceContextText.matches(trimmed,JAPANESE_ADMINISTRATIVE_NAME).first, match.range.location == 0 else { return nil }
        return PlaceContextText.part(trimmed,match.range)
    }
    public static func explicitTravelAnchor(_ text: String) -> String? {
        let matches = namedAnchors(text)
        let specific = matches.filter { candidate in
            !matches.contains { other in other.0 != candidate.0 && other.0.location <= candidate.0.location && NSMaxRange(other.0) >= NSMaxRange(candidate.0) }
        }.map(\.1)
        var seen = Set<String>()
        let distinct = specific.filter { seen.insert($0.lowercased()).inserted }
        let destinations = distinct.filter { !["일본","japan","日本"].contains($0.lowercased()) }
        return destinations.count == 1 ? destinations[0] : (distinct.count == 1 ? distinct[0] : nil)
    }
    public static func hasNamedTravelAnchor(_ text: String) -> Bool { !namedAnchors(text).isEmpty }
    public static func explicitTravelRegion(_ text: String) -> String? { isTravelPlanning(text) ? explicitTravelAnchor(text) : nil }
    public static func isTravelPlanning(_ text: String) -> Bool {
        SearchPattern.has(text,#"여행|여행지|일정|관광|방문|놀러|가려고|갈\s*예정"#) || hasNamedTravelAnchor(text) && isTransportQuestion(text)
    }
    public static func isTransportQuestion(_ text: String) -> Bool { SearchPattern.has(text,TRANSPORT_QUESTION) }
    private static func namedAnchors(_ text: String) -> [(NSRange,String)] {
        JAPAN_MARKERS.flatMap { marker in
            let regex = #"(?i)(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for:marker) + #"(?=$|[\s,.!?]|에|로|으|는|은|가|를|을|와|과|도|의|까지|부터|여행|관광|일정|방문|구경|공항|の|へ|から|まで|で|に|を|は|が|と|周辺)"#
            return PlaceContextText.matches(text,regex).map { ($0.range,PlaceContextText.part(text,$0.range)) }
        }
    }

    static let TRANSPORT_QUESTION = #"(?i)가는\s*(?:길|방법|법)|가야\s*(?:해|하)|어떻게\s*(?:가|갈|이동)|갈\s*때|이동\s*(?:방법|경로)|교통(?:편|수단)?|환승|노선|막차|시간표|(?:버스|열차|기차|전철|지하철|공항).{0,12}(?:타|가는|가야|출발|도착|몇|어디|방법)|(?:route|directions|how\s+(?:do|can|to).{0,24}(?:get|go|reach))|行き方|乗り換え"#
    static let JAPANESE_ADMINISTRATIVE_NAME = #"[\p{Han}ぁ-んァ-ヶー]{1,20}(?:都|道|府|県|市|区|町|村|駅)"#
    static let JAPAN_PLACE_TARGET = #"맛집|식당|밥집|카페|술집|이자카야|라멘|라멘집|우동|스시|초밥|야키니쿠|편의점|약국|호텔|숙소|가게|매장|영업시간|주소|전화|근처|주변|가까운"#
    static let CURRENT_LOCATION_STATEMENT = #"(?:나는\s*)?(?:지금|현재)\s+.+(?:에|에서)\s*(?:있어|있어요|있습니다)[.!\s]*"#
    static let IMPLICIT_LOOKUP_TARGET = #"관광지|명소|가볼\s*만한\s*곳|볼거리|행사|축제|교통|노선|패스|날씨|기온|비\s*와|입장료|운영시간|영업시간|예약|휴무"#
    static let EXPLICIT_LOOKUP_REQUEST = #"찾아|검색|알려|추천|소개|어디|얼마|언제|어때|뭐가|무엇|가볼|먹을까|갈까"#
    static let NON_LOOKUP_CONVERSATION = #"일본어.{0,12}(?:할\s*줄|할\s*수|배우|공부|번역|알아)|(?:친구|가족|지인|아는\s*사람).{0,12}(?:있어|살아)"#
    static let NARRATIVE_ENDING = #"(?:갔어|갔어요|다녀왔어|다녀왔어요|봤어|봤어요|먹었어|먹었어요|좋았어|좋았어요)[.!\s]*$"#
    static let JAPAN_MARKERS = ["나리타 공항", "나리타공항", "나리타", "Narita airport", "Narita", "成田空港", "成田", "NRT", "하네다 공항", "하네다공항", "하네다", "Haneda airport", "Haneda", "羽田空港", "羽田", "HND", "간사이 공항", "간사이공항", "간사이 국제공항", "Kansai airport", "関西空港", "KIX", "일본", "japan", "日本", "도쿄", "tokyo", "東京", "오사카", "osaka", "大阪", "교토", "kyoto", "京都", "후쿠오카", "fukuoka", "福岡", "삿포로", "sapporo", "札幌", "나고야", "nagoya", "名古屋", "요코하마", "yokohama", "横浜", "고베", "kobe", "神戸", "히로시마", "hiroshima", "広島", "가나자와", "kanazawa", "金沢", "나가사키", "nagasaki", "長崎", "오키나와", "okinawa", "沖縄", "하코네", "hakone", "箱根", "가마쿠라", "kamakura", "鎌倉", "센다이", "sendai", "仙台", "구마모토", "kumamoto", "熊本", "벳푸", "beppu", "別府", "유후인", "yufuin", "由布院", "하카타", "hakata", "博多", "신주쿠", "shinjuku", "新宿", "시부야", "shibuya", "渋谷", "긴자", "ginza", "銀座", "아사쿠사", "asakusa", "浅草", "우에노", "ueno", "上野", "아키하바라", "akihabara", "秋葉原", "난바", "namba", "難波", "우메다", "umeda", "梅田", "도톤보리", "dotonbori", "道頓堀", "덴진", "tenjin", "天神", "오다이바", "odaiba", "お台場"]

}
