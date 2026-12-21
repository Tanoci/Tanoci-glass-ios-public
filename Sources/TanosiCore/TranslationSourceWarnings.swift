import Foundation

/// Content-free Android NativeSourceWarningCode values. Recovery means PCM
/// crossed source admission; it does not claim physical playback completion.
public enum TranslationSourceWarningCode: String, Equatable, Sendable {
    case identityUnresolved = "source_identity_unresolved"
    case languageUncertain = "source_language_uncertain"
    case audioCapacity = "source_audio_capacity"
    case identityRecovered = "source_identity_recovered"
    case identityRetired = "source_identity_retired"

    public var message: String? {
        switch self {
        case .identityUnresolved: return "통역 응답의 확인 정보가 도착하지 않아 일부 음성을 재생하지 못했어요."
        case .languageUncertain: return "통역할 언어를 안전하게 확인하지 못해 일부 음성을 재생하지 않았어요."
        case .audioCapacity: return "통역 음성 확인 대기 한도를 넘어 일부 음성을 재생하지 않았어요."
        case .identityRecovered, .identityRetired: return nil
        }
    }
}

/// Owned synchronously by the MainActor router. A lane recovering or retiring
/// cannot clear the other lane's warning. Replacement preserves insertion order.
public struct TranslationSourceWarnings: Sendable {
    private var lanes: [(wearer: Bool, code: TranslationSourceWarningCode)] = []
    public init() {}
    public mutating func unresolved(wearer: Bool, code: TranslationSourceWarningCode) -> TranslationSourceWarningCode? {
        guard code.message != nil else { return nil }
        if let index = lanes.firstIndex(where: { $0.wearer == wearer }) { lanes[index].code = code }
        else { lanes.append((wearer, code)) }
        return code
    }
    public mutating func resolved(wearer: Bool) -> TranslationSourceWarningCode? {
        remove(wearer: wearer, terminal: .identityRecovered)
    }
    public mutating func retired(wearer: Bool) -> TranslationSourceWarningCode? {
        remove(wearer: wearer, terminal: .identityRetired)
    }
    private mutating func remove(wearer: Bool, terminal: TranslationSourceWarningCode) -> TranslationSourceWarningCode? {
        guard let index = lanes.firstIndex(where: { $0.wearer == wearer }) else { return nil }
        lanes.remove(at: index)
        return lanes.first?.code ?? terminal
    }
}

public enum TranslationWarningPresentation {
    /// Recovery must preserve a newer connection, playback or restart warning.
    public static func applying(_ warning: TranslationRoutingWarning, to message: String?) -> String? {
        switch warning {
        case .source(let code):
            if let text = code.message { return text }
            let sourceMessages = [TranslationSourceWarningCode.identityUnresolved, .languageUncertain, .audioCapacity].compactMap(\.message)
            return message.map { sourceMessages.contains($0) } == true ? nil : message
        case .suppressedNonKorean: return "한국어가 아닌 음성이 감지돼 해당 통역 재생을 중단했어요."
        case .wearerRestartFailed: return "내 말 번역을 연결하지 못했어요. 상대방 통역은 계속됩니다. 다시 켜 주세요."
        }
    }
}
