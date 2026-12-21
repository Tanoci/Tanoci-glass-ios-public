import Foundation

/// Original user wording gates positive preferences before a lookup formatter
/// can remove a rejection. These functions do not read or grant phone location.
public enum PersonalizedPlaceQuery {
    public static func allowsPreference(_ original: String) -> Bool {
        guard !trim(original).isEmpty, original.utf16.count <= 200, !SearchPattern.has(original,rejection), !JapanTravelIntent.isTravelPlanning(original) else { return false }
        let clean = PublicSearchQueryCleaner.cleanPlace(original)
        let target = NearbySearchPolicy.namedNearbyQuery(clean)?.target ?? NearbySearchPolicy.searchQuery(clean)
        return genericRestaurantRange(target) != nil
    }
    public static func preferredQuery(_ base: String, constraints: [SilentConstraint], nowMS: Int64) -> String? {
        guard base.utf16.count <= 200 else { return nil }
        let query = trim(base)
        guard let restaurant = genericRestaurantRange(query) else { return nil }
        let safe = PersonalConstraintPolicy.activeAnonymous(constraints,nowMS:nowMS).filter { $0.target == "food" }
        guard !safe.isEmpty else { return nil }
        let negatives = constraints.filter { trim($0.target).lowercased() == "food" && negative.contains($0.type) && ($0.expiresAtMS.map { $0 > nowMS } ?? true) }
        guard !negatives.contains(where:{ PersonalizedPlaceRanking.foodQuery($0.value) == nil || !$0.weight.isFinite || !(0...1).contains($0.weight) }) else { return nil }
        let avoided = Set(negatives.compactMap { PersonalizedPlaceRanking.foodQuery($0.value) })
        let included = safe.filter { $0.type == .include }
        guard !included.contains(where:{ PersonalizedPlaceRanking.foodQuery($0.value) == nil }), Set(included.compactMap { PersonalizedPlaceRanking.foodQuery($0.value) }).count <= 1 else { return nil }
        let candidates = (included.isEmpty ? safe.filter { $0.type == .prefer } : included).enumerated().filter { $0.element.strength != .soft && $0.element.weight >= 0.6 }.sorted { a,b in
            if priority(a.element.scope) != priority(b.element.scope) { return priority(a.element.scope) < priority(b.element.scope) }
            if (a.element.strength == .hard) != (b.element.strength == .hard) { return a.element.strength == .hard }
            if a.element.weight != b.element.weight { return a.element.weight > b.element.weight }
            return a.offset < b.offset
        }
        guard let preferred = candidates.lazy.compactMap({ PersonalizedPlaceRanking.foodQuery($0.element.value) }).first(where:{ !avoided.contains($0) }) else { return nil }
        let prefix = PlaceContextText.part(query,NSRange(location:0,length:restaurant.location))
        let space = prefix.last.map { $0.isWhitespace ? "" : " " } ?? ""
        return (query as NSString).replacingCharacters(in:restaurant,with:space + preferred + " " + PlaceContextText.part(query,restaurant))
    }
    public static func matchesExplicitFood(_ question: String, observed: String) -> Bool {
        let focus = FoodText.split(question,"말고|빼고|제외하고|아니라").last ?? ""
        let clean = PublicSearchQueryCleaner.cleanPlace(focus)
        let scope = ConversationPlaceContext.plan(clean).scope
        let without: String
        if case let .region(region) = scope { without = trim(PlaceContextText.removePrefix(clean,region)) } else { without = clean }
        let target = NearbySearchPolicy.namedNearbyQuery(without)?.target ?? NearbySearchPolicy.searchQuery(without)
        return PersonalizedPlaceRanking.matchesExplicitTarget(target,observed:observed)
    }
    public static func filterExplicitFood(_ batch: RestaurantCandidateBatch, question: String) -> RestaurantCandidateBatch? {
        guard !batch.candidates.isEmpty, !matchesExplicitFood(question,observed:"") else { return batch }
        let kept = batch.candidates.filter {
            let observed = PersonalizedPlaceRanking.observed($0.place)
            return !observed.isEmpty && matchesExplicitFood(question,observed:observed)
        }
        return kept.isEmpty ? nil : .init(candidates:kept)
    }
    public static func providerQuery(_ question: String) -> String {
        let clean = trim(SearchPattern.replace(SearchPattern.replace(question,#"(?:평점|별점)(?:이|가)?\s*(?:좋은|높은|괜찮은|좋|높)?"#," "),#"\s+"#," "))
        return clean.isEmpty ? question : clean
    }
    private static func genericRestaurantRange(_ query: String) -> NSRange? {
        guard !SearchPattern.has(query,rejection), !JapanTravelIntent.isTravelPlanning(query) else { return nil }
        let comparable = providerQuery(query)
        guard let noun = PlaceContextText.matches(comparable,restaurantNoun).last else { return nil }
        let scopeQuestion = (comparable as NSString).replacingCharacters(in:noun.range,with:"맛집")
        let region: String?
        if case let .region(name) = ConversationPlaceContext.plan(scopeQuestion).scope { region = name } else { region = nil }
        if let region, JapanTravelIntent.isJapanRelated(region) { return nil }
        let target = region.map { String(PlaceContextText.removePrefix(comparable,$0).drop(while:{ $0.isWhitespace })) } ?? comparable
        guard generic.contains(where:{ SearchPattern.full(target,$0) }) else { return nil }
        var start = 0
        if let region {
            let range = (query as NSString).range(of:region); guard range.location != NSNotFound else { return nil }; start = NSMaxRange(range)
        }
        return PlaceContextText.matches(query,restaurantNoun).last(where:{ $0.range.location >= start })?.range
    }
    private static func priority(_ scope: ConstraintTemporalScope) -> Int { switch scope { case .oneTime: return 0; case .session: return 1; case .recent: return 2; case .longTerm: return 3 } }
    private static func trim(_ text: String) -> String { text.trimmingCharacters(in:.whitespacesAndNewlines) }
    private static let negative: Set<ConstraintType> = [.exclude,.downrank]
    private static let rejection = #"(?i)아니|아닌|아님|말고|빼고|빼줘|제외|다른|다르게|싫|말아|말자|(?<![\p{L}\p{N}])(?:without|instead|except|not|no|avoid|don['’]?t)(?![\p{L}\p{N}])"#
    private static let restaurantNoun = #"(?i)맛집|식당|음식점|레스토랑|restaurants?"#
    private static let generic = [
        #"^(?:(?:(?:내|여기|이곳|이|현재\s*위치|지금\s*위치)\s*)?(?:근처|주변|근방)(?:에|에서|의)?\s*)?(맛집|식당|음식점|레스토랑)(?:\s*(?:좀\s*)?(?:추천(?:해)?|찾아|검색해|알려)\s*(?:줘|주세요|줄래|주시겠어요)?)?[?.!~]*$"#,
        #"(?i)^(?:nearby\s+)?(restaurants?)(?:\s+near\s+me)?[?.!]*$"#
    ]
}
