import Foundation

public struct CorpusHTTPRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum Endpoint: String, Sendable { case access = "/api/access", search = "/api/search" }
    public let endpoint: Endpoint, body: Data, bearer: String?
    public init(endpoint: Endpoint, body: Data, bearer: String? = nil) throws {
        switch endpoint {
        case .access:
            guard body == Data("{}".utf8), bearer == nil else { throw CorpusSearchFailure.invalidResponse }
        case .search:
            guard let bearer, CorpusSearchContract.validToken(bearer), body.count <= 4_096,
                  let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any], Set(root.keys) == ["query", "sector", "limit"],
                  let query = root["query"] as? String, PublicSearchQueryPolicy.allowed(query), root["sector"] is NSNull,
                  SearchJSON.integer(root["limit"]) == 5 else { throw CorpusSearchFailure.invalidResponse }
        }
        self.endpoint = endpoint; self.body = body; self.bearer = bearer
    }
    public var maximumResponseBytes: Int { endpoint == .access ? 8_192 : CorpusSearchContract.maximumResponseBytes }
    public var url: URL { URL(string: CorpusSearchContract.baseURL + endpoint.rawValue)! }
    public var description: String { "CorpusHTTPRequest(path=\(endpoint.rawValue), credential=[redacted], body=[withheld])" }
    public var debugDescription: String { description }
}
public struct CorpusHTTPResponse: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let status: Int, body: Data
    public init(status: Int, body: Data = Data()) { self.status = status; self.body = body }
    public var description: String { "CorpusHTTPResponse(status=\(status), body=[withheld])" }
    public var debugDescription: String { description }
}
public protocol CorpusSearchTransport: Sendable {
    /// Must cancel its physical request on task cancellation and bound its own IO.
    func post(_ request: CorpusHTTPRequest) async throws -> CorpusHTTPResponse
}

/// Public-query-only supplemental client. The lease stays in memory, acquisition
/// is serialized, and concurrent searches retain identity for 401 invalidation.
public actor CorpusSearchClient {
    private struct StoredLease { let id = UUID(); let access: CorpusAccessLease }
    private struct Waiter { let id: UUID; let continuation: CheckedContinuation<Void, Error> }
    private enum Failure: Error, Equatable { case unavailable, timeout }
    private let enabled: Bool, transport: any CorpusSearchTransport, now: @Sendable () -> Int64, timeoutNanoseconds: UInt64
    private var lease: StoredLease?, epoch = UUID(), leaseBusy = false, waiters: [Waiter] = []
    private var jobs: [UUID: Task<String, Error>] = [:]
    public init(baseURL: String = CorpusSearchContract.baseURL, transport: any CorpusSearchTransport,
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
                timeoutNanoseconds: UInt64 = 3_000_000_000) throws {
        guard CorpusSearchContract.endpointAllowed(baseURL), timeoutNanoseconds > 0, timeoutNanoseconds <= 3_000_000_000 else { throw CorpusSearchFailure.invalidResponse }
        self.enabled = !baseURL.isEmpty; self.transport = transport; self.now = now; self.timeoutNanoseconds = timeoutNanoseconds
    }
    public func search(_ query: String) async throws -> String {
        try Task.checkCancellation()
        guard PublicSearchQueryPolicy.allowed(query) else { return Self.failure("public_query_required") }
        guard enabled else { return Self.failure("corpus_disabled") }
        let id = UUID(), generation = epoch, timeout = timeoutNanoseconds
        let job = Task { [self] in
            try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { try await self.execute(query, generation: generation) }
                group.addTask { try await Task.sleep(nanoseconds: timeout); throw Failure.timeout }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        }
        jobs[id] = job; defer { jobs.removeValue(forKey: id) }
        return try await withTaskCancellationHandler {
            do {
                let result = try await job.value; try ensure(generation); return result
            } catch {
                try ensure(generation)
                if error is CancellationError { throw CancellationError() }
                return Self.failure(error is Failure && (error as? Failure) == .timeout ? "corpus_timeout" : "corpus_unavailable")
            }
        } onCancel: { job.cancel() }
    }
    public func reset() {
        epoch = UUID(); lease = nil
        for job in jobs.values { job.cancel() }
        let pending = waiters; waiters.removeAll()
        for waiter in pending { waiter.continuation.resume(throwing: CancellationError()) }
        // The physical acquisition owner must release the gate itself. Reset must
        // not let new IO overlap an old non-cooperative request still draining.
    }
    private func execute(_ query: String, generation: UUID) async throws -> String {
        try ensure(generation)
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "sector": NSNull(), "limit": 5], options: .sortedKeys)
        var access = try await credentials(generation: generation)
        var reply = try await post(.init(endpoint: .search, body: body, bearer: access.access.token), generation: generation)
        if reply.status == 401 {
            invalidate(access)
            access = try await credentials(generation: generation)
            reply = try await post(.init(endpoint: .search, body: body, bearer: access.access.token), generation: generation)
        }
        if reply.status == 401 || reply.status == 403 { invalidate(access) }
        guard (200...299).contains(reply.status) else { return Self.failure("corpus_unavailable") }
        let result = try CorpusSearchContract.evidence(reply.body, nowMS: now(), query: query)
        try ensure(generation)
        return MainToolOutputBudget.fitSearch(SearchJSON.encode(result) ?? "")
    }
    private func post(_ request: CorpusHTTPRequest, generation: UUID) async throws -> CorpusHTTPResponse {
        try ensure(generation)
        let response = try await transport.post(request)
        try ensure(generation)
        guard response.body.count <= request.maximumResponseBytes else { throw Failure.unavailable }
        return response
    }
    private func credentials(generation: UUID) async throws -> StoredLease {
        try await acquireGate(); defer { releaseGate() }
        try ensure(generation)
        let time = now(); guard time >= 0, time <= Int64.max - 900_000 else { throw Failure.unavailable }
        if let lease, lease.access.expiresAtMS > time + 5_000 { return lease }
        lease = nil
        let response = try await post(.init(endpoint: .access, body: Data("{}".utf8)), generation: generation)
        guard (200...299).contains(response.status) else { throw Failure.unavailable }
        let granted = StoredLease(access: try CorpusSearchContract.lease(response.body, nowMS: now()))
        try ensure(generation); lease = granted; return granted
    }
    private func invalidate(_ access: StoredLease) { if lease?.id == access.id { lease = nil } }
    private func ensure(_ generation: UUID) throws {
        try Task.checkCancellation(); guard epoch == generation else { throw CancellationError() }
    }
    private func acquireGate() async throws {
        try Task.checkCancellation()
        if !leaseBusy { leaseBusy = true; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { waiters.append(.init(id: id, continuation: continuation)) }
            }
        } onCancel: { Task { await self.cancelWaiter(id) } }
        // A waiter may be cancelled just as ownership is handed to it.
        do { try Task.checkCancellation() } catch { releaseGate(); throw error }
    }
    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
    private func releaseGate() {
        if waiters.isEmpty { leaseBusy = false }
        else { waiters.removeFirst().continuation.resume() }
    }
    private static func failure(_ code: String) -> String {
        SearchJSON.encode(["ok": false, "error": code])!
    }
}
