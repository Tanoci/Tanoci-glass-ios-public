import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import TanosiCore
@testable import PerplexityHTTPHarness

final class PerplexityURLFixture: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var mode = "ok", requests: [URLRequest] = [], stops = 0
    static let now: Int64 = 1_791_158_400_000
    static let token = "ps-" + String(repeating:"a",count:48)
    static func reset(_ value: String) { lock.lock(); mode = value; requests = []; stops = 0; lock.unlock() }
    static var count: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
    static var stopCount: Int { lock.lock(); defer { lock.unlock() }; return stops }
    static func snapshot() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    static func configuration() -> URLSessionConfiguration { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [PerplexityURLFixture.self]; return c }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.requests.append(request); let mode = Self.mode, index = Self.requests.count; Self.lock.unlock()
        if mode == "never" { return }
        if mode == "dns" { client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost, userInfo: [NSLocalizedDescriptionKey: "PRIVATE_NETWORK_MESSAGE"])); return }
        if mode == "noresponse" { client?.urlProtocolDidFinishLoading(self); return }
        let limit = 262_144
        let status = mode == "unauthorized" || mode == "renew" && index == 2 ? 401 : mode == "redirect" ? 302 : mode == "limited" ? 429 : 200
        let url = mode == "wrongurl" ? URL(string: "https://other.example/")! : request.url!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mode == "html" ? "text/html" : "application/json; charset=utf-8", "Content-Length": mode == "length" ? String(limit + 1) : "-1"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if mode == "chunks" {
            client?.urlProtocol(self, didLoad: Data(repeating: 32, count: limit)); client?.urlProtocol(self, didLoad: Data([32]))
        } else if mode == "roundtrip" || mode == "renew" {
            let body: Data
            if request.url!.path == "/api/search/perplexity/access" { body = try! JSONSerialization.data(withJSONObject: ["token": Self.token, "expires_at_ms": Self.now + 300_000]) }
            else {
                body = try! JSONSerialization.data(withJSONObject:["ok":true,"provider":"perplexity_fast","search_executed":true,"search_call_count":1,"evidence":"Public facts","sources":[["title":"Public source","url":"https://example.com/article"]]])
            }
            client?.urlProtocol(self, didLoad: body)
        } else { client?.urlProtocol(self, didLoad: Data((status == 200 ? "{}" : "PRIVATE_ERROR_BODY").utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.lock.lock(); Self.stops += 1; Self.lock.unlock() }
}
final class PerplexityHTTPTests: XCTestCase {
    private func request(search: Bool = false) throws -> PerplexityHTTPRequest {
        try search ? .init(endpoint: .search, body: JSONSerialization.data(withJSONObject: ["query": "Node.js Buffer 검색"]), bearer: PerplexityURLFixture.token) : .init(endpoint: .access, body: Data("{}".utf8))
    }
    private func post(_ mode: String, search: Bool = false) async throws -> PerplexityHTTPResponse {
        PerplexityURLFixture.reset(mode); return try await PhonePerplexitySearchTransport(configuration: { PerplexityURLFixture.configuration() }).post(request(search: search))
    }
    private func waitForRequest() async throws {
        for _ in 0..<2000 { if PerplexityURLFixture.count > 0 { return }; try await Task.sleep(nanoseconds: 1_000_000) }; XCTFail("request did not begin")
    }
    private func waitForPhysicalStop() async throws {
        for _ in 0..<1000 { if PerplexityURLFixture.stopCount > 0 { return }; try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("URLProtocol physical load was not stopped")
    }
    func testAccessRequestFixedURLHeadersEmptyBodyAndNoBearer() async throws {
        let result = try await post("ok"), actual = PerplexityURLFixture.snapshot()[0]
        XCTAssertEqual(result.status, 200); XCTAssertEqual(result.body, Data("{}".utf8))
        XCTAssertEqual(actual.url?.absoluteString, PerplexityHTTPRequest.baseURL.absoluteString + "/access"); XCTAssertEqual(actual.httpMethod, "POST")
        XCTAssertEqual(actual.value(forHTTPHeaderField: "Accept"), "application/json"); XCTAssertEqual(actual.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertNil(actual.value(forHTTPHeaderField: "Authorization")); XCTAssertEqual(actual.httpBody, Data("{}".utf8))
    }
    func testSearchRequestOnlyHasPublicBodyAndScopedBearer() async throws {
        _ = try await post("ok", search: true); let actual = PerplexityURLFixture.snapshot()[0]
        XCTAssertEqual(actual.url?.path, "/api/search/perplexity"); XCTAssertEqual(actual.value(forHTTPHeaderField: "Authorization"), "Bearer " + PerplexityURLFixture.token)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(actual.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["query"])
    }
    func testFailureStatusesReadBoundedReceiptBodyWithoutRetry() async throws {
        for (mode, code) in [("unauthorized", 401), ("limited", 429), ("redirect", 302)] {
            let result = try await post(mode); XCTAssertEqual(result.status, code); XCTAssertEqual(result.body,Data("PRIVATE_ERROR_BODY".utf8)); XCTAssertEqual(PerplexityURLFixture.count, 1)
        }
    }
    func testRedirectDelegateNeverForwardsCredentialToNewHost() {
        let operation = PerplexityHTTPQuery(configuration: { PerplexityURLFixture.configuration() }), session = URLSession(configuration: .ephemeral)
        let url = URL(string: PerplexityHTTPRequest.baseURL.absoluteString)!, task = session.dataTask(with: URL(string: PerplexityHTTPRequest.baseURL.absoluteString)!)
        defer { session.invalidateAndCancel() }
        var called = false
        operation.urlSession(session, task: task, willPerformHTTPRedirection: HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil)!, newRequest: URLRequest(url: URL(string: "https://other.example/")!)) { called = true; XCTAssertNil($0) }
        XCTAssertTrue(called)
    }
    func testDeclaredAndStreamedByteLimitsForBothEndpoints() async {
        for search in [false, true] { for mode in ["chunks"] { do { _ = try await post(mode, search: search); XCTFail("oversize accepted") } catch {} } }
    }
    func testWrongMIMEURLOrMissingResponseCannotSucceed() async {
        for mode in ["wrongurl", "noresponse"] { do { _ = try await post(mode); XCTFail("invalid accepted") } catch {} }
    }
    func testNetworkErrorsDoNotExposeRawMessage() async {
        do { _ = try await post("dns"); XCTFail("network failure accepted") } catch { XCTAssertFalse(String(describing: error).contains("PRIVATE_NETWORK_MESSAGE")) }
    }
    func testCancellationTerminatesBlockedPhysicalLoad() async throws {
        PerplexityURLFixture.reset("never")
        let request = try request(), task = Task { try await PhonePerplexitySearchTransport(configuration: { PerplexityURLFixture.configuration() }).post(request) }
        try await waitForRequest(); task.cancel()
        do { _ = try await task.value; XCTFail("cancelled request succeeded") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        try await waitForPhysicalStop()
    }
    func testAbsoluteDeadlineTerminatesBlockedPhysicalLoad() async throws {
        let start = Date()
        do { _ = try await post("never"); XCTFail("timeout succeeded") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 16)
        try await waitForPhysicalStop()
    }
    func testCancellationBeforeAttachPreventsPhysicalRequest() async throws {
        PerplexityURLFixture.reset("never"); let operation = PerplexityHTTPQuery(configuration: { PerplexityURLFixture.configuration() })
        operation.finish(.failure(CancellationError()))
        do { _ = try await operation.run(request()); XCTFail("pre-cancel ignored") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        XCTAssertEqual(PerplexityURLFixture.count, 0)
    }
    func testExactClientAndHTTPAdapterPerformGrantSearchAdmissionAndReuseLease() async throws {
        PerplexityURLFixture.reset("roundtrip")
        let client = PerplexitySearchClient(consent:.init(choice:.allowed),transport: PhonePerplexitySearchTransport(configuration: { PerplexityURLFixture.configuration() }), now: { PerplexityURLFixture.now })
        for query in ["Node.js Buffer slice 검색", "Node.js Buffer subarray 검색"] {
            let raw = try await client.search(query), result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
            XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual(result["source_count"] as? Int, 1)
        }
        XCTAssertEqual(PerplexityURLFixture.snapshot().map { $0.url!.path }, ["/api/search/perplexity/access", "/api/search/perplexity", "/api/search/perplexity"])
    }
    func testExactClientAndHTTPAdapterNeverRetryUnauthorizedSearch() async throws {
        PerplexityURLFixture.reset("renew")
        let client = PerplexitySearchClient(consent:.init(choice:.allowed),transport: PhonePerplexitySearchTransport(configuration: { PerplexityURLFixture.configuration() }), now: { PerplexityURLFixture.now })
        let raw = try await client.search("Node.js Buffer slice 검색"), result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual(result["ok"] as? Bool, false)
        XCTAssertEqual(PerplexityURLFixture.snapshot().map { $0.url!.path }, ["/api/search/perplexity/access", "/api/search/perplexity"])
    }

    func testInvalidMIMEAndDeclaredLengthReturnStatusWithoutBody() async throws {
        for mode in ["html","length"] {
            let result=try await post(mode);XCTAssertEqual(result.status,200);XCTAssertTrue(result.body.isEmpty)
        }
    }
}
