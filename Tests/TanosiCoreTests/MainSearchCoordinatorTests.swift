import XCTest
@testable import TanosiCore

private actor SearchCoordinatorFixture {
    var calls: [String] = [], stopped: [String] = []
    func hit(_ name: String) { calls.append(name) }
    func stop(_ name: String) { stopped.append(name) }
    func count(_ name: String) -> Int { calls.filter { $0 == name }.count }
    func didStop(_ name: String) -> Bool { stopped.contains(name) }
    func slow(_ name: String) async throws -> String {
        hit(name)
        do { try await Task.sleep(nanoseconds: 5_000_000_000); return "{}" }
        catch { stop(name); throw error }
    }
}
private func searchFixture(_ text: String = "확인 자료", provider: String? = nil, execution: Bool? = nil, count: Int64? = nil,
                           url: String = "https://example.org/a", pages: Int = 0, extras: [String: Any] = [:]) -> String {
    var result: [String: Any] = ["ok": true, "evidence": text, "sources": [["title": "공개 자료", "url": url]], "page_read_count": pages]
    if let provider { result["provider"] = provider }; if let execution { result["search_executed"] = execution }; if let count { result["search_count"] = count }
    result.merge(extras, uniquingKeysWith: { _, new in new }); return SearchJSON.encode(result)!
}
final class MainSearchCoordinatorTests: XCTestCase {
    private func object(_ raw: String) throws -> [String: Any] { try XCTUnwrap(SearchJSON.parse(raw)) }
    func testPrivateDirectAndUnknownLeagueNeverReachProviders() async throws {
        let fixture = SearchCoordinatorFixture()
        let provider: MainSearchCoordinator.Provider = { _ in await fixture.hit("any"); return searchFixture() }
        let coordinator = try MainSearchCoordinator(localSearch: provider, research: provider, corpusSearch: provider, specialistSearch: provider, marketSearch: provider)
        for (query, code) in [("내 주소 검색해줘", "public_query_required"), ("오늘 기분 어때?", "search_not_required"), ("축구 순위 알려줘", "football_league_required")] {
            let result = try object(await coordinator.search(query)); XCTAssertEqual(result["error"] as? String, code)
        }
        let calls = await fixture.count("any"); XCTAssertEqual(calls, 0)
    }
    func testLocalKeepsPlaceIdentityAndDoesNotSendQueryToRemoteProviders() async throws {
        let fixture = SearchCoordinatorFixture()
        let remote: MainSearchCoordinator.Provider = { _ in await fixture.hit("remote"); return searchFixture() }
        let coordinator = try MainSearchCoordinator(localSearch: { _ in #"{"ok":true,"places":[{"id":"x"}],"permission":"granted"}"# }, research: remote, corpusSearch: remote, specialistSearch: remote)
        let result = try object(await coordinator.search("근처 치킨집 찾아줘"))
        XCTAssertEqual((result["places"] as? [[String: String]])?.first?["id"], "x"); XCTAssertEqual(result["permission"] as? String, "granted")
        XCTAssertEqual((result["search_workflow"] as? [String: Any])?["topic"] as? String, "local")
        let calls = await fixture.count("remote"); XCTAssertEqual(calls, 0)
    }
    func testSourceCountCannotSkipGapRepair() async throws {
        let fixture = SearchCoordinatorFixture()
        let coordinator = try MainSearchCoordinator(localSearch: { _ in searchFixture() }, research: { _ in await fixture.hit("native"); return searchFixture() })
        let result = try object(await coordinator.search("Qwen 최신 모델"))
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual(result["native_search_requested"] as? Bool, true)
        XCTAssertFalse((result["additional_check_needed"] as? [String] ?? []).isEmpty)
        let calls = await fixture.count("native"); XCTAssertEqual(calls, 1)
    }
    func testHealthyPrimarySkipsNativeAndPagesAndCancelsSupplemental() async throws {
        let fixture = SearchCoordinatorFixture()
        let coordinator = try MainSearchCoordinator(localSearch: { _ in try await Task.sleep(nanoseconds: 20_000_000); return searchFixture("낚시 채비 자료") }, research: { _ in await fixture.hit("native"); return "{}" },
            readPages: { _, _ in await fixture.hit("pages"); return "{}" }, corpusSearch: { _ in try await fixture.slow("corpus") },
            workflowPlan: { selected in _ = try await fixture.slow("workflow"); return selected })
        let start = Date(), result = try object(await coordinator.search("낚시 채비 알려줘"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1); XCTAssertEqual(result["native_search_requested"] as? Bool, false)
        let native = await fixture.count("native"), pages = await fixture.count("pages"), corpusStopped = await fixture.didStop("corpus"), workflowStopped = await fixture.didStop("workflow")
        XCTAssertEqual(native, 0); XCTAssertEqual(pages, 0); XCTAssertTrue(corpusStopped); XCTAssertTrue(workflowStopped)
    }
    func testSlowPrimaryReservesNativeRepairBudgetAndUnknownReceipt() async throws {
        let fixture = SearchCoordinatorFixture()
        let coordinator = try MainSearchCoordinator(localSearch: { _ in try await fixture.slow("app") }, research: { _ in await fixture.hit("native"); return searchFixture("낚시 채비 자료", execution: true, count: 1) }, budgetMS: 240)
        let result = try object(await coordinator.search("낚시 채비 알려줘")), receipts = try XCTUnwrap(result["retrieval_receipts"] as? [[String: Any]])
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertTrue(receipts[0]["search_executed"] is NSNull)
        XCTAssertEqual(result["search_executed"] as? Bool, true); XCTAssertTrue(result["search_count"] is NSNull)
        let stopped = await fixture.didStop("app"), native = await fixture.count("native"); XCTAssertTrue(stopped); XCTAssertEqual(native, 1)
    }
    func testWholeDeadlineCancelsEveryStartedLane() async throws {
        let fixture = SearchCoordinatorFixture()
        let coordinator = try MainSearchCoordinator(localSearch: { _ in try await fixture.slow("app") }, research: { _ in try await fixture.slow("native") }, budgetMS: 120,
            readPages: { _, _ in try await fixture.slow("pages") }, corpusSearch: { _ in try await fixture.slow("corpus") })
        let result = try object(await coordinator.search("오늘 뉴스")); XCTAssertEqual(result["ok"] as? Bool, false)
        for name in ["app", "native", "pages", "corpus"] { let stopped = await fixture.didStop(name); XCTAssertTrue(stopped, name) }
    }
    func testCallerCancellationPropagatesAndDrainsProviders() async throws {
        let fixture = SearchCoordinatorFixture()
        let coordinator = try MainSearchCoordinator(localSearch: { _ in try await fixture.slow("app") }, research: { _ in "{}" }, corpusSearch: { _ in try await fixture.slow("corpus") })
        let task = Task { try await coordinator.search("오늘 뉴스") }
        for _ in 0..<1000 { let app = await fixture.count("app"), corpus = await fixture.count("corpus"); if app > 0 && corpus > 0 { break }; try await Task.sleep(nanoseconds: 1_000_000) }
        task.cancel(); do { _ = try await task.value; XCTFail("cancel ignored") } catch is CancellationError {} catch { XCTFail("wrong error") }
        let stopped = await fixture.didStop("app"), corpusStopped = await fixture.didStop("corpus"); XCTAssertTrue(stopped); XCTAssertTrue(corpusStopped)
    }
    func testFinishedCorpusSurvivesSharedDeadlineAndRemainsLimited() async throws {
        let fixture = SearchCoordinatorFixture()
        let coordinator = try MainSearchCoordinator(localSearch: { _ in try await fixture.slow("app") }, research: { _ in try await fixture.slow("native") }, budgetMS: 120,
            corpusSearch: { _ in searchFixture("Node Buffer 수집본", execution: true, count: 1, extras: ["cache_hit": true]) })
        let result = try object(await coordinator.search("Node Buffer 검색"))
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual(result["corpus_used"] as? Bool, true)
        XCTAssertEqual(result["corpus_coverage"] as? String, "limited"); XCTAssertEqual(result["semantic_verification"] as? Bool, false)
    }
    func testCorpusDoesNotReplaceNativeAndAllEvidenceSurvives() async throws {
        let fixture = SearchCoordinatorFixture()
        let coordinator = try MainSearchCoordinator(localSearch: { _ in try await Task.sleep(nanoseconds: 10_000_000); return searchFixture("app 資料") }, research: { _ in await fixture.hit("native"); return searchFixture("native 추가 자료") }, corpusSearch: { _ in searchFixture("Node Buffer 수집본") })
        let result = try object(await coordinator.search("Node Buffer 최신 자료 검색")), text = result["evidence"] as? String ?? ""
        XCTAssertTrue(text.contains("app 資料")); XCTAssertTrue(text.contains("native 추가 자료")); XCTAssertTrue(text.contains("수집본"))
        let calls = await fixture.count("native"); XCTAssertEqual(calls, 1)
    }
    func testFailedSecondaryRetainsPrimaryAndPendingChecks() async throws {
        let coordinator = try MainSearchCoordinator(localSearch: { _ in searchFixture("제품 공식 자료", extras: ["additional_check_needed": ["가격"]]) }, research: { _ in #"{"ok":false,"error":"research_timeout"}"# })
        let result = try object(await coordinator.search("제품 가격 검색"))
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertTrue((result["evidence"] as? String ?? "").contains("공식 자료")); XCTAssertTrue((result["additional_check_needed"] as? [String] ?? []).contains("가격"))
    }
    func testComplementaryEvidenceDoesNotClaimSemanticVerification() async throws {
        let coordinator = try MainSearchCoordinator(localSearch: { _ in searchFixture("제품 A 공식 자료 지원") }, research: { _ in searchFixture("제품 B 공식 자료 미지원") })
        let result = try object(await coordinator.search("제품 지원 비교 검색")), text = result["evidence"] as? String ?? ""
        XCTAssertTrue(text.contains("A 공식")); XCTAssertTrue(text.contains("B 공식")); XCTAssertEqual(result["semantic_verification"] as? Bool, false)
    }
    func testTypedReceiptsPreserveActualProviderAndCache() async throws {
        let coordinator = try MainSearchCoordinator(localSearch: { _ in searchFixture(provider: "kakao", execution: true, count: 2, extras: ["provider_status": 200, "search_status": "executed"]) }, research: { _ in searchFixture(execution: false, count: 0, extras: ["cache_hit": true, "search_status": "cache"]) })
        let result = try object(await coordinator.search("오늘 뉴스")), receipts = try XCTUnwrap(result["retrieval_receipts"] as? [[String: Any]])
        XCTAssertEqual(result["search_count"] as? Int, 2); XCTAssertEqual(receipts[0]["provider"] as? String, "kakao"); XCTAssertEqual(receipts[0]["provider_status"] as? Int, 200)
        XCTAssertEqual(receipts[1]["search_status"] as? String, "cache"); XCTAssertEqual(receipts[1]["cache_hit"] as? Bool, true)
    }
    func testUnknownAndMalformedExecutionRemainUnknownAndCountsDoNotOverflow() async throws {
        for raw in [searchFixture(), searchFixture(extras: ["search_executed": "true", "search_count": true]), searchFixture(execution: true, count: Int64.max)] {
            let coordinator = try MainSearchCoordinator(localSearch: { _ in raw }, research: { _ in searchFixture(execution: false, count: 1) })
            let result = try object(await coordinator.search("오늘 뉴스")); XCTAssertTrue(result["search_count"] is NSNull)
            if raw != searchFixture(execution: true, count: Int64.max) { XCTAssertTrue(result["search_executed"] is NSNull) }
        }
    }
    func testExactRepositorySpecialistSkipsAppNativeCorpusAndDoesNotDoubleCount() async throws {
        let fixture = SearchCoordinatorFixture()
        let other: MainSearchCoordinator.Provider = { _ in await fixture.hit("other"); return "{}" }
        let coordinator = try MainSearchCoordinator(localSearch: other, research: other, corpusSearch: other, specialistSearch: { _ in
            searchFixture("음악 만드는 AI GitHub 공개 저장소 MusicGen README 자료", execution: true, count: 1, url: "https://github.com/example/music", pages: 1)
        })
        let result = try object(await coordinator.search("음악 만드는 AI GitHub 공개 저장소"))
        XCTAssertEqual(result["provider"] as? String, "github_public"); XCTAssertEqual(result["search_count"] as? Int, 1)
        XCTAssertEqual((result["retrieval_receipts"] as? [Any])?.count, 1); let calls = await fixture.count("other"); XCTAssertEqual(calls, 0)
    }
    func testPartialSpecialistUsesFallbackAndRetainsReceipt() async throws {
        let coordinator = try MainSearchCoordinator(localSearch: { _ in searchFixture() }, research: { _ in searchFixture() }, specialistSearch: { _ in searchFixture("Partial README") })
        let result = try object(await coordinator.search("음악 만드는 AI GitHub 공개 저장소"))
        XCTAssertEqual(result["native_search_requested"] as? Bool, true); XCTAssertTrue((result["evidence"] as? String ?? "").contains("Partial README"))
        XCTAssertEqual((result["retrieval_receipts"] as? [[String: Any]])?.last?["provider"] as? String, "github_public")
    }
    func testMarketProviderIsExclusiveAndBounded() async throws {
        let fixture = SearchCoordinatorFixture()
        let other: MainSearchCoordinator.Provider = { _ in await fixture.hit("other"); return "{}" }
        let coordinator = try MainSearchCoordinator(localSearch: other, research: other, budgetMS: 50, corpusSearch: other, specialistSearch: other, marketSearch: { _ in try await fixture.slow("market") })
        let result = try object(await coordinator.search("오늘 삼성전자 주가")); XCTAssertEqual(result["error"] as? String, "tool_timeout")
        let calls = await fixture.count("other"), stopped = await fixture.didStop("market"); XCTAssertEqual(calls, 0); XCTAssertTrue(stopped)
    }
    func testAirportNativeEvidenceSurvivesDeadlineDuringPageRead() async throws {
        let fixture = SearchCoordinatorFixture()
        let coordinator = try MainSearchCoordinator(localSearch: { _ in "{}" }, research: { _ in searchFixture("인천공항 흡연 시설 안내") }, budgetMS: 100,
            readPages: { _, _ in try await fixture.slow("pages") })
        let result = try object(await coordinator.search("인천공항 흡연 시설 검색"))
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertTrue((result["evidence"] as? String ?? "").contains("인천공항"))
        XCTAssertTrue((result["additional_check_needed"] as? [String] ?? []).contains("공항 공식 시설 안내 원문 확인 필요"))
    }
    func testPageEnrichmentAndNativeRunTogether() async throws {
        let fixture = SearchCoordinatorFixture()
        let coordinator = try MainSearchCoordinator(localSearch: { _ in searchFixture("제품 비교 발췌") }, research: { _ in await fixture.hit("native"); return searchFixture("제품 보완 자료") },
            readPages: { _, _ in await fixture.hit("pages"); return searchFixture("제품 비교 원문", pages: 2) })
        let result = try object(await coordinator.search("제품 비교 검색")); XCTAssertEqual(result["page_read_count"] as? Int, 2)
        XCTAssertTrue((result["evidence"] as? String ?? "").contains("원문")); let pages = await fixture.count("pages"), native = await fixture.count("native"); XCTAssertEqual(pages, 1); XCTAssertEqual(native, 1)
    }
    func testWorkflowFailureAndWrongIdentityKeepLocalSelection() async throws {
        for wrong in [false, true] {
            let coordinator = try MainSearchCoordinator(localSearch: { _ in try await Task.sleep(nanoseconds: 10_000_000); return searchFixture() }, research: { _ in searchFixture() }, workflowPlan: { _ in
                if wrong { return .init(id: "sports-results-and-standings", topic: "sports", roles: ["standings"]) }; throw PublicSearchFailure.connection
            })
            let result = try object(await coordinator.search("낚시 채비 알려줘")), plan = try XCTUnwrap(result["search_workflow"] as? [String: Any])
            XCTAssertEqual(plan["topic"] as? String, "fishing"); XCTAssertEqual(plan["hermes_executed"] as? Bool, false); XCTAssertEqual(plan["search_executed"] as? Bool, false)
        }
    }
    func testWholeOutputBudgetIncludesFinalFieldsAndPreservesWholeNotices() async throws {
        let notice = String(repeating: "Complete public license record. ", count: 130)
        let corpus = SearchJSON.encode(["ok": true, "evidence": String(repeating: "Node public fact ", count: 800), "sources": (0..<5).map { ["title": "Node", "url": "https://example.org/c\($0)", "license": "MIT", "license_notice": notice, "attribution": "Authors", "terms_url": "https://example.org/license"] }])!
        let coordinator = try MainSearchCoordinator(localSearch: { _ in try await Task.sleep(nanoseconds: 10_000_000); return searchFixture() }, research: { _ in searchFixture() }, corpusSearch: { _ in corpus })
        let raw = try await coordinator.search("Node 最新 비교 검색"), result = try object(raw)
        XCTAssertLessThanOrEqual(raw.utf16.count, MainToolOutputBudget.maxCharacters); XCTAssertEqual(result["search_budget_ms"] as? Int, 23_000)
        XCTAssertEqual(result["corpus_used"] as? Bool, true)
        for row in result["sources"] as? [[String: Any]] ?? [] where row["license"] as? String == "MIT" { XCTAssertEqual(row["license_notice"] as? String, notice) }
    }
    func testConcurrentCallsHaveIsolatedEvidenceAndNoSharedTurnState() async throws {
        let coordinator = try MainSearchCoordinator(localSearch: { query in searchFixture(query) }, research: { _ in "{}" })
        async let a = coordinator.search("낚시 채비 알려줘"); async let b = coordinator.search("Node Buffer 검색")
        let (one, two) = try await (a,b)
        XCTAssertTrue(one.contains("낚시")); XCTAssertFalse(one.contains("Node Buffer")); XCTAssertTrue(two.contains("Node Buffer")); XCTAssertFalse(two.contains("낚시"))
    }
    func testMalformedAndThrowingProvidersReturnFailureWithoutRawError() async throws {
        let coordinator = try MainSearchCoordinator(localSearch: { _ in "invalid private payload" }, research: { _ in throw NSError(domain: "PRIVATE_PROVIDER_ERROR", code: 1) })
        let raw = try await coordinator.search("오늘 뉴스"), result = try object(raw)
        XCTAssertEqual(result["ok"] as? Bool, false); XCTAssertFalse(raw.contains("PRIVATE_PROVIDER_ERROR")); XCTAssertFalse(raw.contains("private payload"))
    }
    func testPrecancelledSearchDoesNotInvokeProvider() async throws {
        let fixture = SearchCoordinatorFixture()
        let coordinator = try MainSearchCoordinator(localSearch: { _ in await fixture.hit("app"); return "{}" }, research: { _ in "{}" })
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await coordinator.search("오늘 뉴스") }
        do { _ = try await task.value; XCTFail("ignored cancellation") } catch is CancellationError {}
        let calls = await fixture.count("app"); XCTAssertEqual(calls, 0)
    }
    func testInvalidBudgetRejected() {
        for value in [0, -1, 23_001, Int.max] { XCTAssertThrowsError(try MainSearchCoordinator(localSearch: { _ in "{}" }, research: { _ in "{}" }, budgetMS: value)) }
    }
}
