import Foundation

public struct KakaoRestaurantFoodEvidence: Sendable {
    struct Entry: Sendable {
        let original: RestaurantCandidate, place: RegisteredPlaceEvidence, reviews: [PlaceMenuReview], sources: [KakaoWebDocument]
    }
    let entries: [Entry]
    public var places: [RegisteredPlaceEvidence] { entries.map(\.place) }
    public var names: [String] { places.map(\.name) }
    public var placeRows: String { entries.map { $0.original.row }.joined(separator:"\n") }
    public var supportedCount: Int { entries.filter { !$0.reviews.isEmpty }.count }
    public var sources: [KakaoWebDocument] {
        var ids = Set<String>(); return entries.flatMap(\.sources).filter { ids.insert($0.id).inserted }
    }
    public var text: String {
        let rows = entries.map { entry -> [String:Any] in
            var row = entry.original.json
            row["블로그후기발췌"] = entry.reviews.map { ["제목":$0.title,"발췌":$0.excerpt,"출처":$0.sourceURL] }
            row["음식선택근거있음"] = !entry.reviews.isEmpty; return row
        }
        return KakaoRestaurantEvidencePolicy.header + "\n" + String(decoding:try! JSONSerialization.data(withJSONObject:rows,options:[.sortedKeys,.withoutEscapingSlashes]),as:UTF8.self)
    }
    public func shortlisted() -> Self {
        .init(entries:Array((entries.filter { !$0.reviews.isEmpty } + entries.filter { $0.reviews.isEmpty }).prefix(3)))
    }
}

