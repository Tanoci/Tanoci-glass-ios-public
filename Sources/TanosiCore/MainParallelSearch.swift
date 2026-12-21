import Foundation

/// Each invocation owns its tasks and receipts; no background/late answer is emitted.
actor MainParallelSearchRun {
    private enum Kind:String,Sendable {case primary,parallel,initialParallel,corpus,specialist,native}
    private enum Event:Sendable {case provider(Kind),workflow,grace}
    private let configuration:MainSearchCoordinator,query:String
    private let local:Bool,market:Bool,repository:Bool,started=DispatchTime.now().uptimeNanoseconds,requestID=UUID()
    private var receipts:[Kind:[String:Any]]=[:],jobs:[Kind:Task<String?,Error>]=[:]
    private var workflow:MainSearchWorkflow.Plan?,mergeLimited=false,placeRepair=false,paidRepair=false,nativeRequested=false
    init(configuration:MainSearchCoordinator,query:String) {
        self.configuration=configuration;self.query=query;local=MainSearchPolicy.route(query) == .local
        market=configuration.marketSearch != nil && MainMarketSearchPolicy.requiresLookup(query)
        repository=SearchPattern.has(query,SearchPattern.github);workflow=MainSearchWorkflow.plan(query)
    }
    private var elapsed:Int {Int((DispatchTime.now().uptimeNanoseconds-started)/1_000_000)}
    private var remaining:Int {max(0,configuration.budgetMS-elapsed)}
    private func failed(_ code:String,_ provider:String)->[String:Any] {["ok":false,"error":code,"provider":provider]}
    private func providerName(_ kind:Kind)->String {switch kind {case .primary:market ? "market_search" : "app_search";case .parallel,.initialParallel:"perplexity";case .corpus:"tanoci_corpus";case .specialist:"github_public";case .native:"qwen_native_search"}}
    private func usable(_ value:[String:Any]?)->Bool {guard let value else{return false};return SearchJSON.boolean(value["ok"])==true && SearchJSON.boolean(value["evidence_omitted"]) != true && SearchJSON.boolean(value["source_metadata_only"]) != true && !(value["evidence"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !MainSearchEvidence.sources(value).isEmpty}
    private func gaps(_ value:[String:Any],query:String?=nil)->[String] {MainSearchEvidence.missingForRepair(query:query ?? self.query,result:value,now:configuration.now())}
    private func progress(_ stage:MainSearchCoordinator.Stage,_ value:[String:Any]?=nil,missing:Int=0) {
        configuration.onProgress(.init(stage:stage,goal:MainSearchGoalPlan.plan(query,now:configuration.now())?.goal ?? "public_fact_lookup",missingFieldCount:missing,hasEvidence:usable(value),requestID:requestID))
    }
    func run() async throws -> String {
        progress(.searching)
        _ = try await searchBounded(configuration.budgetMS) {try await self.execute();return true}
        try Task.checkCancellation()
        var result=clarification(receipts[.primary] ?? [:]) ? receipts[.primary]! : merge()
        attachReceipts(&result)
        result["parallel_search_requested"]=true;result["parallel_merge_limited"]=mergeLimited
        result["parallel_completion_status"]=mergeLimited ? "merge_deadline" : usable(receipts[.parallel]) ? "evidence_received" : "no_usable_evidence"
        result["parallel_evidence_received"]=usable(receipts[.parallel]);result["public_place_scope_repair"]=placeRepair;result["parallel_repair_requested"]=paidRepair
        result["native_search_requested"]=nativeRequested;result["corpus_used"]=usable(receipts[.corpus]);result["specialist_search_requested"]=repository && configuration.specialistSearch != nil;result["specialist_evidence_received"]=usable(receipts[.specialist])
        result["parallel_failure"]=(receipts[.parallel]?["error"] as? String ?? receipts[.parallel]?["failure"] as? String) as Any? ?? NSNull()
        result["parallel_repair_blocked_reason"]=paidRepair ? NSNull() : gaps(result).isEmpty ? "no_recoverable_coverage_gap" : configuration.parallelRepairSearch==nil ? "repair_provider_unavailable" : !repairable(receipts[.parallel]) ? "provider_receipt_not_retryable" : "shared_budget_or_query_limit"
        result["search_budget_ms"]=configuration.budgetMS;result["elapsed_ms"]=elapsed
        if let workflow {result["search_workflow"]=workflow.json}
        if let plan=MainSearchGoalPlan.plan(query,now:configuration.now()) {result["answer_plan"]=plan.json}
        var guidance=(result["guidance"] as? String ?? "")+" "+MainSearchWorkflow.answerGuidance
        if mergeLimited {guidance += " 주 검색에서 확보한 자료로 먼저 답하세요. 병렬 검색은 추가 대기 한도로 중단되어 그 결과는 확인되지 않았습니다. 두 검색 결과를 모두 합쳤다고 말하지 마세요."}
        if placeRepair {guidance += " 공개 장소명 보충 자료는 카카오가 확인한 후보별로 같은 이름·지점의 출처인지 확인해 사용하세요. 후보별 자료를 서로 섞거나 웹 자료로 장소 ID·거리·길 안내 권한을 만들지 마세요."}
        result["guidance"]=guidance
        result=MainSearchPricingGoal.annotate(query:query,result:MainNewsDigestPolicy.annotate(query:query,result:result,now:configuration.now()))
        result=MainSearchMarketCapability.annotate(query:query,result:result)
        progress(.completed,result,missing:gaps(result).count)
        return MainToolOutputBudget.fitSearch(SearchJSON.encode(result) ?? "")
    }
    private func execute() async throws {
        try await initial()
        try Task.checkCancellation()
        let primary=receipts[.primary] ?? failed("search_unavailable",providerName(.primary))
        if clarification(primary) {return}
        if let scoped=placeScope(primary,receipts[.parallel]),remaining>0,let provider=configuration.parallelSearch {
            receipts[.initialParallel]=receipts[.parallel];placeRepair=true
            try await fetch(.parallel,query:scoped,window:min(14_000,remaining),provider:provider)
            if let value=receipts[.parallel],usable(value),!gaps(value,query:scoped).isEmpty {try await enrich(.parallel,query:scoped)}
        }
        let regionalSufficient=local && SearchJSON.boolean(primary["ok"])==true && !(primary["places"] as? [Any] ?? []).isEmpty && (!usable(receipts[.parallel]) || placeRepair)
        var reviewed=merge(includeCorpus:false),missing=gaps(reviewed)
        guard !regionalSufficient,!missing.isEmpty else{return}
        if [.primary,.parallel,.specialist].contains(where:{usable(receipts[$0])}) {progress(.readingSources,reviewed,missing:missing.count)}
        try await withThrowingTaskGroup(of:Void.self) {group in
            for kind:Kind in [.primary,.parallel,.specialist] where usable(receipts[kind]) {group.addTask {try await self.enrich(kind,query:self.query)}}
            try await group.waitForAll()
        }
        reviewed=merge(includeCorpus:false);missing=gaps(reviewed)
        if !local,let provider=configuration.parallelRepairSearch,repairable(receipts[.parallel]),!missing.isEmpty,
           let repair=MainSearchGoalPlan.repairQuery(query,missingChecks:missing,now:configuration.now()),remaining>0 {
            progress(.repairingCoverage,reviewed,missing:missing.count)
            receipts[.initialParallel]=receipts[.parallel];paidRepair=true
            try await fetch(.parallel,query:repair,window:min(6_000,remaining),provider:provider)
            reviewed=merge(includeCorpus:false);missing=gaps(reviewed)
        }
        if !missing.isEmpty,let q=nativeQuery(primary),remaining>0 {
            let repair=MainSearchGoalPlan.repairQuery(q,missingChecks:missing,now:configuration.now()) ?? q
            nativeRequested=true;progress(.repairingCoverage,reviewed,missing:missing.count)
            let window=min(configuration.nativeRepairBudgetMS,remaining)
            receipts[.native]=failed("native_search_incomplete","qwen_native_search")
            let completed=try await searchBounded(window) {try await self.nativeStage(repair);return true}
            if completed==nil,!usable(receipts[.native]) {receipts[.native]=failed("native_search_timeout","qwen_native_search")}
        }
    }
    private func initial() async throws {
        guard let parallel=configuration.parallelSearch else{return}
        try await withThrowingTaskGroup(of:Event.self) {group in
            var pending=2,parallelDone=false,primaryDone=false
            let primary=market ? configuration.marketSearch! : configuration.localSearch
            let window=local ? min(15_000,max(1,configuration.budgetMS*2/3)) : market ? min(6_500,max(1,configuration.budgetMS/2)) : min(5_000,max(1,configuration.budgetMS/4))
            group.addTask {try await self.fetch(.primary,query:self.query,window:window,provider:primary);return .provider(.primary)}
            let parallelWindow=min(14_000,max(1,configuration.budgetMS*2/3))
            group.addTask {try await self.fetch(.parallel,query:self.query,window:parallelWindow,provider:parallel);return .provider(.parallel)}
            if let corpus=configuration.corpusSearch,!local,!market,!repository {pending+=1;let w=min(3_000,max(1,configuration.budgetMS/3));group.addTask {try await self.fetch(.corpus,query:self.query,window:w,provider:corpus);return .provider(.corpus)}}
            if let specialist=configuration.specialistSearch,repository {pending+=1;let w=min(4_000,max(1,configuration.budgetMS/4));group.addTask {try await self.fetch(.specialist,query:self.query,window:w,provider:specialist);return .provider(.specialist)}}
            if workflow != nil,configuration.workflowPlan != nil {pending+=1;group.addTask {try await self.loadWorkflow();return .workflow}}
            defer {group.cancelAll()}
            while let event=try await group.next() {
                switch event {
                case let .provider(kind):
                    pending-=1
                    if kind == .parallel {parallelDone=true}
                    if kind == .primary {primaryDone=true}
                    if kind == .primary,!parallelDone,sufficientPrimary() {
                        let grace=min(configuration.mergeGraceMS,max(1,remaining))
                        group.addTask {try await Task.sleep(nanoseconds:UInt64(grace)*1_000_000);return .grace}
                    }
                case .workflow:pending-=1
                case .grace:
                    if primaryDone,!parallelDone {mergeLimited=true;jobs[.parallel]?.cancel()}
                }
                if pending==0 {break}
            }
        }
    }
    private func fetch(_ kind:Kind,query:String,window:Int,provider:@escaping MainSearchCoordinator.Provider) async throws {
        let name=providerName(kind);receipts[kind]=failed(kind.rawValue+"_search_incomplete",name)
        if kind == .parallel,mergeLimited {receipts[kind]=failed("parallel_merge_deadline",name);return}
        let task=Task {try await searchBounded(max(1,min(window,self.remaining))) {try await searchSafe {try await provider(query)}}}
        jobs[kind]=task;defer{jobs.removeValue(forKey:kind)}
        do {
            let raw=try await withTaskCancellationHandler {try await task.value} onCancel:{task.cancel()}
            try Task.checkCancellation()
            receipts[kind]=raw.map {parse($0,fallback:name)} ?? failed(kind.rawValue+"_search_timeout",name)
        } catch is CancellationError {
            try Task.checkCancellation()
            receipts[kind]=failed(kind == .parallel && mergeLimited ? "parallel_merge_deadline" : "provider_cancelled",name)
        }
    }
    private func parse(_ raw:String,fallback:String)->[String:Any] {
        let original=SearchJSON.parse(raw),declared=original?["provider"] as? String ?? ""
        let effective=SearchPattern.full(declared,#"[a-zA-Z0-9_-]{1,64}"#) ? declared : fallback
        return (try? MainSearchEvidence.normalize(raw,provider:effective,now:configuration.now())) ?? failed("search_invalid_response",effective)
    }
    private func loadWorkflow() async throws {
        guard let selected=workflow,let provider=configuration.workflowPlan else{return}
        let found=try await searchBounded(min(500,max(1,configuration.budgetMS/20))) {
            do{return try await provider(selected)}catch is CancellationError {throw CancellationError()}catch{return nil}
        }
        try Task.checkCancellation();if let supplied=found ?? nil,supplied.id==selected.id,supplied.topic==selected.topic {workflow=supplied}
    }
    private func enrich(_ kind:Kind,query:String) async throws {
        guard let value=receipts[kind],usable(value),remaining>0 else{return}
        let raw=SearchJSON.encode(value) ?? "",reader=configuration.readPages
        let enriched=try await searchBounded(min(2_500,max(1,configuration.budgetMS/5),remaining)) {try await searchSafe {try await reader(query,raw)}}
        try Task.checkCancellation()
        if let enriched {let parsed=parse(enriched,fallback:value["provider"] as? String ?? providerName(kind));if usable(parsed) {receipts[kind]=parsed}}
    }
    private func nativeStage(_ q:String) async throws {
        let raw=try await searchSafe {try await configuration.research(q)};try Task.checkCancellation()
        receipts[.native]=parse(raw,fallback:"qwen_native_search")
        if usable(receipts[.native]) {try await enrich(.native,query:q)}
    }
    private func sufficientPrimary()->Bool {
        guard let p=receipts[.primary],usable(p),!MainMarketSearchPolicy.requiresLookup(query),!SearchPattern.has(query,#"비교|차이|장단점|\bvs\.?\b|versus|[과와]\s|\s및\s|[·,]"#),gaps(p).isEmpty else{return false}
        let evidence=p["evidence"] as? String ?? ""
        return PublicSearchCoverageReview.anchors(query).allSatisfy {evidence.range(of:$0,options:.caseInsensitive) != nil} && (!PublicSearchCoverageReview.requiresFreshObservation(query) || SearchJSON.boolean(p["search_executed"])==true && SearchJSON.boolean(p["cache_hit"])==false)
    }
    private func repairable(_ result:[String:Any]?)->Bool {
        guard let result else{return false}
        return ["perplexity_fast","perplexity_web"].contains(result["provider"] as? String ?? "") && SearchJSON.boolean(result["search_executed"])==true && (SearchJSON.boolean(result["ok"])==true || ["no_results","no_safe_sources"].contains(result["error"] as? String ?? ""))
    }
    private func clarification(_ r:[String:Any])->Bool {r["status"] as? String=="clarification_required" || ["search_region_unavailable","nearby_scope_too_broad","search_subject_required","football_league_required","location_required","location_access_unavailable","place_clarification_required"].contains(r["error"] as? String ?? "") || ["LOCATION_REQUIRED","locationRequired"].contains(r["failure"] as? String ?? "")}
    private func placeScope(_ p:[String:Any],_ initial:[String:Any]?)->String? {
        guard local,MainRegionalSearch.needsRegion(query),SearchJSON.boolean(p["ok"])==true,p["provider"] as? String=="kakao",let initial,initial["error"] as? String=="public_region_required",SearchJSON.boolean(initial["search_executed"])==false,SearchJSON.integer(initial["search_count"] ?? initial["search_call_count"])==0,let places=p["places"] as? [[String:Any]] else{return nil}
        let names=Array(MainSearchGoalPlan.unique(places.prefix(5).compactMap {row->String? in
            guard let raw=row["name"] as? String else{return nil};let name=SearchPattern.replace(raw.trimmingCharacters(in:.whitespacesAndNewlines),#"\s+"#," ")
            return (2...64).contains(name.utf16.count) && PerplexityQueryPolicy.publicQuery(name) != nil && !SearchPattern.has(name,#"\b(?:address|history|profile)\b|(?:^|\s)[xy]\s*="#) ? name : nil
        }).prefix(3));guard !names.isEmpty else{return nil}
        let facet=SearchJSON.prefix(SearchPattern.replace(SearchPattern.replace(query,#"현\s*위치|현재\s*위치|이\s*근처|내\s*주변|근처|주변|인근|여기|이곳|가까운|가까이|이\s*근방|이\s*동네|이\s*지역"#," "),#"\s+"#," ").trimmingCharacters(in:.whitespacesAndNewlines),80)
        let q=(names.joined(separator:" · ")+" "+facet).trimmingCharacters(in:.whitespacesAndNewlines)
        return PerplexityQueryPolicy.publicQuery(q) != nil && !PerplexityQueryPolicy.unscopedNearby(q) ? q : nil
    }
    private func nativeQuery(_ p:[String:Any])->String? {
        guard local,MainRegionalSearch.needsRegion(query) else{return query}
        guard let region=p["search_region"] as? String,!region.isEmpty,region != "null",region.utf16.count<=160,PublicSearchQueryPolicy.allowed(region) else{return nil}
        let q=region+" "+query;return PublicSearchQueryPolicy.allowed(q) ? q : nil
    }
    private var orderedKinds:[Kind] {[.primary,.initialParallel,.parallel,.native,.corpus,.specialist]}
    private func merge(includeCorpus:Bool=true)->[String:Any] {
        let primary=receipts[.primary] ?? failed("search_unavailable",providerName(.primary))
        let kinds=orderedKinds.filter {($0 != .corpus || includeCorpus) && usable(receipts[$0])},limit=MainSearchGoalPlan.plan(query,now:configuration.now())==nil ? 12 : 20
        let all=MainSearchEvidence.mergeSources(kinds.flatMap {MainSearchEvidence.sources(receipts[$0]!)})
        var ordered=kinds
        if all.count>limit {ordered=kinds.filter {MainSearchEvidence.sources(receipts[$0]!).contains {$0.license != nil}}+kinds.filter {$0 == .primary}+kinds.reversed()}
        var selected:[Kind]=[]
        for kind in ordered where !selected.contains(kind) {if MainSearchEvidence.mergeSources((selected+[kind]).flatMap {MainSearchEvidence.sources(receipts[$0]!)}).count<=limit {selected.append(kind)}}
        guard !selected.isEmpty else{return MainSearchEvidence.annotate(query:query,result:primary,now:configuration.now())}
        let items=selected.map {receipts[$0]!},sources=MainSearchEvidence.mergeSources(items.flatMap {MainSearchEvidence.sources($0)}),providers=MainSearchGoalPlan.unique(items.compactMap {$0["provider"] as? String})
        var result=primary;result["ok"]=true;result["provider"]=providers.count==1 ? providers[0] : providers.contains("kakao") && providers.contains(where:{$0.hasPrefix("perplexity")}) ? "kakao_and_perplexity" : "multiple_public_sources"
        // Rebuild source/claim state from selected complete bundles. A failed
        // primary's omission flags must not erase a healthy replacement, and its
        // claims must not acquire the replacement provider's identity.
        for key in ["evidence_omitted","source_metadata_only","source_normalization_omitted","original_source_count","omitted_source_count","structured_claims","claim_comparison_hints","omitted_or_rejected_claim_count","claim_context_metadata_omitted"] {
            result.removeValue(forKey:key)
        }
        result["sources"]=(sources.filter {$0.license != nil}+sources.filter {$0.license==nil}).map(\.json);result["source_count"]=sources.count
        let plan=MainSearchGoalPlan.plan(query,now:configuration.now())
        result["evidence"]=items.map {item in
            let provider=item["provider"] as? String ?? "unknown",limit=plan?.profile=="news_digest" && provider.hasPrefix("perplexity_") ? 32_000 : 7_000
            return "[\(provider) 자료]\n"+SearchJSON.prefix(item["evidence"] as? String ?? "",limit)
        }.joined(separator:"\n\n")
        for key in ["page_read_count","page_attempt_count"] {result[key]=sum(items.map {max(0,SearchJSON.integer($0[key]) ?? 0)}) as Any? ?? NSNull()}
        result["cache_hit"]=items.allSatisfy {SearchJSON.boolean($0["cache_hit"])==true};result["search_executed"]=execution(items)
        result["additional_check_needed"]=items.flatMap {($0["additional_check_needed"] as? [String] ?? []).prefix(12).map {SearchJSON.prefix($0,80)}}
        if let plan {result["answer_plan"]=plan.json}
        if kinds.count>selected.count {result["omitted_retrieval_bundle_count"]=kinds.count-selected.count;result["retrieval_selection_guidance"]="출력 한도로 일부 검색 묶음의 본문과 출처를 함께 제외했습니다. evidence와 sources에 남은 자료만 인용하세요."}
        if SearchJSON.boolean(primary["ok"]) != true {
            for key in ["error","failure","message","status","executed","places","place_id"] {result.removeValue(forKey:key)}
            result["navigation_ready"]=false;result["distance_verified"]=false
            if MainMarketSearchPolicy.requiresLookup(query) {result.removeValue(forKey:"asOf");result.removeValue(forKey:"as_of")}
        }
        result.removeValue(forKey:"provider_status");result.removeValue(forKey:"search_status")
        if providers.contains("tanoci_corpus") {result["corpus_coverage"]="limited";result["fallback_recommended"]=true}
        return MainSearchEvidence.annotate(query:query,result:MainSearchClaimEvidence.attach(result,inputs:items),now:configuration.now())
    }
    private func sum(_ values:[Int64?])->Int64? {var total:Int64=0;for value in values {guard let value else{return nil};let next=total.addingReportingOverflow(value);guard !next.overflow else{return nil};total=next.partialValue};return total}
    private func execution(_ items:[[String:Any]])->Any {
        let values=items.map {SearchJSON.boolean($0["search_executed"])}
        if values.contains(true) {return true};if values.allSatisfy({$0==false}) {return false};return NSNull()
    }
    private func attachReceipts(_ result:inout [String:Any]) {
        let items=orderedKinds.compactMap {receipts[$0]}
        result["retrieval_receipts"]=items.map {item->[String:Any] in
            var r:[String:Any]=["provider":item["provider"] as? String ?? "","ok":SearchJSON.boolean(item["ok"])==true,"source_count":MainSearchEvidence.sources(item).count,"fact_verified":false]
            for key in ["search_executed","cache_hit","attempted","upstream_response","retrieved"] {r[key]=SearchJSON.boolean(item[key]) as Any? ?? NSNull()}
            r["search_count"]=SearchJSON.integer(item["search_count"]).flatMap {$0>=0 ? $0 : nil} as Any? ?? NSNull()
            for key in ["provider_status","broker_http_status","provider_http_status"] {r[key]=SearchJSON.integer(item[key]).flatMap {(100...599).contains($0) ? $0 : nil} as Any? ?? NSNull()}
            let status=item["search_status"] as? String ?? "";r["search_status"]=["executed","cache","not_executed","provider_specific"].contains(status) ? status : "unknown"
            return r
        }
        result["search_executed"]=execution(items);result["search_count"]=sum(items.map {SearchJSON.integer($0["search_count"]).flatMap {$0>=0 ? $0 : nil}}) as Any? ?? NSNull()
    }
}
