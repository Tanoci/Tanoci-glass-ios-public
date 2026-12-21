import Foundation
import XCTest
@testable import TanosiCore

final class MainSearchEvidenceTests: XCTestCase {
    private let node = "https://nodejs.org/download/release/v22.20.0/docs/api/buffer.html"
    private let terms = "https://github.com/nodejs/node/blob/v22.20.0/LICENSE"
    private let now = Date(timeIntervalSince1970: 1_791_371_400)
    private func normalized(_ value: [String: Any], provider: String = "app_search") throws -> [String: Any] {
        try MainSearchEvidence.normalize(XCTUnwrap(SearchJSON.encode(value)), provider: provider, now: now)
    }
    private func result(_ evidence: String, sources: [MainSearchSource], provider: String = "app_search") -> [String: Any] {
        ["ok": true, "evidence": evidence, "sources": sources.map(\.json), "provider": provider]
    }
    func testReviewedRegistryHasExactImportedFamiliesAndMetadata() {
        XCTAssertEqual(ReviewedPublicSources.sources.count, 83)
        XCTAssertEqual(ReviewedPublicSources.availableInterests, ["tech", "arts", "news"])
        XCTAssertEqual(ReviewedPublicSources.source(node)?.license, "MIT")
        XCTAssertEqual(ReviewedPublicSources.source(node)?.termsURL, terms)
        XCTAssertEqual(ReviewedPublicSources.source(node)?.ttlMS, 604_800_000)
        XCTAssertEqual(ReviewedPublicSources.sources.values.filter { $0.license == "KOGL-1" }.count, 3)
        for (url, source) in ReviewedPublicSources.sources {
            XCTAssertEqual(PublicSearchText.publicURL(url), url); XCTAssertNotNil(PublicSearchText.publicURL(source.termsURL))
        }
        XCTAssertNil(ReviewedPublicSources.source(node + "?different=1"))
        XCTAssertNil(ReviewedPublicSources.source(node.replacingOccurrences(of: "nodejs.org", with: "nodejs.org.evil.org")))
    }
    func testCacheReturnDoesNotInventFreshRetrieval() throws {
        let value = try normalized(["cache_hit": true, "search_executed": false, "sources": [["url": "https://example.org/a", "retrieved_at_ms": 1_234_567_890_000]]])
        XCTAssertTrue(value["retrieved_at"] is NSNull); XCTAssertNotNil(value["returned_at"] as? String)
        XCTAssertEqual(MainSearchEvidence.sources(value).first?.retrievedAtMS, 1_234_567_890_000)
    }
    func testKnownRetrievalPreservedUnknownAndNumericBooleansNotInvented() throws {
        let known = try normalized(["cache_hit": true, "retrieved_at": "2026-09-30T01:00:00Z"])
        XCTAssertEqual(known["retrieved_at"] as? String, "2026-09-30T01:00:00Z")
        XCTAssertTrue(try normalized([:])["retrieved_at"] is NSNull)
        XCTAssertTrue(try normalized(["search_executed": 1])["retrieved_at"] is NSNull)
        XCTAssertTrue(try normalized(["search_executed": "true"])["retrieved_at"] is NSNull)
        XCTAssertEqual(try normalized(["search_executed": true])["retrieved_at"] as? String, ISO8601DateFormatter().string(from: now))
    }
    func testNativeShapeDeduplicatesRetainingFirstTitle() {
        let value: [String: Any] = ["search_info": ["search_results": [["url": node, "title": "공식 문서"], ["url": node, "title": "중복"]]]]
        XCTAssertEqual(MainSearchEvidence.sources(value).count, 1); XCTAssertEqual(MainSearchEvidence.sources(value).first?.title, "공식 문서")
    }
    func testUnsafeLinksExcludedAndOmissionMarked() throws {
        let value = try normalized(["ok": true, "evidence": "Unattributable text", "sources": [["url": "javascript:alert(1)"], ["url": "https://127.0.0.1/a"], ["url": "https://example.org/?api_key=x"], ["url": "https://user:pass@example.org/"]]])
        XCTAssertTrue(MainSearchEvidence.sources(value).isEmpty); XCTAssertEqual(SearchJSON.boolean(value["evidence_omitted"]), true)
        let fitted = try XCTUnwrap(SearchJSON.parse(MainToolOutputBudget.fitSearch(XCTUnwrap(SearchJSON.encode(value)))))
        XCTAssertEqual(SearchJSON.boolean(fitted["ok"]), false); XCTAssertEqual(fitted["evidence"] as? String, "")
    }
    func testLegacyMetadataOnlyAcceptedFromExplicitAppAdapter() throws {
        let raw: [String: Any] = ["evidence": "요약\n[검색 메타데이터: 본문 전체 검증 아님]\n{\"sources\":[{\"url\":\"https://example.org/a\",\"published_at\":\"2026-10-01\"}]}"]
        XCTAssertTrue(MainSearchEvidence.sources(raw).isEmpty)
        let accepted = try normalized(raw)
        XCTAssertEqual(MainSearchEvidence.sources(accepted).first?.title, "example.org")
        XCTAssertEqual(MainSearchEvidence.sources(accepted).first?.publishedAt, "2026-10-01")
        XCTAssertTrue(MainSearchEvidence.sources(try normalized(raw, provider: "qwen_native_search")).isEmpty)
    }
    func testSourcesCannotInventSearchExecutionReceipt() throws {
        let value = try normalized(["ok": true, "sources": [["url": node]]])
        XCTAssertNil(value["search_executed"]); XCTAssertEqual(value["source_count"] as? Int, 1)
        XCTAssertNil(value["search_count"])
    }
    func testFullNoticeAndAttributionSurviveNormalizationAndDuplicateMerge() throws {
        let notice = String(repeating: "Full license notice\n", count: 300), attribution = String(repeating: "Contributors; ", count: 100)
        let licensed = MainSearchSource(title: "Node 문서", url: node, license: "MIT", termsURL: terms, attribution: attribution, licenseNotice: notice, checkedAt: "2026-10-05T00:00:00Z", expiresAtMS: 1_791_159_000_000)
        let value = try normalized(["sources": [["title": "먼저 검색한 제목", "url": node], licensed.json]])
        let source = try XCTUnwrap(MainSearchEvidence.sources(value).first)
        XCTAssertEqual(source.title, "먼저 검색한 제목"); XCTAssertEqual(source.licenseNotice, notice); XCTAssertEqual(source.attribution, attribution)
        XCTAssertEqual(source.termsURL, terms); XCTAssertEqual(source.expiresAtMS, licensed.expiresAtMS)
    }
    func testLaterThinLicensedDuplicateCannotEraseEarlierNotice() {
        let first = MainSearchSource(title: "first", url: node, license: "MIT", termsURL: terms, attribution: "authors", licenseNotice: "complete notice")
        let second = MainSearchSource(title: "second", url: node, license: "MIT")
        let merged = MainSearchEvidence.mergeSources([first, second])
        XCTAssertEqual(merged.first?.licenseNotice, "complete notice"); XCTAssertEqual(merged.first?.termsURL, terms)
        XCTAssertEqual(merged.first?.attribution, "authors"); XCTAssertEqual(merged.first?.title, "first")
    }
    func testDifferentFullNoticesAreBothRetained() {
        let a = MainSearchSource(title: "a", url: node, license: "MIT", licenseNotice: "full notice A")
        let b = MainSearchSource(title: "b", url: node, license: "MIT", licenseNotice: "full notice B")
        XCTAssertEqual(MainSearchEvidence.mergeSources([a, b]).first?.licenseNotice, "full notice A\n\nfull notice B")
        XCTAssertEqual(MainSearchEvidence.mergeSources([a, a]).first?.licenseNotice, "full notice A")
    }
    func testUnlicensedLaterDuplicateDoesNotEraseCorpusAttribution() {
        let first = MainSearchSource(title: "corpus", url: node, license: "MIT", licenseNotice: "notice")
        XCTAssertEqual(MainSearchEvidence.mergeSources([first, .init(title: "native", url: node)]).first, first)
    }
    func testFixedKoreanPublicationDatesOverrideProviderClaims() {
        for (url, reviewed) in ReviewedPublicSources.sources where reviewed.license == "KOGL-1" {
            let rows: [[String: Any]] = [["url": url, "title": "먼저 찾은 제목", "published_at": "2026-10-07"], ["url": url, "license": reviewed.license, "terms_url": reviewed.termsURL, "published_at": "2026-10-06"]]
            let source = MainSearchEvidence.sources(["sources": rows]).first
            XCTAssertEqual(source?.publishedAt, reviewed.publishedAt); XCTAssertEqual(source?.license, "KOGL-1"); XCTAssertEqual(source?.title, "먼저 찾은 제목")
        }
    }
    func testUnregisteredLicenseAndCredentialTermsAreNotAccepted() {
        let unknown = MainSearchEvidence.sources(["sources": [["url": "https://example.org/a", "license": "KOGL-1", "terms_url": "https://www.kogl.or.kr/info/licenseType1.do"]]])
        XCTAssertNil(unknown.first?.license)
        let source = MainSearchEvidence.sources(["sources": [["url": node, "license": "MIT", "terms_url": "https://example.org/?%74oken=secret", "license_notice": "full notice"]]]).first
        XCTAssertNil(source?.termsURL); XCTAssertEqual(source?.licenseNotice, "full notice")
    }
    func testInvalidDatesAndBooleanIntegersStayAbsent() {
        let source = MainSearchEvidence.sources(["sources": [["url": node, "checked_at": "yesterday", "retrieved_at_ms": true, "expires_at_ms": "100", "published_at": "today"]]]).first
        XCTAssertNil(source?.checkedAt); XCTAssertNil(source?.retrievedAtMS); XCTAssertNil(source?.expiresAtMS); XCTAssertNil(source?.publishedAt)
    }
    func testCandidateCapMarksOmissionRatherThanLeavingUnattributedProse() throws {
        let rows = (1...41).map { ["url": "https://example.org/\($0)"] }
        let value = try normalized(["ok": true, "evidence": "Source 41 facts", "sources": rows])
        XCTAssertEqual(MainSearchEvidence.sources(value).count, 12)
        XCTAssertEqual(value["original_source_count"] as? Int64, 40)
        XCTAssertEqual(value["omitted_source_count"] as? Int64, 28)
        XCTAssertEqual(value["evidence"] as? String, "")
        XCTAssertEqual(SearchJSON.boolean(value["evidence_omitted"]), true)
    }
    func testLicensedSourcePrioritizedButThirteenthSourceDropsAllProse() throws {
        let plain = result("plain facts", sources: (1...12).map { .init(title: "plain", url: "https://example.org/\($0)") })
        let licensed = result("licensed facts", sources: [.init(title: "node", url: node, license: "MIT", licenseNotice: "notice")], provider: "tanoci_corpus")
        let output = try XCTUnwrap(SearchJSON.parse(MainSearchEvidence.merge(query: "Node Buffer 검색", primary: plain, secondary: licensed)))
        XCTAssertEqual((output["sources"] as? [[String: Any]])?.first?["license"] as? String, "MIT")
        XCTAssertEqual(output["source_count"] as? Int, 12); XCTAssertEqual(output["omitted_source_count"] as? Int, 1)
        XCTAssertEqual(output["evidence"] as? String, ""); XCTAssertEqual(SearchJSON.boolean(output["ok"]), false)
    }
    func testProviderIdentityAndLimitedCoverageRemainExplicit() throws {
        let a = result("music generation", sources: [.init(title: "public", url: "https://example.org/a")])
        let b = result("music generation", sources: [.init(title: "repo", url: "https://github.com/example/music")], provider: "github_public")
        var output = try XCTUnwrap(SearchJSON.parse(MainSearchEvidence.merge(query: "GitHub music generation", primary: a, secondary: b)))
        XCTAssertEqual(output["provider"] as? String, "app_and_github"); XCTAssertEqual(SearchJSON.boolean(output["semantic_verification"]), false)
        var corpus = b; corpus["provider"] = "tanoci_corpus"
        output = try XCTUnwrap(SearchJSON.parse(MainSearchEvidence.merge(query: "music generation", primary: a, secondary: corpus)))
        XCTAssertEqual(output["corpus_coverage"] as? String, "limited"); XCTAssertEqual(SearchJSON.boolean(output["fallback_recommended"]), true)
    }
    func testUnknownExecutionAndCountsRemainUnknownWhenMerged() throws {
        var a = result("자료", sources: [.init(title: "public", url: node)]), b = a
        a["search_executed"] = false; a["search_count"] = 0
        var output = try XCTUnwrap(SearchJSON.parse(MainSearchEvidence.merge(query: "자료", primary: a, secondary: b)))
        XCTAssertTrue(output["search_executed"] is NSNull); XCTAssertTrue(output["search_count"] is NSNull)
        b["search_executed"] = true; b["search_count"] = 2
        output = try XCTUnwrap(SearchJSON.parse(MainSearchEvidence.merge(query: "자료", primary: a, secondary: b)))
        XCTAssertEqual(SearchJSON.boolean(output["search_executed"]), true); XCTAssertEqual(output["search_count"] as? Int, 2)
        b["search_count"] = Int64.max; a["search_count"] = 1
        output = try XCTUnwrap(SearchJSON.parse(MainSearchEvidence.merge(query: "자료", primary: a, secondary: b)))
        XCTAssertTrue(output["search_count"] is NSNull)
    }
    func testFootballAnnotationPreservesOriginalRetrievalFactsAndSources() {
        var value = result("EPL 경기 일정", sources: [.init(title: "league", url: "https://www.premierleague.com/en/tables")])
        value["search_executed"] = false; value["cache_hit"] = true; value["search_count"] = 0
        let annotated = MainSearchEvidence.annotate(query: "EPL 순위", result: value)
        XCTAssertEqual(annotated["error"] as? String, "football_table_unverified"); XCTAssertEqual(SearchJSON.boolean(annotated["ok"]), false)
        XCTAssertEqual(SearchJSON.boolean(annotated["search_executed"]), false); XCTAssertEqual(annotated["search_count"] as? Int, 0)
        XCTAssertEqual(MainSearchEvidence.sources(annotated).count, 1)
    }
    func testAllFailedProvidersCannotBecomeSuccessfulMerge() throws {
        let output = try XCTUnwrap(SearchJSON.parse(MainSearchEvidence.merge(query: "자료", primary: ["ok": false, "error": "primary_timeout"], secondary: ["ok": false])))
        XCTAssertEqual(SearchJSON.boolean(output["ok"]), false); XCTAssertEqual(output["error"] as? String, "primary_timeout")
    }
    func testInvalidRawAndOversizedRawCannotNormalize() {
        for raw in ["[]", "{} trailing", "{", String(repeating: "x", count: 256_001)] { XCTAssertThrowsError(try MainSearchEvidence.normalize(raw, provider: "app_search")) }
    }
    func testRawSourceMetadataCannotReintroduceRejectedTermsOrDates() throws {
        let source: [String: Any] = ["url": node, "terms_url": "https://example.org/?token=SYNTHETIC_SECRET"]
        let metadata = try XCTUnwrap(SearchJSON.encode(["sources": [source]]))
        let output = try normalized(["evidence": "본문 근거\n[검색 메타데이터: 본문 전체 검증 아님]\n" + metadata, "search_info": ["search_results": [source]]])
        XCTAssertNil(output["search_info"]); XCTAssertEqual(output["evidence"] as? String, "본문 근거")
        XCTAssertFalse(SearchJSON.encode(output)!.contains("SYNTHETIC_SECRET")); XCTAssertEqual(MainSearchEvidence.sources(output).count, 1)
    }
}
