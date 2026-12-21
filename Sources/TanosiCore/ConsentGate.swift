import Foundation

public struct PersonalizationContext: Equatable, Sendable {
    public let namespace: String
    public let authEpoch: Int64
    public let consentRevision: Int64
    public let dataEpoch: Int64
    public init(namespace: String, authEpoch: Int64, consentRevision: Int64, dataEpoch: Int64) {
        self.namespace = namespace; self.authEpoch = authEpoch
        self.consentRevision = consentRevision; self.dataEpoch = dataEpoch
    }
    fileprivate func sameAuthorization(as other: Self) -> Bool {
        namespace == other.namespace && authEpoch == other.authEpoch && consentRevision == other.consentRevision
    }
}

public struct ConsentTicket: Equatable {
    fileprivate let generation: UUID
    fileprivate let context: PersonalizationContext
}

/// Local policy only. Persistent pending revocations, Keychain credentials and
/// status/profile HTTP verification must be implemented before live enrollment.
@MainActor public final class ConsentGate {
    public private(set) var enabled = false
    public private(set) var needsVerification = true
    private var generation = UUID()
    private var context: PersonalizationContext?
    private var expiresAt = EpochMilliseconds(0)
    public init() {}

    /// Explicit UI consent alone cannot enable uploads: fresh server verification is required.
    public func optIn() {
        generation = UUID(); enabled = true; needsVerification = true; context = nil
    }
    public func turnOff() {
        generation = UUID(); enabled = false; needsVerification = true; context = nil
    }
    public func requireRestartVerification() {
        generation = UUID(); needsVerification = true; context = nil
    }
    public var verificationGeneration: UUID { generation }

    @discardableResult public func verify(
        status: PersonalizationContext, profile: PersonalizationContext,
        expiresAt: EpochMilliseconds, now: EpochMilliseconds, generation ticket: UUID
    ) -> Bool {
        guard ticket == generation, enabled else { return false }
        guard status == profile, !status.namespace.isEmpty,
              status.authEpoch >= 0, status.consentRevision >= 0, status.dataEpoch >= 0,
              now.value >= 0, expiresAt.value > now.value else {
            requireRestartVerification()
            return false
        }
        // A changed auth/consent invalidates existing requests; an ordinary data
        // update does not interrupt a voice session using the same authorization.
        if let old = context, !old.sameAuthorization(as: status) { generation = UUID() }
        context = status; self.expiresAt = expiresAt; needsVerification = false
        return true
    }

    public func capture(now: EpochMilliseconds) -> ConsentTicket? {
        guard enabled, !needsVerification, let context, now.value >= 0,
              expiresAt.value > now.value else { return nil }
        return ConsentTicket(generation: generation, context: context)
    }
    public func accepts(_ ticket: ConsentTicket, now: EpochMilliseconds) -> Bool {
        guard let current = capture(now: now) else { return false }
        return current.generation == ticket.generation && current.context.sameAuthorization(as: ticket.context)
    }
}
