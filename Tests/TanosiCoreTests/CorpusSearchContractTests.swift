import Foundation
import XCTest
@testable import TanosiCore

final class CorpusSearchContractTests: XCTestCase {
    private let now: Int64 = 1_791_158_400_000
    private let token = "s1.synthetic_test_token_1234567890"
    private let root = "https://nodejs.org/download/release/v22.20.0/docs/api/"
    private let body = "Buffer.from shares memory with an ArrayBuffer. Buffer.alloc creates zero-filled memory. Buffer slice and subarray share memory; Buffer.from(buffer) copies data."
    private func instant(_ value: Int64) -> String { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(value) / 1000)) }
    private func document() -> [String: Any] {
        ["title": "Node.js Buffer v22.20.0", "url": root + "buffer.html", "text": body, "sector": "tech",
         "checkedAt": instant(now - 1_000), "expiresAt": now + 60_000, "license": "MIT",
         "termsUrl": "https://github.com/nodejs/node/blob/v22.20.0/LICENSE", "attribution": "Node.js contributors.", "licenseNotice": CorpusSearchContract.nodeMITNotice]
    }
    private func news(_ id: String = "129413") -> [String: Any] {
        var row = document()
        row["url"] = "https://www.mois.go.kr/frt/bbs/type010/commonSelectBoardArticle.do?bbsId=BBSMSTR_000000000008&nttId=\(id)"
        row["title"] = "행정안전부 " + (id == "129351" ? "인공지능 직접개발" : id == "129169" ? "클라우드 총조사" : "물가 안정") + " 보도자료"
        row["text"] = "고정 날짜 보도자료 발췌"; row["sector"] = "news"; row["license"] = "KOGL-1"; row["termsUrl"] = "https://www.kogl.or.kr/info/licenseType1.do"; row["attribution"] = "행정안전부"; row.removeValue(forKey: "licenseNotice")
        return row
    }
    private func art() -> [String: Any] {
        var row = document(); row["url"] = "https://collectionapi.metmuseum.org/public/collection/v1/objects/45734"
        row["sector"] = "arts"; row["license"] = "CC0-1.0"; row["termsUrl"] = "https://www.metmuseum.org/policies/terms-and-conditions"
        row["title"] = "Quail and Millet"; row["text"] = "title: Quail and Millet\nartistDisplayName: Kiyohara Yukinobu\nobjectDate: late 17th century\nmedium: Ink and color on silk"
        row.removeValue(forKey: "licenseNotice"); return row
    }
    private func response(_ rows: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "provider": "tanoci-corpus", "coverage": "limited", "fallbackRecommended": true, "results": rows])
    }
    private func access(expires: Int64? = nil, token: String? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["token": token ?? self.token, "expiresAt": expires ?? now + 600_000])
    }
    private func matches(_ query: String, page: String = "buffer.html", title: String = "Node.js Buffer v22.20.0", text: String? = nil) -> Bool {
        CorpusQueryRelevance.matches(query: query, url: root + page, title: title, text: text ?? body)
    }
    func testOnlyExactFixedEndpointOrDisabledConfigurationAllowed() {
        XCTAssertTrue(CorpusSearchContract.endpointAllowed("")); XCTAssertTrue(CorpusSearchContract.endpointAllowed(CorpusSearchContract.baseURL))
        for url in ["http://z4hyloa05u6axs-8000.proxy.runpod.net", CorpusSearchContract.baseURL + "/", CorpusSearchContract.baseURL + ":443", "https://user@z4hyloa05u6axs-8000.proxy.runpod.net", "https://example.org", "https://z4hy1oa05u6axs-8000.proxy.runpod.net"] { XCTAssertFalse(CorpusSearchContract.endpointAllowed(url), url) }
    }
    func testCorpusReceiptPreservesCollectedTimeAndCompleteNotice() throws {
        let result = try CorpusSearchContract.evidence(response([document()]), nowMS: now)
        XCTAssertEqual(SearchJSON.boolean(result["ok"]), true); XCTAssertEqual(SearchJSON.boolean(result["cache_hit"]), true)
        XCTAssertEqual(SearchJSON.boolean(result["fallback_recommended"]), true); XCTAssertEqual(SearchJSON.boolean(result["semantic_verification"]), false)
        let normalized = try MainSearchEvidence.normalize(XCTUnwrap(SearchJSON.encode(result)), provider: "tanoci_corpus")
        XCTAssertTrue(normalized["retrieved_at"] is NSNull)
        let source = try XCTUnwrap(MainSearchEvidence.sources(normalized).first)
        XCTAssertEqual(source.retrievedAtMS, now - 1_000)
        XCTAssertEqual(source.licenseNotice, PublicSearchText.clean(CorpusSearchContract.nodeMITNotice, limit: 4096))
        XCTAssertTrue((result["evidence"] as? String ?? "").contains("실시간 재조회 아님"))
    }
    func testRegisteredArtworkMetadataAcceptedButUnknownObjectRejected() throws {
        let output = try CorpusSearchContract.evidence(response([art()]), nowMS: now)
        XCTAssertEqual(SearchJSON.boolean(output["ok"]), true)
        var bad = art(); bad["url"] = "https://collectionapi.metmuseum.org/public/collection/v1/objects/1"
        XCTAssertThrowsError(try CorpusSearchContract.evidence(response([bad]), nowMS: now))
    }
    func testPathQueryFragmentVersionAndSectorCannotWidenRegistry() throws {
        let url = root + "buffer.html"
        for variant in [url + "?key=secret", url + "#part", url.replacingOccurrences(of: "v22.20.0", with: "latest"), root + "unknown.html", "https://127.0.0.1/a", "https://nodejs.org.example.org/a"] {
            var bad = document(); bad["url"] = variant
            XCTAssertThrowsError(try CorpusSearchContract.evidence(response([bad]), nowMS: now), variant)
        }
        var bad = document(); bad["sector"] = "news"; XCTAssertThrowsError(try CorpusSearchContract.evidence(response([bad]), nowMS: now))
    }
    func testWrongLicenseTermsAndIncompleteMITNoticeRejected() throws {
        for (field, value) in [("license", "CC0-1.0"), ("termsUrl", "https://example.org/terms"), ("licenseNotice", "Permission is hereby granted. THE SOFTWARE IS PROVIDED")] {
            var bad = document(); bad[field] = value; XCTAssertThrowsError(try CorpusSearchContract.evidence(response([bad]), nowMS: now))
        }
        var missing = document(); missing.removeValue(forKey: "licenseNotice")
        XCTAssertThrowsError(try CorpusSearchContract.evidence(response([missing]), nowMS: now))
        var whitespace = document(); whitespace["licenseNotice"] = CorpusSearchContract.nodeMITNotice.replacingOccurrences(of: "\n", with: "  ")
        XCTAssertEqual(SearchJSON.boolean(try CorpusSearchContract.evidence(response([whitespace]), nowMS: now)["ok"]), true)
    }
    func testExpiredFutureAndOverlongLifetimesRejected() throws {
        for (key, value) in [("expiresAt", now as Any), ("checkedAt", instant(now + 600_000) as Any), ("expiresAt", now + 8 * 86_400_000 as Any), ("checkedAt", "1969-12-31T23:59:59Z" as Any)] {
            var bad = document(); bad[key] = value; XCTAssertThrowsError(try CorpusSearchContract.evidence(response([bad]), nowMS: now))
        }
    }
    func testStrictCountByteAndIntegerTokenBoundaries() throws {
        XCTAssertThrowsError(try CorpusSearchContract.evidence(response(Array(repeating: document(), count: 6)), nowMS: now))
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: response([document()])) as? [String: Any])
        envelope["padding"] = String(repeating: "한", count: 30_000)
        XCTAssertThrowsError(try CorpusSearchContract.evidence(JSONSerialization.data(withJSONObject: envelope), nowMS: now))
        let raw = try XCTUnwrap(String(data: response([document()]), encoding: .utf8))
        for token in ["1.0", "true", "\"1\""] {
            let changed = raw.replacingOccurrences(of: #""schemaVersion":1"#, with: "\"schemaVersion\":" + token)
            XCTAssertNotEqual(changed, raw); XCTAssertThrowsError(try CorpusSearchContract.evidence(Data(changed.utf8), nowMS: now), token)
        }
        for value: Any in [String(now + 60_000), true, NSNull()] {
            var bad = document(); bad["expiresAt"] = value; XCTAssertThrowsError(try CorpusSearchContract.evidence(response([bad]), nowMS: now))
        }
    }
    func testDuplicateAndMalformedRowsRejectedBeforeRelevance() throws {
        XCTAssertThrowsError(try CorpusSearchContract.evidence(response([document(), document()]), nowMS: now, query: "unrelated"))
        var bad = document(); bad["attribution"] = 42
        XCTAssertThrowsError(try CorpusSearchContract.evidence(response([bad]), nowMS: now, query: "GitHub Hermes README"))
        var unknown = document(); unknown["license"] = "wrong"
        XCTAssertThrowsError(try CorpusSearchContract.evidence(response([unknown]), nowMS: now, query: "GitHub Hermes README"))
    }
    func testRequiredTextAndControlCharactersAreStrict() throws {
        for (field, value) in [("title", " "), ("text", String(repeating: "가", count: 1201)), ("url", " " + root + "buffer.html"), ("license", "MIT\n"), ("checkedAt", "not-a-date"), ("attribution", "<b></b>")] {
            var bad = document(); bad[field] = value; XCTAssertThrowsError(try CorpusSearchContract.evidence(response([bad]), nowMS: now), field)
        }
    }
    func testDatedKoreanSourcesUseFixedPublicationAndShortTTL() throws {
        for (id, date) in [("129413", "2026-09-10"), ("129351", "2026-09-08"), ("129169", "2026-09-01")] {
            let result = try CorpusSearchContract.evidence(response([news(id)]), nowMS: now)
            XCTAssertEqual(MainSearchEvidence.sources(result).first?.publishedAt, date)
            XCTAssertTrue((result["evidence"] as? String ?? "").contains("오늘 뉴스나 현재 물가가 아님"))
        }
        var long = news(); long["expiresAt"] = now + 86_400_001
        XCTAssertThrowsError(try CorpusSearchContract.evidence(response([long]), nowMS: now))
        XCTAssertThrowsError(try CorpusSearchContract.evidence(response([news("129414")]), nowMS: now))
    }
    func testLeaseExpiryTokenAndRedactedDescription() throws {
        for expires in [now + 5_000, now + 1_000, now + 900_001] { XCTAssertThrowsError(try CorpusSearchContract.lease(access(expires: expires), nowMS: now)) }
        for value in ["operator-secret", "S1.synthetic_test_token_1234567890", "s1.short", token + "\n"] { XCTAssertThrowsError(try CorpusSearchContract.lease(access(token: value), nowMS: now)) }
        let lease = try CorpusSearchContract.lease(access(), nowMS: now)
        XCTAssertEqual(lease.token, token); XCTAssertFalse(String(describing: lease).contains(token)); XCTAssertFalse(String(reflecting: lease).contains(token))
        XCTAssertNoThrow(try CorpusSearchContract.lease(access(expires: now + 900_000), nowMS: now))
    }
    func testInvalidClocksAndLeaseByteTypesDoNotOverflowOrAuthorize() throws {
        for clock: Int64 in [-1, Int64.max] {
            XCTAssertThrowsError(try CorpusSearchContract.lease(access(), nowMS: clock))
            XCTAssertThrowsError(try CorpusSearchContract.evidence(response([document()]), nowMS: clock))
        }
        XCTAssertThrowsError(try CorpusSearchContract.lease(Data(String(repeating: "x", count: 8193).utf8), nowMS: now))
        for value: Any in [true, String(now + 60_000), NSNull()] {
            let data = try JSONSerialization.data(withJSONObject: ["token": token, "expiresAt": value])
            XCTAssertThrowsError(try CorpusSearchContract.lease(data, nowMS: now))
        }
    }
    func testEnvelopeProviderCoverageAndBooleanAreStrict() throws {
        for (key, value) in [("provider", "other" as Any), ("coverage", "complete" as Any), ("fallbackRecommended", 1 as Any), ("results", "[]" as Any)] {
            var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: response([document()])) as? [String: Any]); raw[key] = value
            XCTAssertThrowsError(try CorpusSearchContract.evidence(JSONSerialization.data(withJSONObject: raw), nowMS: now))
        }
        XCTAssertThrowsError(try CorpusSearchContract.evidence(Data("{} extra".utf8), nowMS: now))
    }
    func testEmptyCorpusHasNoSourcesAndStillRequiresFallback() throws {
        let result = try CorpusSearchContract.evidence(response([]), nowMS: now, query: "Node Buffer")
        XCTAssertEqual(SearchJSON.boolean(result["ok"]), false); XCTAssertEqual(result["source_count"] as? Int, 0)
        XCTAssertEqual(result["error"] as? String, "corpus_no_results"); XCTAssertEqual(SearchJSON.boolean(result["fallback_recommended"]), true)
    }
    func testGithubProjectIsNotIncidentalNodeManualText() {
        let unrelated = "HTTPS documentation mentions GitHub, Hermes, an agent and README."
        for q in ["GitHub Hermes agent README", "깃허브 헤르메스 에이전트 README 검색", "Node.js Buffer GitHub Hermes agent README", "GitHub HTTPS agent fishing repo"] {
            XCTAssertFalse(matches(q, page: "https.html", title: "HTTPS | Node.js", text: unrelated), q)
            XCTAssertFalse(matches(q, text: body + unrelated), q)
        }
    }
    func testUnrelatedCommonWordsCannotBecomeCorpusSources() {
        for q in ["오늘 스포츠 뉴스", "sports fishing hobbies", "fishing buffer technique", "Node.js Buffer 낚시 추천", "음악 agent", "GitHub access", "agent", "README", "API 문서 검색", "Node.js 설명해줘"] { XCTAssertFalse(matches(q, text: body + " sports fishing music agent README API GitHub"), q) }
    }
    func testNodeSubjectAndEveryRequestedFacetMustMatch() {
        for q in ["Node.js Buffer slice 검색", "Node.js v22.20.0 Buffer slice subarray 차이 설명해줘", "Node.js Buffer 메모리 공유 설명해줘", "버퍼 복사 설명해줘", "Buffer.from 설명해줘", "Node.js Buffer.alloc 초기화 설명해줘"] { XCTAssertTrue(matches(q), q) }
        for q in ["Node.js Buffer.allocUnsafe 초기화 설명", "Node.js Buffer 성능 비교", "Node.js Buffer Bitcoin explain", "Node.js Buffer 바다수온 분석"] { XCTAssertFalse(matches(q), q) }
        XCTAssertFalse(matches("Node.js Buffer 메모리 공유", text: "Buffer copies data into a new memory region."))
        XCTAssertFalse(matches("Node.js Buffer.from", text: "Buffer allocation and memory sharing overview."))
    }
    func testWrongPageAndPinnedVersionMismatchCannotBeHiddenInSnippet() {
        XCTAssertFalse(matches("Node.js Buffer slice", page: "https.html", title: "HTTPS", text: "HTTPS mentions Buffer slice."))
        for q in ["Node.js v24 Buffer slice", "Node.js 22 버전 Buffer", "Node.js latest Buffer", "Node.js 현재 Buffer"] { XCTAssertFalse(matches(q), q) }
        XCTAssertTrue(matches("Node.js fs.readFile 읽기 설명해줘", page: "fs.html", title: "File system", text: "fs.readFile reads a file asynchronously."))
        XCTAssertTrue(matches("Node.js node:test 실행 명령", page: "test.html", title: "Test runner", text: "node:test is the test runner; run with node --test command."))
    }
    func testArtworkNeedsSpecificTitleArtistOrObjectAndMatchingFacet() {
        let row = art(), url = row["url"] as! String, title = row["title"] as! String, text = row["text"] as! String
        for q in ["Quail and Millet 설명해줘", "Met 45734 메타데이터 알려줘", "키요하라 유키노부 작품 정보"] { XCTAssertTrue(CorpusQueryRelevance.matches(query: q, url: url, title: title, text: text), q) }
        for q in ["Hokusai Great Wave 설명해줘", "Quail and Millet GitHub access", "Met 45734 스포츠 뉴스", "그림 작가 알려줘", "Quail and Millet 오늘 가격"] { XCTAssertFalse(CorpusQueryRelevance.matches(query: q, url: url, title: title, text: text), q) }
    }
    func testArtistIdentitySurvivesContractCleaningOfMetadataLines() throws {
        let result = try CorpusSearchContract.evidence(response([art()]), nowMS: now, query: "키요하라 유키노부 작품 정보")
        XCTAssertEqual(SearchJSON.boolean(result["ok"]), true); XCTAssertEqual(result["source_count"] as? Int, 1)
        XCTAssertTrue((result["evidence"] as? String ?? "").contains("artistDisplayName: Kiyohara Yukinobu\nobjectDate:"))
    }
    func testFixedAnnouncementNeedsExactTopicDateWithoutForeignCondition() {
        let row = news("129351"), url = row["url"] as! String
        XCTAssertTrue(CorpusQueryRelevance.matches(query: "2026-09-08 행안부 인공지능 직접개발 보도자료 요약해줘", url: url, title: "행정안전부 인공지능 직접개발", text: "발표 내용"))
        for q in ["인공지능 설명해줘", "2026-09-09 행안부 인공지능 직접개발 보도자료 요약", "2025년 행안부 인공지능 직접개발 보도자료 요약", "행안부 인공지능 직접개발 공항 흡연실", "오늘 행안부 인공지능 직접개발 뉴스", "행안부 인공지능 직접개발 GitHub README"] {
            XCTAssertFalse(CorpusQueryRelevance.matches(query: q, url: url, title: "행정안전부 인공지능 직접개발", text: "발표 내용"), q)
        }
    }
    func testQueryAwareContractExcludesStructurallyValidButIrrelevantRows() throws {
        var row = document(); row["url"] = root + "https.html"; row["text"] = "HTTPS agent GitHub Hermes README"
        XCTAssertEqual(SearchJSON.boolean(try CorpusSearchContract.evidence(response([row]), nowMS: now)["ok"]), true)
        let result = try CorpusSearchContract.evidence(response([row]), nowMS: now, query: "GitHub Hermes agent README")
        XCTAssertEqual(SearchJSON.boolean(result["ok"]), false); XCTAssertEqual(result["source_count"] as? Int, 0)
        XCTAssertFalse((result["evidence"] as? String ?? "").contains("HTTPS agent"))
    }
    func testMixedRowsCountOnlyRelevantSourceAndKeepFallbackRequirement() throws {
        var unrelated = document(); unrelated["url"] = root + "https.html"; unrelated["text"] = "HTTPS mentions Buffer slice"
        let result = try CorpusSearchContract.evidence(response([document(), unrelated]), nowMS: now, query: "Node.js Buffer slice 검색")
        XCTAssertEqual(result["source_count"] as? Int, 1); XCTAssertEqual(MainSearchEvidence.sources(result).first?.url, root + "buffer.html")
        XCTAssertEqual(SearchJSON.boolean(result["fallback_recommended"]), true)
    }
    func testUnicodeNormalizationAndUnknownQueryBounds() {
        XCTAssertTrue(matches("Ｎｏｄｅ．ｊｓ Ｂｕｆｆｅｒ slice 검색"))
        for q in ["", "  ", String(repeating: "a", count: 601)] { XCTAssertFalse(matches(q)) }
        XCTAssertFalse(CorpusQueryRelevance.matches(query: "Buffer slice", url: "https://example.org/buffer.html", title: "Buffer", text: body))
    }
}
