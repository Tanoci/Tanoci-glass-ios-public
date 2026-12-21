import XCTest
@testable import TanosiCore

private actor RegionalFixture {
    var calls: [String] = [], stopped = false
    func hit(_ value: String) { calls.append(value) }
    func count(_ value: String) -> Int { calls.filter { $0 == value }.count }
    func slow() async throws { hit("slow"); do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { stopped = true; throw error } }
}
private func regionSnapshot(_ country: String? = "KR", area: String = "서울 중구", neighbourhood: String? = "명동", failure: CurrentLocationSnapshot.Failure? = nil, permission: MainLocationState.Permission = .precise) -> CurrentLocationSnapshot {
    .init(state: .init(permission: permission, servicesEnabled: true, foreground: true, backgroundGranted: false, sessionReady: false, canRequestPermission: false),
          region: .init(countryCode: country, areas: [area], subLocality: neighbourhood, street: nil), failure: failure)
}
private let regionalEvidence = #"{"ok":true,"search_executed":true,"evidence":"공개 출처의 지역 정보","sources":[{"url":"https://example.org/places"}],"places":[{"id":"invented"}],"place_id":"invented"}"#
final class MainRegionalSearchTests: XCTestCase {
    private func json(_ raw: String) throws -> [String: Any] { try XCTUnwrap(SearchJSON.parse(raw)) }
    func testRegionalPrivateInputStopsBeforeAnyProviderOrLocation() async throws {
        let fixture = RegionalFixture()
        let service = try MainRegionalSearch(localConfigured: { await fixture.hit("any"); return true }, localSearch: { _ in await fixture.hit("any"); return "{}" }, region: { await fixture.hit("any"); return regionSnapshot() }, research: { _ in await fixture.hit("any"); return "{}" })
        let result = try json(await service.search("내 주소 검색해줘")); XCTAssertEqual(result["error"] as? String, "public_query_required")
        let calls = await fixture.count("any"); XCTAssertEqual(calls, 0)
    }
    func testRegionalNamedPlaceDoesNotAcquireCurrentLocationAndStripsNavigationClaims() async throws {
        let fixture = RegionalFixture()
        let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in XCTFail("local not expected"); return "{}" }, region: { XCTFail("named destination must not acquire location"); return regionSnapshot() }, research: { query in await fixture.hit(query); return regionalEvidence }, invalidateLocalPlaces: { await fixture.hit("clear") })
        let result = try json(await service.search("베이징 왕푸징 맛집"))
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertNil(result["places"]); XCTAssertNil(result["place_id"])
        XCTAssertEqual(result["navigation_ready"] as? Bool, false); XCTAssertEqual(result["distance_verified"] as? Bool, false); XCTAssertEqual(result["location_scope"] as? String, "query_named_place")
        let query = await fixture.count("베이징 왕푸징 맛집"), clears = await fixture.count("clear"); XCTAssertEqual(query, 1); XCTAssertEqual(clears, 1)
    }
    func testRegionalKoreanNearbyKeepsRealIDsWithoutNativeFallback() async throws {
        let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in #"{"ok":true,"places":[{"id":"real"}],"navigation_ready":true}"# }, region: { regionSnapshot() }, research: { _ in XCTFail("no fallback"); return regionalEvidence })
        let result = try json(await service.search("근처 카페")); XCTAssertEqual(result["provider"] as? String, "kakao")
        XCTAssertEqual((result["places"] as? [[String: String]])?.first?["id"], "real"); XCTAssertEqual(result["navigation_ready"] as? Bool, true)
    }
    func testRegionalMissingKakaoConnectionDoesNotBecomePermissionFailureOrWebFallback() async throws {
        let fixture = RegionalFixture()
        let service = try MainRegionalSearch(localConfigured: { false }, localSearch: { _ in XCTFail("missing connection"); return "{}" }, region: { regionSnapshot() }, research: { _ in XCTFail("no web substitution"); return "{}" }, invalidateLocalPlaces: { await fixture.hit("clear") })
        let result = try json(await service.search("근처 카페")); XCTAssertEqual(result["error"] as? String, "kakao_not_configured"); XCTAssertEqual(result["failure"] as? String, "CONNECTION_MISSING")
        XCTAssertTrue((result["message"] as? String ?? "").contains("위치 권한 문제는 아니")); let cleared = await fixture.count("clear"); XCTAssertEqual(cleared, 1)
    }
    func testRegionalKakaoFailuresRetainCauseAndClearOldPlaceIDs() async throws {
        for failure in ["LOCATION_REQUIRED", "CONNECTION_MISSING", "NO_MATCHING_RESULTS", "PROVIDER_FAILED"] {
            let fixture = RegionalFixture()
            let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in SearchJSON.encode(["ok": false, "failure": failure])! }, region: { regionSnapshot() }, research: { _ in XCTFail("no fallback"); return "{}" }, invalidateLocalPlaces: { await fixture.hit("clear") })
            let result = try json(await service.search("근처 카페")); XCTAssertEqual(result["ok"] as? Bool, false); XCTAssertEqual(result["failure"] as? String, failure)
            XCTAssertFalse((result["message"] as? String ?? "").isEmpty); let clears = await fixture.count("clear"); XCTAssertEqual(clears, 1)
        }
    }
    func testRegionalKakaoTimeoutCancelsAndDoesNotReportMissingKey() async throws {
        let fixture = RegionalFixture()
        let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in try await fixture.slow(); return "{}" }, region: { regionSnapshot() }, research: { _ in XCTFail("no fallback"); return "{}" }, localBudgetMS: 30)
        let result = try json(await service.search("근처 맛집")); XCTAssertEqual(result["failure"] as? String, "PROVIDER_TIMEOUT")
        XCTAssertFalse((result["message"] as? String ?? "").contains("키")); let stopped = await fixture.stopped; XCTAssertTrue(stopped)
    }
    func testRegionalColdLocalSearchCanExceedOldSixSecondCutoff() async throws {
        let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in try await Task.sleep(nanoseconds: 6_100_000_000); return #"{"ok":true,"places":[{"id":"verified"}]}"# }, region: { regionSnapshot() }, research: { _ in XCTFail("no fallback"); return "{}" })
        let result = try json(await service.search("근처 맛집")); XCTAssertEqual(result["ok"] as? Bool, true)
    }
    func testRegionalOverseasNearbySelectsDedicatedProviderAndInvalidatesKakao() async throws {
        let fixture = RegionalFixture()
        let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in XCTFail("no overseas Kakao"); return "{}" }, region: { regionSnapshot("CN", area: "中国 上海市 黄浦区", neighbourhood: "南京东路") }, research: { _ in XCTFail("not a web fallback"); return "{}" }, invalidateLocalPlaces: { await fixture.hit("clear") }, overseasSearch: { query, country in await fixture.hit(query); XCTAssertEqual(country, "CN"); return #"{"ok":true,"provider":"google_places","places":[{"id":"actual"}]}"# })
        let result = try json(await service.search("근처 카페 찾아줘")); XCTAssertEqual(result["provider"] as? String, "google_places"); XCTAssertEqual((result["places"] as? [[String: String]])?.first?["id"], "actual")
        let clears = await fixture.count("clear"); XCTAssertEqual(clears, 1)
    }
    func testRegionalFailedSnapshotCannotRouteUsingItsCountry() async throws {
        let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in XCTFail("invalid region"); return "{}" }, region: { regionSnapshot("CN", failure: .locationFixUnavailable) }, research: { _ in XCTFail("no unscoped web"); return "{}" }, overseasSearch: { _, _ in XCTFail("failed snapshot country is not authoritative"); return "{}" })
        let result = try json(await service.search("근처 카페")); XCTAssertEqual(result["error"] as? String, "search_region_unavailable")
    }
    func testRegionalUnknownRegionAndBroadDistrictAskWithoutGuessingPlaces() async throws {
        for (snapshot, expected) in [(regionSnapshot(nil, area: ""), "search_region_unavailable"), (regionSnapshot(nil, area: "서울 중구", neighbourhood: nil), "nearby_scope_too_broad")] {
            let service = try MainRegionalSearch(localConfigured: { false }, localSearch: { _ in "{}" }, region: { snapshot }, research: { _ in XCTFail("no broad nearby query"); return "{}" })
            let result = try json(await service.search("맛집 추천해줘")); XCTAssertEqual(result["error"] as? String, expected)
        }
    }
    func testRegionalWebNearbyUsesOnlyPublicNeighbourhoodAndNoPlaceIDs() async throws {
        let fixture = RegionalFixture()
        let service = try MainRegionalSearch(localConfigured: { false }, localSearch: { _ in "{}" }, region: { regionSnapshot(nil, area: "서울 중구", neighbourhood: "명동") }, research: { query in await fixture.hit(query); XCTAssertTrue(query.hasPrefix("서울 중구 명동")); XCTAssertTrue(query.contains("시 전체 유명 장소 제외")); return regionalEvidence })
        let result = try json(await service.search("근처 맛집")); XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertNil(result["places"])
        XCTAssertEqual(result["location_scope"] as? String, "neighbourhood_or_street"); XCTAssertEqual(result["search_region"] as? String, "서울 중구 명동")
    }
    func testRegionalWeatherUsesDistrictResearchAndDoesNotClearNavigation() async throws {
        let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in XCTFail("not a weather provider"); return "{}" }, region: { regionSnapshot() }, research: { query in XCTAssertTrue(query.contains("서울 중구")); XCTAssertTrue(query.contains("날씨")); return regionalEvidence }, invalidateLocalPlaces: { XCTFail("weather must retain navigation IDs") })
        let result = try json(await service.search("오늘 현재 날씨")); XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual(result["location_scope"] as? String, "district_only")
    }
    func testRegionalWebSuccessRequiresActualTypedExecutionAndEvidence() async throws {
        for response in [#"{"ok":true,"evidence":"made up","sources":[]}"#, regionalEvidence.replacingOccurrences(of: "\"search_executed\":true", with: "\"search_executed\":\"true\""), regionalEvidence.replacingOccurrences(of: "공개 출처의 지역 정보", with: "")] {
            let service = try MainRegionalSearch(localConfigured: { false }, localSearch: { _ in "{}" }, region: { XCTFail("named place"); return regionSnapshot() }, research: { _ in response })
            let result = try json(await service.search("상하이 맛집")); XCTAssertEqual(result["ok"] as? Bool, false); XCTAssertNil(result["places"])
        }
    }
    func testRegionalOverallAndRegionTimeoutsCancelOwnedWork() async throws {
        for regionSlow in [false,true] {
            let fixture = RegionalFixture()
            let service = try MainRegionalSearch(localConfigured: { false }, localSearch: { _ in "{}" }, region: { try await fixture.slow(); return regionSnapshot() }, research: { _ in try await fixture.slow(); return regionalEvidence }, budgetMS: regionSlow ? 200 : 30, regionBudgetMS: 30)
            let result = try json(await service.search(regionSlow ? "근처 카페" : "상하이 맛집")); XCTAssertEqual(result["error"] as? String, regionSlow ? "search_region_unavailable" : "regional_search_timeout")
            let stopped = await fixture.stopped; XCTAssertTrue(stopped)
        }
    }
    func testRegionalCallerCancellationPropagates() async throws {
        let fixture = RegionalFixture()
        let service = try MainRegionalSearch(localConfigured: { false }, localSearch: { _ in "{}" }, region: { regionSnapshot() }, research: { _ in try await fixture.slow(); return regionalEvidence })
        let task = Task { try await service.search("상하이 맛집") }; for _ in 0..<1000 { if await fixture.count("slow") > 0 { break }; try await Task.sleep(nanoseconds: 1_000_000) }
        task.cancel(); do { _ = try await task.value; XCTFail("cancel ignored") } catch is CancellationError {}
        let stopped = await fixture.stopped; XCTAssertTrue(stopped)
    }
    func testRegionalMalformedProviderAndRawErrorsDoNotLeak() async throws {
        let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in "PRIVATE_RESPONSE" }, region: { regionSnapshot() }, research: { _ in throw NSError(domain: "PRIVATE_NETWORK_ERROR", code: 1) })
        let local = try await service.search("근처 카페"), named = try await service.search("상하이 맛집")
        XCTAssertEqual(try json(local)["failure"] as? String, "PROVIDER_FAILED"); XCTAssertFalse(local.contains("PRIVATE_RESPONSE")); XCTAssertFalse(named.contains("PRIVATE_NETWORK_ERROR"))
    }
    func testRegionalProviderExistingMessageIsPreserved() async throws {
        let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in #"{"ok":false,"failure":"PROVIDER_FAILED","message":"기존 확인 안내"}"# }, region: { regionSnapshot() }, research: { _ in "{}" })
        let result = try json(await service.search("근처 카페")); XCTAssertEqual(result["message"] as? String, "기존 확인 안내")
    }
    func testRegionalNeedsLocationAndBudgetValidationMatchScope() throws {
        for q in ["근처 카페", "주변 식당", "주변 초밥집 찾아줘", "주변 일식집 찾아줘", "여기 날씨", "맛집 추천해줘", "오늘 현재 날씨"] { XCTAssertTrue(MainRegionalSearch.needsRegion(q), q) }
        for q in ["주변 초밥집 찾아줘", "주변 일식집 찾아줘", "다산동 일식집"] { XCTAssertEqual(MainSearchPolicy.route(q), .local, q) }
        for q in ["상하이 맛집", "베이징 왕푸징 카페", "부산 날씨"] { XCTAssertFalse(MainRegionalSearch.needsRegion(q), q) }
        for budget in [0, -1, 37_001] { XCTAssertThrowsError(try MainRegionalSearch(localConfigured: { false }, localSearch: { _ in "{}" }, region: { regionSnapshot() }, research: { _ in "{}" }, budgetMS: budget)) }
    }
    func testRegionalCoordinatorDoesNotApplyShorterGeneralWebBudgetToLocalSearch() async throws {
        let service = try MainRegionalSearch(localConfigured: { true }, localSearch: { _ in
            try await Task.sleep(nanoseconds: 30_000_000); return #"{"ok":true,"places":[{"id":"verified"}]}"#
        }, region: { regionSnapshot() }, research: { _ in XCTFail("no regional web fallback"); return "{}" })
        let coordinator = try MainSearchCoordinator(localSearch: { query in try await service.search(query) }, research: { _ in XCTFail("no coordinator web fallback"); return "{}" }, budgetMS: 1)
        let result = try json(await coordinator.search("근처 카페"))
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual((result["places"] as? [[String: String]])?.first?["id"], "verified")
    }
}
