import Foundation

public struct MeetingRecordStamp: Sendable {
    public let id: String
    public let createdAt: Date
    public let kind: LibraryRecordKind
    public init(id: String, createdAt: Date, kind: LibraryRecordKind) { self.id = id; self.createdAt = createdAt; self.kind = kind }
}
public struct MeetingDaySection: Identifiable, Equatable, Sendable {
    public let id: Date
    public let label: String
    public let recordIDs: [String]
}

/// Port of Android records/MeetingRecordPolicy.kt. Titles are deterministic local
/// presentation, not a further model call or evidence that a task was performed.
public enum MeetingRecordPolicy {
    public static func minuteLabel(_ seconds: Int) -> String { "[\(max(0, seconds) / 60)분]" }

    public static func displaySummary(_ summary: String) -> String {
        var section = ""
        var lines: [String] = []
        for raw in summary.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#") || line.range(of: "^\\[\\d+초\\]", options: .regularExpression) != nil { section = line }
            if line == "[미결 사항]" { section = line }
            if section.contains("미결 사항") || line.hasPrefix("회의 제목:") || line.hasPrefix("제목:") { continue }
            if line.isEmpty { continue }
            let content = line.trimmingCharacters(in: CharacterSet(charactersIn: "#-*•[] "))
            if content.isEmpty || ["언급 없음", "없음", "없음.", "미정", "미정."].contains(content) ||
                (line.hasPrefix("[") && ["결정 사항", "할 일 / 담당자 / 기한", "핵심 내용"].contains(content)) ||
                content.range(of: "^(결정 사항|할 일|미결 사항|담당자|기한)\\s*[:：]\\s*(없음|미정)?[.]?$", options: .regularExpression) != nil ||
                content.hasPrefix("미결 사항:") ||
                content.range(of: "^할 일[·/ ]담당자[·/ ]기한[:：]?$", options: .regularExpression) != nil { continue }
            var cleaned = line.replacingOccurrences(of: "\\s*\\([^)]*미정[^)]*\\)", with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: "\\s*(담당자|기한)\\s*미정", with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: "\\s*\\(?미정\\)?(?=[.)]|$)", with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: "\\s*//+\\s*$", with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: "\\[(핵심 내용|결정 사항|할 일 / 담당자 / 기한)\\]", with: "", options: .regularExpression)
            if cleaned.hasPrefix("["), let close = cleaned.firstIndex(of: "]"), let seconds = Int(cleaned[cleaned.index(after: cleaned.startIndex)..<close].replacingOccurrences(of: "초", with: "")) {
                cleaned = minuteLabel(seconds) + String(cleaned[cleaned.index(after: close)...])
            }
            if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.append(cleaned) }
        }
        return lines.enumerated().compactMap { index, line in
            guard line.hasPrefix("#") else { return line }
            let next = lines.dropFirst(index + 1).first
            return next == nil || next!.hasPrefix("#") ? nil : line
        }.joined(separator: "\n")
    }
    public static func savedDate(_ date: Date, timeZone: TimeZone = .current) -> String { format(date, "yyyy년 M월 d일 HH:mm", timeZone) }
    public static func time(_ date: Date, timeZone: TimeZone = .current) -> String { format(date, "a h:mm", timeZone) }
    public static func duration(_ milliseconds: Int64) -> String {
        let seconds = max(0, milliseconds) / 1_000
        let hours = seconds / 3_600, minutes = (seconds % 3_600) / 60, remainder = seconds % 60
        return hours > 0 ? String(format: "%02lld:%02lld:%02lld", hours, minutes, remainder) : String(format: "%02lld:%02lld", minutes, remainder)
    }
    public static func title(manual: String = "", summary: String, transcript: String, createdAt: Date, timeZone: TimeZone = .current) -> String {
        let manual = normalized(manual).trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty { return limitTitle(manual) }
        let source = beforeTasks(summary)
        for line in source.components(separatedBy: .newlines) {
            if let value = capture(stripMarkdown(line), explicitTitle) {
                let cleaned = clean(beforeNext(value))
                if usable(cleaned) { return limitTitle(cleaned) }
            }
        }
        if let value = narrativeTitle(source) ?? narrativeTitle(transcript) { return value }
        if let value = keywordTitle(source) ?? keywordTitle(transcript) { return value }
        return "회의 기록 · " + format(createdAt, "M월 d일 HH:mm", timeZone)
    }

    public static func group(_ records: [MeetingRecordStamp], now: Date = Date(), timeZone: TimeZone = .current) -> [MeetingDaySection] {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let ordered = records.filter { $0.kind == .meeting }.sorted {
            $0.createdAt == $1.createdAt ? $0.id > $1.id : $0.createdAt > $1.createdAt
        }
        let grouped = Dictionary(grouping: ordered) { calendar.startOfDay(for: $0.createdAt) }
        return grouped.keys.sorted(by: >).map { date in
            let prefix = date == today ? "오늘 · " : date == yesterday ? "어제 · " : ""
            let pattern = calendar.component(.year, from: date) == calendar.component(.year, from: today) ? "M월 d일 EEEE" : "yyyy년 M월 d일 EEEE"
            return MeetingDaySection(id: date, label: prefix + format(date, pattern, timeZone), recordIDs: grouped[date]!.map(\.id))
        }
    }

    public static func fallbackSummary(_ transcript: String) -> String {
        let value = normalized(transcript)
        guard !value.isEmpty else { return "음성 인식 내용이 없어 요약을 만들 수 없습니다." }
        let sentences = split(value, sentenceBoundary).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(3).joined(separator: " ")
        return limited(sentences, maximum: 360, ellipsis: true)
    }

    public static func taskCandidates(from summary: String) -> [String] {
        var inTasks = false
        var tasks: [String] = []
        var assignedActions: [String] = []
        for rawLine in displaySummary(summary).components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#") {
                inTasks = line.localizedCaseInsensitiveContains("할 일")
                continue
            }
            guard line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") else { continue }
            let task = String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !task.isEmpty else { continue }
            if inTasks { tasks.append(String(task.prefix(1_000))) }
            else if task.contains("담당"), task.range(of: "확인|체크|순회|점검", options: .regularExpression) != nil {
                assignedActions.append(String(task.prefix(1_000)))
            }
        }
        return Array((tasks.isEmpty ? assignedActions : tasks).prefix(100))
    }
    private struct Token { let display: String; let key: String; let index: Int }
    private static func keywordTitle(_ source: String) -> String? {
        let semantic = beforeTasks(source).components(separatedBy: .newlines).flatMap { split($0, sentenceBoundary) }
            .map(stripMarkdown).filter { capture($0, explicitTitle) == nil && capture($0, explicitKeywords) == nil }
            .map { replace($0, "(?i)^\\s*(?:요약|핵심\\s*내용|주요\\s*내용|summary)\\s*[:：]\\s*", "") }
            .map(clean).filter { !$0.isEmpty && !generic($0) }.joined(separator: " ")
        let tokens = matches(semantic, tokenPattern).enumerated().compactMap { token($0.element, index: $0.offset) }
        let frequencies = Dictionary(grouping: tokens, by: \.key).mapValues(\.count)
        var seen = Set<String>()
        let selected = tokens.filter { seen.insert($0.key).inserted }.sorted {
            let first = score($0, frequency: frequencies[$0.key]!), second = score($1, frequency: frequencies[$1.key]!)
            if first != second { return first > second }
            if $0.index != $1.index { return $0.index < $1.index }
            return $0.key < $1.key
        }.prefix(4).sorted { $0.index < $1.index }.map(\.display).joined(separator: " · ")
        return usable(selected) ? limitTitle(selected) : nil
    }
    private static func narrativeTitle(_ source: String) -> String? {
        let candidate = beforeTasks(source).components(separatedBy: .newlines)
            .map(stripMarkdown).map(clean)
            .first { line in
                !line.isEmpty && !generic(line) && capture(line, explicitTitle) == nil
                    && capture(line, explicitKeywords) == nil
                    && !failureKeys.contains { key(line).contains($0) }
            }
        guard let candidate else { return nil }
        let sentence = split(candidate, sentenceBoundary).first ?? candidate
        let withoutLabel = replace(sentence, "(?i)^\\s*(?:핵심\\s*내용|요약|주요\\s*내용)\\s*[:：]\\s*", "")
        let concise = replace(withoutLabel, "(?:논의했습니다|확인했습니다|말했습니다|하였습니다)[.!?。！？]*$", "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard usable(concise), concise.unicodeScalars.count >= 4 else { return nil }
        return limitTitle(concise)
    }
    private static func token(_ raw: String, index: Int) -> Token? {
        var value = raw.trimmingCharacters(in: tokenEdge)
        for suffixes in [verbEndings, particles] {
            if let suffix = suffixes.first(where: { value.hasSuffix($0) && value.unicodeScalars.count - $0.unicodeScalars.count >= 2 }) {
                value = String(value.dropLast(suffix.count))
            }
        }
        value = value.trimmingCharacters(in: tokenEdge)
        let comparison = key(value)
        guard (2...24).contains(value.unicodeScalars.count), !comparison.isEmpty, !stopWords.contains(comparison), !generic(value) else { return nil }
        return Token(display: value, key: comparison, index: index)
    }
    private static func score(_ token: Token, frequency: Int) -> Int {
        let distinctive = token.display.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) ? 8 :
            token.display.unicodeScalars.contains(where: { CharacterSet.uppercaseLetters.contains($0) }) ? 4 : 0
        return frequency * 100 + max(0, 30 - token.index) + distinctive
    }
    private static func usable(_ value: String) -> Bool { !value.isEmpty && !generic(value) && matches(value, tokenPattern).contains { token($0, index: 0) != nil } }
    private static func generic(_ value: String) -> Bool { let k = key(value); return k.isEmpty || genericKeys.contains(k) || failureKeys.contains { k.contains($0) } }
    private static func clean(_ value: String) -> String {
        normalized(value.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: ""))
            .trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: titleEnd).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func stripMarkdown(_ value: String) -> String { replace(value, "^\\s*(?:#{1,6}\\s*|[-*•]\\s*|\\d+[.)]\\s*)", "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func normalized(_ value: String) -> String { replace(value.precomposedStringWithCompatibilityMapping, "\\s+", " ").trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func key(_ value: String) -> String { replace(value.precomposedStringWithCompatibilityMapping.lowercased(with: Locale(identifier: "en_US_POSIX")), "[^\\p{L}\\p{N}]+", "") }
    private static func beforeTasks(_ value: String) -> String { before(value, "(?im)(?:^|[\\r\\n]|\\s)(?:[-*•#]\\s*)?(?:할\\s*일(?:\\s*후보)?|할일|해야\\s*할\\s*일|액션\\s*아이템|후속\\s*조치|todo)\\s*(?:[:：]|(?=[\\r\\n]|$))") }
    private static func beforeNext(_ value: String) -> String { before(value, "(?i)\\s+(?:요약|핵심\\s*내용|주요\\s*내용|summary|할\\s*일|할일|todo)\\s*[:：]") }
    private static func limitTitle(_ value: String) -> String { limited(value, maximum: 32, ellipsis: false).trimmingCharacters(in: titleEnd).trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func limited(_ value: String, maximum: Int, ellipsis: Bool) -> String {
        guard value.unicodeScalars.count > maximum else { return value }
        let count = maximum - (ellipsis ? 1 : 0)
        let hard = String(String.UnicodeScalarView(value.unicodeScalars.prefix(count))).trimmingCharacters(in: .whitespacesAndNewlines)
        var output = hard
        if let boundary = hard.lastIndex(where: { $0.isWhitespace || " ·,;/|".contains($0) }), boundary > hard.startIndex {
            let candidate = String(hard[..<boundary]).trimmingCharacters(in: CharacterSet(charactersIn: " ·,;/|").union(.whitespacesAndNewlines))
            if candidate.unicodeScalars.count >= count * 2 / 3 { output = candidate }
        }
        return output + (ellipsis ? "…" : "")
    }
    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static func replace(_ value: String, _ pattern: String, _ replacement: String) -> String { regex(pattern).stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: replacement) }
    private static func capture(_ value: String, _ pattern: String) -> String? {
        guard let match = regex(pattern).firstMatch(in: value, range: NSRange(value.startIndex..., in: value)), let range = Range(match.range(at: 1), in: value) else { return nil }
        return String(value[range])
    }
    private static func matches(_ value: String, _ pattern: String) -> [String] { regex(pattern).matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap { Range($0.range, in: value).map { String(value[$0]) } } }
    private static func before(_ value: String, _ pattern: String) -> String {
        guard let match = regex(pattern).firstMatch(in: value, range: NSRange(value.startIndex..., in: value)), let range = Range(match.range, in: value) else { return value }
        return String(value[..<range.lowerBound])
    }
    private static func split(_ value: String, _ pattern: String) -> [String] {
        let ranges = regex(pattern).matches(in: value, range: NSRange(value.startIndex..., in: value))
        var output: [String] = []; var start = value.startIndex
        for match in ranges { if let range = Range(match.range, in: value) { output.append(String(value[start..<range.lowerBound])); start = range.upperBound } }
        output.append(String(value[start...])); return output
    }
    private static func format(_ date: Date, _ pattern: String, _ zone: TimeZone) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.calendar = Calendar(identifier: .gregorian); f.timeZone = zone; f.dateFormat = pattern
        return f.string(from: date)
    }
    private static let sentenceBoundary = "(?<=[.!?。！？])\\s+"
    private static let tokenPattern = "[\\p{L}\\p{N}][\\p{L}\\p{N}._+\\-]*"
    private static let explicitTitle = "(?i)^\\s*(?:(?:회의|meeting)\\s*)?(?:제목|title)\\s*[:：]\\s*(.+?)\\s*$"
    private static let explicitKeywords = "(?i)^\\s*(?:(?:주요|핵심)\\s*)?(?:키워드|핵심어|keywords?)\\s*[:：]\\s*(.+?)\\s*$"
    private static let tokenEdge = CharacterSet(charactersIn: ".,:;!?。！？_+-")
    private static let titleEnd = CharacterSet(charactersIn: ".,:;!?。！？·- ")
    private static let quotes = CharacterSet(charactersIn: " \"'“”‘’「」『』")
    private static let verbEndings = ["하기로했습니다", "하였습니다", "되었습니다", "이었습니다", "였습니다", "됐습니다", "했습니다", "하겠습니다", "하기로", "합니다", "됩니다", "입니다", "이었다", "였다", "했고", "하며", "해서", "한다", "된다", "했다"].sorted { $0.utf16.count > $1.utf16.count }
    private static let particles = ["으로부터", "에게서는", "에서부터", "에게서", "으로는", "에서는", "까지는", "부터는", "이라고", "라도", "처럼", "보다", "만큼", "에게", "한테", "에서", "으로", "이나", "에는", "에도", "까지", "부터", "와", "과", "을", "를", "은", "는", "이", "가", "의", "에", "로", "도", "만"].sorted { $0.utf16.count > $1.utf16.count }
    private static let stopWords = Set(["회의", "회의록", "기록", "음성기록", "내용", "요약", "요약하면", "주요", "핵심", "키워드", "이번", "오늘", "어제", "관련", "대한", "대해", "관해", "그리고", "그러나", "또한", "논의", "진행", "이야기", "말씀", "확인", "시작", "하겠습니다", "했습니다", "합니다", "있습니다", "없습니다", "것입니다", "그러니까", "일단", "저기", "안녕하세요", "meeting", "summary", "title", "keyword", "keywords", "the", "and", "or", "to", "of", "for", "in", "on", "with", "is", "are", "was", "were", "todo", "http", "https", "www"])
    private static let failureKeys = ["임시ai요약을만들지못했습니다", "ai요약을만들지못했습니다", "요약을만들지못했습니다", "요약할기록내용이없습니다", "음성인식내용이없어요약을만들수없습니다", "요청하신결과를준비했습니다", "요청하신내용을확인했습니다", "말씀하신내용을확인했습니다", "기록내용을확인했습니다", "저장된요약이없습니다"]
    private static let genericKeys = Set(["회의요약", "회의기록", "음성기록"])
}
