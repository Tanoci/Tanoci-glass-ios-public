import Foundation
import TanosiCore

/// A confirmed public_search call owns its providers, coordinate lifetime and
/// result. No shared UI snapshot is used as a receipt for an in-flight request.
@MainActor final class PhoneMainPublicSearch {
    typealias Provider = MainSearchCoordinator.Provider
    private let location: PhoneSearchLocation
    private let transport: (NavigationConsentGate, NavigationConsentGate) -> any KakaoEvidenceTransport
    private let research: Provider, corpus: Provider?, specialist: Provider?
    private let personalization: HermesConversationSession?
    private let publicSearchConsent:PhonePerplexityConsent?,perplexity:PerplexitySearchClient?
    private let pageReader:MainSearchPageReader?
    private var job: Task<String, Error>?, epoch = UUID()
    private var progressInvocation:UUID?
    var onProgress:(@MainActor(MainPublicSearchRequest,MainSearchCoordinator.Progress)->Void)?
    private var sourceContext=MainSearchSourceContext(),sourceContextSession:String?
    private(set) var sources: [MainSearchSource] = []
    private(set) var places: [RegisteredPlaceEvidence] = []
    private(set) var completedSessionID: String?, completedTurnID: String?
    var navigationPlaces: ConversationNavigationPlaces? {
        completedSessionID.map { .init(sessionID:$0,places:places) }
    }

    init(location: PhoneSearchLocation, research: @escaping Provider, corpus: Provider? = nil,
         specialist: Provider? = nil, personalization: HermesConversationSession? = nil,
         publicSearchConsent:PhonePerplexityConsent?=nil,perplexity:PerplexitySearchClient?=nil,
         pageReader:MainSearchPageReader?=nil,
         transport: @escaping (NavigationConsentGate, NavigationConsentGate) -> any KakaoEvidenceTransport = {
             PhoneKakaoEvidenceTransport(searchConsent:$0,coordinateConsent:$1)
         }) {
        self.location = location; self.research = research; self.personalization = personalization
        self.publicSearchConsent=publicSearchConsent;self.perplexity=perplexity
        self.pageReader=pageReader
        if let corpus {
            self.corpus = { query in
                if let prepared = await personalization?.preparedEvidence(query) { return prepared }
                return try await corpus(query)
            }
        } else { self.corpus = nil }
        self.specialist = specialist; self.transport = transport
    }

    static func live(configuration: VoiceConfiguration = .read(), installationID: String, personalization: HermesConversationSession? = nil,publicSearchConsent:PhonePerplexityConsent?=nil,access:ConversationReadAccess?=nil) throws -> PhoneMainPublicSearch {
        let native = PhonePublicResearch(configuration:configuration)
        let corpus = try CorpusSearchClient(transport:PhoneCorpusSearchTransport())
        let github = try MainPublicGithubSearch(transport:PhoneGithubPublicTransport())
        let consent=publicSearchConsent ?? PhonePerplexityConsent()
        let perplexity=PerplexitySearchClient(consent:consent.gate,transport:PhonePerplexitySearchTransport())
        let pages=PhonePublicSourcePageTransport.live
return .init(location:PhoneSearchLocation(access:access,requestPermissionIfNeeded:true),research:{ try await native.search($0,installationID:installationID).json() },
                     corpus:{ try await corpus.search($0) },specialist:{ try await github.search($0) },personalization:personalization,
                     publicSearchConsent:consent,perplexity:perplexity,pageReader:.init(fetch:{try await pages.read($0)}))
    }

