import Foundation

/// Bounds the complete serialized tool JSON. Retained source notices are never
/// shortened. Delivery failure is not evidence that an action did not execute.
public enum MainToolOutputBudget {
    public static let maxCharacters = 16_000
    public static let maxSearchInputCharacters = 256_000
    private static func sourceLimit(_ input:[String:Any])->Int {input["news_digest"] is [String:Any] || input["answer_plan"] is [String:Any] ? 20 : 12}
    private static let warning = "출력 길이 제한으로 검색 근거 일부가 생략됐습니다. 생략된 자료를 확인했다고 단정하지 마세요. 출처 메타데이터와 검색 성공은 사실 검증이 아닙니다."
    private static let missing = "출력 길이 제한으로 본문 근거 생략; 이 결과만으로 사실 확인 불가"

    public static func fit(_ raw: String, isSearch: Bool = false) -> String {
        if isSearch { return fitSearch(raw) }
        guard raw.utf16.count <= maxCharacters else { return failure("tool_output_too_large", search: false) }
        guard let input = SearchJSON.parse(raw), let encoded = SearchJSON.encode(input) else { return failure("invalid_tool_output", search: false) }
        return encoded.utf16.count <= maxCharacters ? encoded : failure("tool_output_too_large", search: false)
    }
    public static func fitSearch(_ raw: String) -> String {
        guard raw.utf16.count <= maxSearchInputCharacters else { return failure("search_output_too_large", search: true) }
        guard let input = SearchJSON.parse(raw), let encoded = SearchJSON.encode(input) else { return failure("invalid_tool_output", search: true) }
        let sourceCount = (input["sources"] as? [Any] ?? []).count
        let previouslyOmitted = (SearchJSON.integer(input["original_source_count"]) ?? Int64(sourceCount)) > Int64(sourceCount)
            || (SearchJSON.integer(input["omitted_source_count"]) ?? 0) > 0
        if encoded.utf16.count <= maxCharacters && sourceCount <= sourceLimit(input) && !previouslyOmitted && SearchJSON.boolean(input["evidence_omitted"]) != true { return encoded }
        guard input["evidence"] is String, input["sources"] is [Any] else { return failure("tool_output_too_large", search: false) }
        return compact(input)
    }

