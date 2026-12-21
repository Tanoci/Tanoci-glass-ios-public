import XCTest
@testable import TanosiCore

final class MainSearchNormalizationLimitTests: XCTestCase {
    private func rows(_ count: Int, start: Int = 0) -> [[String: Any]] {
        (start..<(start + count)).map { ["url": "https://example.org/source/\($0)", "title": "Source \($0)"] }
    }
    private func normalized(_ input: [String: Any]) throws -> [String: Any] {
        try MainSearchEvidence.normalize(XCTUnwrap(SearchJSON.encode(input)), provider: "app_search", now: Date(timeIntervalSince1970: 1_791_371_400))
    }
    func testTwelveNormalSourcesRetainEvidenceAndUnknownExecution() throws {
        let result = try normalized(["ok": true, "evidence": "complete evidence", "sources": rows(12), "search_executed": NSNull()])
        XCTAssertEqual(result["source_count"] as? Int, 12); XCTAssertEqual(result["evidence"] as? String, "complete evidence")
        XCTAssertEqual(SearchJSON.boolean(result["ok"]), true)
        XCTAssertTrue(result["search_executed"] is NSNull); XCTAssertNil(result["omitted_source_count"])
    }
    func testThirteenthSourceDropsEvidenceBeforeBudgetAndClearsClaims() throws {
        let result = try normalized(["ok": true, "evidence": "facts using source thirteen", "sources": rows(13),
            "search_executed": true, "search_count": 1,
            "structured_claims": [["source_url": "https://example.org/source/0", "value_type": "string", "value": "assertion"]]])
        XCTAssertEqual(SearchJSON.boolean(result["ok"]), false)
        XCTAssertEqual(result["error"] as? String, "search_evidence_omitted")
        XCTAssertEqual(result["evidence"] as? String, ""); XCTAssertEqual(result["source_count"] as? Int, 12)
        XCTAssertEqual(result["original_source_count"] as? Int64, 13); XCTAssertEqual(result["omitted_source_count"] as? Int64, 1)
        XCTAssertTrue((result["structured_claims"] as? [Any])?.isEmpty == true)
        XCTAssertTrue((result["claim_comparison_hints"] as? [Any])?.isEmpty == true)
        XCTAssertEqual(SearchJSON.boolean(result["source_metadata_only"]), true)
        XCTAssertEqual(SearchJSON.boolean(result["search_executed"]), true); XCTAssertEqual(SearchJSON.integer(result["search_count"]), 1)
    }
    func testTwentyNewsSourcesRetainEvidence() throws {
        let result = try normalized(["ok": true, "evidence": "news evidence", "sources": rows(20), "news_digest": [String: Any]()])
        XCTAssertEqual(result["source_count"] as? Int, 20); XCTAssertEqual(result["evidence"] as? String, "news evidence")
        XCTAssertEqual(SearchJSON.boolean(result["ok"]), true)
    }
    func testTwentyFirstNewsSourceDropsWholeProse() throws {
        let result = try normalized(["ok": true, "evidence": "twenty one news facts", "sources": rows(21), "news_digest": [String: Any]()])
        XCTAssertEqual(result["source_count"] as? Int, 20); XCTAssertEqual(result["evidence"] as? String, "")
        XCTAssertEqual(SearchJSON.boolean(result["ok"]), false)
        XCTAssertEqual(result["original_source_count"] as? Int64, 21); XCTAssertEqual(result["omitted_source_count"] as? Int64, 1)
    }
    func testNonobjectNewsMarkerAndAnswerPlanDoNotRaiseProviderLimit() throws {
        for marker: Any in [true, "news", ["news"], NSNull()] {
            let result = try normalized(["ok": true, "evidence": "facts", "sources": rows(13), "news_digest": marker, "answer_plan": ["profile": "news_digest"]])
            XCTAssertEqual(result["source_count"] as? Int, 12); XCTAssertEqual(result["evidence"] as? String, "")
        }
    }
    func testDuplicatesMergeBeforeLimitAndPreserveFullLicenseNotice() throws {
        var repeated = rows(12)
        repeated.append(["url": "https://example.org/source/0", "license": "MIT", "license_notice": "Full license notice", "attribution": "Original author"])
        let result = try normalized(["ok": true, "evidence": "complete evidence", "sources": repeated])
        XCTAssertEqual(result["source_count"] as? Int, 12); XCTAssertEqual(SearchJSON.boolean(result["ok"]), true)
        let source = try XCTUnwrap(MainSearchEvidence.sources(result).first)
        XCTAssertEqual(source.licenseNotice, "Full license notice"); XCTAssertEqual(source.attribution, "Original author")
    }
    func testAllThreeBoundedCandidateArraysCountBeforeRetention() throws {
        let legacy = try XCTUnwrap(SearchJSON.encode(["sources": rows(40, start: 80)]))
        let result = try normalized(["ok": true, "sources": rows(40), "search_info": ["search_results": rows(40, start: 40)],
            "evidence": "facts\n[검색 메타데이터: 본문 전체 검증 아님]\n" + legacy])
        XCTAssertEqual(result["original_source_count"] as? Int64, 120); XCTAssertEqual(result["omitted_source_count"] as? Int64, 108)
        XCTAssertEqual(result["source_count"] as? Int, 12); XCTAssertNil(result["search_info"])
        XCTAssertEqual(result["evidence"] as? String, "")
    }
    func testRenormalizationAndRepeatedBudgetCannotRestoreOmittedEvidence() throws {
        let first = try normalized(["ok": true, "evidence": "lost evidence", "sources": rows(13)])
        let second = try normalized(first)
        let fitted = MainToolOutputBudget.fitSearch(try XCTUnwrap(SearchJSON.encode(second)))
        let third = try XCTUnwrap(SearchJSON.parse(MainToolOutputBudget.fitSearch(fitted)))
        for result in [first, second, third] {
            XCTAssertEqual(SearchJSON.integer(result["original_source_count"]), 13)
            XCTAssertEqual(SearchJSON.integer(result["omitted_source_count"]), 1)
            XCTAssertEqual(result["evidence"] as? String, "")
            XCTAssertEqual(SearchJSON.boolean(result["ok"]), false)
        }
    }
    func testDeclaredPriorOmissionSaturatesWithoutLosingCount() throws {
        let result = try normalized(["ok": true, "evidence": "facts", "sources": rows(13), "omitted_source_count": Int64.max])
        XCTAssertEqual(result["original_source_count"] as? Int64, Int64.max)
        XCTAssertEqual(result["omitted_source_count"] as? Int64, Int64.max - 12)
        let fitted = try XCTUnwrap(SearchJSON.parse(MainToolOutputBudget.fitSearch(try XCTUnwrap(SearchJSON.encode(result)))))
        XCTAssertEqual(SearchJSON.integer(fitted["original_source_count"]), Int64.max)
        XCTAssertEqual(fitted["evidence"] as? String, "")
    }
    func testDiscardedProviderBundleCannotReappearInMergedEvidence() throws {
        let large = try normalized(["ok": true, "evidence": "OMITTED_PROVIDER_FACT", "sources": rows(13)])
        let good = try normalized(["ok": true, "evidence": "retained evidence", "sources": rows(1, start: 30)])
        let result = try XCTUnwrap(SearchJSON.parse(MainSearchEvidence.merge(query: "공개 자료 검색", primary: large, secondary: good)))
        XCTAssertFalse((result["evidence"] as? String ?? "").contains("OMITTED_PROVIDER_FACT"))
        XCTAssertEqual(MainSearchEvidence.sources(result).map(\.url), ["https://example.org/source/30"])
    }
}
