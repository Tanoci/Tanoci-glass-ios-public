import Foundation

/// A cue may borrow an idle conversation's existing audio session. The parent
/// retains its resource lease until physical speech and its echo tail retire.
/// No PCM or utterance text is retained by this gate.
@MainActor public final class WalkingAudioGate {
    public struct Reservation: Equatable, Sendable {
        fileprivate let id: UUID
        public let usesConversationSession: Bool
    }
    private struct Participant {
        let owner: UUID
        let lease: ActivityLease
        let reserve: @MainActor () -> Bool
        let release: @MainActor () -> Void
    }
    private let activities: ActivityCoordinator
    private var participant: Participant?
    private var held: Reservation?
    private var retirement: (@MainActor () -> Void)?
    private var reserving = false
    public var busy: Bool { held != nil }
    public init(activities: ActivityCoordinator) { self.activities = activities }
    public func attach(owner: UUID, lease: ActivityLease,
                       reserve: @escaping @MainActor () -> Bool,
                       release: @escaping @MainActor () -> Void) {
        guard lease.feature == .conversation,
              lease.resources.isSuperset(of: [.microphone, .speaker]), activities.owns(lease) else { return }
        participant = Participant(owner: owner, lease: lease, reserve: reserve, release: release)
    }
    public func detach(owner: UUID) {
        if participant?.owner == owner { participant = nil }
        // An already reserved cue must still retire its original session.
    }
    public func reserve() -> Reservation? {
        guard held == nil, !reserving else { return nil }
        reserving = true; defer { reserving = false }
        if let participant, activities.owns(participant.lease) {
            guard participant.reserve() else { return nil }
            guard self.participant?.owner == participant.owner, activities.owns(participant.lease) else {
                participant.release(); return nil
            }
            let value = Reservation(id: UUID(), usesConversationSession: true)
            held = value; retirement = participant.release
            return value
        }
        guard let lease = try? activities.acquire(.navigation, resources: [.speaker]) else { return nil }
        let value = Reservation(id: UUID(), usesConversationSession: false)
        held = value; retirement = { [activities] in activities.release(lease) }
        return value
    }
    /// Caller must first finish/cancel physical TTS and any tail suppression.
    public func release(_ reservation: Reservation) {
        guard held == reservation else { return }
        let finish = retirement
        retirement = nil; held = nil
        finish?()
    }
}

/// Android's 700 ms quiet window, measured from local PCM energy rather than
/// waiting for server VAD alone. Input/output admission remains session-owned.
public struct ConversationCueQuietWindow: Sendable {
    private var lastVoiceAt: Double
    public init(startedAt: Double) { lastVoiceAt = startedAt }
    public mutating func observe(_ pcm: Data, at now: Double) {
        guard now.isFinite, !pcm.isEmpty, pcm.count <= 3_200, pcm.count.isMultiple(of: 2) else { return }
        let energy: Double = pcm.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var total = 0.0
            for index in stride(from: 0, to: bytes.count, by: 2) {
                let value = Double(Int16(bitPattern: UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8))
                total += value * value
            }
            return total / Double(bytes.count / 2)
        }
        if energy > 600 * 600 { lastVoiceAt = now }
    }
    public func allowsCue(at now: Double, turnInProgress: Bool, playing: Bool) -> Bool {
        now.isFinite && lastVoiceAt.isFinite && now - lastVoiceAt >= 0.7 && !turnInProgress && !playing
    }
    public func hasBeenQuiet(for duration: Double, at now: Double, since listeningSince: Double = 0) -> Bool {
        now.isFinite && lastVoiceAt.isFinite && listeningSince.isFinite &&
            now - max(lastVoiceAt, listeningSince) >= duration
    }
}