    func search(_ request: MainPublicSearchRequest, canPresentConsent: Bool = true, current: @escaping @MainActor () -> Bool) async throws -> String {
        try Task.checkCancellation()
        guard job == nil else { throw VoiceFailure.busy }
        guard current(), PublicSearchQueryPolicy.allowed(request.query) else { throw CancellationError() }
        if sourceContextSession != request.sessionID {sourceContext.clear();sourceContextSession=request.sessionID}
        let previousDomains=sourceContext.domains(request.query)
        let knownSources=sourceContext.sources(request.query),contextAge=sourceContext.ageMS(request.query)
        let rereadPrevious=sourceContext.staticFollowupAllowed(request.query) && !knownSources.isEmpty
        let previousSeed=rereadPrevious ? try OmniProtocol.json(["ok":true,"provider":"previous_public_sources","evidence":"",
            "sources":knownSources.map(\.json),"search_executed":false,"search_count":0]) : nil
        let ticket = epoch
        let invocation=UUID();progressInvocation=invocation
        // This grant belongs only to the confirmed public lookup. It neither
        // changes the manual navigation opt-in nor grants OS location access.
        let queryGrant = NavigationConsentGate(granted:true)
        let scope = ConversationPlaceContext.plan(request.query,history:request.priorTurns)
        let coordinateGrant = NavigationConsentGate(granted:scope.currentLocation || scope.namedNearby != nil)
        let admission=publicSearchConsent?.admission(foreground:canPresentConsent && current() && MainSearchGoalPlan.plan(request.query) != nil)
        let parallel:Provider?,repair:Provider?
        if let admission,let perplexity,let gate=publicSearchConsent?.gate {
            parallel={query in
                try Task.checkCancellation()
                guard admission.allowed,gate.snapshot()==admission else{return PerplexitySearchClient.failure("perplexity_consent_required",executed:false,stage:.consent)}
                guard await MainActor.run(body:current) else{throw CancellationError()}
                let domains=MainSearchPricingGoal.preferredDomains(query)+MainMarketSourceDirectory.domains(query,previous:previousDomains)
                return try await perplexity.search(query,sourceDomains:domains,admission:admission)
            }
            repair={query in
                try Task.checkCancellation()
                guard admission.allowed,gate.snapshot()==admission else{return PerplexitySearchClient.failure("perplexity_consent_required",executed:false,stage:.consent)}
                guard await MainActor.run(body:current) else{throw CancellationError()}
                return try await perplexity.search(query,sourceDomains:MainMarketSourceDirectory.domains(query,previous:previousDomains),profileOverride:"standard",expandQueries:false,admission:admission)
            }
        } else{parallel=nil;repair=nil}
        let run = PhonePublicSearchRun(request:request,location:location,
            transport:transport(queryGrant,coordinateGrant),research:research,corpus:corpus,specialist:specialist,parallel:parallel,repair:repair,pageReader:pageReader,
            progress:{[weak self] progress in Task {@MainActor in
                guard let self,self.epoch==ticket,self.progressInvocation==invocation,current() else{return}
                self.onProgress?(request,progress)
            }})
        sources = []; places = []; completedSessionID = nil; completedTurnID = nil
        let task = Task {
            let lookup:Provider={[personalization] _ in
                if let personalization {return try await personalization.withSearchContext {try await run.search()}}
                return try await run.search()
            }
            if let previousSeed,let contextAge,let pageReader {
                return try await MainSearchFollowupMerge.search(query:request.query,contextAgeMS:contextAge,current:lookup,
                    previous:{query in try await pageReader.enrich(query:query,raw:previousSeed,forceRead:true)})
            }
            return try await lookup(request.query)
        }; job = task
        defer { queryGrant.revoke(); coordinateGrant.revoke(); job = nil;if progressInvocation==invocation {progressInvocation=nil} }
        return try await withTaskCancellationHandler {
            let raw = try await task.value
            try Task.checkCancellation()
            guard ticket == epoch, current() else { throw CancellationError() }
            if let bytes=raw.data(using:.utf8),let result=try? JSONSerialization.jsonObject(with:bytes) as? [String:Any] {
                // The parallel coordinator has its own path; record the final
                // bounded receipt here as well, never the query or raw response.
                SupportRing.shared.record(.search,"completed ok=\(result["ok"] as? Bool == true) sources=\(MainSearchEvidence.sources(result).count)")
                sourceContext.remember(query:request.query,result:result)
            }
            else {sourceContext.clear()}
            if let bytes = raw.data(using:.utf8), let result = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],
               result["ok"] as? Bool == true {
                sources = MainSearchEvidence.sources(result)
                // Only IDs actually present in the final bounded receipt can
                // retain their typed provider coordinates for later selection.
                let ids = Set((result["places"] as? [[String:Any]] ?? []).compactMap { $0["id"] as? String })
                places = run.places.filter { ids.contains($0.id) }
                completedSessionID = request.sessionID; completedTurnID = request.input.itemID
            }
            return raw
        } onCancel: { task.cancel() }
    }

    func cancel() {
        epoch = UUID(); job?.cancel(); location.cancel()
        progressInvocation=nil
        sourceContext.clear();sourceContextSession=nil
        sources = []; places = []; completedSessionID = nil; completedTurnID = nil
    }
}

