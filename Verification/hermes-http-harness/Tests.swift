import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import TanosiCore
@testable import HermesHTTPHarness

final class HermesURLFixture: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var mode = "ok", requests: [URLRequest] = [], stops = 0
    static let now: Int64 = 1_791_158_400_000
    static let token = "hp2_TTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTT"
    static func reset(_ value: String) { lock.lock(); mode = value; requests = []; stops = 0; lock.unlock() }
    static var count: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
    static var stopCount: Int { lock.lock(); defer { lock.unlock() }; return stops }
    static func snapshot() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    static func configuration() -> URLSessionConfiguration { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [HermesURLFixture.self]; return c }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.requests.append(request); let mode = Self.mode, index = Self.requests.count; Self.lock.unlock()
        if mode == "never" { return }
        if mode == "dns" { client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost, userInfo: [NSLocalizedDescriptionKey: "PRIVATE_NETWORK_MESSAGE"])); return }
        if mode == "noresponse" { client?.urlProtocolDidFinishLoading(self); return }
        let limit = 65_536
        let status = mode == "unauthorized" || mode == "renew" && index == 2 ? 401 : mode == "redirect" ? 302 : mode == "limited" ? 429 : 200
        let url = mode == "wrongurl" ? URL(string: "https://other.example/")! : request.url!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mode == "html" ? "text/html" : "application/json; charset=utf-8", "Content-Length": mode == "length" ? String(limit + 1) : "-1"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if mode == "chunks" {
            client?.urlProtocol(self, didLoad: Data(repeating: 32, count: limit)); client?.urlProtocol(self, didLoad: Data([32]))
        } else if mode == "roundtrip" {
            let fields = (try? JSONSerialization.jsonObject(with:request.httpBody ?? Data())) as? [String:Any] ?? [:]
            let enrolling = request.url!.path.hasSuffix("/enroll")
            let enabled = fields["enabled"] as? Bool ?? !enrolling
            var profile: [String:Any] = ["ok":true,"installation_id":"4f616d6b-4592-40d7-a8f9-d49f29ac816d",
                "expires_at_ms":Self.now+60_000,"enabled":enabled,"auth_epoch":1,"consent_revision":1,"data_epoch":0,
                "feature_counts":[String:Int](),"confirmed_interests":[String](),"prepared_sources":[[String:Any]]()]
            if enrolling { profile["token"] = Self.token }
            client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:profile))
        } else { client?.urlProtocol(self, didLoad: Data((status == 200 ? "{}" : "PRIVATE_ERROR_BODY").utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.lock.lock(); Self.stops += 1; Self.lock.unlock() }
}
@MainActor final class FixtureStore: HermesCredentialStoring {
    var data: Data?, footprint = false
    func readRecord() throws -> Data? { data }
    func writeRecord(_ value: Data) throws { data = value }
    func removeRecord() throws { data = nil }
    func hasFootprint() throws -> Bool { footprint }
    func markFootprint() throws { footprint = true }
}
@MainActor final class RequestFactory: HermesTransport {
    var requests: [HermesHTTPRequest] = []
    func post(_ request: HermesHTTPRequest) async throws -> HermesHTTPResponse {
        requests.append(request)
        var profile: [String:Any] = ["ok":true,"installation_id":"4f616d6b-4592-40d7-a8f9-d49f29ac816d",
            "expires_at_ms":HermesURLFixture.now+60_000,"enabled":false,"auth_epoch":1,"consent_revision":0,"data_epoch":0,
            "feature_counts":[String:Int](),"confirmed_interests":[String](),"prepared_sources":[[String:Any]]()]
        if request.endpoint == .enroll { profile["token"] = HermesURLFixture.token }
        return .init(status:200,body:try JSONSerialization.data(withJSONObject:profile))
    }
}
@MainActor final class HermesHTTPTests: XCTestCase {
    private func request(search: Bool = false) async throws -> HermesHTTPRequest {
        let factory = RequestFactory(), service = HermesPersonalization(store:FixtureStore(),transport:factory,now:{HermesURLFixture.now})
        _ = try await service.pair()
        if search { _ = try await service.refresh() }
        return factory.requests.last!
    }
    private func post(_ mode: String, search: Bool = false) async throws -> HermesHTTPResponse {
        HermesURLFixture.reset(mode); return try await PhoneHermesTransport(configuration: { HermesURLFixture.configuration() }).post(await request(search: search))
    }
    private func waitForRequest() async throws {
        for _ in 0..<2000 { if HermesURLFixture.count > 0 { return }; try await Task.sleep(nanoseconds: 1_000_000) }; XCTFail("request did not begin")
    }
    private func waitForPhysicalStop() async throws {
        for _ in 0..<1000 { if HermesURLFixture.stopCount > 0 { return }; try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("URLProtocol physical load was not stopped")
    }
    func testEnrollmentRequestFixedURLHeadersEmptyBodyAndNoBearer() async throws {
        let result = try await post("ok"), actual = HermesURLFixture.snapshot()[0]
        XCTAssertEqual(result.status, 200); XCTAssertEqual(result.body, Data("{}".utf8))
        XCTAssertEqual(actual.url?.absoluteString, HermesProtocol.baseURL + "/enroll"); XCTAssertEqual(actual.httpMethod, "POST")
        XCTAssertEqual(actual.value(forHTTPHeaderField: "Accept"), "application/json"); XCTAssertEqual(actual.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertNil(actual.value(forHTTPHeaderField: "Authorization")); XCTAssertEqual(actual.httpBody, Data("{}".utf8))
    }
    func testStatusRequestOnlyHasEmptyBodyAndPrivateBearer() async throws {
        _ = try await post("ok", search: true); let actual = HermesURLFixture.snapshot()[0]
        XCTAssertEqual(actual.url?.path, "/api/hermes/status"); XCTAssertEqual(actual.value(forHTTPHeaderField: "Authorization"), "Bearer " + HermesURLFixture.token)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(actual.httpBody)) as? [String: Any])
        XCTAssertTrue(body.isEmpty)
    }
    func testFailureStatusesDiscardServerBodyWithoutRetry() async throws {
        for (mode, code) in [("unauthorized", 401), ("limited", 429), ("redirect", 302)] {
            let result = try await post(mode); XCTAssertEqual(result.status, code); XCTAssertTrue(result.body.isEmpty); XCTAssertEqual(HermesURLFixture.count, 1)
        }
    }
    func testRedirectDelegateNeverForwardsCredentialToNewHost() async {
        let operation = HermesHTTPQuery(configuration: { HermesURLFixture.configuration() }), session = URLSession(configuration: .ephemeral)
        let url = URL(string: HermesProtocol.baseURL + "/status")!, task = session.dataTask(with: URL(string: HermesProtocol.baseURL)!)
        defer { session.invalidateAndCancel() }
        var called = false
        operation.urlSession(session, task: task, willPerformHTTPRedirection: HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil)!, newRequest: URLRequest(url: URL(string: "https://other.example/")!)) { called = true; XCTAssertNil($0) }
        XCTAssertTrue(called)
    }
    func testDeclaredAndStreamedByteLimitsForBothEndpoints() async {
        for search in [false, true] { for mode in ["length", "chunks"] { do { _ = try await post(mode, search: search); XCTFail("oversize accepted") } catch { XCTAssertEqual(error as? HermesTransportFailure,.invalidResponse) } } }
    }
    func testWrongMIMEURLOrMissingResponseCannotSucceed() async {
        for mode in ["html", "wrongurl", "noresponse"] { do { _ = try await post(mode); XCTFail("invalid accepted") } catch { XCTAssertEqual(error as? HermesTransportFailure,.invalidResponse) } }
    }
    func testNetworkErrorsDoNotExposeRawMessage() async {
        do { _ = try await post("dns"); XCTFail("network failure accepted") } catch { XCTAssertEqual(error as? HermesTransportFailure,.transport); XCTAssertFalse(String(describing: error).contains("PRIVATE_NETWORK_MESSAGE")) }
    }
    func testCancellationTerminatesBlockedPhysicalLoad() async throws {
        HermesURLFixture.reset("never")
        let request = try await request(), task = Task { try await PhoneHermesTransport(configuration: { HermesURLFixture.configuration() }).post(request) }
        try await waitForRequest(); task.cancel()
        do { _ = try await task.value; XCTFail("cancelled request succeeded") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        try await waitForPhysicalStop()
    }
    func testAbsoluteDeadlineTerminatesBlockedPhysicalLoad() async throws {
        let start = Date()
        do { _ = try await post("never"); XCTFail("timeout succeeded") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        try await waitForPhysicalStop()
    }
    func testCancellationBeforeAttachPreventsPhysicalRequest() async throws {
        HermesURLFixture.reset("never"); let operation = HermesHTTPQuery(configuration: { HermesURLFixture.configuration() })
        operation.finish(.failure(CancellationError()))
        do { _ = try await operation.run(await request()); XCTFail("pre-cancel ignored") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        XCTAssertEqual(HermesURLFixture.count, 0)
    }
    func testExactControllerEnrollmentConsentAndRestartVerificationOverHTTP() async throws {
        HermesURLFixture.reset("roundtrip")
        let store = FixtureStore(), transport = PhoneHermesTransport(configuration:{HermesURLFixture.configuration()})
        let service = HermesPersonalization(store:store,transport:transport,now:{HermesURLFixture.now})
        XCTAssertEqual(HermesURLFixture.count,0)
        let enabled = try await service.consentAndEnable(); XCTAssertTrue(enabled); XCTAssertTrue(service.state.enabled)
        let fresh = HermesPersonalization(store:store,transport:transport,now:{HermesURLFixture.now})
        XCTAssertNil(fresh.snapshot()); let checked = try await fresh.refresh(); XCTAssertTrue(checked); XCTAssertNotNil(fresh.snapshot())
        XCTAssertEqual(HermesURLFixture.snapshot().map { $0.url!.path },["/api/hermes/enroll","/api/hermes/consent","/api/hermes/status","/api/hermes/profile"])
    }
    func testControllerWorkerOutagesRetainConsentButInvalidHTTPPayloadRevokesIt() async throws {
        HermesURLFixture.reset("roundtrip")
        let service = HermesPersonalization(store:FixtureStore(),transport:PhoneHermesTransport(configuration:{HermesURLFixture.configuration()}),now:{HermesURLFixture.now})
        let enabled = try await service.consentAndEnable(); XCTAssertTrue(enabled)
        let lease = try XCTUnwrap(service.snapshot())
        for mode in ["dns","limited"] {
            HermesURLFixture.reset(mode)
            let failed = try await service.execute("read_profile",snapshot:lease)
            XCTAssertTrue(failed.contains("personalization_unavailable")); XCTAssertTrue(service.isConsentSessionCurrent(lease))
            XCTAssertEqual(HermesURLFixture.count,1)
        }
        HermesURLFixture.reset("html")
        let invalid = try await service.execute("read_profile",snapshot:lease)
        XCTAssertTrue(invalid.contains("personalization_unavailable")); XCTAssertNil(service.snapshot())
        XCTAssertEqual(HermesURLFixture.count,1)
    }
    func testUnauthorizedControllerNeverReenrollsAndKeepsPendingRevocation() async throws {
        HermesURLFixture.reset("roundtrip")
        let store = FixtureStore(), service = HermesPersonalization(store:store,transport:PhoneHermesTransport(configuration:{HermesURLFixture.configuration()}),now:{HermesURLFixture.now})
        let enabled = try await service.consentAndEnable(); XCTAssertTrue(enabled)
        HermesURLFixture.reset("unauthorized")
        let off = try await service.setEnabled(false); XCTAssertFalse(off); XCTAssertTrue(service.state.pendingServerOff); XCTAssertNil(service.snapshot())
        XCTAssertNotNil(store.data); XCTAssertEqual(HermesURLFixture.snapshot().map { $0.url!.path },["/api/hermes/consent"])
    }
}
