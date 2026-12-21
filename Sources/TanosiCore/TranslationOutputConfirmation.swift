import Foundation

public struct TranslationOutputCandidate: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let glassesID: UUID
    public let outputUID: String
    public let name: String
}
/// User attribution of an OS-selected A2DP output to the connected BLE glasses.
/// Neither a matching display name nor a Bluetooth port proves that identity.
/// Confirmation is one-use, volatile, and invalidated by a route/link change.
public struct TranslationOutputConfirmation: Sendable {
    public private(set) var candidate: TranslationOutputCandidate?
    private var confirmed: UUID?
    public init() {}
    public mutating func observe(glassesID: UUID?, outputUID: String?, name: String, a2dp: Bool) {
        guard let glassesID, let outputUID, a2dp, !outputUID.isEmpty, outputUID.utf8.count <= 1_024 else { clear(); return }
        let cleaned = String(String.UnicodeScalarView(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        let display = String(cleaned.prefix(80))
        if candidate?.glassesID == glassesID, candidate?.outputUID == outputUID, candidate?.name == display { return }
        candidate = .init(id: UUID(), glassesID: glassesID, outputUID: outputUID, name: display); confirmed = nil
    }
    @discardableResult public mutating func confirm(_ displayedCandidate: UUID) -> Bool {
        guard candidate?.id == displayedCandidate else { return false }; confirmed = displayedCandidate; return true
    }
    public mutating func consume(glassesID: UUID?, currentOutputUID: String?) -> String? {
        defer { clear() }
        guard let candidate, confirmed == candidate.id, candidate.glassesID == glassesID,
              candidate.outputUID == currentOutputUID else { return nil }
        return candidate.outputUID
    }
    public mutating func clear() { candidate = nil; confirmed = nil }
}
