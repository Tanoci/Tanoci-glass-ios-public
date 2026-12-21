import Foundation
import TanosiCore

private final class PublicResearchSocketLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?, cancelled = false
    func attach(_ value: URLSessionWebSocketTask) {
        lock.lock(); socket = value; let stopped = cancelled; lock.unlock()
        if stopped { value.cancel(with: .goingAway, reason: nil) }
    }
    func cancel() {
        lock.lock(); cancelled = true; let value = socket; lock.unlock()
        value?.cancel(with: .goingAway, reason: nil)
    }
}
private final class PublicResearchSocket: PublicResearchConnection, @unchecked Sendable {
    private let socket: URLSessionWebSocketTask, lifetime: PublicResearchSocketLifetime
    init(socket: URLSessionWebSocketTask, lifetime: PublicResearchSocketLifetime) { self.socket = socket; self.lifetime = lifetime }
    func send(_ text: String) async throws { try Task.checkCancellation(); try await socket.send(.string(text)); try Task.checkCancellation() }
    func receive() async throws -> Data {
        try Task.checkCancellation()
        switch try await socket.receive() {
        case .string(let text): return Data(text.utf8)
        case .data(let bytes): return bytes
        @unknown default: throw PublicSearchFailure.invalidResponse
        }
    }
    func cancel() { lifetime.cancel() }
}

/// Independent text-only native search provider. The public_search coordinator
/// will own routing/evidence review; this is not yet advertised as a customer tool.
struct PhonePublicResearch {
    let configuration: VoiceConfiguration
    func search(_ query: String, installationID: String) async throws -> PublicResearchResult {
        guard PublicSearchQueryPolicy.allowed(query) else { throw PublicSearchFailure.invalidQuery }
        let lifetime = PublicResearchSocketLifetime()
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: PublicResearchResult.self) { group in
                group.addTask { try await perform(query, installationID: installationID, lifetime: lifetime) }
                group.addTask { try await Task.sleep(nanoseconds: 22_000_000_000); throw PublicSearchFailure.timeout }
                defer { lifetime.cancel(); group.cancelAll() }
                guard let result = try await group.next() else { throw PublicSearchFailure.connection }
                try Task.checkCancellation(); return result
            }
        } onCancel: { lifetime.cancel() }
    }
    private func perform(_ query: String, installationID: String, lifetime: PublicResearchSocketLifetime) async throws -> PublicResearchResult {
        try Task.checkCancellation()
        let access = try await AIAccessBroker(configuration: configuration).access(installationID: installationID)
        try Task.checkCancellation()
        var request = URLRequest(url: access.webSocketURL); request.timeoutInterval = 3
        request.setValue(try access.authorization(for: access.webSocketURL, now: .init(Int64(Date().timeIntervalSince1970))), forHTTPHeaderField: "Authorization")
        let options = URLSessionConfiguration.ephemeral
        options.httpShouldSetCookies = false; options.urlCredentialStorage = nil; options.urlCache = nil
        let session = URLSession(configuration: options, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let socket = session.webSocketTask(with: request); socket.maximumMessageSize = 262_144
        lifetime.attach(socket); try Task.checkCancellation(); socket.resume()
        return try await PublicResearchExchange.run(query: query, connection: PublicResearchSocket(socket: socket, lifetime: lifetime))
    }
}
