import Foundation

extension MainSearchFollowupMerge {
    /// Runs the old-source reread concurrently. A healthy current result waits
    /// at most500ms for it; all exits cancel and drain the reread before return.
    public static func search(query:String,contextAgeMS:Int64,current:@escaping MainSearchCoordinator.Provider,
                              previous:@escaping MainSearchCoordinator.Provider) async throws->String {
        try Task.checkCancellation()
        guard PublicSearchQueryPolicy.allowed(query),(0...600_000).contains(contextAgeMS) else{return try await current(query)}
        let reading=Task<String?,Error> {
            do {return try await searchBounded(3_000){try await previous(query)}}
            catch is CancellationError {throw CancellationError()}
            catch {return nil}
        }
        return try await withTaskCancellationHandler {
            do {
                let raw=try await current(query)
                try Task.checkCancellation()
                guard var result=SearchJSON.parse(raw) else {reading.cancel();_=try? await reading.value;return raw}
                let sufficient=SearchJSON.boolean(result["ok"])==true && !(result["evidence"] as? String ?? "").isEmpty
                    && !MainSearchEvidence.sources(result).isEmpty && MainSearchEvidence.missingForRepair(query:query,result:result).isEmpty
                let old:String?
                if sufficient {
                    let bounded:String??=try await searchBounded(500) {
                        try await withTaskCancellationHandler {try await reading.value} onCancel:{reading.cancel()}
                    }
                    if bounded==nil {result["historical_reference_wait_limited"]=true}
                    old=bounded ?? nil
                } else {old=try await reading.value}
                try Task.checkCancellation()
                if let old,let previous=SearchJSON.parse(old) {result=attach(query:query,current:result,previous:previous,contextAgeMS:contextAgeMS)}
                return MainToolOutputBudget.fitSearch(SearchJSON.encode(result) ?? raw)
            } catch {
                reading.cancel();_=try? await reading.value;throw error
            }
        } onCancel:{reading.cancel()}
    }
}
