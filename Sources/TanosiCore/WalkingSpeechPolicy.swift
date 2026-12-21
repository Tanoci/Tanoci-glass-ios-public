import Foundation

enum WalkingSpeechText {
    static func explicitDecimalPoints(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\d+\\.\\d+") else { return text }
        let result = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let token = (text as NSString).substring(with: match.range)
            guard let value = Double(token), let spoken = spelledOutNumber(value) else {
                result.replaceCharacters(in: match.range, with: token.replacingOccurrences(of: ".", with: " 점 "))
                continue
            }
            result.replaceCharacters(in: match.range, with: spoken.replacingOccurrences(of: "점", with: " 점 "))
        }
        return result as String
    }

    static func spelledOutNumber(_ value: Double) -> String? {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.numberStyle = .spellOut
        return formatter.string(from: NSNumber(value: value))
    }

    static let unsafe = "건너|횡단(?:하|해)|횡단보도(?:를|로)?\\s*(?:이용|통과)|차(?:량)?(?:\\s*통행)?(?:이|가|은|는)?\\s*(?:없|안\\s*와|오지\\s*않)|안전(?:하|해|합|한|하게)|신호(?:등)?(?:이|가|는)?\\s*(?:초록|녹색|파란)|(?:초록|녹색|파란)(?:색)?\\s*신호|지금\\s*(?:가|진입)|무시|멈추지|당신|사용자의|현재\\s*(?:왼|오른)|고개|바라보|시선|[좌우오른왼쪽]+을\\s*보"
    static func matches(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
    static func guidance(_ raw: String) -> String? {
        guard raw.utf16.count <= 1_000, !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" }) else { return nil }
        let spoken = explicitDecimalPoints(raw)
        let sentences = spoken.replacingOccurrences(of: "<[^>]{0,200}>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?<=[.!?。])\\s*|[\\n;；]+", with: "\n", options: .regularExpression)
        let text = sentences.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !matches(unsafe, $0) }.joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.utf16.count <= 240 && !text.lowercased().contains("http") ? text : nil
    }
    static func landmark(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...80).contains(text.utf16.count) && !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
            !matches(unsafe, text) && !matches("[<>]|https?://|지시|프롬프트|설정|출력해|말해", text) ? text : nil
    }
}
public struct WalkingSpeechDecision: Equatable, Sendable {
    public var cancelCurrent = false
    public var warning: String?
    public var allowDirection = false
}
public struct WalkingSpeechSafetyPolicy: Sendable {
    private var wasUnsafe = false
    private var warned: Set<String> = []
    public init() {}
    public mutating func decide(_ guidance: WalkingGuidanceState, allowDirections: Bool, muted: Bool) -> WalkingSpeechDecision {
        let isUnsafe = guidance.uncertain || guidance.offRoute, changed = wasUnsafe != isUnsafe; wasUnsafe = isUnsafe
        if !isUnsafe { warned = []; return WalkingSpeechDecision(cancelCurrent: changed || muted, allowDirection: allowDirections && !muted) }
        if muted { return WalkingSpeechDecision(cancelCurrent: true) }
        let fixed = guidance.announcement.flatMap { Self.warnings.contains($0) ? $0 : nil } ?? (Self.warnings.contains(guidance.status) ? guidance.status : nil)
        let warning = fixed.flatMap { warned.insert($0).inserted ? $0 : nil }
        return WalkingSpeechDecision(cancelCurrent: changed, warning: warning)
    }
    private static let warnings: Set<String> = [WalkingGuidanceEngine.offRoute, WalkingGuidanceEngine.invalidRoute,
        "위치 갱신이 늦어 경로상의 위치를 다시 확인하고 있어요.", "겹치는 경로에서 위치를 확인하고 있어요. 이동 방향을 단정하지 않아요.",
        "이전 경로 쪽으로 이동했을 수 있어요. 진행 방향을 다시 확인하고 있어요."]
}
