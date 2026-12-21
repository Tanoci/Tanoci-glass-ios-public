import Foundation

/// Region is a typed administrative-area snapshot, never a GPS coordinate or
/// geocoder object. Actual local providers own their coordinate consent separately.
public struct MainRegionalSearch: Sendable {
    public typealias Provider = @Sendable (String) async throws -> String
    private let localConfigured: @Sendable () async -> Bool, localSearch: Provider, research: Provider
    private let region: @Sendable () async throws -> CurrentLocationSnapshot
    private let invalidateLocalPlaces: @Sendable () async -> Void
    private let overseasSearch: @Sendable (String, String) async throws -> String
    private let onTelemetry: @Sendable (String) -> Void
    private let budgetMS: Int, localBudgetMS: Int, regionBudgetMS: Int
    public init(localConfigured: @escaping @Sendable () async -> Bool, localSearch: @escaping Provider,
                region: @escaping @Sendable () async throws -> CurrentLocationSnapshot, research: @escaping Provider,
                budgetMS: Int = 37_000, invalidateLocalPlaces: @escaping @Sendable () async -> Void = {},
                overseasSearch: @escaping @Sendable (String, String) async throws -> String = { _, _ in "{\"ok\":false,\"error\":\"google_places_not_configured\"}" },
                onTelemetry: @escaping @Sendable (String) -> Void = { _ in }, localBudgetMS: Int = 14_000, regionBudgetMS: Int = 12_500) throws {
        guard (1...37_000).contains(budgetMS), (1...14_000).contains(localBudgetMS), (1...12_500).contains(regionBudgetMS) else { throw PublicSearchFailure.invalidResponse }
        self.localConfigured = localConfigured; self.localSearch = localSearch; self.region = region; self.research = research
        self.budgetMS = budgetMS; self.invalidateLocalPlaces = invalidateLocalPlaces; self.overseasSearch = overseasSearch; self.onTelemetry = onTelemetry
        self.localBudgetMS = localBudgetMS; self.regionBudgetMS = regionBudgetMS
    }
    public static func needsRegion(_ query: String) -> Bool {
        SearchPattern.has(query, #"근처|주변|여기|이곳|가까|인근|현\s*위치"#)
            || SearchPattern.replace(query, #"맛집|식당|카페|치킨집|추천|검색|알려|찾아|해|줘|주세요|좀|좋은|오늘|현재|지금|날씨|어때|[\s?!.,]"#).isEmpty
    }
    public func search(_ query: String) async throws -> String {
        try Task.checkCancellation()
        guard PublicSearchQueryPolicy.allowed(query) else { return Self.output(["ok": false, "error": "public_query_required"]) }
        do {
            return try await regionalBounded(budgetMS) { try await perform(query) }
                ?? Self.output(["ok": false, "error": "regional_search_timeout", "message": "지역 검색 응답이 늦어 완료하지 못했어요. 잠시 후 다시 요청해 주세요."])
        } catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return Self.output(["ok": false, "error": "search_failed", "message": "검색 결과를 확인하지 못했어요. 잠시 후 다시 요청해 주세요."]) }
    }
    private func perform(_ query: String) async throws -> String {
        let nearby = Self.needsRegion(query), local = MainSearchPolicy.route(query) == .local
        let snapshot = nearby ? try await readRegion() : nil
        try Task.checkCancellation()
        let place = snapshot.flatMap { try? $0.json() }.flatMap(SearchJSON.parse)
        let ready = SearchJSON.boolean(place?["ok"]) == true
        let configured = await localConfigured(); try Task.checkCancellation()
        onTelemetry("regionReady=\(ready) localConfigured=\(configured)")
        let country = ready ? snapshot?.region?.countryCode : nil
        if nearby, local, let country, country != "KR" {
            await invalidateLocalPlaces(); try Task.checkCancellation(); onTelemetry("provider=google_places overseas=true")
            let raw = try await overseasSearch(query, country); try Task.checkCancellation()
            return Self.output(SearchJSON.parse(raw) ?? ["ok": false, "error": "search_invalid_response"])
        }
        if nearby, local, ready, country == "KR" {
            if !configured {
                await invalidateLocalPlaces(); try Task.checkCancellation(); onTelemetry("provider=kakao configured=false")
                return Self.output(["ok": false, "error": "kakao_not_configured", "failure": "CONNECTION_MISSING", "provider": "kakao",
                    "message": "국내 장소 검색 서비스 연결이 준비되지 않았어요. 앱의 검색 연결 설정을 확인해야 해요. 위치 권한 문제는 아니에요."])
            }
            onTelemetry("provider=kakao"); let started = DispatchTime.now().uptimeNanoseconds
            var result: [String: Any]
            do {
                let raw = try await regionalBounded(localBudgetMS) { try await localSearch(query) }
                try Task.checkCancellation()
                result = raw.flatMap(SearchJSON.parse) ?? ["ok": false, "failure": raw == nil ? "PROVIDER_TIMEOUT" : "PROVIDER_FAILED"]
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation(); result = ["ok": false, "failure": "PROVIDER_FAILED"] }
            let ok = SearchJSON.boolean(result["ok"]) == true, failure = result["failure"] as? String ?? ""
            onTelemetry("provider=kakao stage=complete ok=\(ok) timedOut=\(failure == "PROVIDER_TIMEOUT") elapsedMs=\((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)")
            result["provider"] = "kakao"
            if !ok {
                await invalidateLocalPlaces(); try Task.checkCancellation(); result["ok"] = false
                if result["message"] == nil {
                    switch failure {
                    case "LOCATION_REQUIRED": result["message"] = "현재 위치를 확인하지 못해 주변 장소를 검색하지 못했어요."
                    case "CONNECTION_MISSING": result["message"] = "국내 장소 검색 서비스 연결을 확인해야 해요. 위치 권한 문제는 아니에요."
                    case "NO_MATCHING_RESULTS": result["message"] = "카카오에서 조건에 맞는 주변 장소를 확인하지 못했어요. 음식 종류나 가까운 역을 알려주세요."
                    case "PROVIDER_TIMEOUT": result["message"] = "카카오 검색 응답이 늦어 완료하지 못했어요. 잠시 후 다시 요청해 주세요."
                    default: result["message"] = "카카오 장소 검색 응답을 받지 못했어요. 잠시 후 다시 요청해 주세요."
                    }
                }
            }
            return Self.output(result)
        }
        if local { await invalidateLocalPlaces(); try Task.checkCancellation() }
        let localPlaces = nearby && local
        let proposed = place?["search_region"] as? String ?? place?["region"] as? String
        let label = ready ? proposed.flatMap { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf16.count <= 160 && PublicSearchQueryPolicy.allowed($0) ? $0 : nil } : nil
        if nearby, label == nil {
            return Self.output(["ok": false, "error": "search_region_unavailable", "message": "검색할 동네 이름을 확인하지 못했어요. 지금 계신 동네나 가까운 역을 말씀해 주세요.",
                "guidance": "검색 지역 확인 실패입니다. 위치 권한이 없다고 단정하지 마세요. 촘촘한 주변 거리 검색은 수행하지 않았습니다."])
        }
        if localPlaces, snapshot?.region?.neighbourhood == nil {
            return Self.output(["ok": false, "error": "nearby_scope_too_broad", "message": "현재 동네까지는 확인하지 못했어요. 시 전체의 식당을 근처라고 추천하지 않을게요. 가까운 역이나 동네를 알려주세요.",
                "guidance": "지역이 너무 넓어 주변 검색을 중단했습니다. 위치 권한 실패가 아니며 임의의 유명 식당을 대체 추천하지 마세요."])
        }
        let publicQuery = localPlaces ? "\(label!) \(query) (이 동네·도로의 실제 주소가 확인되는 장소만, 시 전체 유명 장소 제외)" : nearby ? "\(label!) \(query)" : query
        guard PublicSearchQueryPolicy.allowed(publicQuery) else { return Self.output(["ok": false, "error": "public_query_required"]) }
        let raw = try await research(publicQuery); try Task.checkCancellation()
        var result = try MainSearchEvidence.normalize(raw, provider: "qwen_native_search")
        let verified = SearchJSON.boolean(result["ok"]) == true && SearchJSON.boolean(result["search_executed"]) == true
            && !MainSearchEvidence.sources(result).isEmpty && !(result["evidence"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        result["ok"] = verified; result["native_search_requested"] = true; result["navigation_ready"] = false
        result["location_scope"] = localPlaces ? "neighbourhood_or_street" : nearby ? "district_only" : "query_named_place"
        result["search_region"] = label as Any? ?? NSNull(); result["distance_verified"] = false
        result["guidance"] = MainSearchEvidence.guidance + " 지역 웹 검색 자료입니다. 정확한 거리·가장 가까운 순서·실시간 영업 상태·카카오 장소 ID·길 안내 경로를 만들지 마세요. 국가·도시·지점이 맞는 출처만 사용하세요."
            + (localPlaces ? " 검색 기준은 \(label!) 입니다. 첫 문장에서 해당 동네 기준임을 짧게 알리고, 출처에서 이 동네·도로에 있는 주소가 확인된 장소만 최대 3곳 소개하세요. 다른 읍면동이나 시 전체 유명 식당으로 범위를 넓히지 마세요. 주소 근거가 없으면 주변 장소를 확인하지 못했다고 말하세요. 도보 거리나 가까운 순서는 검증되지 않았습니다." : "")
        result.removeValue(forKey: "places"); result.removeValue(forKey: "place_id")
        if !verified { result["message"] = result["error"] as? String == "research_timeout" ? "검색 서버 응답이 늦어 결과를 받아오지 못했어요. 위치 권한 문제는 아니에요." : "검색 결과의 출처를 확인하지 못했어요. 잠시 후 다시 요청해 주세요." }
        return Self.output(result)
    }
    private func readRegion() async throws -> CurrentLocationSnapshot? {
        do { return try await regionalBounded(regionBudgetMS) { try await region() } }
        catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return nil }
    }
    private static func output(_ value: [String: Any]) -> String { MainToolOutputBudget.fitSearch(SearchJSON.encode(value) ?? "") }
}
private enum RegionalDeadline: Error { case expired }
private func regionalBounded<T: Sendable>(_ milliseconds: Int, _ operation: @escaping @Sendable () async throws -> T) async throws -> T? {
    try Task.checkCancellation()
    do {
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask { try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000); throw RegionalDeadline.expired }
            defer { group.cancelAll() }; let result = try await group.next(); try Task.checkCancellation(); return result
        }
    } catch RegionalDeadline.expired { try Task.checkCancellation(); return nil }
}
