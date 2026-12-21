import Foundation

public struct UserProfile: Codable, Equatable, Sendable {
    public static let availableInterests: Set<String> = [
        "산책", "러닝", "등산", "헬스", "자전거", "축구", "골프",
        "음악", "영화", "독서", "공연", "전시", "여행", "사진",
        "맛집", "카페", "자연", "도시 산책", "바다", "문화유산", "박물관", "쇼핑", "축제", "액티비티",
        "주식", "경제", "스포츠", "야구", "낚시", "자동차", "IT·기기", "게임"
    ]

    public let name: String
    public let interests: [String]

    public static func isValidName(_ name: String) -> Bool {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...30).contains(normalized.count)
            && !normalized.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    public init?(name: String, interests: Set<String>) {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidName(name),
              (1...8).contains(interests.count),
              interests.isSubset(of: Self.availableInterests) else { return nil }
        self.name = normalizedName
        self.interests = interests.sorted()
    }

    public var aiReference: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(self) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
