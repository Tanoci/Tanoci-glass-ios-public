import Foundation

/// Local phrase templates. This is a wake gesture, not speaker authentication.
public struct PersonalWakeProfile: Codable, Sendable {
    public let templates: [[[Float]]]
    public let threshold: Float

    public var isValid: Bool {
        templates.count == 4 && templates.allSatisfy(PersonalWakeFeatures.valid) &&
            threshold.isFinite && (0.12...0.32).contains(threshold)
    }

    public init(samples: [[[Float]]]) throws {
        guard samples.count == 4, samples.allSatisfy(PersonalWakeFeatures.valid) else { throw PersonalWakeError.invalidSamples }
        let distances = (0..<4).flatMap { i in ((i + 1)..<4).map { PersonalWakeFeatures.distance(samples[i], samples[$0]) } }
        guard distances.allSatisfy({ $0.isFinite && $0 < 0.36 }) else { throw PersonalWakeError.differentPronunciation }
        templates = samples
        threshold = min(0.32, max(0.12, (distances.max() ?? 0) * 1.35 + 0.025))
    }

    /// "타노시 + 명령"처럼 호출어 뒤에 말이 이어진 경우 (#365). 소리 앞부분을 0.1초씩 늘려 가며 잘라 호출어인지 본다.
    /// 특징은 문장 전체 평균으로 정규화되므로 반드시 잘라낸 소리에서 다시 뽑는다. 맞으면 호출어가 끝나는 바이트 위치를 돌려준다.
    /// 뒤에 남는 명령이 0.4초보다 짧으면 명령이 없다고 본다.
    public func commandSplit(_ pcm: Data) -> Int? {
        guard isValid, pcm.count.isMultiple(of: 2) else { return nil }
        let step = 3_200, minimumCommand = 12_800
        var best: (end: Int, score: Float)?
        var end = 11_200
        while end <= min(70_400, pcm.count - minimumCommand) {
            if let sample = try? PersonalWakeFeatures.extract(pcm.prefix(end)), matches(sample) {
                let score = templates.map { PersonalWakeFeatures.distance($0, sample) }.sorted()[1]
                if best == nil || score < best!.score { best = (end, score) }
            }
            end += step
        }
        return best?.end
    }

    public func matches(_ sample: [[Float]]) -> Bool {
        guard PersonalWakeFeatures.valid(sample), isValid else { return false }
        let scores = templates.map { PersonalWakeFeatures.distance($0, sample) }.sorted()
        return scores[1] <= threshold && (scores[0] + scores[1]) / 2 <= threshold * 0.9
    }
}

public enum PersonalWakeError: Error, Equatable {
    case invalidSamples, differentPronunciation
}

/// Keeps an existing saved profile untouched until all four phrases agree.
public final class PersonalWakeEnrollment {
    private var samples = [[[Float]]]()
    public var count: Int { samples.count }
    public init() {}

    @discardableResult public func accept(_ sample: [[Float]]) throws -> PersonalWakeProfile? {
        guard PersonalWakeFeatures.valid(sample) else { throw PersonalWakeError.invalidSamples }
        guard samples.allSatisfy({ PersonalWakeFeatures.distance($0, sample) < 0.36 }) else {
            throw PersonalWakeError.differentPronunciation
        }
        guard samples.count < 4 else { throw PersonalWakeError.invalidSamples }
        samples.append(sample)
        return samples.count == 4 ? try PersonalWakeProfile(samples: samples) : nil
    }
}

public enum PersonalWakeFeatures {
    private static let dimensions = 12
    private static let fftSize = 512
    private static let window = (0..<400).map { 0.54 - 0.46 * cos(2 * Double.pi * Double($0) / 399) }
    private static let bins: [Int] = (0..<42).map { index in
        let mel = 2595 * log10(1 + 80.0 / 700) +
            (2595 * log10(1 + 7600.0 / 700) - 2595 * log10(1 + 80.0 / 700)) * Double(index) / 41
        return min(256, max(0, Int(floor(513 * 700 * (pow(10, mel / 2595) - 1) / 16_000))))
    }

