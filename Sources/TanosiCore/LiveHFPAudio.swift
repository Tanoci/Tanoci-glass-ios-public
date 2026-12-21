import Foundation

public struct LiveHFPPort: Equatable, Sendable {
    public let uid: String
    public let name: String
    public let isHFP: Bool
    public init(uid: String, name: String, isHFP: Bool) { self.uid = uid; self.name = name; self.isHFP = isHFP }
}
public enum LiveHFPFailure: Error, Equatable, Sendable {
    case permissionDenied, missing, ambiguous, routeChanged, invalidPCM, stale, overflow, stopped
}
public enum LiveHFPRoutingPolicy {
    /// Port names are a device-family heuristic, as on Android, not BLE identity proof.
    public static func isM08(_ port: LiveHFPPort) -> Bool {
        port.isHFP && !port.uid.isEmpty && port.name.uppercased().range(
            of: "(^|[^A-Z0-9])M08[A-Z0-9]([^A-Z0-9]|$)", options: .regularExpression) != nil
    }
    public static func select(_ available: [LiveHFPPort]) throws -> LiveHFPPort {
        let matching = available.filter(isM08)
        let ids = Set(matching.map(\.uid))
        guard !ids.isEmpty else { throw LiveHFPFailure.missing }
        guard ids.count == 1, let port = matching.first,
              matching.allSatisfy({ $0 == port }) else { throw LiveHFPFailure.ambiguous }
        return port
    }
    public static func matches(expected: LiveHFPPort, inputs: [LiveHFPPort], outputs: [LiveHFPPort]) -> Bool {
        guard inputs.count == 1, outputs.count == 1, isM08(expected), isM08(inputs[0]), isM08(outputs[0]) else { return false }
        return inputs[0].uid == expected.uid && normalized(inputs[0].name) == normalized(expected.name) &&
            normalized(outputs[0].name) == normalized(expected.name)
    }
    private static func normalized(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").uppercased()
    }
}

public struct LiveCapturedPCM: Sendable {
    public let data: Data
    /// Monotonic host time of the first input sample, not UI delivery time.
    public let capturedAt: Double
    public init(data: Data, capturedAt: Double) { self.data = data; self.capturedAt = capturedAt }
}
public struct LiveHFPPacket: Equatable, Sendable {
    public let pcm16k: Data
    public let sampleIndex: Int64
    public let capturedAt: Double
}
/// Consumes converted 16 kHz mono PCM16LE and emits complete 20 ms packets.
/// Never pads a missing interval with data from a different microphone/session.
public struct LiveHFPPacketizer {
    private var pending = Data()
    private var anchor: Double?
    private var lastCapturedAt: Double?
    private var receivedSamples: Int64 = 0
    private var emittedSamples: Int64 = 0
    private var failed = false
    public init() {}
    public mutating func append(_ chunk: LiveCapturedPCM, now: Double) throws -> [LiveHFPPacket] {
        guard !failed else { throw LiveHFPFailure.stopped }
        do {
            guard !chunk.data.isEmpty, chunk.data.count <= 6_400, chunk.data.count.isMultiple(of: 2),
                  chunk.capturedAt.isFinite, now.isFinite, chunk.capturedAt >= 0, now >= chunk.capturedAt,
                  now - chunk.capturedAt <= 0.5 else { throw LiveHFPFailure.invalidPCM }
            if let anchor {
                let expected = anchor + Double(receivedSamples) / 16_000
                guard chunk.capturedAt > (lastCapturedAt ?? -1), abs(chunk.capturedAt - expected) <= 0.05 else { throw LiveHFPFailure.stale }
            } else { anchor = chunk.capturedAt }
            guard receivedSamples <= Int64.max - Int64(chunk.data.count / 2) else { throw LiveHFPFailure.overflow }
            lastCapturedAt = chunk.capturedAt
            receivedSamples += Int64(chunk.data.count / 2); pending.append(chunk.data)
            var packets: [LiveHFPPacket] = []
            while pending.count >= 640 {
                packets.append(LiveHFPPacket(pcm16k: Data(pending.prefix(640)), sampleIndex: emittedSamples,
                    capturedAt: anchor! + Double(emittedSamples) / 16_000))
                emittedSamples += 320; pending.removeFirst(640)
            }
            return packets
        } catch { failed = true; pending.removeAll(); throw error }
    }
}

public struct LiveHFPBatch: Sendable {
    public let chunks: [LiveCapturedPCM]
    public let failure: LiveHFPFailure?
}
/// Bounded before scheduling MainActor; one instance per physical capture attempt.
public final class LiveHFPInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [LiveCapturedPCM] = []
    private var bytes = 0
    private var scheduled = false
    private var closed = false
    private var failure: LiveHFPFailure?
    public init() {}
    public func push(_ chunk: LiveCapturedPCM) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !closed, failure == nil else { return false }
        if chunk.data.isEmpty || !chunk.data.count.isMultiple(of: 2) || chunk.data.count > 6_400 || !chunk.capturedAt.isFinite {
            failure = .invalidPCM
        } else if chunks.count >= 64 || bytes + chunk.data.count > 32_000 { failure = .overflow }
        else { chunks.append(chunk); bytes += chunk.data.count }
        if failure != nil { chunks.removeAll(); bytes = 0 }
        let launch = !scheduled; scheduled = true; return launch
    }
    public func reject(_ error: LiveHFPFailure) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return false }
        failure = error; chunks.removeAll(); bytes = 0
        let launch = !scheduled; scheduled = true; return launch
    }
    public func drain() -> LiveHFPBatch {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return LiveHFPBatch(chunks: [], failure: nil) }
        let batch = LiveHFPBatch(chunks: chunks, failure: failure)
        chunks.removeAll(); bytes = 0; scheduled = false
        if failure != nil { closed = true; failure = nil }
        return batch
    }
    public func close() {
        lock.lock(); defer { lock.unlock() }
        closed = true; chunks.removeAll(); bytes = 0; failure = nil
    }
}
