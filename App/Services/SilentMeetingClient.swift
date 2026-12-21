import Foundation
import TanosiCore

private final class MeetingSocketLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?
    private var cancelled = false
    func attach(_ value: URLSessionWebSocketTask) {
        lock.lock(); socket = value; let stop = cancelled; lock.unlock()
        if stop { value.cancel(with: .goingAway, reason: nil) }
    }
    func cancel() {
        lock.lock(); cancelled = true; let value = socket; lock.unlock()
        value?.cancel(with: .goingAway, reason: nil)
    }
}

/// One bounded text-only transaction per segment/summary. No microphone, player,
/// tools, background retry, stored token, or arbitrary WebSocket destination.
struct SilentMeetingClient {
    let configuration: VoiceConfiguration

    func analyze(pcm: Data, installationID: String) async throws -> String {
        guard (3_200...960_000).contains(pcm.count), pcm.count.isMultiple(of: 2) else { throw MeetingFailure.invalidInput }
        return try await request(pcm: pcm, text: nil, instructions: MeetingNotes.instructions, installationID: installationID)
    }
    func summarize(notes: String, installationID: String) async throws -> String {
        var batches = try MeetingNotes.batches(notes)
        guard !batches.isEmpty else { throw MeetingFailure.invalidInput }
        // At most three reduction levels; no nonshrinking/indefinite model loop.
        for _ in 0..<3 {
            if batches.count == 1 {
                return try await request(pcm: nil, text: batches[0], instructions: MeetingNotes.summaryInstructions, installationID: installationID)
            }
            let previousUnits = batches.reduce(0) { $0 + $1.utf16.count }
            var reduced: [String] = []
            for batch in batches {
                try Task.checkCancellation()
                reduced.append(try await request(pcm: nil, text: batch, instructions: MeetingNotes.summaryInstructions, installationID: installationID))
            }
            let joined = reduced.joined(separator: "\n\n")
            guard joined.utf16.count < previousUnits else { throw MeetingFailure.limit }
            batches = try MeetingNotes.batches(joined)
        }
        throw MeetingFailure.limit
    }
    private func request(pcm: Data?, text: String?, instructions: String, installationID: String) async throws -> String {
        let lifetime = MeetingSocketLifetime()
        return try await withTaskCancellationHandler(operation: {
            try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { try await perform(pcm: pcm, text: text, instructions: instructions, installationID: installationID, lifetime: lifetime) }
                group.addTask { try await Task.sleep(nanoseconds: 95_000_000_000); throw MeetingFailure.timeout }
                defer { lifetime.cancel(); group.cancelAll() }
                guard let result = try await group.next() else { throw MeetingFailure.connection }
                return result
            }
        }, onCancel: { lifetime.cancel() })
    }
    private func perform(pcm: Data?, text: String?, instructions: String, installationID: String,
                         lifetime: MeetingSocketLifetime) async throws -> String {
        let access = try await AIAccessBroker(configuration: configuration).access(installationID: installationID)
        try Task.checkCancellation()
        var request = URLRequest(url: access.webSocketURL); request.timeoutInterval = 12
        request.setValue(try access.authorization(for: access.webSocketURL, now: .init(Int64(Date().timeIntervalSince1970))), forHTTPHeaderField: "Authorization")
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.urlCredentialStorage = nil; config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let socket = session.webSocketTask(with: request); socket.maximumMessageSize = 262_144
        lifetime.attach(socket); try Task.checkCancellation(); socket.resume()
        var machine = MeetingProtocol(instructions: instructions)
        while !machine.ready {
            let actions = try machine.receive(await receive(socket))
            for action in actions { if case .send(let message) = action { try await socket.send(.string(message)) } }
        }
        let actions: [MeetingAction]
        if let pcm {
            for offset in stride(from: 0, to: pcm.count, by: 3_200) {
                try Task.checkCancellation()
                try await socket.send(.string(machine.appendAudio(pcm.subdata(in: offset..<min(offset + 3_200, pcm.count)))))
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            actions = try machine.commitAudio()
        } else if let text {
            actions = try machine.requestText(text)
        } else { throw MeetingFailure.invalidInput }
        for action in actions { if case .send(let message) = action { try await socket.send(.string(message)) } }
        while true {
            try Task.checkCancellation()
            for action in try machine.receive(await receive(socket)) {
                if case .completed(let text) = action { return text }
                if case .send = action { throw MeetingFailure.invalidResponse }
            }
        }
    }
    private func receive(_ socket: URLSessionWebSocketTask) async throws -> Data {
        try Task.checkCancellation()
        switch try await socket.receive() {
        case .string(let text): return Data(text.utf8)
        case .data(let bytes): return bytes
        @unknown default: throw MeetingFailure.invalidResponse
        }
    }
}
