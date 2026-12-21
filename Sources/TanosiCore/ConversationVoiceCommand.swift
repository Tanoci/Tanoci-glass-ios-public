import Foundation

/// The voice commands printed in the glasses' manual (#337). The same words work for TANOCI AI (spoken or typed) and
/// are listed for Claude and ChatGPT in the tool descriptions, so all three do the same thing.
///
/// A command runs only when the whole utterance is the command (spaces, punctuation and polite endings aside),
/// never when it appears inside a longer sentence, a question or a negation.
public enum ConversationVoiceCommand: String, Equatable, Sendable, CaseIterable {
    /// 이어서 대화하기: "계속 대화" / "이어서 대화" / "연속 대화 켜"
    case followUpOn
    /// 한 번씩만 대화하기: "한 번씩만" / "연속 대화 꺼" / "그만 이어"
    case followUpOff
    /// 타임머신 컷 켜기: "타임머신 (컷) 켜/켜기/시작/활성화"
    case timeMachineOn
    /// 타임머신 컷 끄기: "타임머신 (컷) 꺼/끄기/종료/그만/멈춰/중지/해제/비활성화"
    case timeMachineOff
    /// 지나간 영상 저장: "타임머신샷/컷/찍어/영상/저장/담아", "방금 그거 찍어", "아까 그 장면 저장"
    case timeMachineSave

    /// The manual's phrases, exactly as printed. Tests check that every one of them is recognized.
    public static let manualPhrases: [ConversationVoiceCommand: [String]] = [
        .followUpOn: ["계속 대화", "이어서 대화", "연속 대화 켜"],
        .followUpOff: ["한 번씩만", "연속 대화 꺼", "그만 이어"],
        .timeMachineOn: ["타임머신 켜", "타임머신 켜기", "타임머신 시작", "타임머신 활성화",
                         "타임머신 컷 켜", "타임머신 컷 켜기", "타임머신 컷 시작", "타임머신 컷 활성화"],
        .timeMachineOff: ["타임머신 꺼", "타임머신 끄기", "타임머신 종료", "타임머신 그만", "타임머신 멈춰", "타임머신 중지",
                          "타임머신 해제", "타임머신 비활성화",
                          "타임머신 컷 꺼", "타임머신 컷 끄기", "타임머신 컷 종료", "타임머신 컷 그만", "타임머신 컷 멈춰",
                          "타임머신 컷 중지", "타임머신 컷 해제", "타임머신 컷 비활성화"],
        .timeMachineSave: ["타임머신샷", "타임머신 컷", "타임머신 찍어", "타임머신 영상", "타임머신 저장", "타임머신 담아",
                           "방금 그거 찍어", "아까 그 장면 저장"],
    ]

    /// The words a tool description gives Claude, ChatGPT and TANOCI AI for this command.
    public var phraseList: String { (Self.manualPhrases[self] ?? []).map { "\"\($0)\"" }.joined(separator: ", ") }

    public static func detect(_ utterance: String) -> Self? {
        let raw = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.count <= 40 else { return nil }
        // Questions, negations and quoted words are talk about a command, not the command.
        if raw.range(of: #"\?|？|하지\s*마|지\s*마|말고|취소|아니|않|라고|라는|뭐야|뭐지|어떻게|왜|["'“”‘’`]"#, options: .regularExpression) != nil {
            return nil
        }
        var text = raw.replacingOccurrences(of: #"[\s.,!。！~…]+"#, with: "", options: .regularExpression)
        // Speech-recognition spellings of the same words.
        text = text.replacingOccurrences(of: #"컷트|커트|커드|컽"#, with: "컷", options: .regularExpression)
            .replacingOccurrences(of: #"타임머쉰|타임머씬|타임머신에"#, with: "타임머신", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:지금|바로|이제|그럼)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "좀", with: "")
            // "타임머신을 켜", "컷을 저장": object particles.
            .replacingOccurrences(of: #"(타임머신|컷|대화|영상|장면)(?:을|를)"#, with: "$1", options: .regularExpression)
        // Polite and request endings: "켜줘" → "켜", "시작해 주세요" → "시작", "저장해요" → "저장".
        for _ in 0..<3 {
            let trimmed = text.replacingOccurrences(of: #"(?:주세요|주라|줘요|줘|요|해)$"#, with: "", options: .regularExpression)
            if trimmed == text { break }
            text = trimmed
        }
        guard !text.isEmpty else { return nil }
        func whole(_ pattern: String) -> Bool { text.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil }

        // Off before on: "비활성화" ends with "활성화".
        if whole("타임머신(?:컷)?(?:꺼|끄기|종료|그만|멈춰|중지|해제|비활성화)") { return .timeMachineOff }
        if whole("타임머신(?:컷)?(?:켜|켜기|시작|활성화)") { return .timeMachineOn }
        // "타임머신 컷" alone saves; "타임머신 컷 켜" (above) turns it on.
        if whole("타임머신(?:샷|컷)|타임머신(?:컷|영상)?(?:찍어|영상|저장|담아)|방금그거찍어|아까그장면저장") { return .timeMachineSave }
        if whole("계속대화|이어서대화|연속대화(?:켜|켜기|시작)") { return .followUpOn }
        if whole("한번씩만(?:대화)?|연속대화(?:꺼|끄기)|그만이어") { return .followUpOff }
        return nil
    }

    /// The app runs a manual phrase the moment it is heard, while the model may answer the same words with
    /// `voice_command`. The command that ran is remembered with the user's speech item, so the model's call for that
    /// same item does not run it twice. Another request (another item) always runs.
    @MainActor private static var lastRun: (command: ConversationVoiceCommand, itemID: String, at: Date)?
    @MainActor public static func noteRun(_ command: ConversationVoiceCommand, itemID: String, at now: Date = Date()) {
        lastRun = (command, itemID, now)
    }
    @MainActor public static func ranRecently(_ command: ConversationVoiceCommand, itemID: String, within seconds: TimeInterval = 30,
                                              now: Date = Date()) -> Bool {
        guard let lastRun, lastRun.command == command, lastRun.itemID == itemID, !itemID.isEmpty else { return false }
        return now.timeIntervalSince(lastRun.at) < seconds
    }

    /// What TANOCI says back when the command is done.
    public var reply: String {
        switch self {
        case .followUpOn: return "이제 계속 이어서 대화할게요."
        case .followUpOff: return "이제 한 번씩만 대답할게요. 대답한 뒤에는 대기 모드로 기다려요."
        case .timeMachineOn: return "타임머신을 켰어요."
        case .timeMachineOff: return "타임머신을 껐어요."
        case .timeMachineSave: return "지난 영상을 저장했어요."
        }
    }
}
