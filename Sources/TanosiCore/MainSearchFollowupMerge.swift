import Foundation

/// Previously read pages stay visibly historical and cannot repair today's search receipt.
public enum MainSearchFollowupMerge {
    public static func attach(query:String,current:[String:Any],previous:[String:Any],contextAgeMS:Int64,now:Date = Date())->[String:Any] {
        guard (0...600_000).contains(contextAgeMS),SearchJSON.boolean(previous["ok"])==true,(SearchJSON.integer(previous["page_read_count"]) ?? 0)>0,
              !(previous["evidence"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,PublicSearchQueryPolicy.allowed(query),
              SearchJSON.boolean(current["evidence_omitted"]) != true,SearchJSON.boolean(current["tool_output_omitted"]) != true,
              !["public_query_required","search_subject_required","football_table_unverified","search_region_unavailable","nearby_scope_too_broad"].contains(current["error"] as? String ?? "") else{return current}
        let sources=MainSearchEvidence.sources(previous);guard !sources.isEmpty else{return current}
        let usable=SearchJSON.boolean(current["ok"])==true && !(current["evidence"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !MainSearchEvidence.sources(current).isEmpty
        var result=current
        result["historical_sources"]=sources.map {source->[String:Any] in var row=source.json;row["context_kind"]="historical_reference";return row}
        result["historical_source_count"]=sources.count;result["source_context_used"]=true;result["source_context_age_ms"]=contextAgeMS
        result["followup_page_read_count"]=SearchJSON.integer(previous["page_read_count"]);result["historical_context_only"] = !usable
        result["historical_evidence"]=SearchJSON.prefix(previous["evidence"] as? String ?? "",5000)
        result=MainSearchEvidence.annotate(query:query,result:result,now:now)
        result["guidance"]=(result["guidance"] as? String ?? "")+" historical_evidence/historical_sources는 이전 공개 출처를 다시 읽은 참고 자료입니다. 현재 검색 성공·현재 시세·최신 규정의 증거가 아닙니다. 현재 검색이 실패해도 정적인 설명에 도움이 되는 부분은 과거 출처와 한계를 밝히고 설명하되, 새로 확인한 사실처럼 말하지 마세요."
        return result
    }
}
