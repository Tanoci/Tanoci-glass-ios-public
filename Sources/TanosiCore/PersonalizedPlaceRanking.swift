import Foundation

/// Ranks already observed registration text. Query specialization, original-turn
/// preference gates and explicit-food routing belong to the conversation planner.
public enum PersonalizedPlaceRanking {
    public static func order(observed: [String], constraints: [SilentConstraint], nowMS: Int64) -> [Int] {
        let unchanged = Array(observed.indices)
        guard observed.count <= 64 else { return unchanged }
        let conditions = PersonalConstraintPolicy.activeAnonymous(constraints,nowMS:nowMS).compactMap { item -> (SilentConstraint,FoodTerm)? in
            guard item.target == "food", rankedTypes.contains(item.type), let term = term(item.value) else { return nil }
            return (item,term)
        }
        guard !conditions.isEmpty else { return unchanged }
        struct Score {
            let index: Int, excluded: Bool, downranked: Bool, include: Double, prefer: Double
        }
        let scores = observed.enumerated().map { index, text -> Score in
            let matches = conditions.filter { $0.1.matches(text) }
            func score(_ type: ConstraintType) -> Double {
                matches.filter { $0.0.type == type }.reduce(0) { sum,item in
                    let factor: Double
                    switch item.0.strength { case .hard: factor = 1.2; case .medium: factor = 1; case .soft: factor = 0.5 }
                    return sum + item.0.weight * factor
                }
            }
            return .init(index:index,excluded:matches.contains { $0.0.type == .exclude },downranked:matches.contains { $0.0.type == .downrank },include:score(.include),prefer:score(.prefer))
        }
        return scores.sorted { a,b in
            if a.excluded != b.excluded { return !a.excluded }
            if a.downranked != b.downranked { return !a.downranked }
            if a.include != b.include { return a.include > b.include }
            if a.prefer != b.prefer { return a.prefer > b.prefer }
            return a.index < b.index
        }.map(\.index)
    }
    /// One permutation of immutable candidate bundles keeps text, rows, names,
    /// original reviews, coordinates and source ownership aligned automatically.
    public static func rank(_ batch: RestaurantCandidateBatch, constraints: [SilentConstraint], nowMS: Int64) -> RestaurantCandidateBatch {
        guard (2...15).contains(batch.candidates.count) else { return batch }
        let order = order(observed:batch.places.map(observed),constraints:constraints,nowMS:nowMS)
        return .init(candidates:order.map { batch.candidates[$0] })
    }
    /// Use this closure with RestaurantCandidatePoolPolicy.combine so measured
    /// nearest-pool restriction still happens before personalization.
    public static func rankedIDs(_ candidates: [RestaurantCandidate], constraints: [SilentConstraint], nowMS: Int64) -> [String] {
        let order = order(observed:candidates.map { observed($0.place) },constraints:constraints,nowMS:nowMS)
        return order.map { candidates[$0].place.id }
    }
    /// Only registered categories justify a spoken preference match; disclosure
    /// never turns a preferred food into a verified menu item.
    public static func matchingRegisteredPreference(category: String, constraints: [SilentConstraint], nowMS: Int64) -> String? {
        let active = PersonalConstraintPolicy.activeAnonymous(constraints,nowMS:nowMS).filter { $0.target == "food" }
        if active.contains(where: { negativeTypes.contains($0.type) && (term($0.value) == nil || term($0.value)!.matches(category)) }) { return nil }
        let selected = active.enumerated().filter { _,item in
            item.type == .prefer && item.disclosure == .alwaysDisclose && item.weight >= 0.6 && item.strength != .soft
        }.sorted { a,b in a.element.weight == b.element.weight ? a.offset < b.offset : a.element.weight > b.element.weight }
        for (_,item) in selected { if let food = term(item.value), food.matches(category) { return food.query } }
        return nil
    }
    /// Legacy Kakao summary path, preserving every separator and non-place line.
    public static func rankSummary(_ summary: String, constraints: [SilentConstraint], nowMS: Int64) -> String {
        guard !summary.isEmpty, summary.utf16.count <= 16_384 else { return summary }
        let source = summary as NSString
        let endings = try! NSRegularExpression(pattern:#"\r\n|\n|\r"#)
        var lines: [(text:String,ending:String)] = [], start = 0
        for match in endings.matches(in:summary,range:NSRange(location:0,length:source.length)) {
            lines.append((source.substring(with:NSRange(location:start,length:match.range.location-start)),source.substring(with:match.range)))
            start = NSMaxRange(match.range)
        }
        lines.append((source.substring(from:start),"")); guard lines.count <= 64 else { return summary }
        let ranked = lines.enumerated().compactMap { index,line -> (Int,String)? in
            let fields = line.text.components(separatedBy:" — ")
            guard fields.count >= 2, !fields[0].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
            let category = fields[1].trimmingCharacters(in:.whitespacesAndNewlines)
            guard category == "음식점" || category.hasPrefix("음식점 > ") else { return nil }
            return (index,fields[0] + " " + category)
        }
        guard ranked.count >= 2 else { return summary }
        let permutation = order(observed:ranked.map(\.1),constraints:constraints,nowMS:nowMS)
        var replacements: [Int:String] = [:]
        for (position,original) in ranked.enumerated() { replacements[original.0] = lines[ranked[permutation[position]].0].text }
        return lines.enumerated().map { index,line in (replacements[index] ?? line.text) + line.ending }.joined()
    }
    static func observed(_ place: RegisteredPlaceEvidence) -> String {
        let root = place.category.components(separatedBy:">")[0].trimmingCharacters(in:.whitespacesAndNewlines)
        return restaurantCategories.contains(root) ? place.name + " " + place.category : ""
    }
    private static let restaurantCategories: Set<String> = ["음식점","한식","일식","중식","양식","분식","치킨","피자","햄버거","아시아음식","패밀리레스토랑","뷔페","육류,고기요리","고기요리","해물,생선요리","생선회","카페,디저트","카페","술집","맥주,호프","이자카야","포장마차"]
    private static let negativeTypes: Set<ConstraintType> = [.exclude,.downrank]
    private static let rankedTypes: Set<ConstraintType> = [.include,.prefer,.exclude,.downrank]
    private struct FoodTerm {
        let query: String, aliases: [String]
        init(_ query: String, _ aliases: [String]? = nil) { self.query = query; self.aliases = aliases ?? [query] }
        func accepts(_ value: String) -> Bool {
            let key = Self.key(value)
            return aliases.contains { alias in
                let normalized = Self.key(alias)
                return key == normalized || ["음식","요리","식당","집"].contains { key == normalized + $0 }
            }
        }
        func matches(_ observed: String) -> Bool {
            aliases.contains { alias in
                if alias.utf16.count == 1 || alias.contains(where: { $0.isASCII && $0.isLetter }) {
                    return SearchPattern.has(observed,#"(?i)(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for:alias) + #"(?![\p{L}\p{N}])"#)
                }
                return observed.range(of:alias,options:.caseInsensitive) != nil
            }
        }
        private static func key(_ value: String) -> String { SearchPattern.replace(value.trimmingCharacters(in:.whitespacesAndNewlines).lowercased(),#"\s+"#) }
    }
    private static func term(_ value: String) -> FoodTerm? { terms.first { $0.accepts(value) } }
    static func foodQuery(_ value: String) -> String? { term(value)?.query }
    static func matchesExplicitTarget(_ target: String, observed: String) -> Bool {
        let foods = terms.filter { $0.matches(target) }
        return foods.isEmpty || foods.contains { $0.matches(observed) }
    }
    private static let terms: [FoodTerm] = [
        .init("치킨",["치킨","통닭","chicken","fried chicken"]),.init("피자",["피자","pizza"]),.init("떡볶이",["떡볶이","tteokbokki"]),
        .init("한식",["한식","한국 음식","Korean food"]),.init("일식",["일식","일본 음식","Japanese food"]),
        .init("중식",["중식","중국 음식","Chinese food"]),.init("양식",["양식","서양 음식","Western food"]),.init("초밥",["초밥","스시","sushi"]),
        .init("국밥"),.init("삼겹살"),.init("갈비"),.init("불고기"),.init("김치찌개"),.init("된장찌개"),.init("순두부"),.init("삼계탕"),
        .init("냉면"),.init("칼국수"),.init("국수"),.init("라멘"),.init("우동"),.init("돈까스",["돈까스","돈가스"]),.init("쌀국수"),
        .init("파스타",["파스타","pasta"]),.init("스테이크",["스테이크","steak"]),.init("햄버거",["햄버거","버거","burger"]),
        .init("해산물",["해산물","해물","seafood"]),.init("회",["회","횟집"]),.init("채식",["채식","vegetarian"]),.init("비건",["비건","vegan"]),
        .init("매운 음식",["매운 음식","매운 것","매운 요리","spicy food"])
    ]
}
