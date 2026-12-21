import Foundation

public enum ConversationPlaceSearchFailure: String, Sendable {
    case publicQueryRequired = "PUBLIC_QUERY_REQUIRED", locationRequired = "LOCATION_REQUIRED", regionRequired = "REGION_REQUIRED"
    case connectionMissing = "CONNECTION_MISSING", providerFailed = "PROVIDER_FAILED", noMatchingResults = "NO_MATCHING_RESULTS"
    public var message: String {
        switch self {
        case .publicQueryRequired: return "공개 장소와 검색 조건만 말씀해 주세요."
        case .locationRequired: return "현재 위치를 충분히 정확하게 확인하지 못했어요. 위치 서비스와 정확한 위치 권한을 확인하거나 동네나 역 이름을 말씀해 주세요."
        case .regionRequired: return "검색할 지역을 확인하지 못했어요. 동네나 역 이름을 말씀해 주세요."
        case .connectionMissing: return "검색 서비스 연결 설정을 확인하지 못했어요. 앱의 검색 설정을 확인해 주세요."
        case .providerFailed: return "검색 서비스에서 결과를 받아오지 못했어요. 잠시 후 다시 말씀해 주세요."
        case .noMatchingResults: return "검색은 했지만 요청하신 지역과 조건에 맞는 자료를 확인하지 못했어요. 동네나 역 이름, 원하는 음식 종류를 조금 더 알려 주세요."
        }
    }
}
public struct KakaoRestaurantLookupRequest: Sendable {
    public let question: String, history: [PlaceConversationTurn], origin: KakaoSearchOrigin?, regionHints: [String], conditions: [SilentConstraint]
    public let recentEvidence: RecentPlaceSearchEvidence?, sessionID: String?, nowMS: Int64
    public init(question: String, history: [PlaceConversationTurn] = [], origin: KakaoSearchOrigin? = nil, regionHints: [String] = [],
                conditions: [SilentConstraint] = [], recentEvidence: RecentPlaceSearchEvidence? = nil, sessionID: String? = nil, nowMS: Int64) {
        self.question = question; self.history = history; self.origin = origin; self.regionHints = regionHints; self.conditions = conditions
        self.recentEvidence = recentEvidence; self.sessionID = sessionID; self.nowMS = nowMS
    }
}
public struct KakaoRestaurantLookupResult: Sendable {
    public enum Outcome: Sendable {
        case found(KakaoRestaurantFoodEvidence)
        case failed(ConversationPlaceSearchFailure)
        /// A genuine non-restaurant/document/named-anchor path for the outer
        /// composer to handle; never relabel this as a successful Kakao search.
        case deferred(LocationAwarePlacePlan?, ConversationPlaceSearchPlan)
        case clarification(String)
    }
    public let outcome: Outcome, query: String?, scope: ConversationPlaceScope?, providerResponded: Bool, registrationAttempts: Int
}

