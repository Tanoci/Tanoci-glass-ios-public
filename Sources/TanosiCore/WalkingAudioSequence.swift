import Foundation

/// Joins verified 24 kHz, mono, signed 16-bit speech audio without a playback handoff.
public enum WalkingAudioSequence {
    public enum Error: Swift.Error { case invalidPCM }

    public static func join(opening: Data, briefing: Data) throws -> Data {
        guard !opening.isEmpty, !briefing.isEmpty,
              opening.count.isMultiple(of: 2), briefing.count.isMultiple(of: 2),
              opening.count <= 4_320_000, briefing.count <= 4_320_000 else { throw Error.invalidPCM }
        let samples = opening.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        let lastVoice = samples.lastIndex { abs(Int32($0)) > 100 }
        let keptSamples = lastVoice.map { min(samples.count, $0 + 1 + 2_400) } ?? samples.count
        var joined = Data(opening.prefix(keptSamples * 2))
        joined.append(Data(repeating: 0, count: 2_400)) // 50 ms at 24 kHz.
        joined.append(briefing)
        return joined
    }
}