    public static func valid(_ frames: [[Float]]) -> Bool {
        (1...220).contains(frames.count) && frames.allSatisfy { $0.count == dimensions && $0.allSatisfy(\.isFinite) }
    }

    /// PCM16LE, mono 16 kHz; keeps only 12 normalized MFCC coefficients per frame.
    public static func extract(_ pcm: Data) throws -> [[Float]] {
        guard pcm.count.isMultiple(of: 2), (11_200...70_400).contains(pcm.count) else { throw PersonalWakeError.invalidSamples }
        var samples = [Float](repeating: 0, count: pcm.count / 2)
        pcm.withUnsafeBytes { bytes in
            for i in samples.indices {
                let value = UInt16(bytes[i * 2]) | UInt16(bytes[i * 2 + 1]) << 8
                samples[i] = Float(Int16(bitPattern: value)) / 32768
            }
        }
        defer { for index in samples.indices { samples[index] = 0 } }
        let count = 1 + (samples.count - 400) / 160
        var frames = [[Float]](); frames.reserveCapacity(count)
        for index in 0..<count {
            let offset = index * 160
            var real = [Double](repeating: 0, count: fftSize)
            var imaginary = [Double](repeating: 0, count: fftSize)
            for i in 0..<400 {
                let position = offset + i
                real[i] = (Double(samples[position]) - 0.97 * Double(position > 0 ? samples[position - 1] : 0)) * window[i]
            }
            fft(&real, &imaginary)
            let power = (0...256).map { real[$0] * real[$0] + imaginary[$0] * imaginary[$0] }
            var logMel = [Double](repeating: 0, count: 40)
            for band in 0..<40 {
                let left = bins[band], center = bins[band + 1], right = bins[band + 2]
                var energy = 0.0
                if left < center { for k in left..<center { energy += power[k] * Double(k - left) / Double(center - left) } }
                if center < right { for k in center..<right { energy += power[k] * Double(right - k) / Double(right - center) } }
                logMel[band] = log(max(energy, 1e-10))
            }
            frames.append((0..<dimensions).map { coefficient in
                Float((0..<40).reduce(0.0) { $0 + logMel[$1] * cos(Double.pi * Double(coefficient + 1) * (Double($1) + 0.5) / 40) })
            })
        }
        let mean = (0..<dimensions).map { dimension in frames.reduce(0) { $0 + $1[dimension] } / Float(frames.count) }
        for index in frames.indices {
            for dimension in 0..<dimensions { frames[index][dimension] -= mean[dimension] }
            let norm = sqrt(frames[index].reduce(0) { $0 + $1 * $1 })
            if norm > 1e-6 { for dimension in 0..<dimensions { frames[index][dimension] /= norm } }
        }
        return frames
    }

    static func distance(_ a: [[Float]], _ b: [[Float]]) -> Float {
        guard valid(a), valid(b) else { return .infinity }
        var previous = [Float](repeating: .infinity, count: b.count + 1); previous[0] = 0
        for i in a.indices {
            var row = [Float](repeating: .infinity, count: b.count + 1)
            for j in b.indices where abs(Float(i + 1) / Float(a.count) - Float(j + 1) / Float(b.count)) <= 0.3 {
                let dot = (0..<dimensions).reduce(0) { $0 + a[i][$1] * b[j][$1] }
                let cost = 1 - dot
                row[j + 1] = min(previous[j] + 2 * cost, previous[j + 1] + cost, row[j] + cost)
            }
            previous = row
        }
        return previous[b.count] / Float(a.count + b.count)
    }

