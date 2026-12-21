import Foundation

public struct PlaceProviderPlan: Equatable, Sendable {
    public enum Mode: String, Sendable { case local, blogs }
    public let query: String, mode: Mode, origin: KakaoSearchOrigin?, requiredRegion: String
    /// Public document-provider schema deliberately excludes coordinates.
    public var documentRequestBody: Data { try! JSONSerialization.data(withJSONObject:["query":query,"mode":mode.rawValue],options:.sortedKeys) }
}
public struct LocationAwarePlacePlan: Sendable {
    public let query: String, kind: ConversationPlaceContext.SearchKind, origin: KakaoSearchOrigin?, route: String
}

/// Provider selection only. Callers must own an actual location/relay grant and
/// recheck it at IO; neither a plan nor an origin value grants permission.
public enum PlaceProviderPlanning {
    public static func locationAware(baseQuery: String, kind: ConversationPlaceContext.SearchKind, currentLocationRequested: Bool,
                                     namedNearby: NamedNearbyQuery? = nil, origin: KakaoSearchOrigin? = nil, hints: [String] = []) -> LocationAwarePlacePlan? {
        guard kind == .local else { return .init(query:baseQuery,kind:kind,origin:nil,route:"document") }
        let named = namedNearby.map { $0.anchor + " " + $0.target } ?? baseQuery
        if JapanTravelIntent.isJapanRelated(named) { return .init(query:PublicSearchQueryCleaner.cleanPlace(named),kind:.general,origin:nil,route:"japan_named_web") }
        if !currentLocationRequested { return .init(query:baseQuery,kind:.local,origin:origin,route:"kakao_local") }
        guard let origin else { return nil }
        let safe = safeHints(hints,canonical:false)
        if safe.contains(where:JapanTravelIntent.isJapanRelated) || likelyJapan(origin) {
            return .init(query:documentTarget(baseQuery,hints:safe.isEmpty ? ["일본"] : safe),kind:.general,origin:nil,route:"japan_current_web")
        }
        if supportsKakao(origin) { return .init(query:baseQuery,kind:.local,origin:origin,route:"kakao_local") }
        guard !safe.isEmpty else { return nil }
        return .init(query:documentTarget(baseQuery,hints:safe),kind:.general,origin:nil,route:"foreign_current_web")
    }
    /// Android's shared public-region plan; does not implement the Naver parser
    /// or HTTP provider. Kakao's current-location fast path is separate below.
    public static func publicRegion(query: String, kind: ConversationPlaceContext.SearchKind, scope: ConversationPlaceScope?,
                                    origin: KakaoSearchOrigin? = nil, hints: [String] = []) -> PlaceProviderPlan? {
        let safe = safeHints(hints,canonical:true), region: String
        switch scope {
        case .currentLocation:
            guard origin != nil, let last = safe.last else { return nil }; region = last
        case let .region(name): region = specificRegion(query,canonical(name))
        case let .around(anchor,_): region = canonical(anchor)
        case nil: return nil
        }
        let applicable: KakaoSearchOrigin?
        switch scope { case .currentLocation,.around: applicable = origin; default: applicable = nil }
        let korean = applicable.map(supportsKakao) ?? false
        let known = KoreanPublicRegionPolicy.cityOrProvincePrefix(region) != nil || KoreanPublicRegionPolicy.isNeighbourhoodShortName(region)
            || { if case .region = scope { return SearchPattern.full(region,#"[가-힣]{2,20}(?:군|구|읍|면|동)"#) }; return false }()
        let japanese = JapanTravelIntent.isJapanRelated(region + " " + query) || applicable != nil && !korean
        let resolvedAnchor: Bool = { if case .around = scope { return applicable != nil }; return true }()
        let mode: PlaceProviderPlan.Mode = kind == .local && !japanese && (korean || known) && resolvedAnchor ? .local : .blogs
        let prefix = scope == .currentLocation ? safe.joined(separator:" ") : region
        guard let cleaned = publicQuery(query.hasPrefix(prefix) ? query : prefix + " " + query) else { return nil }
        return .init(query:cleaned,mode:mode,origin:mode == .local ? applicable : nil,requiredRegion:region)
    }
    public static func kakaoRestaurant(query: String, kind: ConversationPlaceContext.SearchKind, scope: ConversationPlaceScope?,
                                       origin: KakaoSearchOrigin? = nil, hints: [String] = []) -> PlaceProviderPlan? {
        if scope == .currentLocation, kind == .local, let origin, supportsKakao(origin) {
            return .init(query:query,mode:.local,origin:origin,requiredRegion:"")
        }
        guard let plan = publicRegion(query:query,kind:kind,scope:scope,origin:origin,hints:hints), plan.mode == .local else { return nil }
        return plan
    }
    public static func restaurantPoolApplies(question: String, plan: PlaceProviderPlan, kind: ConversationPlaceContext.SearchKind) -> Bool {
        plan.mode == .local && kind == .local && !ConversationPlaceContext.isFactQuestion(question)
            && ConversationPlaceContext.searchKind(question) == .local
            && SearchPattern.has(ConversationSpacing.normalize(question),"맛집|식당|음식점|레스토랑|치킨집|고깃집|밥집|횟집|분식집|카페")
    }
    static func supportsKakao(_ origin: KakaoSearchOrigin) -> Bool { (32.8...38.8).contains(origin.latitude) && (124...130).contains(origin.longitude) }
    private static func likelyJapan(_ origin: KakaoSearchOrigin) -> Bool {
        (30...46.6).contains(origin.latitude) && (130...146.5).contains(origin.longitude) || (24...32.5).contains(origin.latitude) && (122...132).contains(origin.longitude)
    }
    private static func safeHints(_ hints: [String], canonical: Bool) -> [String] {
        var seen = Set<String>()
        return Array(hints.map { value -> String in let value = value.trimmingCharacters(in:.whitespacesAndNewlines); return canonical ? self.canonical(value) : value }
            .filter { value in (2...40).contains(value.utf16.count) && value.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) || " -'".unicodeScalars.contains($0) } }
            .filter { !canonical || !["대한민국","한국","일본","Japan","대한민국 Korea","South Korea"].contains($0) }
            .filter { seen.insert($0).inserted }.prefix(3))
    }
    private static func documentTarget(_ base: String, hints: [String]) -> String {
        let stripped = SearchPattern.replace(NearbySearchPolicy.searchQuery(base),#"(?:이\s*근처|내\s*근처|여기\s*근처|현재\s*위치|지금\s*위치|주변|가까운)"#," ")
        let target = SearchPattern.replace(stripped,#"\s+"#," ").trimmingCharacters(in:.whitespacesAndNewlines)
        var seen = Set<String>(); return (hints + [target.isEmpty ? "주변 장소" : target]).filter { seen.insert($0).inserted }.joined(separator:" ")
    }
    private static func canonical(_ value: String) -> String { aliases[value] ?? aliases[value.lowercased()] ?? value }
    private static func specificRegion(_ query: String, _ region: String) -> String {
        if let prefix = KoreanPublicRegionPolicy.regionPrefix(query), prefix == region || prefix.hasPrefix(region+" ") { return prefix }
        let areas = region == "도쿄" ? ["신주쿠","시부야"] : region == "오사카" ? ["난바","우메다"] : []
        let mentioned = areas.filter { area in
            (aliases.filter { $0.value == area }.map(\.key) + [area]).contains { alias in
                SearchPattern.has(query,#"(?i)(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for:alias) + #"(?=\s|$)"#)
            }
        }
        return mentioned.count == 1 ? mentioned[0] : region
    }
    /// The HOTEL_NAME branch used by Android's public plan, with its exact
    /// privacy/instruction checks. NFKC is inspected, not substituted into text.
    private static func publicQuery(_ raw: String) -> String? {
        var clean = ""
        for scalar in raw.unicodeScalars {
            let value = scalar.value
            if [9,10,13].contains(value) { clean.append(" ") }
            else if value < 32 || (127...159).contains(value) || (0x200B...0x200F).contains(value) || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value) || value == 0xFEFF { continue }
            else { clean.unicodeScalars.append(scalar) }
        }
        clean = clean.trimmingCharacters(in:.whitespacesAndNewlines)
        // A query must fit 240 UTF-16 units; rejecting a larger value avoids any
        // truncated suffix becoming a different public search request.
        guard (1...240).contains(clean.utf16.count) else { return nil }
        let inspected = clean.precomposedStringWithCompatibilityMapping
        guard !privacyPatterns.contains(where:{ SearchPattern.has(inspected,$0) }),
              !SearchPattern.full(clean,#"(?-i:(?=.*[0-9])[A-Z0-9]{5,9})"#),
              !SearchPattern.has(clean,#"(?i)\b(?:gps|latitude|longitude|transcript|conversation)\b|위도|경도|대화\s*(?:내용|기록)|\d{1,3}\.\d+\s*[, ]\s*\d{1,3}\.\d+"#) else { return nil }
        return clean
    }
    private static let privacyPatterns = [
        #"(?i)\b(?:pnr|passport|passenger|barcode|qr|credit\s*card|card\s*(?:number|no)|booking\s*(?:reference|code|number|id)|reservation\s*(?:reference|code|number|id)|confirmation\s*(?:number|code))\b|예약\s*(?:번호|코드)|여권|탑승객|승객|카드\s*(?:번호|정보)|予約番号|予約コード|氏名|旅券|パスポート|搭乗者"#,
        #"(?i)https?://|www\.|[\w.+-]+@[\w.-]+\.[a-z]{2,}|(?:\d[ -]?){10,19}"#,
        #"(?i)\b(?:room|rm)\s*(?:number|no\.?)?\s*[:#-]?\s*\d|(?:객실|호실|部屋)\s*[:#-]?\s*\d|\d{1,5}\s*(?:호실|号室)|\d{1,5}호(?:\s|$)"#,
        #"(?i)ignore\s+(?:all\s+)?(?:previous|instructions)|system\s*:|execute\s+|<[/!]?(?:system|script)|이전\s*지시|명령을?\s*실행|지시를?\s*무시"#
    ]
    private static let aliases = ["東京都":"도쿄","東京":"도쿄","tokyo":"도쿄","新宿区":"신주쿠","新宿":"신주쿠","shinjuku":"신주쿠","渋谷区":"시부야","渋谷":"시부야","shibuya":"시부야","大阪市":"오사카","大阪":"오사카","osaka":"오사카","難波":"난바","namba":"난바","梅田":"우메다","umeda":"우메다"]
}