/// Android's current domestic restaurant path composed with real Kakao clients.
/// General places, unresolved named anchors and overseas documents remain explicit
/// handoffs. Each caller owns its result; only current tickets may publish it.
public struct KakaoRestaurantLookup: Sendable {
    public typealias RegisteredSearch = @Sendable (String,PlaceProviderPlan) async throws -> RestaurantCandidateBatch?
    private let configured: @Sendable () async -> Bool, registeredSearch: RegisteredSearch
    private let enrich: @Sendable (RestaurantCandidateBatch) async throws -> KakaoRestaurantFoodEvidence
    public init(local: KakaoLocalEvidenceClient, web: KakaoWebEvidenceClient, configured: @escaping @Sendable () async -> Bool) {
        let enricher = KakaoRestaurantEnricher(client:web)
        self.init(configured:configured,registeredSearch:{ query,plan in
            try await local.searchRestaurants(query:query,origin:plan.origin,requiredRegion:plan.requiredRegion,candidateLimit:15)
        },enrich:{ try await enricher.enrich($0) })
    }
    public init(configured: @escaping @Sendable () async -> Bool = { true }, registeredSearch: @escaping RegisteredSearch,
                enrich: @escaping @Sendable (RestaurantCandidateBatch) async throws -> KakaoRestaurantFoodEvidence) {
        self.configured = configured; self.registeredSearch = registeredSearch; self.enrich = enrich
    }
    public func search(_ input: KakaoRestaurantLookupRequest) async throws -> KakaoRestaurantLookupResult {
        try Task.checkCancellation()
        var attempts = 0, responded = false
        let recent = input.recentEvidence.flatMap { $0.active(sessionID:input.sessionID,nowMS:input.nowMS) ? $0 : nil }
        let plan = ConversationPlaceContext.plan(input.question,history:input.history,verifiedPreviousScope:recent?.scope)
        func result(_ outcome: KakaoRestaurantLookupResult.Outcome, query: String? = nil) -> KakaoRestaurantLookupResult {
            .init(outcome:outcome,query:query,scope:plan.scope,providerResponded:responded,registrationAttempts:attempts)
        }
        guard PublicSearchQueryPolicy.allowed(input.question) else { return result(.failed(.publicQueryRequired)) }
        if plan.locationStatementOnly { return result(.deferred(nil,plan)) }
        if let clarification = ConversationPlaceContext.unresolvedClarification(input.question,history:input.history,verifiedCandidates:recent?.names ?? []) { return result(.clarification(clarification)) }
        if let anchor = plan.namedNearby?.anchor, anchor.trimmingCharacters(in:.whitespacesAndNewlines).utf16.count <= 1 { return result(.failed(.regionRequired)) }
        let recommendationQuestion = ConversationPlaceContext.contextualRecommendationQuestion(input.question,history:input.history)
        let kind = ConversationPlaceContext.searchKind(recommendationQuestion)
        // An explicit named area must never borrow the phone's coordinates.
        let requestedOrigin = plan.currentLocation ? input.origin : nil
        let hints = plan.currentLocation ? input.regionHints : []
        if plan.currentLocation && requestedOrigin == nil { return result(.failed(.locationRequired)) }
        let base = PersonalizedPlaceQuery.providerQuery(plan.query)
        guard let execution = PlaceProviderPlanning.locationAware(baseQuery:base,kind:kind,currentLocationRequested:plan.currentLocation,namedNearby:plan.namedNearby,origin:requestedOrigin,hints:hints) else { return result(.failed(.regionRequired)) }
        let allow = PersonalizedPlaceQuery.allowsPreference(input.question)
        let preferred = execution.kind == .local && allow ? PersonalizedPlaceQuery.preferredQuery(plan.namedNearby?.target ?? execution.query,constraints:input.conditions,nowMS:input.nowMS) : nil
        let query = preferred ?? execution.query
        guard PublicSearchQueryPolicy.allowed(query) else { return result(.failed(.publicQueryRequired)) }
        guard let provider = PlaceProviderPlanning.kakaoRestaurant(query:query,kind:kind,scope:plan.scope,origin:requestedOrigin,hints:hints),
              PlaceProviderPlanning.restaurantPoolApplies(question:recommendationQuestion,plan:provider,kind:execution.kind) else { return result(.deferred(execution,plan)) }
        guard PublicSearchQueryPolicy.allowed(provider.query) else { return result(.failed(.publicQueryRequired)) }
        let ready = await configured(); try Task.checkCancellation()
        guard ready else { return result(.failed(.connectionMissing)) }
        // Failed provider calls are not evidence of an empty result. The original
        // query fallback is allowed only when a saved preference specialized it.
        attempts += 1
        var registered: RestaurantCandidateBatch?
        do {
            let batch = try await registeredSearch(provider.query,provider); try Task.checkCancellation(); responded = true
            registered = batch.flatMap { PersonalizedPlaceQuery.filterExplicitFood($0,question:recommendationQuestion) }
        } catch is CancellationError { throw CancellationError() }
        catch KakaoEvidenceFailure.missingConnection { try Task.checkCancellation(); return result(.failed(.connectionMissing),query:provider.query) }
        catch { try Task.checkCancellation() }
        if registered == nil && preferred != nil {
            attempts += 1
            do {
                let batch = try await registeredSearch(execution.query,provider); try Task.checkCancellation(); responded = true
                registered = batch.flatMap { PersonalizedPlaceQuery.filterExplicitFood($0,question:recommendationQuestion) }
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        let ranking = allow ? input.conditions : input.conditions.filter { $0.type == .exclude || $0.type == .downrank }
        let excluded = ConversationPlaceContext.requestsAlternativePlaces(input.question) ? Set(recent?.names ?? []) : []
        guard let pool = try RestaurantCandidatePoolPolicy.combine(naver:nil,kakao:registered,shortlistSize:15,excludedNames:excluded,rank:{
            PersonalizedPlaceRanking.rankedIDs($0,constraints:ranking,nowMS:input.nowMS)
        }) else { return result(.failed(responded ? .noMatchingResults : .providerFailed),query:provider.query) }
        let found = try await enrich(pool); try Task.checkCancellation()
        return result(.found(found),query:provider.query)
    }
    /// The caller begins a ticket before starting any async lookup and retains
    /// its session/turn token. A late completion cannot replace a newer request.
    @discardableResult public func publish(_ result: KakaoRestaurantLookupResult, to store: PlaceSearchEvidenceStore,
                                           ticket: PlaceSearchTicket, sessionID: String, turnToken: String?, storedAtMS: Int64) async throws -> Bool {
        try Task.checkCancellation()
        guard case let .found(evidence) = result.outcome, let query = result.query else { await store.clear(ticket); return false }
        return await store.publish(.init(sessionID:sessionID,request:ticket,query:query,turnToken:turnToken,evidence:evidence,scope:result.scope,storedAtMS:storedAtMS))
    }
}
