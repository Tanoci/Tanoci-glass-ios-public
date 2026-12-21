import Foundation

/// Android MainWeatherLookup's secondary path. Search remains external evidence,
/// never a fabricated WeatherBrief or an exact-message device receipt.
public enum WeatherSearchFallback {
    public static let query = "오늘 현재 날씨"
    public static func eligible(_ code: String) -> Bool {
        [WeatherFailure.timeout, .dns, .connection, .tls, .http, .format, .failed].contains { $0.rawValue == code }
    }
    public static func evidence(_ raw: String, primaryError: String) -> String? {
        guard eligible(primaryError), let input = SearchJSON.parse(raw),
              SearchJSON.boolean(input["ok"]) == true, SearchJSON.boolean(input["search_executed"]) == true,
              input["location_scope"] as? String == "district_only",
              let region = input["search_region"] as? String, !region.isEmpty, region.utf16.count <= 160,
              PublicSearchQueryPolicy.allowed(region),
              let evidence = input["evidence"] as? String, !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let normalized = try? MainSearchEvidence.normalize(raw, provider: "qwen_native_search"),
              !MainSearchEvidence.sources(normalized).isEmpty else { return nil }
        // Only retain search fields. A provider's message, action, precise location
        // or unrelated result_type must not become an app-authored instruction.
        let keys = ["evidence", "sources", "source_count", "returned_at", "retrieved_at", "search_count", "cache_hit",
                    "evidence_scope", "evidence_omitted", "source_normalization_omitted", "additional_check_needed"]
        var output = normalized.filter { keys.contains($0.key) }
        output["ok"] = true; output["search_executed"] = true; output["provider"] = "qwen_native_search"
        output["result_type"] = "weather_web_evidence"; output["primary_error"] = primaryError
        output["location_scope"] = "district_only"; output["search_region"] = region
        output["navigation_ready"] = false; output["semantic_verification"] = false
        output["guidance"] = MainSearchEvidence.guidance + " 기본 날씨 조회 실패 뒤의 지역 웹 검색 자료입니다. 출처의 지역·날짜·시점을 확인하고, 현재 관측값이나 예보인지 구분하세요. 확인되지 않은 기온·강수·날짜는 만들지 말고 자료가 부족하면 확인하지 못했다고 답하세요."
        let bounded = MainToolOutputBudget.fitSearch(SearchJSON.encode(output) ?? "")
        return isEvidence(bounded) ? bounded : nil
    }
    public static func isEvidence(_ raw: String) -> Bool {
        guard raw.utf16.count <= MainToolOutputBudget.maxCharacters, let value = SearchJSON.parse(raw),
              value["result_type"] as? String == "weather_web_evidence",
              SearchJSON.boolean(value["ok"]) == true, SearchJSON.boolean(value["search_executed"]) == true,
              eligible(value["primary_error"] as? String ?? ""),
              value["location_scope"] as? String == "district_only",
              let region = value["search_region"] as? String, !region.isEmpty, region.utf16.count <= 160,
              PublicSearchQueryPolicy.allowed(region),
              let evidence = value["evidence"] as? String, !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !MainSearchEvidence.sources(value).isEmpty else { return false }
        return true
    }
    public static func failureCode(_ raw: String) -> String {
        let code = SearchJSON.parse(raw)?["error"] as? String ?? ""
        return ["regional_search_timeout", "search_region_unavailable", "search_failed", "research_timeout",
                "search_evidence_omitted", "search_output_too_large"].contains(code) ? code : "weather_search_failed"
    }
}
