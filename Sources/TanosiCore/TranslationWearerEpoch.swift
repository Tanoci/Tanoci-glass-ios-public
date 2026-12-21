import Foundation

/// MainActor lane owner changes this value before cancelling the retired socket.
/// A fresh ON never admits an old socket's delayed audio, captions, or errors.
public struct TranslationWearerEpoch: Sendable {
    public private(set) var enabled: Bool
    public private(set) var token = UUID()
    public init(initiallyEnabled: Bool = true) { enabled = initiallyEnabled }
    public func current(_ candidate: UUID) -> Bool { enabled && candidate == token }
    @discardableResult public mutating func change(_ value: Bool) -> Bool {
        guard enabled != value else { return false }
        enabled = value; token = UUID(); return true
    }
}
