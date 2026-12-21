import Foundation

public enum ConversationInputAction: Equatable, Sendable { case restartCapture, microphoneMissing }

/// Android's eight-second input continuity windows. Silence PCM is valid input;
/// this does not infer speech, switch microphones, or reconnect the network.
public struct ConversationInputWatchdog: Sendable {
    public private(set) var captureID: UUID
    public private(set) var retrying = false
    public private(set) var closed = false
    private var received = false
    private var next: Int64
    public init(now: Int64, captureID: UUID = UUID()) {
        self.captureID = captureID; next = Self.after(now)
    }
    /// Call only after a successful socket send on the current transport.
    /// Capture identity prevents an old in-flight frame proving a new capture.
    @discardableResult public mutating func sentFrame(captureID: UUID) -> Bool {
        guard !closed, self.captureID == captureID else { return false }
        received = true; return true
    }
    public mutating func poll(now: Int64, enabled: Bool) -> ConversationInputAction? {
        guard !closed else { return nil }
        if !enabled {
            next = Self.after(now); received = false; retrying = false; return nil
        }
        guard now >= next else { return nil }
        next = Self.after(now)
        if received { received = false; retrying = false; return nil }
        if !retrying { retrying = true; captureID = UUID(); return .restartCapture }
        close(); return .microphoneMissing
    }
    public mutating func close() { closed = true; received = false; retrying = false }
    private static func after(_ now: Int64) -> Int64 { min(max(0, now), Int64.max - 8_000) + 8_000 }
}
