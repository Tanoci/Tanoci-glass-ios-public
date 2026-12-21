import Foundation

public struct GlassesTransferProgress: Equatable, Sendable {
    public let receivedBytes: Int64
    public let expectedBytes: Int64?
    public let bytesPerSecond: Int64
    public var percent: Int? {
        guard let expectedBytes, expectedBytes > 0 else { return nil }
        return min(100, max(0, Int(Double(receivedBytes) / Double(expectedBytes) * 100)))
    }
    public var label: String {
        var parts: [String] = []
        if let percent { parts.append("\(percent)%") }
        if bytesPerSecond > 0 {
            parts.append(bytesPerSecond >= 1_024 * 1_024 ? String(format: "%.1f MB/s", Double(bytesPerSecond) / (1_024 * 1_024)) : "\(bytesPerSecond / 1_024) KB/s")
        }
        return parts.joined(separator: " · ")
    }
}

/// Monotonic byte/time samples, at most four ordinary UI updates a second.
/// Progress describes transferred bytes, never decoder/store/Photos completion.
public struct GlassesTransferMeter: Sendable {
    private var previousTime: Double?
    private var previousBytes: Int64 = 0
    public init() {}
    public mutating func sample(received: Int64, expected: Int64, now: Double, force: Bool = false) -> GlassesTransferProgress? {
        guard now.isFinite, now >= 0, received >= previousBytes, received >= 0,
              expected <= 0 || received <= expected else { return nil }
        let elapsed = previousTime.map { now - $0 } ?? 0
        if let previousTime, now < previousTime { return nil }
        if previousTime != nil && elapsed < 0.25 && !force { return nil }
        let rate = elapsed > 0 ? Double(received - previousBytes) / elapsed : 0
        // Guard conversion even if a malformed clock sample approaches zero.
        let speed = rate.isFinite && rate >= 0 && rate < Double(Int64.max) ? Int64(rate) : 0
        previousTime = now; previousBytes = received
        return GlassesTransferProgress(receivedBytes: received, expectedBytes: expected > 0 ? expected : nil, bytesPerSecond: speed)
    }
}
