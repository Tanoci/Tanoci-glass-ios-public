import Foundation
import XCTest
@testable import TanosiCore

private enum CorpusFixture {
    static let now: Int64 = 1_791_158_400_000
    static let token = "s1.synthetic_test_token_1234567890"
    static func access(token: String = token, expires: Int64 = now + 600_000) -> CorpusHTTPResponse {
        .init(status: 200, body: try! JSONSerialization.data(withJSONObject: ["token": token, "expiresAt": expires]))
    }
    static func result() -> CorpusHTTPResponse {
        let row: [String: Any] = ["title": "Node.js Buffer v22.20.0", "url": "https://nodejs.org/download/release/v22.20.0/docs/api/buffer.html",
            "text": "Buffer slice and subarray share memory.", "sector": "tech", "checkedAt": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(now - 1_000) / 1_000)), "expiresAt": now + 60_000,
            "license": "MIT", "termsUrl": "https://github.com/nodejs/node/blob/v22.20.0/LICENSE", "attribution": "Node contributors", "licenseNotice": CorpusSearchContract.nodeMITNotice]
        return .init(status: 200, body: try! JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "provider": "tanoci-corpus", "coverage": "limited", "fallbackRecommended": true, "results": [row]]))
    }
}
private actor CorpusTransportFixture: CorpusSearchTransport {
    var requests: [CorpusHTTPRequest] = []
    let handler: @Sendable (CorpusHTTPRequest, Int) async throws -> CorpusHTTPResponse
    init(_ handler: @escaping @Sendable (CorpusHTTPRequest, Int) async throws -> CorpusHTTPResponse = { request, _ in request.endpoint == .access ? CorpusFixture.access() : CorpusFixture.result() }) { self.handler = handler }
    func post(_ request: CorpusHTTPRequest) async throws -> CorpusHTTPResponse {
        let index = requests.count; requests.append(request); return try await handler(request, index)
    }
    var count: Int { requests.count }
}
private actor CorpusGateFixture {
    var opened = false, stopped = false
    var waiting: CheckedContinuation<Void, Error>?
    func wait(cooperative: Bool = true) async throws {
        if opened { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if cooperative && Task.isCancelled { stopped = true; continuation.resume(throwing: CancellationError()) }
                else { waiting = continuation }
            }
        } onCancel: { if cooperative { Task { await self.cancel() } } }
    }
    func open() { opened = true; let continuation = waiting; waiting = nil; continuation?.resume() }
    func cancel() { stopped = true; let continuation = waiting; waiting = nil; continuation?.resume(throwing: CancellationError()) }
}
private final class CorpusClockFixture: @unchecked Sendable {
    private let lock = NSLock(); private var time = CorpusFixture.now
    func read() -> Int64 { lock.lock(); defer { lock.unlock() }; return time }
    func advance(_ value: Int64) { lock.lock(); time += value; lock.unlock() }
}

