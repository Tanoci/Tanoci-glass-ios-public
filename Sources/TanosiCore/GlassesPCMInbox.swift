import Foundation

public enum GlassesPCMChannel: Equatable, Sendable { case dialogue, translation }
public enum GlassesPCMFailure: Error, Equatable, Sendable { case invalidFrame, discontinuity, overflow }
public struct GlassesPCMFrame: Equatable, Sendable {
    public let index: Int
    public let pcm16k: Data
}
public struct GlassesPCMBatch: Sendable {
    public let frames: [GlassesPCMFrame]
    public let failure: GlassesPCMFailure?
}

/// Bounded handoff from the SDK callback thread, BEFORE scheduling MainActor.
/// This SDK binary's decoded path is 16kHz/mono/signed PCM16 little-endian.
/// This gate does not start hardware or prove the origin of untagged SDK frames.
/// Create a new inbox per transport generation; close the old one before stop.
public final class GlassesPCMInbox: @unchecked Sendable {
    private let lock = NSLock()
    private let channel: GlassesPCMChannel
    private var frames: [GlassesPCMFrame] = []
    private var bytes = 0
    private var lastIndex: Int?
    private var scheduled = false
    private var closed = false
    private var failure: GlassesPCMFailure?
    public init(channel: GlassesPCMChannel) { self.channel = channel }

    /// true means schedule one drain, NOT that capture/start has been confirmed.
    /// Failed queues discard all pending PCM; they never compress a lost interval.
    public func push(channel: GlassesPCMChannel, index: Int, data: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !closed, failure == nil, channel == self.channel else { return false }
        if index < 0 || data.isEmpty || !data.count.isMultiple(of: 2) || data.count > 3_200 {
            failure = .invalidFrame
        } else if let previous = lastIndex, previous == Int.max || index != previous + 1 {
            failure = .discontinuity
        } else if frames.count >= 64 || bytes + data.count > 32_000 {
            failure = .overflow
        } else {
            frames.append(GlassesPCMFrame(index: index, pcm16k: data))
            bytes += data.count; lastIndex = index
        }
        if failure != nil { frames.removeAll(); bytes = 0 }
        let launch = !scheduled; scheduled = true; return launch
    }

    public func drain() -> GlassesPCMBatch {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return GlassesPCMBatch(frames: [], failure: nil) }
        let batch = GlassesPCMBatch(frames: frames, failure: failure)
        frames.removeAll(); bytes = 0; scheduled = false
        if failure != nil { closed = true; failure = nil }
        return batch
    }
    public func close() {
        lock.lock(); defer { lock.unlock() }
        closed = true; frames.removeAll(); bytes = 0; failure = nil
    }
}
