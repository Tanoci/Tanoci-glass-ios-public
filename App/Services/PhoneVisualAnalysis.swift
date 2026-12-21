import Foundation
import TanosiCore

private final class VisualSocketLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?, cancelled = false
    func attach(_ value: URLSessionWebSocketTask) {
        lock.lock(); socket = value; let stopped = cancelled; lock.unlock()
        if stopped { value.cancel(with:.goingAway,reason:nil) }
    }
    func cancel() {
        lock.lock(); cancelled = true; let value = socket; lock.unlock()
        value?.cancel(with:.goingAway,reason:nil)
    }
}
private final class VisualSocketConnection: VisualAnalysisConnection, @unchecked Sendable {
    private let socket: URLSessionWebSocketTask, lifetime: VisualSocketLifetime
    init(socket: URLSessionWebSocketTask, lifetime: VisualSocketLifetime) { self.socket = socket; self.lifetime = lifetime }
    func send(_ text: String) async throws { try Task.checkCancellation(); try await socket.send(.string(text)); try Task.checkCancellation() }
    func receive() async throws -> Data {
        try Task.checkCancellation()
        switch try await socket.receive() {
        case .string(let text): return Data(text.utf8)
        case .data(let data): return data
        @unknown default: throw VisualAnalysisFailure.invalidResponse
        }
    }
    func cancel() { lifetime.cancel() }
}

/// One isolated 25-second broker/visual session. Callers must supply a fresh,
/// normalized capture and a revocable owner; never uses the live voice socket.
/// Customer inspect_view uses this session separately from its spoken answer.
struct PhoneVisualAnalysis {
    let configuration: VoiceConfiguration
    func analyze(jpeg: Data, question: String, installationID: String,
                 maySend: @escaping @Sendable () async -> Bool) async throws -> VisualAnalysisEvidence {
        // Reject oversized/invalid inputs before broker access or socket creation.
        _ = try VisualAnalysisProtocol(jpeg:jpeg,question:question)
        let lifetime = VisualSocketLifetime()
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of:VisualAnalysisEvidence.self) { group in
                group.addTask { try await perform(jpeg:jpeg,question:question,installationID:installationID,maySend:maySend,lifetime:lifetime) }
                group.addTask { try await Task.sleep(nanoseconds:25_000_000_000); throw VisualAnalysisFailure.timeout }
                defer { lifetime.cancel(); group.cancelAll() }
                guard let result = try await group.next() else { throw VisualAnalysisFailure.provider }
                try Task.checkCancellation(); guard await maySend() else { throw CancellationError() }; return result
            }
        } onCancel: { lifetime.cancel() }
    }
    private func perform(jpeg: Data, question: String, installationID: String,
                         maySend: @escaping @Sendable () async -> Bool, lifetime: VisualSocketLifetime) async throws -> VisualAnalysisEvidence {
        try Task.checkCancellation(); guard await maySend() else { throw CancellationError() }
        let access = try await AIAccessBroker(configuration:configuration).access(installationID:installationID)
        try Task.checkCancellation(); guard await maySend() else { throw CancellationError() }
        var request = URLRequest(url:access.webSocketURL); request.timeoutInterval = 3
        request.setValue(try access.authorization(for:access.webSocketURL,now:.init(Int64(Date().timeIntervalSince1970))),forHTTPHeaderField:"Authorization")
        let options = URLSessionConfiguration.ephemeral
        options.httpShouldSetCookies = false; options.urlCredentialStorage = nil; options.urlCache = nil
        let session = URLSession(configuration:options,delegate:NoRedirectSessionDelegate(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let socket = session.webSocketTask(with:request); socket.maximumMessageSize = 262_144
        lifetime.attach(socket); try Task.checkCancellation(); guard await maySend() else { throw CancellationError() }; socket.resume()
        return try await VisualAnalysisExchange.run(jpeg:jpeg,question:question,
            connection:VisualSocketConnection(socket:socket,lifetime:lifetime),maySend:maySend)
    }
}
