import Foundation

/// Exact Android typed intent: UTF-16 bound, no truncation or hidden controls.
public enum ConversationTextInput {
    public static let maximumCharacters = 4_000
    public static func normalize(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf16.count <= maximumCharacters,
              !text.unicodeScalars.contains(where: {
                  ($0.value < 32 || (127...159).contains($0.value)) && $0.value != 10 && $0.value != 9
              }) else { return nil }
        return text
    }
    public enum Action: Equatable, Sendable { case disabled, connect, send }
    public static func action(draft: String, foreground: Bool, active: Bool,
                              ready: Bool, reconnecting: Bool, pending: Bool) -> Action {
        guard foreground, normalize(draft) != nil else { return .disabled }
        guard active else { return .connect }
        guard ready, !reconnecting, !pending else { return .disabled }
        return .send
    }
}
