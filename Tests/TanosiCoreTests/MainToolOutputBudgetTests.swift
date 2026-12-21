import Foundation
import XCTest
@testable import TanosiCore

final class MainToolOutputBudgetTests: XCTestCase {
    private func source(_ i: Int, notice: String = "Complete license notice.\nRedistribution requires preserving this notice.", title: String? = nil) -> [String: Any] {
        ["title": title ?? "Public source \(i)", "url": "https://example.org/public-\(i)", "published_at": NSNull(), "retrieved_at_ms": 1_000,
         "license": "MIT", "license_notice": notice, "terms_url": "https://example.org/terms", "attribution": "Synthetic public attribution",
         "checked_at": "2026-10-05T00:00:00Z", "expires_at_ms": 2_000]
    }
    private func search(_ sources: [[String: Any]], _ evidence: String) -> [String: Any] {
        ["ok": true, "provider": "app_native_and_corpus", "evidence": evidence, "sources": sources, "source_count": sources.count,
         "search_executed": true, "cache_hit": false, "page_read_count": 0, "corpus_coverage": "limited", "fallback_recommended": true,
         "corpus_used": true, "native_search_requested": true, "semantic_verification": false,
         "additional_check_needed": ["기준 날짜 추가 확인"], "guidance": "Regional provider guidance", "search_budget_ms": 23_000]
    }
    private func bounded(_ input: [String: Any]) throws -> [String: Any] {
        let output = MainToolOutputBudget.fitSearch(try XCTUnwrap(SearchJSON.encode(input)))
        XCTAssertLessThanOrEqual(output.utf16.count, MainToolOutputBudget.maxCharacters)
        return try XCTUnwrap(SearchJSON.parse(output))
    }
    private func preserved(_ output: [String: Any], originals: [[String: Any]], file: StaticString = #filePath, line: UInt = #line) {
        let sources = output["sources"] as? [[String: Any]] ?? []
        for actual in sources {
            let original = originals.first { $0["url"] as? String == actual["url"] as? String }
            XCTAssertNotNil(original, file: file, line: line)
            XCTAssertEqual(SearchJSON.encode(actual), original.flatMap(SearchJSON.encode), file: file, line: line)
        }
    }
    func testSmallValidSearchRemainsUncompacted() throws {
        let input = search([source(0)], "Public facts")
        let output = try bounded(input)
        XCTAssertEqual(SearchJSON.encode(input), SearchJSON.encode(output)); XCTAssertNil(output["output_compacted"])
    }
    func testBalancedCompactionKeepsBothProvidersAndCompleteNotices() throws {
        let sources = (0..<10).map { source($0) }
        let evidence = "[app_search 자료]\n" + String(repeating: "APP public facts. ", count: 800) + "\n\n[tanoci_corpus 자료]\n" + String(repeating: "CORPUS public facts. ", count: 800)
        let output = try bounded(search(sources, evidence))
        XCTAssertEqual(SearchJSON.boolean(output["ok"]), true); XCTAssertEqual(output["source_count"] as? Int, 10)
        XCTAssertEqual(SearchJSON.boolean(output["output_compacted"]), true)
        XCTAssertTrue((output["evidence"] as? String ?? "").contains("APP public")); XCTAssertTrue((output["evidence"] as? String ?? "").contains("CORPUS public"))
        XCTAssertEqual(output["corpus_coverage"] as? String, "limited"); preserved(output, originals: sources)
    }
    func testOversizedNoticesRemoveWholeSourcesAndAllUnattributableText() throws {
        let sources = (0..<12).map { source($0, notice: String(repeating: "Complete notice line.\n", count: 200)) }
        let output = try bounded(search(sources, String(repeating: "EXCLUDED_SOURCE_TEXT ", count: 900)))
        XCTAssertGreaterThan(output["omitted_source_count"] as? Int ?? 0, 0); XCTAssertEqual(output["original_source_count"] as? Int, 12)
        XCTAssertEqual(SearchJSON.boolean(output["ok"]), false); XCTAssertEqual(output["evidence"] as? String, "")
        XCTAssertEqual(SearchJSON.boolean(output["source_metadata_only"]), true); XCTAssertFalse(SearchJSON.encode(output)!.contains("EXCLUDED_SOURCE_TEXT"))
        preserved(output, originals: sources)
    }
    func testCompleteNoticeBeyondLegacyFieldCapIsNeverCut() throws {
        var original = source(0, notice: String(repeating: "Complete notice.\n", count: 320))
        original["attribution"] = String(repeating: "Contributors; ", count: 70)
        let output = try bounded(search([original], String(repeating: "Public evidence. ", count: 1800)))
        XCTAssertEqual(SearchJSON.boolean(output["ok"]), true); XCTAssertEqual(output["source_count"] as? Int, 1); preserved(output, originals: [original])
    }
    func testRegionalAndFutureMetadataRemainUnchanged() throws {
        var input = search([source(0)], String(repeating: "Public regional text. ", count: 1600))
        input["places"] = [["id": "opaque-place", "name": "Fixture cafe"]]; input["place_id"] = "opaque-place"
        input["device_location_state"] = ["permission": "precise", "coordinate_fix": "not_checked"]
        input["navigation_ready"] = false; input["distance_verified"] = false; input["location_scope"] = "neighbourhood_or_street"
        input["future_context"] = ["version": 1, "limits": ["no distance claim", "no route claim"]]
        let output = try bounded(input)
        for key in ["places", "place_id", "device_location_state", "navigation_ready", "distance_verified", "location_scope", "future_context", "guidance"] {
            XCTAssertEqual(SearchJSON.encode(["v": output[key]!]), SearchJSON.encode(["v": input[key]!]), key)
        }
        XCTAssertEqual(SearchJSON.boolean(output["ok"]), true)
    }
    func testOversizedMetadataFailsInsteadOfReturningSuccessWithoutPlaceIDs() throws {
        var input = search([source(0)], "Public facts")
        input["places"] = [["id": "opaque-place", "name": String(repeating: "N", count: 18_000)]]
        let output = try bounded(input)
        XCTAssertEqual(output["error"] as? String, "search_output_too_large"); XCTAssertEqual(SearchJSON.boolean(output["output_delivery_failed"]), true)
        XCTAssertEqual(output["evidence"] as? String, ""); XCTAssertEqual(output["corpus_coverage"] as? String, "limited")
        XCTAssertEqual(SearchJSON.boolean(output["fallback_recommended"]), true)
    }
    func testExcludedSourceStillPreservesRegionalAccuracyMetadata() throws {
        var input = search((0..<12).map { source($0, notice: String(repeating: "Full license context. ", count: 200)) }, "Private-to-excluded-source excerpt")
        input["navigation_ready"] = false; input["distance_verified"] = false; input["location_scope"] = "district_only"
        let output = try bounded(input)
        XCTAssertEqual(output["evidence"] as? String, ""); XCTAssertEqual(SearchJSON.boolean(output["ok"]), false)
        XCTAssertEqual(output["location_scope"] as? String, "district_only"); XCTAssertEqual(SearchJSON.boolean(output["distance_verified"]), false)
    }
    func testHugeWholeSourceExcludedWhileSmallSourceMetadataRetained() throws {
        let huge = source(0, title: String(repeating: "HUGE_TITLE_", count: 2000)), small = source(1)
        let output = try bounded(search([huge, small], "Excerpt from huge source"))
        XCTAssertEqual(output["source_count"] as? Int, 1); XCTAssertEqual(output["omitted_source_count"] as? Int, 1)
        XCTAssertEqual(output["evidence"] as? String, ""); preserved(output, originals: [small])
    }
    func testThirteenthSourceCannotSilentlyLeaveItsProse() throws {
        let output = try bounded(search((0..<13).map { source($0) }, "Source thirteen facts"))
        XCTAssertEqual(output["source_count"] as? Int, 12); XCTAssertEqual(output["omitted_source_count"] as? Int, 1)
        XCTAssertEqual(output["evidence"] as? String, ""); XCTAssertEqual(SearchJSON.boolean(output["ok"]), false)
    }
    func testEscapesAndSurrogatesCountAgainstSerializedLength() throws {
        let evidence = String(repeating: "public \"quoted\" \\ text\n\t\u{0} emoji 😀 ", count: 1200)
        let output = try bounded(search([source(0)], evidence)), text = output["evidence"] as? String ?? ""
        XCTAssertFalse(text.isEmpty); XCTAssertFalse(text.contains("�")); preserved(output, originals: [source(0)])
        XCTAssertLessThanOrEqual(SearchJSON.encode(output)!.utf16.count, 16_000)
    }
    func testOversizedDeviceResultDoesNotClaimActionDidNotExecuteOrAuthorizeRetry() throws {
        let raw = try XCTUnwrap(SearchJSON.encode(["ok": true, "recording_started": true, "already_executed": true, "data": String(repeating: "X", count: 20_000)]))
        let output = try XCTUnwrap(SearchJSON.parse(MainToolOutputBudget.fit(raw)))
        XCTAssertEqual(output["error"] as? String, "tool_output_too_large"); XCTAssertEqual(SearchJSON.boolean(output["side_effects_may_have_occurred"]), true)
        XCTAssertEqual(SearchJSON.boolean(output["do_not_repeat_action"]), true); XCTAssertEqual(output["execution_status"] as? String, "not_determined_by_output_budget")
        XCTAssertNil(output["recording_started"]); XCTAssertNil(output["evidence"])
    }
    func testSmallDeviceReceiptRemainsUnchanged() throws {
        let output = try XCTUnwrap(SearchJSON.parse(MainToolOutputBudget.fit(#"{"ok":true,"recording_started":true}"#)))
        XCTAssertEqual(SearchJSON.boolean(output["ok"]), true); XCTAssertEqual(SearchJSON.boolean(output["recording_started"]), true)
        XCTAssertNil(output["do_not_repeat_action"]); XCTAssertNil(output["evidence"])
    }
    func testInvalidJSONTrailingPayloadAndArrayReturnRedactedFailures() throws {
        for raw in ["not-json", #"{"ok":true} PRIVATE_TRAILING"#, "[1,2]", #"{"x":"#] {
            for search in [false, true] {
                let fitted = MainToolOutputBudget.fit(raw, isSearch: search), output = try XCTUnwrap(SearchJSON.parse(fitted))
                XCTAssertEqual(output["error"] as? String, "invalid_tool_output"); XCTAssertFalse(fitted.contains("PRIVATE_TRAILING"))
            }
        }
    }
    func testHugeSearchInputFailsClosed() throws {
        let output = try bounded(search([source(0)], String(repeating: "A", count: 300_000)))
        XCTAssertEqual(output["error"] as? String, "search_output_too_large"); XCTAssertEqual(output["source_count"] as? Int, 0)
    }
    func testExactBoundaryMeasuresWholeObject() throws {
        let overhead = try XCTUnwrap(SearchJSON.encode(["ok": true, "data": ""])).utf16.count
        let accepted = try XCTUnwrap(SearchJSON.encode(["ok": true, "data": String(repeating: "X", count: 16_000 - overhead)]))
        XCTAssertEqual(accepted.utf16.count, 16_000)
        XCTAssertEqual(SearchJSON.boolean(SearchJSON.parse(MainToolOutputBudget.fit(accepted))?["ok"]), true)
        let rejected = try XCTUnwrap(SearchJSON.encode(["ok": true, "data": String(repeating: "X", count: 16_001 - overhead)]))
        XCTAssertEqual(SearchJSON.parse(MainToolOutputBudget.fit(rejected))?["error"] as? String, "tool_output_too_large")
    }
    func testAlreadyOmittedEvidenceNeverBecomesSuccessOnSecondCompaction() throws {
        var input = search([source(0)], "must disappear"); input["evidence_omitted"] = true
        let output = try bounded(input), repeated = try bounded(output)
        XCTAssertEqual(repeated["evidence"] as? String, ""); XCTAssertEqual(SearchJSON.boolean(repeated["ok"]), false)
        XCTAssertEqual(output["omitted_source_count"] as? Int, repeated["omitted_source_count"] as? Int)
    }
    func testPreviousOmittedCountCannotBeResetBySmallerSourceArray() throws {
        var input = search([source(0)], String(repeating: "facts ", count: 4000)); input["original_source_count"] = 13
        let output = try bounded(input)
        XCTAssertEqual(output["omitted_source_count"] as? Int, 12); XCTAssertEqual(output["evidence"] as? String, "")
    }
    func testOversizedNonEvidencePlaceReceiptIsNotSilentlyRewritten() throws {
        let input: [String: Any] = ["ok": true, "places": [["id": "opaque", "name": String(repeating: "x", count: 20_000)]]]
        let output = try bounded(input)
        XCTAssertEqual(output["error"] as? String, "tool_output_too_large"); XCTAssertNil(output["evidence"])
        XCTAssertEqual(SearchJSON.boolean(output["side_effects_may_have_occurred"]), true)
    }
    func testSmallResultCannotHideEarlierOmissionReceipt() throws {
        for field in ["original_source_count", "omitted_source_count"] {
            var input = search([source(0)], "Unattributable facts"); input[field] = 2
            let output = try bounded(input)
            XCTAssertEqual(output["evidence"] as? String, "", field); XCTAssertEqual(SearchJSON.boolean(output["ok"]), false)
            XCTAssertGreaterThan(output["omitted_source_count"] as? Int ?? 0, 0)
        }
    }
}