public enum KakaoRestaurantEvidencePolicy {
    public static let header = "카카오 장소·음식 근거", webTimeoutMS = 4_000
    public static func isEvidence(_ text: String) -> Bool { text.hasPrefix(header + "\n") }
    public static func queries(_ place: RegisteredPlaceEvidence) -> [String] {
        let region = FoodText.split(place.address, #"\s+"#).prefix(3).joined(separator:" ")
        return [region + " " + place.name + " 메뉴 맛", place.name + " 메뉴 후기"]
    }
    public static func foodPassages(name: String, title: String, snippet: String) -> [String] {
        let sentences = FoodText.split(snippet.replacingOccurrences(of:"&#34;",with:"\""), #"(?<=[.!?。])\s+|[\r\n]+"#)
        var passages: [String] = []
        for sentence in sentences {
            for original in RestaurantReviewReasonPolicy.passages(name:name,title:title,excerpt:sentence) {
                var passage = original
                if snippet.contains("..."), let comma = passage.lastIndex(of:","),
                   FoodText.trim(String(passage[passage.index(after:comma)...])).utf16.count < 12,
                   !SearchPattern.has(passage, #"[요다고죠]$"#) { passage = FoodText.trim(String(passage[..<comma])) }
                if !FoodRecommendationEvidencePolicy.unwantedFacility(passage,question:""), !passages.contains(passage) {
                    passages.append(passage); if passages.count == 4 { return passages }
                }
            }
        }
        return passages
    }
    public static func related(_ place: RegisteredPlaceEvidence, document: KakaoWebDocument) -> Bool {
        if PlaceRegionEvidence.related(name:place.name,address:place.address,document:document) { return true }
        let regions = FoodText.split(place.address, #"\s+"#).filter { $0.utf16.count >= 3 && $0.hasSuffix("동") }
        return regions.contains { region in
            let short = String(region.dropLast()); guard short.utf16.count >= 2 else { return false }
            let pattern = #"(?<![가-힣])"# + NSRegularExpression.escapedPattern(for:short) + #"(?=\s|$|[),]|에서|에|의)"#
            guard SearchPattern.has(document.title + " " + document.snippet,pattern) else { return false }
            // Only the matching predicate sees the established district alias.
            // Never rewrite the branch name or the returned source/snippet.
            let comparison = KakaoWebDocument(id:document.id,title:document.title,snippet:document.snippet + " " + region,url:document.url,
                                              documentDatetime:document.documentDatetime,retrievedAtMS:document.retrievedAtMS)
            return PlaceRegionEvidence.related(name:place.name,address:place.address,document:comparison)
        }
    }
    public static func enrich(_ registered: RestaurantCandidateBatch, documentsByPlaceID: [String:[KakaoWebDocument]]) -> KakaoRestaurantFoodEvidence {
        .init(entries:registered.candidates.map { candidate in
            var reviews: [PlaceMenuReview] = [], sources: [KakaoWebDocument] = [], seen = Set<String>()
            for doc in (documentsByPlaceID[candidate.place.id] ?? []).prefix(10) {
                guard doc.id == PublicSourceIdentifier.web(doc.url), PublicSearchText.publicURL(doc.url) == doc.url,
                      (1...240).contains(doc.title.utf16.count), (1...700).contains(doc.snippet.utf16.count),
                      (1...253_402_300_799_999).contains(doc.retrievedAtMS), related(candidate.place,document:doc) else { continue }
                let passages = foodPassages(name:candidate.place.name,title:doc.title,snippet:doc.snippet)
                guard !passages.isEmpty, seen.insert(doc.id).inserted else { continue }
                sources.append(doc); reviews.append(.init(title:doc.title,excerpt:passages.joined(separator:". "),sourceURL:doc.url))
                if reviews.count == 2 { break }
            }
            var place = candidate.place; place.menuHighlights = PlaceMenuEvidencePolicy.highlights(businessName:place.name,reviews:reviews)
            return .init(original:candidate,place:place,reviews:reviews,sources:sources)
        })
    }
}

/// Android's Kakao-only food-evidence phase: five registered businesses at a
/// time, two public web/blog queries each, stop at three supported candidates.
/// No current location or raw conversation is included in these public queries.
public struct KakaoRestaurantEnricher: Sendable {
    public typealias Search = @Sendable (String, Bool, Int) async throws -> [KakaoWebDocument]
    private let search: Search, budgetMS: Int
    private let monotonicMS: @Sendable () -> UInt64
    public init(client: KakaoWebEvidenceClient, budgetMS: Int = 4_500) {
        self.init(budgetMS:budgetMS,search:{ query, blog, budget in
            try await client.search(query:query,timeoutMS:budget,totalTimeoutMS:budget,blog:blog).documents
        })
    }
    public init(budgetMS: Int = 4_500, monotonicMS: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds / 1_000_000 }, search: @escaping Search) {
        self.budgetMS = max(250,min(4_500,budgetMS)); self.monotonicMS = monotonicMS; self.search = search
    }
    public func enrich(_ registered: RestaurantCandidateBatch) async throws -> KakaoRestaurantFoodEvidence {
        try Task.checkCancellation()
        let start = monotonicMS(); var documents: [String:[KakaoWebDocument]] = [:]
        for offset in stride(from:0,to:min(15,registered.candidates.count),by:5) {
            let now = monotonicMS(), elapsed = now >= start ? now-start : UInt64(budgetMS)
            guard elapsed < UInt64(budgetMS), UInt64(budgetMS)-elapsed >= 250 else { break }
            let remaining = min(4_000,budgetMS-Int(elapsed))
            let group = Array(registered.places.dropFirst(offset).prefix(5))
            let batches = try await withThrowingTaskGroup(of:(String,[KakaoWebDocument]).self) { tasks in
                for place in group {
                    tasks.addTask {
                        let queries = KakaoRestaurantEvidencePolicy.queries(place)
                        let results = try await withThrowingTaskGroup(of:(Int,[KakaoWebDocument]).self) { queriesGroup in
                            for (index,query) in queries.enumerated() { queriesGroup.addTask { (index,try await boundedSearch(query,blog:index==1,budget:remaining)) } }
                            var values: [(Int,[KakaoWebDocument])] = []; for try await value in queriesGroup { values.append(value) }; return values.sorted { $0.0 < $1.0 }
                        }
                        var urls = Set<String>(); return (place.id,results.flatMap(\.1).filter { urls.insert($0.url).inserted })
                    }
                }
                var batches: [String:[KakaoWebDocument]] = [:]; for try await (id,docs) in tasks { batches[id] = docs }; return batches
            }
            try Task.checkCancellation(); documents.merge(batches,uniquingKeysWith:{ _, new in new })
            if KakaoRestaurantEvidencePolicy.enrich(registered,documentsByPlaceID:documents).supportedCount >= 3 { break }
        }
        try Task.checkCancellation(); return KakaoRestaurantEvidencePolicy.enrich(registered,documentsByPlaceID:documents).shortlisted()
    }
    private func boundedSearch(_ query: String, blog: Bool, budget: Int) async throws -> [KakaoWebDocument] {
        try await withThrowingTaskGroup(of:[KakaoWebDocument].self) { group in
            group.addTask {
                do { try Task.checkCancellation(); let result = try await search(query,blog,budget); try Task.checkCancellation(); return Array(result.prefix(5)) }
                catch is CancellationError { throw CancellationError() }
                catch { try Task.checkCancellation(); return [] }
            }
            group.addTask { try await Task.sleep(nanoseconds:UInt64(budget)*1_000_000); return [] }
            defer { group.cancelAll() }; let result = try await group.next()!; try Task.checkCancellation(); return result
        }
    }
}