final class CorpusSearchClientTests: XCTestCase {
    private func client(_ transport: CorpusTransportFixture, baseURL: String = CorpusSearchContract.baseURL, timeout: UInt64 = 3_000_000_000) throws -> CorpusSearchClient {
        try .init(baseURL: baseURL, transport: transport, now: { CorpusFixture.now }, timeoutNanoseconds: timeout)
    }
    private func waitFor(_ condition: @escaping () async -> Bool) async throws {
        for _ in 0..<2000 { if await condition() { return }; try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("fixture did not reach expected operation"); throw CorpusSearchFailure.invalidResponse
    }
    private func cancelled(_ task: Task<String, Error>) async {
        do { _ = try await task.value; XCTFail("cancelled search returned evidence") } catch is CancellationError {} catch { XCTFail("wrong cancellation: \(type(of: error))") }
    }
    private func ok(_ raw: String) -> Bool { SearchJSON.boolean(SearchJSON.parse(raw)?["ok"]) == true }
    func testPrivateOrDisabledSearchDoesNoIO() async throws {
        let transport = CorpusTransportFixture(), active = try client(transport), disabled = try client(transport, baseURL: "")
        let privateResult = try await active.search("내 주소 검색해줘"), disabledResult = try await disabled.search("Node.js Buffer 검색")
        XCTAssertEqual(SearchJSON.parse(privateResult)?["error"] as? String, "public_query_required")
        XCTAssertEqual(SearchJSON.parse(disabledResult)?["error"] as? String, "corpus_disabled")
        let count = await transport.count; XCTAssertEqual(count, 0)
    }
    func testAccessEmptyBodySearchOnlyPublicQueryAndCachedLease() async throws {
        let transport = CorpusTransportFixture(), client = try client(transport)
        let a = try await client.search("Node.js Buffer slice 검색"), b = try await client.search("Node.js Buffer subarray 검색")
        XCTAssertTrue(ok(a)); XCTAssertTrue(ok(b))
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.endpoint), [.access, .search, .search]); XCTAssertEqual(requests[0].body, Data("{}".utf8)); XCTAssertNil(requests[0].bearer)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requests[1].body) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["query", "sector", "limit"]); XCTAssertTrue(body["sector"] is NSNull); XCTAssertEqual(body["limit"] as? Int, 5)
        XCTAssertEqual(requests[1].bearer, CorpusFixture.token)
    }
    func testExpiredLeaseRenewedBeforeSearch() async throws {
        let clock = CorpusClockFixture(), transport = CorpusTransportFixture { request, _ in
            request.endpoint == .access ? CorpusFixture.access(expires: clock.read() + 10_000) : CorpusFixture.result()
        }
        let client = try CorpusSearchClient(transport: transport, now: { clock.read() })
        _ = try await client.search("Node.js Buffer 검색"); clock.advance(5_000); _ = try await client.search("Node.js Buffer 검색")
        let requests = await transport.requests; XCTAssertEqual(requests.map(\.endpoint), [.access, .search, .access, .search])
    }
    func testRepeated401RenewsOnlyOnceAndClearsRenewedLease() async throws {
        let transport = CorpusTransportFixture { request, _ in request.endpoint == .access ? CorpusFixture.access() : .init(status: 401) }, client = try client(transport)
        let a = try await client.search("Node.js Buffer 검색"), b = try await client.search("Node.js Buffer 검색")
        XCTAssertFalse(ok(a)); XCTAssertFalse(ok(b))
        let requests = await transport.requests; XCTAssertEqual(requests.filter { $0.endpoint == .access }.count, 4); XCTAssertEqual(requests.count, 8)
    }
    func test403InvalidatesWithoutRetryAnd429DoesNotRetry() async throws {
        for status in [403, 429] {
            let transport = CorpusTransportFixture { request, _ in request.endpoint == .access ? CorpusFixture.access() : .init(status: status) }, client = try client(transport)
            _ = try await client.search("Node.js Buffer 검색"); let first = await transport.count; XCTAssertEqual(first, 2)
            _ = try await client.search("Node.js Buffer 검색"); let requests = await transport.requests
            XCTAssertEqual(requests.filter { $0.endpoint == .access }.count, status == 403 ? 2 : 1)
        }
    }
    func testAccessFailureDoesNotSearchOrRetry() async throws {
        let transport = CorpusTransportFixture { _, _ in .init(status: 429) }, client = try client(transport)
        let result = try await client.search("Node.js Buffer 검색"); XCTAssertFalse(ok(result))
        let count = await transport.count; XCTAssertEqual(count, 1)
    }
    func testOriginalQueryAlwaysReachesCorpusAdmission() async throws {
        let transport = CorpusTransportFixture(), client = try client(transport)
        let result = try await client.search("GitHub Hermes agent README")
        XCTAssertFalse(ok(result)); XCTAssertEqual(SearchJSON.parse(result)?["source_count"] as? Int, 0)
        XCTAssertEqual(SearchJSON.parse(result)?["error"] as? String, "corpus_no_results")
    }
    func testMalformedOrOversizedReplyNeverInventsEvidence() async throws {
        for data in [Data("{}".utf8), Data(repeating: 65, count: 65_537)] {
            let transport = CorpusTransportFixture { request, _ in request.endpoint == .access ? CorpusFixture.access() : .init(status: 200, body: data) }, client = try client(transport)
            let result = try await client.search("Node.js Buffer 검색"); XCTAssertEqual(SearchJSON.parse(result)?["error"] as? String, "corpus_unavailable")
        }
    }
    func testConcurrentSearchesShareOneSerializedAccessGrant() async throws {
        let gate = CorpusGateFixture(), transport = CorpusTransportFixture { request, _ in
            if request.endpoint == .access { try await gate.wait(); return CorpusFixture.access() }; return CorpusFixture.result()
        }, client = try client(transport)
        let a = Task { try await client.search("Node.js Buffer slice 검색") }, b = Task { try await client.search("Node.js Buffer subarray 검색") }
        try await waitFor { await transport.count == 1 }; await gate.open()
        let first = try await a.value, second = try await b.value; XCTAssertTrue(ok(first)); XCTAssertTrue(ok(second))
        let requests = await transport.requests; XCTAssertEqual(requests.filter { $0.endpoint == .access }.count, 1); XCTAssertEqual(requests.count, 3)
    }
    func testCancellationReachesPhysicalAcquisitionAndDoesNotCacheLease() async throws {
        let gate = CorpusGateFixture(), transport = CorpusTransportFixture { request, index in
            if index == 0 { try await gate.wait() }; return request.endpoint == .access ? CorpusFixture.access() : CorpusFixture.result()
        }, client = try client(transport)
        let task = Task { try await client.search("Node.js Buffer 검색") }; try await waitFor { await transport.count == 1 }; task.cancel(); await cancelled(task)
        let stopped = await gate.stopped; XCTAssertTrue(stopped)
        let next = try await client.search("Node.js Buffer 검색"); XCTAssertTrue(ok(next))
        let requests = await transport.requests; XCTAssertEqual(requests.filter { $0.endpoint == .access }.count, 2)
    }
    func testCancelledGateWaiterDoesNotCancelOwnerOrStrandFutureSearch() async throws {
        let gate = CorpusGateFixture(), transport = CorpusTransportFixture { request, index in
            if index == 0 { try await gate.wait() }; return request.endpoint == .access ? CorpusFixture.access() : CorpusFixture.result()
        }, client = try client(transport)
        let owner = Task { try await client.search("Node.js Buffer slice 검색") }; try await waitFor { await transport.count == 1 }
        let waiter = Task { try await client.search("Node.js Buffer subarray 검색") }
        try await Task.sleep(nanoseconds: 10_000_000); waiter.cancel(); await cancelled(waiter)
        let stopped = await gate.stopped; XCTAssertFalse(stopped)
        await gate.open(); let first = try await owner.value, next = try await client.search("Node.js Buffer 검색")
        XCTAssertTrue(ok(first)); XCTAssertTrue(ok(next))
        let requests = await transport.requests; XCTAssertEqual(requests.filter { $0.endpoint == .access }.count, 1)
    }
    func testWholeDeadlineCancelsBlockedRequestAndReturnsTypedFailure() async throws {
        let gate = CorpusGateFixture(), transport = CorpusTransportFixture { _, _ in try await gate.wait(); return CorpusFixture.access() }, client = try client(transport, timeout: 30_000_000)
        let result = try await client.search("Node.js Buffer 검색")
        XCTAssertEqual(SearchJSON.parse(result)?["error"] as? String, "corpus_timeout")
        let stopped = await gate.stopped; XCTAssertTrue(stopped)
    }
    func testResetFencesNonCooperativeLateGrantAndForcesNewAccess() async throws {
        let gate = CorpusGateFixture(), transport = CorpusTransportFixture { request, index in
            if index == 0 { try await gate.wait(cooperative: false) }; return request.endpoint == .access ? CorpusFixture.access() : CorpusFixture.result()
        }, client = try client(transport)
        let old = Task { try await client.search("Node.js Buffer 검색") }; try await waitFor { await transport.count == 1 }
        await client.reset(); await gate.open(); await cancelled(old)
        let result = try await client.search("Node.js Buffer 검색"); XCTAssertTrue(ok(result))
        let requests = await transport.requests; XCTAssertEqual(requests.map(\.endpoint), [.access, .access, .search])
    }
    func testStale401CannotDeleteNewConcurrentGrant() async throws {
        let gate = CorpusGateFixture(), newer = "s1.synthetic_new_token_1234567890"
        let transport = CorpusTransportFixture { request, index in
            if index == 0 { return CorpusFixture.access() }
            if index == 1 { try await gate.wait(); return .init(status: 401) }
            if index == 2 { return .init(status: 401) }
            if request.endpoint == .access { return CorpusFixture.access(token: newer) }
            return CorpusFixture.result()
        }, client = try client(transport)
        let old = Task { try await client.search("Node.js Buffer slice 검색") }; try await waitFor { await transport.count == 2 }
        let second = try await client.search("Node.js Buffer subarray 검색"); XCTAssertTrue(ok(second)); await gate.open()
        let first = try await old.value; XCTAssertTrue(ok(first))
        let requests = await transport.requests; XCTAssertEqual(requests.filter { $0.endpoint == .access }.count, 2); XCTAssertEqual(requests.last?.bearer, newer)
    }
    func testRequestAuthorityAndDebugDescriptionsExcludeCredentialsAndBody() throws {
        let body = try JSONSerialization.data(withJSONObject: ["query": "Node.js Buffer 검색", "sector": NSNull(), "limit": 5])
        let request = try CorpusHTTPRequest(endpoint: .search, body: body, bearer: CorpusFixture.token)
        XCTAssertFalse(String(describing: request).contains(CorpusFixture.token)); XCTAssertFalse(String(reflecting: request).contains("Node.js"))
        XCTAssertFalse(String(reflecting: CorpusFixture.access()).contains(CorpusFixture.token))
        XCTAssertThrowsError(try CorpusHTTPRequest(endpoint: .access, body: Data("{}".utf8), bearer: CorpusFixture.token))
        XCTAssertThrowsError(try CorpusHTTPRequest(endpoint: .search, body: body))
        XCTAssertThrowsError(try CorpusHTTPRequest(endpoint: .search, body: Data(#"{"query":"내 주소","sector":null,"limit":5}"#.utf8), bearer: CorpusFixture.token))
        XCTAssertThrowsError(try CorpusHTTPRequest(endpoint: .search, body: Data(#"{"query":"public","sector":null,"limit":5,"history":"private"}"#.utf8), bearer: CorpusFixture.token))
    }
    func testInvalidClientEndpointOrDeadlineCannotStart() {
        XCTAssertThrowsError(try client(CorpusTransportFixture(), baseURL: "https://example.org"))
        XCTAssertThrowsError(try client(CorpusTransportFixture(), timeout: 0))
        XCTAssertThrowsError(try client(CorpusTransportFixture(), timeout: 3_000_000_001))
    }
}
