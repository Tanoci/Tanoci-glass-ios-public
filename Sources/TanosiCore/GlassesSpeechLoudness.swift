import Foundation

/// Android's optional PCM16 lift. No route, microphone or system-volume changes.
public struct GlassesSpeechLoudness: Sendable {
    private var lowByte: UInt8?
    public init() {}
    public var hasIncompleteSample: Bool { lowByte != nil }

    public static func sample(_ value: Int16) -> Int16 {
        guard value != 0 else { return 0 }
        let normalized = Float(value) / 32_768
        let lifted = Float(0.96) * Float(1.8) * normalized / (1 + (Float(1.8) - 1) * abs(normalized))
        let scaled = min(Float(0.96), max(Float(-0.96), lifted)) * 32_767
        // Kotlin roundToInt resolves exact half ties toward positive infinity.
        return Int16(clamping: Int(floor(Double(scaled) + 0.5)))
    }

    /// A split little-endian sample stays private to this response instance.
    public mutating func process(_ pcm: Data) -> Data {
        var output = Data(); output.reserveCapacity((pcm.count + (lowByte == nil ? 0 : 1)) / 2 * 2)
        for byte in pcm {
            if let lowByte {
                let converted = UInt16(bitPattern: Self.sample(Int16(bitPattern: UInt16(lowByte) | UInt16(byte) << 8)))
                output.append(UInt8(truncatingIfNeeded: converted)); output.append(UInt8(truncatingIfNeeded: converted >> 8))
                self.lowByte = nil
            } else { lowByte = byte }
        }
        return output
    }
}

public enum GlassesSpeechOutputPreference {
    public static let key = "tanoci.glassesSpeechOutput.enhanced"
    public static func isEnhanced(in defaults: UserDefaults = .standard) -> Bool {
        // A versioned app key with exact values avoids platform Boolean coercion.
        (defaults.object(forKey: key) as? String) == "enabled"
    }
    public static func setEnhanced(_ value: Bool, in defaults: UserDefaults = .standard) { defaults.set(value ? "enabled" : "disabled", forKey: key) }
}

/// #432: 이어폰 모드. 켜면 안경 기능은 그대로 쓰고 통역·대화 소리만 블루투스 이어폰(에어팟 등)으로 낸다.
/// iOS는 앱이 출력 기기를 직접 고를 수 없어, 사용자가 출력 선택 버튼에서 이어폰을 고른다.
public enum EarphoneOutputPreference {
    public static let key = "tanoci.audioOutput.earphone"
    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        (defaults.object(forKey: key) as? String) == "enabled"
    }
    public static func setEnabled(_ value: Bool, in defaults: UserDefaults = .standard) { defaults.set(value ? "enabled" : "disabled", forKey: key) }
    /// 안경(M08 계열) 스피커가 아닌 블루투스 출력 이름이면 이어폰으로 본다.
    public static func isEarphoneName(_ name: String) -> Bool { !name.uppercased().contains("M08") }
}
