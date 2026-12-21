import Foundation

public struct KakaoGenericPlaceLookupResult: Sendable {
    public enum Outcome: Sendable {
        case found(KakaoLocalEvidence), failed(ConversationPlaceSearchFailure)
        /// General/review/overseas queries belong to the document path. This
        /// component does not execute that path or manufacture registrations.
        case document(LocationAwarePlacePlan)
        case locationStatement(ConversationPlaceSearchPlan)
    }
    public let outcome: Outcome, query: String?, scope: ConversationPlaceScope?, providerResponded: Bool, lookupAttempts: Int
    public func recent(sessionID: String, storedAtMS: Int64) -> RecentPlaceSearchEvidence? {
        guard case let .found(evidence) = outcome else { return nil }
        return .init(sessionID:sessionID,text:evidence.text,storedAtMS:storedAtMS,scope:scope)
    }
}

/// Android's five-registration continuation after restaurant-pool routing. The
/// outer conversation router must first establish a public *place* intent and
/// supply the confirmed original turn and the deferred plans. These plans do not
/// grant location or relay consent; the real transport rechecks both at IO.
public struct KakaoGenericPlaceLookup: Sendable {
    public typealias LocalSearch = @Sendable (String,KakaoSearchOrigin?) async throws -> KakaoLocalEvidence
    public typealias NamedSearch = @Sendable (NamedNearbyQuery) async throws -> KakaoLocalEvidence
    private let configured: @Sendable () async -> Bool, local: LocalSearch, named: NamedSearch
    public init(client: KakaoLocalEvidenceClient, configured: @escaping @Sendable () async -> Bool) {
        self.init(configured:configured,local:{ try await client.search(query:$0,origin:$1) },
                  named:{ try await client.searchNamedNearby(anchor:$0.anchor,target:$0.target) })
    }
    public init(configured: @escaping @Sendable () async -> Bool = { true }, local: @escaping LocalSearch, named: @escaping NamedSearch) {
        self.configured = configured; self.local = local; self.named = named
    }
    public func search(originalQuestion: String, execution: LocationAwarePlacePlan?, placePlan: ConversationPlaceSearchPlan,
                       conditions: [SilentConstraint] = [], nowMS: Int64) async throws -> KakaoGenericPlaceLookupResult {
        try Task.checkCancellation()
        var attempts = 0, responded = false
        func result(_ outcome: KakaoGenericPlaceLookupResult.Outcome, query: String? = nil) -> KakaoGenericPlaceLookupResult {
            .init(outcome:outcome,query:query,scope:placePlan.scope,providerResponded:responded,lookupAttempts:attempts)
        }
        guard PublicSearchQueryPolicy.allowed(originalQuestion) else { return result(.failed(.publicQueryRequired)) }
        if placePlan.locationStatementOnly { return result(.locationStatement(placePlan)) }
        guard let execution else { return result(.failed(placePlan.currentLocation ? .locationRequired : .regionRequired)) }
        guard PublicSearchQueryPolicy.allowed(execution.query) else { return result(.failed(.publicQueryRequired)) }
        guard execution.kind == .local else { return result(.document(execution)) }
        // An explicit anchor or named region must not borrow a caller's GPS.
        let origin = placePlan.currentLocation ? execution.origin : nil
        if placePlan.currentLocation && origin == nil { return result(.failed(.locationRequired)) }
        let anchor = placePlan.namedNearby
        if let anchor {
            guard anchor.anchor.trimmingCharacters(in:.whitespacesAndNewlines).utf16.count > 1 else { return result(.failed(.regionRequired)) }
            guard PublicSearchQueryPolicy.allowed(anchor.anchor), PublicSearchQueryPolicy.allowed(anchor.target) else { return result(.failed(.publicQueryRequired)) }
        }
        let allow = PersonalizedPlaceQuery.allowsPreference(originalQuestion)
        let preferred = allow ? PersonalizedPlaceQuery.preferredQuery(anchor?.target ?? execution.query,constraints:conditions,nowMS:nowMS) : nil
        let requested = preferred ?? execution.query
        let category = placePlan.currentLocation ? ConversationNavigationRequest.genericCategoryQuery(requested) : nil
        let query = category.flatMap { $0 == "음식점" ? nil : $0 } ?? requested
        guard PublicSearchQueryPolicy.allowed(query) else { return result(.failed(.publicQueryRequired)) }
        let ready = await configured(); try Task.checkCancellation()
        guard ready else { return result(.failed(.connectionMissing)) }
        var failure: ConversationPlaceSearchFailure = .providerFailed
        func lookup(_ query: String, target: String?) async throws -> KakaoLocalEvidence? {
            attempts += 1
            do {
                let evidence: KakaoLocalEvidence
                if let anchor, let target { evidence = try await named(.init(anchor:anchor.anchor,target:target)) }
                else { evidence = try await local(query,origin) }
                try Task.checkCancellation(); responded = true
                let matched: KakaoLocalEvidence
                if placePlan.currentLocation, let category = ConversationNavigationRequest.genericCategoryQuery(requested), category != "음식점" {
                    let indexes = evidence.places.indices.filter { evidence.places[$0].category.contains(category) }
                    let sources = indexes.map { evidence.sources[$0] }
                    matched = .init(text: sources.map(\.snippet).joined(separator: "\n"), sources: sources,
                                    places: indexes.map { evidence.places[$0] })
                } else { matched = evidence }
                guard !matched.places.isEmpty else { failure = .noMatchingResults; return nil }
                return matched
            } catch is CancellationError { throw CancellationError() }
            catch KakaoEvidenceFailure.missingConnection { try Task.checkCancellation(); failure = .connectionMissing; return nil }
            catch { try Task.checkCancellation(); failure = .providerFailed; return nil }
        }
        var evidence = try await lookup(query,target:anchor.map { preferred ?? $0.target })
        // A missing connection cannot be repaired by issuing the same request
        // with different wording. A normal empty/network result may retry once.
        if evidence == nil && failure != .connectionMissing {
            if preferred != nil {
                evidence = try await lookup(execution.query,target:anchor?.target)
            } else if query != originalQuestion && placePlan.scope == nil && !ConversationPlaceContext.isFactQuestion(originalQuestion) {
                evidence = try await lookup(originalQuestion,target:nil)
            }
        }
        guard let evidence else { return result(.failed(failure),query:query) }
        let ranking = allow ? conditions : conditions.filter { $0.type == .exclude || $0.type == .downrank }
        return result(.found(evidence.ranked(constraints:ranking,nowMS:nowMS)),query:query)
    }
    /// Begin the store ticket before any provider call. Results stay caller-owned
    /// while only the current session/turn request may update shared evidence.
    @discardableResult public func publish(_ result: KakaoGenericPlaceLookupResult, to store: PlaceSearchEvidenceStore,
                                           ticket: PlaceSearchTicket, sessionID: String, turnToken: String?) async throws -> Bool {
        try Task.checkCancellation()
        guard case let .found(evidence) = result.outcome, let query = result.query else { await store.clear(ticket); return false }
        return await store.publish(.init(sessionID:sessionID,request:ticket,query:query,turnToken:turnToken,evidence:evidence))
    }
}

extension KakaoLocalEvidence {
    /// Apply the legacy restaurant-only ranking as a bundle permutation, so
    /// spoken text, source ownership, coordinates and ordinal selection agree.
    /// Non-restaurant rows retain their original positions.
    public func ranked(constraints: [SilentConstraint], nowMS: Int64) -> KakaoLocalEvidence {
        guard places.count == sources.count, (2...5).contains(places.count),
              text == sources.map(\.snippet).joined(separator:"\n") else { return self }
        let indexes = places.indices.filter { places[$0].category == "음식점" || places[$0].category.hasPrefix("음식점 > ") }
        guard indexes.count > 1 else { return self }
        let order = PersonalizedPlaceRanking.order(observed:indexes.map { places[$0].name + " " + places[$0].category },constraints:constraints,nowMS:nowMS)
        var permutation = Array(places.indices)
        for (position,index) in indexes.enumerated() { permutation[index] = indexes[order[position]] }
        let rankedSources = permutation.map { sources[$0] }
        return .init(text:rankedSources.map(\.snippet).joined(separator:"\n"),sources:rankedSources,places:permutation.map { places[$0] })
    }
}
