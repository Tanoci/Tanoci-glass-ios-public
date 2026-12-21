import Foundation

/// A sample emitted by the video-only encoder, with frame reordering disabled.
/// The platform encoder supplies sync-frame status; RTP arrival is not sufficient.
public struct EncodedVideoFrame: Equatable, Sendable {
    public let data: Data
    public let presentationTimeMicroseconds: Int64
    public let isKeyFrame: Bool
    public init(data: Data, presentationTimeMicroseconds: Int64, isKeyFrame: Bool) {
        self.data = data; self.presentationTimeMicroseconds = presentationTimeMicroseconds
        self.isKeyFrame = isKeyFrame
    }
}

public struct RollingVideoSnapshot: Equatable, Sendable {
    /// Keep this origin when appending the live frames after the shutter press.
    public let originMicroseconds: Int64
    /// Samples start with a sync frame and have timestamps rebased to zero.
    public let frames: [EncodedVideoFrame]
    public var durationMicroseconds: Int64 { frames.last?.presentationTimeMicroseconds ?? 0 }
}

public struct RollingVideoAppendResult: Equatable, Sendable {
    public let accepted: Bool
    /// An active clip must stop/recover rather than bridge this missing interval.
    public let discontinuity: Bool
}

/// Android's 15-second, keyframe-aligned pre-roll, bounded by both bytes and count.
/// One owner serializes mutation. Call reset on codec/format changes or shutdown.
public struct RollingVideoBuffer: Sendable {
    private let window: Int64
    private let maximumGap: Int64
    private let maximumBytes: Int
    private let maximumFrameBytes: Int
    private let maximumFrames: Int
    private var frames: [EncodedVideoFrame] = []
    private var lastTime: Int64?
    public private(set) var byteCount = 0
    public var frameCount: Int { frames.count }
    public var awaitingKeyFrame: Bool { frames.isEmpty }
    public var durationMicroseconds: Int64 {
        guard let first = frames.first, let last = frames.last else { return 0 }
        return last.presentationTimeMicroseconds - first.presentationTimeMicroseconds
    }

    public init(windowMicroseconds: Int64 = 15_000_000, maximumGapMicroseconds: Int64 = 2_000_000,
                maximumBytes: Int = 48 * 1_024 * 1_024, maximumFrameBytes: Int = 4 * 1_024 * 1_024,
                maximumFrames: Int = 1_200) throws {
        guard (1...60_000_000).contains(windowMicroseconds), (1...10_000_000).contains(maximumGapMicroseconds),
              (1...(128 * 1_024 * 1_024)).contains(maximumBytes), (1...maximumBytes).contains(maximumFrameBytes),
              (2...10_000).contains(maximumFrames) else { throw GlassesStreamFailure.unsupportedVideo }
        window = windowMicroseconds; maximumGap = maximumGapMicroseconds
        self.maximumBytes = maximumBytes; self.maximumFrameBytes = maximumFrameBytes; self.maximumFrames = maximumFrames
    }

    @discardableResult public mutating func append(_ frame: EncodedVideoFrame) throws -> RollingVideoAppendResult {
        let time = frame.presentationTimeMicroseconds
        guard time >= 0, !frame.data.isEmpty else { reset(); throw GlassesStreamFailure.malformedMessage }
        guard frame.data.count <= maximumFrameBytes else { reset(); throw GlassesStreamFailure.tooLarge }
        var discontinuity = false
        if let lastTime, time <= lastTime || time - lastTime > maximumGap {
            reset(); discontinuity = true
        }
        lastTime = time
        guard !frames.isEmpty || frame.isKeyFrame else {
            return RollingVideoAppendResult(accepted: false, discontinuity: discontinuity)
        }
        frames.append(frame); byteCount += frame.data.count
        let cutoff = max(0, time - window)
        if let index = frames.lastIndex(where: { $0.isKeyFrame && $0.presentationTimeMicroseconds <= cutoff }), index > 0 {
            removePrefix(index)
        }
        // Preserve decodability when a long GOP or bitrate exceeds the budget.
        while byteCount > maximumBytes || frames.count > maximumFrames {
            guard let nextKey = frames.dropFirst().firstIndex(where: { $0.isKeyFrame }) else {
                frames.removeAll(); byteCount = 0
                return RollingVideoAppendResult(accepted: false, discontinuity: true)
            }
            removePrefix(nextKey)
        }
        return RollingVideoAppendResult(accepted: true, discontinuity: discontinuity)
    }

    public func snapshot() -> RollingVideoSnapshot? {
        guard let first = frames.first, first.isKeyFrame else { return nil }
        let origin = first.presentationTimeMicroseconds
        return RollingVideoSnapshot(originMicroseconds: origin, frames: frames.map {
            EncodedVideoFrame(data: $0.data, presentationTimeMicroseconds: $0.presentationTimeMicroseconds - origin, isKeyFrame: $0.isKeyFrame)
        })
    }
    public mutating func reset() { frames.removeAll(); byteCount = 0; lastTime = nil }
    private mutating func removePrefix(_ count: Int) {
        byteCount -= frames.prefix(count).reduce(0) { $0 + $1.data.count }
        frames.removeFirst(count)
    }
}
