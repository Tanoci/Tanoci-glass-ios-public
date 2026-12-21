import Foundation

public struct ConversationAlbumCreation: Equatable, Identifiable, Sendable {
    public let name: String
    public let startDate: Date
    public let endDate: Date
    public var id: String { name + "\u{0}" + String(startDate.timeIntervalSince1970) + "\u{0}" + String(endDate.timeIntervalSince1970) }

    public static func detectRequest(_ utterance: String) -> Bool {
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains("앨범"),
              !["하지 마", "하지마", "만들지 마", "만들지마", "말고", "취소", "방법", "어떻게", "예문", "만약"].contains(where: text.contains),
              text.range(of: #"(?:만들|생성|추가|새로|새\s*앨범)"#, options: .regularExpression) != nil else { return false }
        return !text.contains("?") || text.range(of: #"(?:줄래|주세요|줘|할래|있어|있나요)\s*[?？]$"#, options: .regularExpression) != nil
    }

    public static func parse(_ text: String) -> Self? {
        let lines = text.components(separatedBy: .newlines)
        guard let nameLine = lines.first(where: { $0.range(of: #"^\s*(?:앨범\s*)?이름\s*(?:은|으로)?\s*[:：]?\s*\S"#, options: .regularExpression) != nil }),
              let dateLine = lines.first(where: { $0.range(of: #"^\s*(?:여행\s*)?날짜\s*[:：]?\s*\d"#, options: .regularExpression) != nil }) else { return nil }
        let name = nameLine.replacingOccurrences(of: #"^\s*(?:앨범\s*)?이름\s*(?:은|으로)?\s*[:：]?\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80,
              let expression = try? NSRegularExpression(pattern: #"^\s*(?:여행\s*)?날짜\s*[:：]?\s*(\d{4})\D+(\d{1,2})\D+(\d{1,2})\D*[~～-]\D*(\d{4})\D+(\d{1,2})\D+(\d{1,2})\D*$"#),
              let match = expression.firstMatch(in: dateLine, range: NSRange(dateLine.startIndex..<dateLine.endIndex, in: dateLine)) else { return nil }
        let numbers = (1...6).compactMap { index -> Int? in
            guard let range = Range(match.range(at: index), in: dateLine) else { return nil }
            return Int(dateLine[range])
        }
        guard numbers.count == 6 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func day(_ offset: Int) -> Date? {
            let components = DateComponents(year: numbers[offset], month: numbers[offset + 1], day: numbers[offset + 2])
            guard let date = calendar.date(from: components) else { return nil }
            let actual = calendar.dateComponents([.year, .month, .day], from: date)
            guard actual.year == components.year, actual.month == components.month,
                  actual.day == components.day else { return nil }
            return date
        }
        guard let start = day(0), let end = day(3), start <= end else { return nil }
        return Self(name: name, startDate: start, endDate: end)
    }
}
