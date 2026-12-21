import Foundation

/// App/local first, bounded gap repair, isolated state per invocation. Providers
/// must cooperate with cancellation and impose their own physical IO deadlines.
public struct MainSearchCoordinator: Sendable {
    public enum Stage:String,Sendable {case searching,readingSources,repairingCoverage,completed}
    public struct Progress:Sendable {public let stage:Stage,goal:String,missingFieldCount:Int,hasEvidence:Bool,requestID:UUID}
    public typealias Provider = @Sendable (String) async throws -> String
    public typealias PageReader = @Sendable (String, String) async throws -> String
    public typealias WorkflowProvider = @Sendable (MainSearchWorkflow.Plan) async throws -> MainSearchWorkflow.Plan?
    let localSearch: Provider, research: Provider, readPages: PageReader
    let corpusSearch: Provider?, specialistSearch: Provider?, marketSearch: Provider?, workflowPlan: WorkflowProvider?
    let budgetMS: Int, now: @Sendable () -> Date, onTelemetry: @Sendable (String) -> Void
    let parallelSearch:Provider?,parallelRepairSearch:Provider?,mergeGraceMS:Int,nativeRepairBudgetMS:Int
    let onProgress:@Sendable(Progress)->Void
    public init(localSearch: @escaping Provider, research: @escaping Provider, budgetMS: Int = 23_000,
                readPages: @escaping PageReader = { _, raw in raw }, onTelemetry: @escaping @Sendable (String) -> Void = { _ in },
                corpusSearch: Provider? = nil, specialistSearch: Provider? = nil, marketSearch: Provider? = nil,
                workflowPlan: WorkflowProvider? = nil, now: @escaping @Sendable () -> Date = { Date() },
                parallelSearch:Provider?=nil,parallelRepairSearch:Provider?=nil,mergeGraceMS:Int=1_500,nativeRepairBudgetMS:Int=8_000,
                onProgress:@escaping @Sendable(Progress)->Void={_ in}) throws {
        guard budgetMS > 0, budgetMS <= 23_000,mergeGraceMS>0,mergeGraceMS<=23_000,(1...8_000).contains(nativeRepairBudgetMS) else { throw PublicSearchFailure.invalidResponse }
        self.localSearch = localSearch; self.research = research; self.budgetMS = budgetMS; self.readPages = readPages; self.onTelemetry = onTelemetry
        self.corpusSearch = corpusSearch; self.specialistSearch = specialistSearch; self.marketSearch = marketSearch; self.workflowPlan = workflowPlan; self.now = now
        self.parallelSearch=parallelSearch;self.parallelRepairSearch=parallelRepairSearch;self.mergeGraceMS=mergeGraceMS;self.nativeRepairBudgetMS=nativeRepairBudgetMS;self.onProgress=onProgress
    }
    public func search(_ query: String) async throws -> String {
        try Task.checkCancellation()
        guard PublicSearchQueryPolicy.allowed(query) else { return searchFailure("public_query_required") }
        guard !MainSearchPolicy.definitelyDirect(query) else { return searchFailure("search_not_required") }
        guard MainSearchGoalPlan.plan(query,now:now()) != nil else{return searchFailure("public_query_required")}
        if parallelSearch != nil {
            if PublicSearchLeaguePolicy.footballRanking(query),PublicSearchLeaguePolicy.footballLeague(query)==nil {
                return SearchJSON.encode(["ok":false,"error":"football_league_required","message":"어느 축구 리그 순위를 찾을까요? 프리미어리그나 K리그1처럼 리그 이름을 말씀해 주세요.","search_executed":false,"search_count":0])!
            }
            return try await MainParallelSearchRun(configuration:self,query:query).run()
        }
        return try await SearchRun(configuration: self, query: query).run()
    }
}

private enum SearchDeadline: Error { case expired }
private func searchFailure(_ code: String) -> String { SearchJSON.encode(["ok": false, "error": code])! }
func searchBounded<T: Sendable>(_ milliseconds: Int, _ operation: @escaping @Sendable () async throws -> T) async throws -> T? {
    try Task.checkCancellation()
    do {
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask { try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000); throw SearchDeadline.expired }
            defer { group.cancelAll() }
            let result = try await group.next(); try Task.checkCancellation(); return result
        }
    } catch SearchDeadline.expired { try Task.checkCancellation(); return nil }
}
func searchSafe(_ operation: () async throws -> String) async throws -> String {
    do { let raw = try await operation(); try Task.checkCancellation(); return raw }
    catch is CancellationError { throw CancellationError() }
    catch { try Task.checkCancellation(); return searchFailure("search_failed") }
}