@MainActor private final class PhonePublicSearchRun {
    let request: MainPublicSearchRequest, location: PhoneSearchLocation
    let local: KakaoLocalEvidenceClient, web: KakaoWebEvidenceClient
    let research: MainSearchCoordinator.Provider, corpus: MainSearchCoordinator.Provider?, specialist: MainSearchCoordinator.Provider?
    let parallel:MainSearchCoordinator.Provider?,repair:MainSearchCoordinator.Provider?
    let pageReader:MainSearchPageReader?
    let progress:@Sendable(MainSearchCoordinator.Progress)->Void
    var snapshot: PhoneSearchLocation.Snapshot?, places: [RegisteredPlaceEvidence] = []
    init(request: MainPublicSearchRequest, location: PhoneSearchLocation, transport: any KakaoEvidenceTransport,
         research: @escaping MainSearchCoordinator.Provider, corpus: MainSearchCoordinator.Provider?, specialist: MainSearchCoordinator.Provider?,parallel:MainSearchCoordinator.Provider?=nil,repair:MainSearchCoordinator.Provider?=nil,pageReader:MainSearchPageReader?=nil,progress:@escaping @Sendable(MainSearchCoordinator.Progress)->Void={_ in}) {
        self.request = request; self.location = location; local = .init(transport:transport); web = .init(transport:transport)
        self.research = research; self.corpus = corpus; self.specialist = specialist
        self.parallel=parallel;self.repair=repair
        self.pageReader=pageReader
        self.progress=progress
    }
    func search() async throws -> String {
        let regional = try MainRegionalSearch(localConfigured:{ true },localSearch:{ try await self.localPlaces($0) },
            region:{ try await self.region() },research:research,invalidateLocalPlaces:{ await self.clearPlaces() },onTelemetry:{SupportRing.shared.record(.search,$0)})
        let coordinator = try MainSearchCoordinator(localSearch:{ query in
            if MainSearchPolicy.route(query) == .local { return try await regional.search(query) }
            return try await self.documents(query)
        },research:research,readPages:{[pageReader] query,raw in
            guard let pageReader else{return raw};return try await pageReader.enrich(query:query,raw:raw)
        },onTelemetry:{SupportRing.shared.record(.search,$0)},corpusSearch:corpus,specialistSearch:specialist,parallelSearch:parallel,parallelRepairSearch:repair,onProgress:progress)
        return try await coordinator.search(request.query)
    }
    func clearPlaces() { places = [] }
    func region() async throws -> CurrentLocationSnapshot {
        if let snapshot { return snapshot.location }
        let value = try await location.read(); try Task.checkCancellation(); snapshot = value; return value.location
    }
    func localPlaces(_ query: String) async throws -> String {
        let now = Int64(Date().timeIntervalSince1970*1_000)
        let restaurant = KakaoRestaurantLookup(local:local,web:web,configured:{ true })
        let result = try await restaurant.search(.init(question:query,history:request.priorTurns,origin:snapshot?.origin,
            regionHints:snapshot?.hints ?? [],sessionID:request.sessionID,nowMS:now))
        try Task.checkCancellation()
        switch result.outcome {
        case let .found(evidence):
            places = evidence.places
            return try receipt(text:evidence.text,sources:evidence.sources.map(\.mainSource),places:evidence.places)
        case let .failed(failure): return try failureReceipt(failure)
        case let .clarification(message): return try encode(["ok":false,"error":"place_clarification_required","message":message,"search_executed":false,"search_count":0])
        case let .deferred(execution,plan):
            let generic = KakaoGenericPlaceLookup(client:local,configured:{ true })
            let result = try await generic.search(originalQuestion:query,execution:execution,placePlan:plan,nowMS:now)
            try Task.checkCancellation()
            switch result.outcome {
            case let .found(evidence):
                places = evidence.places
                return try receipt(text:evidence.text,sources:evidence.sources.map(\.mainSource),places:evidence.places)
            case let .failed(failure): return try failureReceipt(failure)
            case let .document(plan): return try await documents(plan.query)
            case .locationStatement: return try encode(["ok":false,"error":"place_query_required","message":"그 지역에서 무엇을 찾아볼까요?","search_executed":false,"search_count":0])
            }
        }
    }
    func documents(_ query: String) async throws -> String {
        places = []
        guard PublicSearchQueryPolicy.allowed(query) else { return try encode(["ok":false,"error":"public_query_required","search_executed":false,"search_count":0]) }
        do {
            let batch = try await web.search(query:query); try Task.checkCancellation()
            return try receipt(text:batch.documents.map { $0.title + " — " + $0.snippet }.joined(separator:"\n"),
                sources:batch.documents.map(\.mainSource),places:[],searchCount:1)
        } catch is CancellationError { throw CancellationError() }
        catch KakaoEvidenceFailure.missingConnection { return try failureReceipt(.connectionMissing) }
        catch { try Task.checkCancellation(); return try failureReceipt(.providerFailed) }
    }
    private func receipt(text: String, sources: [MainSearchSource], places: [RegisteredPlaceEvidence], searchCount: Int? = nil) throws -> String {
        let verified = !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !sources.isEmpty
        var result: [String:Any] = ["ok":verified,"provider":"kakao","evidence":verified ? text : "",
            "sources":sources.map(\.json),"source_count":sources.count,"search_count":searchCount as Any? ?? NSNull(),
            "search_executed":searchCount.map { $0 > 0 } as Any? ?? NSNull(),"search_status":searchCount == nil ? "provider_specific" : "executed",
            "cache_hit":false,"navigation_ready":verified && places.contains(where:{ RegisteredPlaceEvidencePolicy.validCoordinates(latitude:$0.latitude,longitude:$0.longitude) }),"guidance":MainSearchEvidence.guidance,
            "places":verified ? Array(places.prefix(5)).map { ["id":$0.id,"name":$0.name,"address":$0.displayAddress] } : []]
        if !verified { result["error"] = "search_sources_unverified"; result["message"] = "검색 결과의 출처를 확인하지 못했어요. 잠시 후 다시 요청해 주세요." }
        return try encode(result)
    }
    private func failureReceipt(_ failure: ConversationPlaceSearchFailure) throws -> String {
        let message = failure == .noMatchingResults && ConversationPlaceContext.plan(request.query, history: request.priorTurns).currentLocation
            ? "현재 위치 주변에서 일치하는 장소를 찾지 못했어요. 검색 범위를 넓히거나 다른 검색어로 다시 시도해 주세요."
            : failure.message
        return try encode(["ok":false,"provider":"kakao","failure":failure.rawValue,"message":message,
                    "search_executed":NSNull(),"search_count":NSNull(),"navigation_ready":false])
    }
    private func encode(_ result: [String:Any]) throws -> String { MainToolOutputBudget.fitSearch(try OmniProtocol.json(result)) }
}
