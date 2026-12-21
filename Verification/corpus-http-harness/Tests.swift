import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import TanosiCore
@testable import CorpusHTTPHarness

final class CorpusURLFixture: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var mode = "ok", requests: [URLRequest] = [], stops = 0
    static let now: Int64 = 1_791_158_400_000
    static let token = "s1.synthetic_http_token_1234567890"
    static func reset(_ value: String) { lock.lock(); mode = value; requests = []; stops = 0; lock.unlock() }
    static var count: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
    static var stopCount: Int { lock.lock(); defer { lock.unlock() }; return stops }
    static func snapshot() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    static func configuration() -> URLSessionConfiguration { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [CorpusURLFixture.self]; return c }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.requests.append(request); let mode = Self.mode, index = Self.requests.count; Self.lock.unlock()
        if mode == "never" { return }
        if mode == "dns" { client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost, userInfo: [NSLocalizedDescriptionKey: "PRIVATE_NETWORK_MESSAGE"])); return }
        if mode == "noresponse" { client?.urlProtocolDidFinishLoading(self); return }
        let limit = request.url!.path == "/api/access" ? 8_192 : 65_536
        let status = mode == "unauthorized" || mode == "renew" && index == 2 ? 401 : mode == "redirect" ? 302 : mode == "limited" ? 429 : 200
        let url = mode == "wrongurl" ? URL(string: "https://other.example/")! : request.url!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mode == "html" ? "text/html" : "application/json; charset=utf-8", "Content-Length": mode == "length" ? String(limit + 1) : "-1"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if mode == "chunks" {
            client?.urlProtocol(self, didLoad: Data(repeating: 32, count: limit)); client?.urlProtocol(self, didLoad: Data([32]))
        } else if mode == "roundtrip" || mode == "renew" {
            let body: Data
            if request.url!.path == "/api/access" { body = try! JSONSerialization.data(withJSONObject: ["token": Self.token, "expiresAt": Self.now + 600_000]) }
            else {
                let row: [String: Any] = ["title": "Node.js Buffer v22.20.0", "url": "https://nodejs.org/download/release/v22.20.0/docs/api/buffer.html", "text": "Buffer slice and subarray share memory.", "sector": "tech", "checkedAt": "2026-10-04T23:59:59Z", "expiresAt": Self.now + 60_000, "license": "MIT", "termsUrl": "https://github.com/nodejs/node/blob/v22.20.0/LICENSE", "attribution": "Node contributors", "licenseNotice": CorpusSearchContract.nodeMITNotice]
                body = try! JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "provider": "tanoci-corpus", "coverage": "limited", "fallbackRecommended": true, "results": [row]])
            }
            client?.urlProtocol(self, didLoad: body)
        } else { client?.urlProtocol(self, didLoad: Data((status == 200 ? "{}" : "PRIVATE_ERROR_BODY").utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.lock.lock(); Self.stops += 1; Self.lock.unlock() }
}
final class CorpusHTTPTests: XCTestCase {
    private func request(search: Bool = false) throws -> CorpusHTTPRequest {
        try search ? .init(endpoint: .search, body: JSONSerialization.data(withJSONObject: ["query": "Node.js Buffer 검색", "sector": NSNull(), "limit": 5]), bearer: CorpusURLFixture.token) : .init(endpoint: .access, body: Data("{}".utf8))
    }
    private func post(_ mode: String, search: Bool = false) async throws -> CorpusHTTPResponse {
        CorpusURLFixture.reset(mode); return try await PhoneCorpusSearchTransport(configuration: { CorpusURLFixture.configuration() }).post(request(search: search))
    }
    private func waitForRequest() async throws {
        for _ in 0..<2000 { if CorpusURLFixture.count > 0 { return }; try await Task.sleep(nanoseconds: 1_000_000) }; XCTFail("request did not begin")
    }
    private func waitForPhysicalStop() async throws {
        for _ in 0..<1000 { if CorpusURLFixture.stopCount > 0 { return }; try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("URLProtocol physical load was not stopped")
    }
    func testAccessRequestFixedURLHeadersEmptyBodyAndNoBearer() async throws {
        let result = try await post("ok"), actual = CorpusURLFixture.snapshot()[0]
        XCTAssertEqual(result.status, 200); XCTAssertEqual(result.body, Data("{}".utf8))
        XCTAssertEqual(actual.url?.absoluteString, CorpusSearchContract.baseURL + "/api/access"); XCTAssertEqual(actual.httpMethod, "POST")
        XCTAssertEqual(actual.value(forHTTPHeaderField: "Accept"), "application/json"); XCTAssertEqual(actual.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertNil(actual.value(forHTTPHeaderField: "Authorization")); XCTAssertEqual(actual.httpBody, Data("{}".utf8))
    }
    func testSearchRequestOnlyHasPublicBodyAndScopedBearer() async throws {
        _ = try await post("ok", search: true); let actual = CorpusURLFixture.snapshot()[0]
        XCTAssertEqual(actual.url?.path, "/api/search"); XCTAssertEqual(actual.value(forHTTPHeaderField: "Authorization"), "Bearer " + CorpusURLFixture.token)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(actual.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["query", "sector", "limit"])
    }
    func testFailureStatusesDiscardServerBodyWithoutRetry() async throws {
        for (mode, code) in [("unauthorized", 401), ("limited", 429), ("redirect", 302)] {
            let result = try await post(mode); XCTAssertEqual(result.status, code); XCTAssertTrue(result.body.isEmpty); XCTAssertEqual(CorpusURLFixture.count, 1)
        }
    }
    func testRedirectDelegateNeverForwardsCredentialToNewHost() {
        let operation = CorpusHTTPQuery(configuration: { CorpusURLFixture.configuration() }), session = URLSession(configuration: .ephemeral)
        let url = URL(string: CorpusSearchContract.baseURL + "/api/search")!, task = session.dataTask(with: URL(string: CorpusSearchContract.baseURL)!)
        defer { session.invalidateAndCancel() }
        var called = false
        operation.urlSession(session, task: task, willPerformHTTPRedirection: HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil)!, newRequest: URLRequest(url: URL(string: "https://other.example/")!)) { called = true; XCTAssertNil($0) }
        XCTAssertTrue(called)
    }
    func testDeclaredAndStreamedByteLimitsForBothEndpoints() async {
        for search in [false, true] { for mode in ["length", "chunks"] { do { _ = try await post(mode, search: search); XCTFail("oversize accepted") } catch {} } }
    }
    func testWrongMIMEURLOrMissingResponseCannotSucceed() async {
        for mode in ["html", "wrongurl", "noresponse"] { do { _ = try await post(mode); XCTFail("invalid accepted") } catch {} }
    }
    func testNetworkErrorsDoNotExposeRawMessage() async {
        do { _ = try await post("dns"); XCTFail("network failure accepted") } catch { XCTAssertFalse(String(describing: error).contains("PRIVATE_NETWORK_MESSAGE")) }
    }
    func testCancellationTerminatesBlockedPhysicalLoad() async throws {
        CorpusURLFixture.reset("never")
        let request = try request(), task = Task { try await PhoneCorpusSearchTransport(configuration: { CorpusURLFixture.configuration() }).post(request) }
        try await waitForRequest(); task.cancel()
        do { _ = try await task.value; XCTFail("cancelled request succeeded") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        try await waitForPhysicalStop()
    }
    func testAbsoluteDeadlineTerminatesBlockedPhysicalLoad() async throws {
        let start = Date()
        do { _ = try await post("never"); XCTFail("timeout succeeded") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
        try await waitForPhysicalStop()
    }
    func testCancellationBeforeAttachPreventsPhysicalRequest() async throws {
        CorpusURLFixture.reset("never"); let operation = CorpusHTTPQuery(configuration: { CorpusURLFixture.configuration() })
        operation.finish(.failure(CancellationError()))
        do { _ = try await operation.run(request()); XCTFail("pre-cancel ignored") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        XCTAssertEqual(CorpusURLFixture.count, 0)
    }
    func testExactClientAndHTTPAdapterPerformGrantSearchAdmissionAndReuseLease() async throws {
        CorpusURLFixture.reset("roundtrip")
        let client = try CorpusSearchClient(transport: PhoneCorpusSearchTransport(configuration: { CorpusURLFixture.configuration() }), now: { CorpusURLFixture.now })
        for query in ["Node.js Buffer slice 검색", "Node.js Buffer subarray 검색"] {
            let raw = try await client.search(query), result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
            XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual(result["source_count"] as? Int, 1)
        }
        XCTAssertEqual(CorpusURLFixture.snapshot().map { $0.url!.path }, ["/api/access", "/api/search", "/api/search"])
    }
    func testExactClientAndHTTPAdapterRenewOnlyAfterUnauthorizedSearch() async throws {
        CorpusURLFixture.reset("renew")
        let client = try CorpusSearchClient(transport: PhoneCorpusSearchTransport(configuration: { CorpusURLFixture.configuration() }), now: { CorpusURLFixture.now })
        let raw = try await client.search("Node.js Buffer slice 검색"), result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(CorpusURLFixture.snapshot().map { $0.url!.path }, ["/api/access", "/api/search", "/api/access", "/api/search"])
    }
}
