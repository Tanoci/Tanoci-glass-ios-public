import Foundation

public enum WebSocketHeartbeatAction: Equatable, Sendable {
    case ping(UUID), timeout, connectionFailure
}

/// One outstanding RFC 6455 ping. Application messages are not pong receipts.
/// Clock values are monotonic milliseconds, never wall-clock dates.
public struct WebSocketHeartbeat: Sendable {
    public private(set) var closed = false
    private var next: Int64
    private var awaiting: UUID?
    private let interval: Int64
    public init(nowMilliseconds: Int64, intervalMilliseconds: Int64 = 20_000) {
        precondition(intervalMilliseconds > 0)
        interval = intervalMilliseconds
        next = Self.deadline(nowMilliseconds, after: intervalMilliseconds)
    }
    public mutating func poll(nowMilliseconds: Int64) -> WebSocketHeartbeatAction? {
        guard !closed, nowMilliseconds >= next else { return nil }
        guard awaiting == nil else { close(); return .timeout }
        let id = UUID(); awaiting = id; next = Self.deadline(nowMilliseconds, after: interval)
        return .ping(id)
    }
    public mutating func pong(id: UUID, succeeded: Bool, nowMilliseconds: Int64) -> WebSocketHeartbeatAction? {
        guard !closed, awaiting == id else { return nil }
        // A late callback cannot resurrect a connection past its pong deadline,
        // even when the timer itself was delayed by a busy foreground thread.
        if nowMilliseconds >= next { close(); return .timeout }
        if !succeeded { close(); return .connectionFailure }
        awaiting = nil; return nil
    }
    public mutating func close() { closed = true; awaiting = nil }
    private static func deadline(_ now: Int64, after duration: Int64) -> Int64 {
        min(max(0, now), Int64.max - duration) + duration
    }
}