    private static func fft(_ real: inout [Double], _ imaginary: inout [Double]) {
        var j = 0
        for i in 1..<fftSize {
            var bit = fftSize >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { real.swapAt(i, j); imaginary.swapAt(i, j) }
        }
        var length = 2
        while length <= fftSize {
            let angle = -2 * Double.pi / Double(length)
            let wr = cos(angle), wi = sin(angle)
            for start in stride(from: 0, to: fftSize, by: length) {
                var cr = 1.0, ci = 0.0
                for offset in 0..<(length / 2) {
                    let a = start + offset, b = a + length / 2
                    let tr = real[b] * cr - imaginary[b] * ci
                    let ti = real[b] * ci + imaginary[b] * cr
                    real[b] = real[a] - tr; imaginary[b] = imaginary[a] - ti
                    real[a] += tr; imaginary[a] += ti
                    let next = cr * wr - ci * wi
                    ci = cr * wi + ci * wr; cr = next
                }
            }
            length *= 2
        }
    }
}

/// 20 ms VAD frames. Silence calibration is 0.8 s, phrase audio is at most 3.2 s.
public final class PersonalWakeSegmenter {
    private var frame = [Float](); private var noise = [Float]()
    private var pre = [[Float]](); private var speech = [[Float]]()
    private var silent = 0, loud = 0, blocked = false
    private var threshold: Float = 0.008
    public var calibrated: Bool { noise.count >= 40 }
    /// 호출어 대기에서는 "타노시 + 명령"을 받기 위해 최대 8초 문장까지 넘긴다 (#365). 등록은 기존 3.2초 그대로.
    public var allowsLongPhrases = false

    public init() { frame.reserveCapacity(320) }

    public func append(_ pcm: Data) -> [Data] {
        guard pcm.count.isMultiple(of: 2), pcm.count <= 64_000 else { reset(); return [] }
        var phrases = [Data]()
        pcm.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: bytes.count, by: 2) {
                let value = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
                frame.append(Float(Int16(bitPattern: value)) / 32768)
                if frame.count == 320 {
                    if let phrase = process(frame) { phrases.append(phrase) }
                    for index in frame.indices { frame[index] = 0 }
                    frame.removeAll(keepingCapacity: true)
                }
            }
        }
        return phrases
    }

    public func reset() {
        for index in frame.indices { frame[index] = 0 }
        clearAudio()
        frame.removeAll(); noise.removeAll()
        silent = 0; loud = 0; blocked = false; threshold = 0.008
    }

    private func process(_ samples: [Float]) -> Data? {
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / 320)
        if !calibrated {
            noise.append(rms)
            if calibrated { threshold = max(0.006, noise.sorted()[20] * 3) }
            return nil
        }
        if blocked {
            silent = rms < threshold ? silent + 1 : 0
            if silent >= 20 { blocked = false; silent = 0 }
            return nil
        }
        if speech.isEmpty {
            if rms > threshold {
                speech = pre; pre.removeAll(); speech.append(samples); loud = 1; silent = 0
            } else {
                pre.append(samples)
                if pre.count > 8 {
                    for index in pre[0].indices { pre[0][index] = 0 }
                    pre.removeFirst()
                }
            }
            return nil
        }
        speech.append(samples)
        if rms > threshold { loud += 1; silent = 0 } else { silent += 1 }
        let limit = allowsLongPhrases ? 400 : 160
        if speech.count >= limit {
            guard allowsLongPhrases else { clearAudio(); blocked = true; silent = 0; return nil }
            silent = 18 // 너무 긴 말은 여기서 끊어 넘긴다.
        }
        guard silent >= 18 else { return nil }
        let kept = speech.count - 13
        defer { clearAudio(); silent = 0; loud = 0; blocked = true }
        guard loud >= 12, (5600...(allowsLongPhrases ? 128_000 : 35200)).contains(kept * 320) else { return nil }
        var data = Data(capacity: kept * 640)
        for frame in speech.prefix(kept) {
            for sample in frame {
                let value = UInt16(bitPattern: Int16(clamping: Int((sample * 32768).rounded())))
                data.append(UInt8(truncatingIfNeeded: value)); data.append(UInt8(truncatingIfNeeded: value >> 8))
            }
        }
        return data
    }

    private func clearAudio() {
        for outer in pre.indices { for index in pre[outer].indices { pre[outer][index] = 0 } }
        for outer in speech.indices { for index in speech[outer].indices { speech[outer][index] = 0 } }
        pre.removeAll(); speech.removeAll()
    }
}