private actor SearchRun {
    private enum Event: Sendable { case primary(Bool), supplemental }
    private let configuration: MainSearchCoordinator, query: String, repository: Bool
    private let started = DispatchTime.now().uptimeNanoseconds
    private var primary: [String: Any] = ["ok": false, "error": "search_unavailable"]
    private var secondary: [String: Any]?, corpus: [String: Any]?, specialist: [String: Any]?
    private var specialistIsPrimary = false, nativeRequested = false, workflow: MainSearchWorkflow.Plan?
    init(configuration: MainSearchCoordinator, query: String) {
        self.configuration = configuration; self.query = query; repository = SearchPattern.has(query, SearchPattern.github)
        workflow = MainSearchWorkflow.plan(query)
    }
    func run() async throws -> String {
        if let provider = configuration.marketSearch, MainMarketSearchPolicy.requiresLookup(query) {
            let query = query
            let raw = try await searchBounded(min(configuration.budgetMS, 6_500)) { try await searchSafe { try await provider(query) } } ?? searchFailure("tool_timeout")
            var result = SearchJSON.parse(raw) ?? ["ok": false, "error": "search_invalid_response"]
            result["elapsed_ms"] = elapsed; telemetry("market_news", result); return output(result)
        }
        if PublicSearchLeaguePolicy.footballRanking(query), PublicSearchLeaguePolicy.footballLeague(query) == nil {
            return output(["ok": false, "error": "football_league_required", "message": "어느 축구 리그 순위를 찾을까요? 프리미어리그나 K리그1처럼 리그 이름을 말씀해 주세요.", "search_executed": false, "search_count": 0])
        }
        if MainSearchPolicy.route(query) == .local {
            let query = query, provider = configuration.localSearch
            // The regional service owns its 37-second location + local budget.
            // The general web-search budget must not truncate a cold local lookup.
            let raw = try await searchSafe { try await provider(query) }
            var result = SearchJSON.parse(raw) ?? ["ok": false, "error": "search_invalid_response"]
            decorate(&result); return output(result)
        }
        _ = try await searchBounded(configuration.budgetMS) { try await self.execute(); return true }
        try Task.checkCancellation(); return finalize()
    }
    private func execute() async throws {
        try await withThrowingTaskGroup(of: Event.self) { group in
            if configuration.workflowPlan != nil, workflow != nil { group.addTask { try await self.loadWorkflow(); return .supplemental } }
            if configuration.corpusSearch != nil, !repository { group.addTask { try await self.loadCorpus(); return .supplemental } }
            group.addTask { .primary(try await self.pipeline()) }
            defer { group.cancelAll() }
            while let event = try await group.next() {
                if case .primary(true) = event { group.cancelAll(); break }
            }
        }
    }
    private func loadWorkflow() async throws {
        guard let selected = workflow, let provider = configuration.workflowPlan else { return }
        let found = try await searchBounded(min(500, max(1, configuration.budgetMS / 20))) {
            do { return try await provider(selected) }
            catch is CancellationError { throw CancellationError() }
            catch { return nil }
        }
        try Task.checkCancellation()
        if let supplied = found ?? nil, supplied.id == selected.id, supplied.topic == selected.topic { workflow = supplied }
    }
    private func loadCorpus() async throws {
        guard let provider = configuration.corpusSearch else { return }; let query = query
        let raw = try await searchBounded(3_000) { try await searchSafe { try await provider(query) } }
        try Task.checkCancellation()
        if let raw { let found = parse(raw, provider: "tanoci_corpus"); if good(found) { corpus = found } }
    }
    private func pipeline() async throws -> Bool {
        let query = query
        if repository, let provider = configuration.specialistSearch {
            let raw = try await searchBounded(min(4_000, max(1, configuration.budgetMS / 6))) { try await searchSafe { try await provider(query) } }
            try Task.checkCancellation()
            if let raw { specialist = parse(raw, provider: "github_public") }
            if let specialist {
                telemetry("specialist", specialist)
                if good(specialist), !(specialist["evidence"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, missing(specialist).isEmpty {
                    primary = specialist; specialistIsPrimary = true; return true
                }
            }
        }
        let provider = configuration.localSearch
        let raw = try await searchBounded(min(5_000, max(1, configuration.budgetMS / 4))) { try await searchSafe { try await provider(query) } }
        try Task.checkCancellation()
        primary = raw.map { parse($0, provider: "app_search") } ?? ["ok": false, "error": "primary_search_timeout", "provider": "app_search"]
        telemetry("primary", primary)
        if missing(primary).isEmpty { return true }
        nativeRequested = true
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.enrichPrimary() }
            group.addTask { try await self.loadResearch() }
            try await group.waitForAll()
        }
        return false
    }
    private func enrichPrimary() async throws {
        let query = query, raw = SearchJSON.encode(primary) ?? "", reader = configuration.readPages
        let enriched = try await searchBounded(min(2_500, max(1, configuration.budgetMS / 5))) { try await searchSafe { try await reader(query, raw) } }
        try Task.checkCancellation()
        if let enriched { let found = parse(enriched, provider: "app_search"); if SearchJSON.boolean(found["ok"]) == true { primary = found } }
    }
    private func loadResearch() async throws {
        let raw = try await searchSafe { try await configuration.research(query) }
        try Task.checkCancellation(); let found = parse(raw, provider: "qwen_native_search"); secondary = found
        if MainSearchPolicy.airportFacility(query), SearchJSON.boolean(found["ok"]) == true {
            let enriched = try await searchSafe { try await configuration.readPages(query, SearchJSON.encode(found) ?? "") }
            try Task.checkCancellation(); let parsed = parse(enriched, provider: "qwen_native_search")
            if SearchJSON.boolean(parsed["ok"]) == true { secondary = parsed }
        }
    }
    private func parse(_ raw: String, provider: String) -> [String: Any] {
        let declared = SearchJSON.parse(raw)?["provider"] as? String ?? ""
        let effective = provider == "app_search" && ["kakao", "google_places"].contains(declared) ? declared : provider
        return (try? MainSearchEvidence.normalize(raw, provider: effective, now: configuration.now())) ?? ["ok": false, "error": "search_invalid_response", "provider": effective]
    }
    private func missing(_ item: [String: Any]) -> [String] {
        MainSearchEvidence.missingForRepair(query:query,result:item,now:configuration.now())
    }
    private func good(_ item: [String: Any]) -> Bool { SearchJSON.boolean(item["ok"]) == true && !MainSearchEvidence.sources(item).isEmpty }
    private var elapsed: Int64 { Int64((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000) }
    private func telemetry(_ stage: String, _ result: [String: Any]) {
        configuration.onTelemetry("stage=\(stage) ok=\(SearchJSON.boolean(result["ok"]) == true) sources=\(MainSearchEvidence.sources(result).count) gaps=\(missing(result).count) elapsedMs=\(elapsed)")
    }
    private func decorate(_ result: inout [String: Any]) {
        if let workflow { result["search_workflow"] = workflow.json }
        result["guidance"] = (result["guidance"] as? String ?? "") + " " + MainSearchWorkflow.answerGuidance
    }
    private func output(_ result: [String: Any]) -> String { MainToolOutputBudget.fitSearch(SearchJSON.encode(MainSearchMarketCapability.annotate(query:query,result:result)) ?? "") }
    private func finalize() -> String {
        let now = configuration.now()
        var result: [String: Any]
        if let secondary { result = SearchJSON.parse(MainSearchEvidence.merge(query: query, primary: primary, secondary: secondary, supplemental: corpus ?? specialist, now: now)) ?? [:] }
        else if let specialist, !specialistIsPrimary { result = SearchJSON.parse(MainSearchEvidence.merge(query: query, primary: primary, secondary: specialist, supplemental: corpus, now: now)) ?? [:] }
        else if let corpus { result = SearchJSON.parse(MainSearchEvidence.merge(query: query, primary: primary, secondary: corpus, now: now)) ?? [:] }
        else { result = MainSearchEvidence.annotate(query: query, result: primary, now: now) }
        // Do not double count the specialist fast path or fabricate execution
        // receipts for providers that timed out before returning a receipt.
        let retrieved = [primary] + [secondary, corpus, specialistIsPrimary ? nil : specialist].compactMap { $0 }
        result["retrieval_receipts"] = retrieved.map { item -> [String: Any] in
            let status = SearchJSON.integer(item["provider_status"]).flatMap { (100...599).contains($0) ? $0 : nil }
            let searchStatus = item["search_status"] as? String ?? "unknown"
            return ["provider": item["provider"] as? String ?? "", "ok": SearchJSON.boolean(item["ok"]) == true,
                    "source_count": MainSearchEvidence.sources(item).count, "search_executed": SearchJSON.boolean(item["search_executed"]) as Any? ?? NSNull(),
                    "search_count": SearchJSON.integer(item["search_count"]).flatMap { $0 >= 0 ? $0 : nil } as Any? ?? NSNull(),
                    "provider_status": status as Any? ?? NSNull(), "search_status": ["executed", "cache", "not_executed", "provider_specific"].contains(searchStatus) ? searchStatus : "unknown",
                    "cache_hit": SearchJSON.boolean(item["cache_hit"]) == true]
        }
        let executions = retrieved.map { SearchJSON.boolean($0["search_executed"]) }
        if executions.contains(true) { result["search_executed"] = true }
        else if executions.allSatisfy({ $0 == false }) { result["search_executed"] = false }
        else { result["search_executed"] = NSNull() }
        var count: Int64 = 0, known = true
        for item in retrieved {
            if let value = SearchJSON.integer(item["search_count"]), value >= 0 { let sum = count.addingReportingOverflow(value); if sum.overflow { known = false } else { count = sum.partialValue } }
            else { known = false }
        }
        result["search_count"] = known ? count as Any : NSNull()
        result["native_search_requested"] = nativeRequested; result["corpus_used"] = corpus != nil
        result["specialist_search_requested"] = repository && configuration.specialistSearch != nil
        result["specialist_evidence_received"] = specialist.map(good) ?? false
        result["search_budget_ms"] = configuration.budgetMS; result["elapsed_ms"] = elapsed
        decorate(&result); telemetry("complete", result); return output(result)
    }
}
