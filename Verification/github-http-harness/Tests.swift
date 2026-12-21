import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import TanosiCore
@testable import GithubHTTPHarness

final class GithubURLFixture: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var mode = "ok", requests: [URLRequest] = [], stopped = 0
    static func reset(_ value: String) { lock.lock(); mode = value; requests = []; stopped = 0; lock.unlock() }
    static func snapshot() -> ([URLRequest], Int) { lock.lock(); defer { lock.unlock() }; return (requests,stopped) }
    static func configuration() -> URLSessionConfiguration { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [GithubURLFixture.self]; c.httpAdditionalHeaders = ["Authorization": "must-be-cleared"]; return c }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.requests.append(request); let mode = Self.mode; Self.lock.unlock()
        if mode == "never" { return }
        if mode == "dns" { client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost, userInfo: [NSLocalizedDescriptionKey: "PRIVATE_NETWORK_ERROR"])); return }
        let code = Int(mode) ?? 200, limit = MainPublicGithubSearch.maximumResponseBytes
        let url = mode == "wrongurl" ? URL(string: "https://other.example/")! : request.url!
        let headers = ["Content-Type": mode == "html" ? "text/html" : "application/json", "Content-Length": mode == "length" ? String(limit+1) : "-1"]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        if mode == "chunks" { client?.urlProtocol(self, didLoad: Data(repeating: 32, count: limit)); client?.urlProtocol(self, didLoad: Data([32])) }
        else if mode == "roundtrip" {
            let object: [String: Any]
            if request.url!.path == "/search/repositories" {
                object = ["incomplete_results": false, "items": [["private": false, "archived": false, "full_name": "example/music-ai", "name": "music-ai", "owner": ["login": "example"], "html_url": "https://github.com/example/music-ai", "description": "A neural model for music generation", "topics": ["music-generation"]]]]
            } else {
                let bytes = Data("# Music AI A neural model for music generation".utf8)
                object = ["type": "file", "encoding": "base64", "size": bytes.count, "name": "README.md", "path": "README.md", "sha": String(repeating: "a", count: 40), "url": "https://api.github.com/repos/example/music-ai/contents/README.md", "html_url": "https://github.com/example/music-ai/blob/main/README.md", "content": bytes.base64EncodedString()]
            }
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: object))
        } else { client?.urlProtocol(self, didLoad: Data((code == 200 ? "{}" : "PRIVATE_SERVER_BODY").utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.lock.lock(); Self.stopped += 1; Self.lock.unlock() }
}
final class GithubHTTPTests: XCTestCase {
    let transport = PhoneGithubPublicTransport(configuration: { GithubURLFixture.configuration() })
    func request() throws -> GithubPublicRequest { try .search("music generation in:name,description is:public archived:false") }
    func post(_ mode: String) async throws -> GithubPublicResponse { GithubURLFixture.reset(mode); return try await transport.get(request()) }
    func waitForStop() async throws { for _ in 0..<1000 { if GithubURLFixture.snapshot().1 > 0 { return }; try await Task.sleep(nanoseconds: 1_000_000) }; XCTFail("physical request not stopped") }
    func testAnonymousGETHasFixedURLVersionAndNoCredentials() async throws {
        let result = try await post("ok"), actual = GithubURLFixture.snapshot().0[0]
        XCTAssertEqual(result.status, 200); XCTAssertEqual(actual.httpMethod, "GET"); XCTAssertNil(actual.httpBody); XCTAssertNil(actual.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(actual.url?.host, "api.github.com"); XCTAssertEqual(actual.url?.path, "/search/repositories")
        XCTAssertEqual(actual.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2026-03-10"); XCTAssertEqual(actual.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertEqual(actual.value(forHTTPHeaderField: "Cache-Control"), "no-store"); XCTAssertEqual(URLComponents(url: actual.url!, resolvingAgainstBaseURL: false)?.queryItems?.count, 2)
    }
    func testReadmeGETDoesNotFetchDownloadURLOrAttachQuery() async throws {
        GithubURLFixture.reset("ok"); _ = try await transport.get(.readme("example/music-ai")); let actual = GithubURLFixture.snapshot().0[0]
        XCTAssertEqual(actual.url?.absoluteString, "https://api.github.com/repos/example/music-ai/readme"); XCTAssertNil(actual.value(forHTTPHeaderField: "Authorization"))
    }
    func testFailureStatusesWithholdBodiesAndRedirectIsRefused() async throws {
        for code in [201,302,403,429,500] { let result = try await post(String(code)); XCTAssertEqual(result.status, code); XCTAssertTrue(result.body.isEmpty); XCTAssertEqual(GithubURLFixture.snapshot().0.count, 1) }
        let operation = GithubHTTPQuery(configuration: { .ephemeral }), session = URLSession(configuration: .ephemeral), url = try request().url
        defer { session.invalidateAndCancel() }; var called = false
        operation.urlSession(session, task: session.dataTask(with: url), willPerformHTTPRedirection: HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil)!, newRequest: URLRequest(url: URL(string: "https://other.example/")!)) { called = true; XCTAssertNil($0) }
        XCTAssertTrue(called)
    }
    func testResponseCapsMIMEAndIdentityAreEnforced() async {
        for mode in ["length", "chunks", "html", "wrongurl"] { do { _ = try await post(mode); XCTFail("accepted \(mode)") } catch {} }
    }
    func testCallerCancellationStopsBlockedPhysicalRequest() async throws {
        GithubURLFixture.reset("never"); let request = try request(), task = Task { try await transport.get(request) }
        for _ in 0..<1000 { if !GithubURLFixture.snapshot().0.isEmpty { break }; try await Task.sleep(nanoseconds: 1_000_000) }
        task.cancel(); do { _ = try await task.value; XCTFail("cancelled result") } catch is CancellationError {}
        try await waitForStop()
    }
    func testPhysicalDeadlineTerminatesBlockedRequest() async throws {
        let start = Date(); do { _ = try await post("never"); XCTFail("timeout success") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 4); try await waitForStop()
    }
    func testPrecancelPreventsIOAndNetworkErrorHidesRawText() async throws {
        GithubURLFixture.reset("never"); let operation = GithubHTTPQuery(configuration: { GithubURLFixture.configuration() })
        operation.finish(.failure(CancellationError())); do { _ = try await operation.run(request()); XCTFail("pre-cancel ignored") } catch is CancellationError {}
        XCTAssertTrue(GithubURLFixture.snapshot().0.isEmpty)
        do { _ = try await post("dns"); XCTFail("network error accepted") } catch { XCTAssertFalse(String(describing: error).contains("PRIVATE_NETWORK_ERROR")) }
    }
    func testExactClientAndTransportProduceReadmeEvidence() async throws {
        GithubURLFixture.reset("roundtrip"); let client = try MainPublicGithubSearch(transport: transport)
        let raw = try await client.search("GitHub music generation AI"), result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual(result["page_read_count"] as? Int, 1); XCTAssertEqual(result["request_count"] as? Int, 2)
        XCTAssertEqual(GithubURLFixture.snapshot().0.map { $0.url!.path }, ["/search/repositories", "/repos/example/music-ai/readme"])
    }
}
