import Foundation

/// Public read-only tools may continue an explicitly started voice session.
/// This gate grants neither OS location access nor permission to show a prompt.
@MainActor public final class ConversationReadAccess {
    public private(set) var owner: UUID?
    private let foreground: @MainActor () -> Bool
    private let background: @MainActor () -> Bool
    public init(foreground: @escaping @MainActor () -> Bool, background: @escaping @MainActor () -> Bool) {
        self.foreground = foreground; self.background = background
    }
    public func bind(_ owner: UUID?) { self.owner = owner }
    public var mayPresentConsent: Bool { foreground() }
    public var mayRead: Bool { permits(owner) }
    public func permits(_ capturedOwner: UUID?) -> Bool {
        if let capturedOwner, capturedOwner != owner { return false }
        return foreground() || (background() && capturedOwner != nil && capturedOwner == owner)
    }
}