    private static func compact(_ input: [String: Any]) -> String {
        var result = input
        for key in ["evidence", "sources", "source_count", "original_source_count", "omitted_source_count"] { result.removeValue(forKey: key) }
        for key in ["structured_claims","claim_comparison_hints","historical_evidence","historical_sources","historical_source_count"] {
            if result.removeValue(forKey:key) != nil {result["claim_context_metadata_omitted"]=true}
        }
        result["semantic_verification"] = false; result["output_compacted"] = true; result["evidence_truncated"] = true
        result["sources_scope"] = "retrieved_metadata_not_all_quoted"; result["output_budget_guidance"] = warning
        // Preserve provider-specific guidance, place IDs, permission/accuracy and
        // unknown future metadata. Oversized metadata fails instead of disappearing.
        var checks = input["additional_check_needed"] as? [Any] ?? []
        func addCheck(_ text: String) { if !checks.contains(where: { $0 as? String == text }) { checks.append(text) } }
        addCheck("출력 길이 제한으로 일부 근거 생략"); result["additional_check_needed"] = checks
        let coreLength = SearchJSON.length(result)
        let originalSources = input["sources"] as? [Any] ?? []
        let declaredOmitted = max(0, SearchJSON.integer(input["omitted_source_count"]) ?? 0)
        let total = Int64(originalSources.count).addingReportingOverflow(declaredOmitted)
        let originalCount = max(total.overflow ? Int64.max : total.partialValue, SearchJSON.integer(input["original_source_count"]) ?? Int64(originalSources.count))
        var omitted = originalCount - Int64(originalSources.count), sources: [[String: Any]] = []
        for value in originalSources {
            guard var source = value as? [String: Any], sources.count < sourceLimit(input), SearchJSON.length(source) + coreLength <= maxCharacters - 500 else { omitted += 1; continue }
            if input["structured_claims"] != nil,let observations=source["observations"] as? [[String:Any]] {
                source["observations"]=observations.map {original -> [String:Any] in var observation=original;observation["claim_ids"]=[String]();return observation}
            }
            sources.append(source)
        }
        result["evidence"] = ""; result["original_source_count"] = originalCount
        func updateSources() { result["sources"] = sources; result["source_count"] = sources.count; result["omitted_source_count"] = omitted }
        updateSources()
        while SearchJSON.length(result) > maxCharacters - 500 && !sources.isEmpty {
            sources.removeLast(); omitted += 1; updateSources()
        }
        guard SearchJSON.length(result) <= maxCharacters - 500 else { return searchFailure(input, "search_output_too_large") }
        if omitted > 0 || SearchJSON.boolean(input["evidence_omitted"]) == true {
            // Synthesis has no reliable per-link attribution. Removing one source
            // requires removing ALL free-form prose that may derive from it.
            result["ok"] = false; result["error"] = "search_evidence_omitted"; result["evidence_omitted"] = true; result["source_metadata_only"] = true
            result["message"] = "검색 자료가 너무 길어 본문 근거를 안전하게 전달하지 못했어요. 이 결과만으로 내용을 확인했다고 말할 수 없어요."
            addCheck(missing); result["additional_check_needed"] = checks
        } else {
            let evidence = input["evidence"] as? String ?? "", parts = evidenceParts(input["evidence"] as? String ?? "",spreadNews:input["news_digest"] is [String:Any] || (input["answer_plan"] as? [String:Any])?["profile"] as? String=="news_digest")
            var low = 0, high = evidence.utf16.count
            while low < high {
                let middle = low + (high - low + 1) / 2
                result["evidence"] = balancedEvidence(parts, characters: middle)
                if SearchJSON.length(result) <= maxCharacters { low = middle } else { high = middle - 1 }
            }
            let bounded = balancedEvidence(parts, characters: low); result["evidence"] = bounded
            if bounded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result["ok"] = false; result["error"] = "search_evidence_omitted"; result["evidence_omitted"] = true; result["source_metadata_only"] = true
                addCheck(missing); result["additional_check_needed"] = checks
            }
        }
        guard let encoded = SearchJSON.encode(result), encoded.utf16.count <= maxCharacters else { return searchFailure(input, "search_output_too_large") }
        return encoded
    }
    private static func evidenceParts(_ text: String,spreadNews:Bool = false) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"(?m)^\[[A-Za-z0-9_-]{1,80} 자료]\n"#) else { return [text] }
        let headers = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard headers.first?.range.location == 0 else { return [text] }
        let parts:[String] = headers.enumerated().compactMap { index, header in
            let end = index + 1 < headers.count ? headers[index + 1].range.location : text.utf16.count
            guard let range = Range(NSRange(location: header.range.location, length: end - header.range.location), in: text) else { return nil }
            var part = String(text[range]); while part.last?.isWhitespace == true { part.removeLast() }; return part
        }
        guard spreadNews else{return parts}
        let items=try! NSRegularExpression(pattern:#"(?m)^\[[0-9]{1,2}] "#)
        return parts.flatMap {part -> [String] in
            guard part.hasPrefix("[perplexity_") else{return [part]}
            let found=items.matches(in:part,range:NSRange(part.startIndex...,in:part));guard let first=found.first,let prefix=Range(NSRange(location:0,length:first.range.location),in:part) else{return [part]}
            let label=String(part[prefix])
            return found.enumerated().compactMap {i,item in
                let end=i+1<found.count ? found[i+1].range.location : part.utf16.count
                guard let range=Range(NSRange(location:item.range.location,length:end-item.range.location),in:part) else{return nil}
                var value=String(part[range]);while value.last?.isWhitespace==true {value.removeLast()};return label+value
            }
        }
    }
    private static func balancedEvidence(_ parts: [String], characters: Int) -> String {
        guard characters > 0, !parts.isEmpty else { return "" }
        let available = max(0, characters - 2 * (parts.count - 1)), perPart = available / parts.count, remainder = available % parts.count
        return parts.enumerated().map { SearchJSON.prefix($0.element, perPart + ($0.offset < remainder ? 1 : 0)) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
    private static func searchFailure(_ input: [String: Any], _ code: String) -> String {
        var result = SearchJSON.parse(failure(code, search: true))!
        for field in ["provider", "corpus_coverage", "fallback_recommended", "corpus_used", "native_search_requested","quote_capability","coverage"] {
            if let flag = SearchJSON.boolean(input[field]) { result[field] = flag }
            else if let text = input[field] as? String, text.utf16.count <= 80 { result[field] = text }
        }
        return SearchJSON.encode(result)!
    }
    private static func failure(_ code: String, search: Bool) -> String {
        let message = search ? "검색 자료를 안전하게 전달하지 못했어요. 이 결과로 확인되지 않은 내용을 사실로 말할 수 없어요." : "도구 결과를 안전하게 전달하지 못했어요. 작업이 이미 실행됐을 수 있어 같은 작업을 자동으로 다시 실행하지 않을게요."
        var result: [String: Any] = ["ok": false, "error": code, "message": message, "guidance": message,
            "output_delivery_failed": true, "tool_output_omitted": true, "do_not_repeat_action": true,
            "execution_status": "not_determined_by_output_budget", "side_effects_may_have_occurred": !search]
        if search { result.merge(["evidence": "", "sources": [], "source_count": 0, "semantic_verification": false, "evidence_omitted": true, "additional_check_needed": [missing]], uniquingKeysWith: { _, new in new }) }
        return SearchJSON.encode(result)!
    }
}

enum SearchJSON {
    static func parse(_ raw: String) -> [String: Any]? {
        guard raw.utf16.count <= MainToolOutputBudget.maxSearchInputCharacters, let data = raw.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    static func encode(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object), let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func length(_ object: [String: Any]) -> Int { encode(object)?.utf16.count ?? MainToolOutputBudget.maxSearchInputCharacters + 1 }
    static func integer(_ value: Any?) -> Int64? { PublicResearchEvidence.integer(value) }
    static func boolean(_ value: Any?) -> Bool? {
        guard let value, let data = try? JSONSerialization.data(withJSONObject: [value]), let array = try? JSONDecoder().decode([Bool].self, from: data) else { return nil }; return array.first
    }
    static func instant(_ value: Any?) -> String? {
        guard let text = value as? String, text.utf16.count <= 40 else { return nil }
        let formatter = ISO8601DateFormatter()
        if formatter.date(from: text) != nil { return text }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) != nil ? text : nil
    }
    static func prefix(_ text: String, _ characters: Int) -> String {
        var result = "", count = 0
        for scalar in text.unicodeScalars {
            let length = scalar.value > 0xFFFF ? 2 : 1
            guard count + length <= characters else { break }; result.unicodeScalars.append(scalar); count += length
        }
        return result
    }
}
