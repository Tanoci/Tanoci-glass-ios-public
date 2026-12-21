import Foundation
import NaturalLanguage

/// 사진 번역(#373)에서 쓰는 글자 상자. 원점은 사진 왼쪽 위이고 단위는 사진 픽셀이다.
public struct PhotoTextBox: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }

    public func union(_ other: PhotoTextBox) -> PhotoTextBox {
        let minX = min(x, other.x), minY = min(y, other.y)
        return PhotoTextBox(x: minX, y: minY, width: max(maxX, other.maxX) - minX, height: max(maxY, other.maxY) - minY)
    }

    /// Vision의 0~1 비율 좌표(왼쪽 아래 원점)를 사진 픽셀 좌표(왼쪽 위 원점)로 바꾼다.
    public static func fromVision(x: Double, y: Double, width: Double, height: Double,
                                  imageWidth: Double, imageHeight: Double) -> PhotoTextBox {
        let left = clamp(x), bottom = clamp(y)
        let right = clamp(x + width), top = clamp(y + height)
        return PhotoTextBox(x: left * imageWidth, y: (1 - top) * imageHeight,
                            width: (right - left) * imageWidth, height: (top - bottom) * imageHeight)
    }

    /// 서버 인식 결과의 꼭짓점 좌표(보낸 사진 픽셀)를 실제 사진 픽셀로 옮긴다. 잘못된 상자는 nil.
    public static func fromCorners(_ corners: [Double], sourceWidth: Double, sourceHeight: Double,
                                   imageWidth: Double, imageHeight: Double) -> PhotoTextBox? {
        guard corners.count == 4, corners.allSatisfy(\.isFinite), sourceWidth > 0, sourceHeight > 0 else { return nil }
        let left = clamp(min(corners[0], corners[2]) / sourceWidth), right = clamp(max(corners[0], corners[2]) / sourceWidth)
        let top = clamp(min(corners[1], corners[3]) / sourceHeight), bottom = clamp(max(corners[1], corners[3]) / sourceHeight)
        guard right > left, bottom > top else { return nil }
        return PhotoTextBox(x: left * imageWidth, y: top * imageHeight,
                            width: (right - left) * imageWidth, height: (bottom - top) * imageHeight)
    }

    private static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
}

/// 사진 속 한 줄의 실제 네 꼭짓점(사진 픽셀, 왼쪽 위 원점). 비스듬히 찍으면 기울어진 사각형이 된다.
public struct PhotoTextQuad: Equatable, Sendable {
    public var topLeft: PhotoTextPoint
    public var topRight: PhotoTextPoint
    public var bottomLeft: PhotoTextPoint
    public var bottomRight: PhotoTextPoint

    public init(topLeft: PhotoTextPoint, topRight: PhotoTextPoint, bottomLeft: PhotoTextPoint, bottomRight: PhotoTextPoint) {
        self.topLeft = topLeft; self.topRight = topRight; self.bottomLeft = bottomLeft; self.bottomRight = bottomRight
    }

    public init(box: PhotoTextBox) {
        self.init(topLeft: .init(x: box.x, y: box.y), topRight: .init(x: box.maxX, y: box.y),
                  bottomLeft: .init(x: box.x, y: box.maxY), bottomRight: .init(x: box.maxX, y: box.maxY))
    }

    /// Vision의 0~1 비율 꼭짓점(왼쪽 아래 원점)을 사진 픽셀(왼쪽 위 원점)로 바꾼다.
    public static func fromVision(topLeft: PhotoTextPoint, topRight: PhotoTextPoint, bottomLeft: PhotoTextPoint,
                                  bottomRight: PhotoTextPoint, imageWidth: Double, imageHeight: Double) -> Self {
        func convert(_ point: PhotoTextPoint) -> PhotoTextPoint { .init(x: point.x * imageWidth, y: (1 - point.y) * imageHeight) }
        return Self(topLeft: convert(topLeft), topRight: convert(topRight), bottomLeft: convert(bottomLeft), bottomRight: convert(bottomRight))
    }

    /// 줄 방향 길이(위·아래 변 평균).
    public var width: Double { (topLeft.distance(to: topRight) + bottomLeft.distance(to: bottomRight)) / 2 }
    /// 실제 줄 높이(왼쪽·오른쪽 변 평균). 기울어져도 부풀지 않는다.
    public var height: Double { (topLeft.distance(to: bottomLeft) + topRight.distance(to: bottomRight)) / 2 }
}

public struct PhotoTextPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public func distance(to other: PhotoTextPoint) -> Double { ((x - other.x) * (x - other.x) + (y - other.y) * (y - other.y)).squareRoot() }
}

public struct RecognizedPhotoLine: Equatable, Sendable {
    public var text: String
    public var box: PhotoTextBox
    public var quad: PhotoTextQuad
    public init(text: String, box: PhotoTextBox, quad: PhotoTextQuad? = nil) {
        self.text = text; self.box = box; self.quad = quad ?? PhotoTextQuad(box: box)
    }
}

/// 번역 단위. 가까운 줄을 묶은 문단이다.
public struct PhotoTextParagraph: Equatable, Sendable, Identifiable {
    public let id: Int
    public var text: String
    public var box: PhotoTextBox
    /// 묶인 줄의 평균 높이(픽셀). 덮어쓸 글자 크기의 기준이다.
    public var lineHeight: Double
    public var lineCount: Int
    /// 원문 줄 상자(위에서 아래 순서). 번역문을 이 줄 자리에 다시 깐다. 비어 있으면 `box` 한 줄로 본다.
    public var lines: [PhotoTextBox]
    /// 원문 줄의 실제 네 꼭짓점. 비어 있으면 줄 상자로 만든다.
    public var quads: [PhotoTextQuad]

    public init(id: Int, text: String, box: PhotoTextBox, lineHeight: Double, lineCount: Int,
                lines: [PhotoTextBox] = [], quads: [PhotoTextQuad] = []) {
        self.id = id; self.text = text; self.box = box; self.lineHeight = lineHeight; self.lineCount = lineCount
        self.lines = lines; self.quads = quads
    }

    public var lineBoxes: [PhotoTextBox] { lines.isEmpty ? [box] : lines }
    public var lineQuads: [PhotoTextQuad] { quads.count == lineBoxes.count ? quads : lineBoxes.map(PhotoTextQuad.init(box:)) }
}

/// 원문 언어. `auto`를 빼면 번역 언어로도 고를 수 있다(같은 rawValue).
public enum PhotoTranslationSourceLanguage: String, CaseIterable, Sendable {
    case auto, korean = "ko", english = "en", simplifiedChinese = "zh-Hans", traditionalChinese = "zh-Hant"
    case japanese = "ja", vietnamese = "vi", thai = "th", indonesian = "id", spanish = "es", french = "fr"
    case german = "de", russian = "ru", portuguese = "pt", italian = "it"

    public var title: String {
        switch self {
        case .auto: "자동 감지"
        case .korean: "한국어"
        case .english: "영어"
        case .simplifiedChinese: "중국어(간체)"
        case .traditionalChinese: "중국어(번체)"
        case .japanese: "일본어"
        case .vietnamese: "베트남어"
        case .thai: "태국어"
        case .indonesian: "인도네시아어"
        case .spanish: "스페인어"
        case .french: "프랑스어"
        case .german: "독일어"
        case .russian: "러시아어"
        case .portuguese: "포르투갈어"
        case .italian: "이탈리아어"
        }
    }

    /// Qwen 번역 모델(qwen-mt)이 쓰는 언어 이름.
    public var providerName: String {
        switch self {
        case .auto: "auto"
        case .korean: "Korean"
        case .english: "English"
        case .simplifiedChinese: "Chinese"
        case .traditionalChinese: "Traditional Chinese"
        case .japanese: "Japanese"
        case .vietnamese: "Vietnamese"
        case .thai: "Thai"
        case .indonesian: "Indonesian"
        case .spanish: "Spanish"
        case .french: "French"
        case .german: "German"
        case .russian: "Russian"
        case .portuguese: "Portuguese"
        case .italian: "Italian"
        }
    }

    /// 읽어 주기 음성 언어.
    public var speechLocale: String {
        switch self {
        case .auto, .korean: "ko-KR"
        case .english: "en-US"
        case .simplifiedChinese: "zh-CN"
        case .traditionalChinese: "zh-TW"
        case .japanese: "ja-JP"
        case .vietnamese: "vi-VN"
        case .thai: "th-TH"
        case .indonesian: "id-ID"
        case .spanish: "es-ES"
        case .french: "fr-FR"
        case .german: "de-DE"
        case .russian: "ru-RU"
        case .portuguese: "pt-BR"
        case .italian: "it-IT"
        }
    }

    /// 기기 글자 인식(Vision)에 넘길 언어. 앞에 있을수록 우선한다. 기기가 지원하지 않는 언어는 앱에서 걸러 낸다.
    public var recognitionLanguages: [String] {
        switch self {
        case .auto: ["ko-KR", "en-US", "ja-JP", "zh-Hans", "zh-Hant"]
        case .korean: ["ko-KR", "en-US"]
        case .english, .indonesian: ["en-US"]
        case .simplifiedChinese: ["zh-Hans", "en-US"]
        case .traditionalChinese: ["zh-Hant", "en-US"]
        case .japanese: ["ja-JP", "en-US"]
        case .vietnamese: ["vi-VT", "en-US"]
        case .thai: ["th-TH", "en-US"]
        case .spanish: ["es-ES", "en-US"]
        case .french: ["fr-FR", "en-US"]
        case .german: ["de-DE", "en-US"]
        case .russian: ["ru-RU", "en-US"]
        case .portuguese: ["pt-BR", "en-US"]
        case .italian: ["it-IT", "en-US"]
        }
    }
}

/// 번역 언어. 원문 언어에서 자동 감지만 뺀 목록이다.
public struct PhotoTranslationTargetLanguage: Hashable, Sendable, RawRepresentable {
    public let asSource: PhotoTranslationSourceLanguage
    public init?(rawValue: String) {
        guard let language = PhotoTranslationSourceLanguage(rawValue: rawValue), language != .auto else { return nil }
        asSource = language
    }
    public init?(_ source: PhotoTranslationSourceLanguage) { self.init(rawValue: source.rawValue) }
    public var rawValue: String { asSource.rawValue }
    public var title: String { asSource.title }

    public static let korean = Self(rawValue: "ko")!
    public static let english = Self(rawValue: "en")!
    public static var allCases: [Self] { PhotoTranslationSourceLanguage.allCases.compactMap { Self($0) } }
    /// 원문과 겹칠 때 대신 쓸 언어. 한국어면 영어, 나머지는 한국어.
    public var other: Self { self == .korean ? .english : .korean }
}

public struct PhotoTranslationLanguages: Equatable, Sendable {
    public private(set) var source: PhotoTranslationSourceLanguage
    public private(set) var target: PhotoTranslationTargetLanguage

    public init(source: PhotoTranslationSourceLanguage = .auto, target: PhotoTranslationTargetLanguage = .korean) {
        self.source = source
        self.target = source == target.asSource ? target.other : target
    }

    /// 원문과 번역 언어가 같아지면 번역 언어를 다른 쪽으로 바꾼다.
    public func with(source: PhotoTranslationSourceLanguage) -> Self { Self(source: source, target: target) }
    public func with(target: PhotoTranslationTargetLanguage) -> Self {
        // 원문과 같은 언어를 번역 언어로 고르면 두 언어를 맞바꾼다 (예: 영어→한국어에서 번역을 영어로 → 한국어→영어).
        if source == target.asSource { return Self(source: self.target.asSource, target: target) }
        return Self(source: source, target: target)
    }

    /// ⇄ 버튼. 원문이 자동이면 번역 언어만 한국어·영어 사이에서 바꾸고, 아니면 두 언어를 맞바꾼다.
    public func swapped() -> Self {
        guard source != .auto, let newTarget = PhotoTranslationTargetLanguage(source) else {
            return Self(source: .auto, target: target.other)
        }
        return Self(source: target.asSource, target: newTarget)
    }
}

/// 시각 모델이 읽은 줄. `corners`는 보낸 사진 픽셀 기준 [x1, y1, x2, y2].
public struct PhotoOCRLine: Equatable, Sendable {
    public var text: String
    public var corners: [Double]
    public init(text: String, corners: [Double]) { self.text = text; self.corners = corners }
}

public enum PhotoTranslationLayout {
    public static let recognitionPrompt = "Read every text line in this image. Reply with only a JSON array: "
        + "[{\"text\": \"line text\", \"bbox_2d\": [x1, y1, x2, y2]}] using pixel coordinates of this image."

    /// 시각 모델 답에서 JSON 배열만 꺼낸다. 코드 블록 표시나 앞뒤 설명이 붙어도 읽고, 형식이 틀린 줄은 버린다.
    public static func ocrLines(from content: String) -> [PhotoOCRLine] {
        guard let start = content.firstIndex(of: "["), let end = content.lastIndex(of: "]"), start < end,
              let data = String(content[start...end]).data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        // 배열 안에 객체가 아닌 항목이 섞여도 그 항목만 버리고 나머지는 쓴다.
        return items.prefix(300).compactMap { element in
            guard let item = element as? [String: Any],
                  let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  let raw = (item["bbox_2d"] ?? item["bbox"]) as? [Any], raw.count == 4 else { return nil }
            let corners = raw.compactMap { ($0 as? NSNumber)?.doubleValue }
            guard corners.count == 4, corners.allSatisfy(\.isFinite) else { return nil }
            return PhotoOCRLine(text: String(text.prefix(500)), corners: corners)
        }
    }

    public static let maximumParagraphCharacters = 2_000
    public static let maximumBatchCharacters = 5_000
    public static let maximumBatchCount = 40

    /// 줄 높이가 비슷하고, 세로로 붙어 있고, 왼쪽·가운데·오른쪽 중 하나가 맞는 줄을 한 문단으로 묶는다.
    public static func paragraphs(from lines: [RecognizedPhotoLine]) -> [PhotoTextParagraph] {
        var cleaned: [RecognizedPhotoLine] = []
        for line in lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, line.box.width > 0, line.box.height > 0 else { continue }
            cleaned.append(RecognizedPhotoLine(text: text, box: line.box, quad: line.quad))
        }
        let sorted = cleaned.sorted { (a: RecognizedPhotoLine, b: RecognizedPhotoLine) -> Bool in
            a.box.y == b.box.y ? a.box.x < b.box.x : a.box.y < b.box.y
        }
        var groups: [[RecognizedPhotoLine]] = []
        for line in sorted {
            if let index = groups.lastIndex(where: { canJoin($0, line) }) {
                groups[index].append(line)
            } else {
                groups.append([line])
            }
        }
        // 한 문단이 글자 수 한도를 넘으면 줄 단위로 나눈다. 원문 글을 자르면 뒤쪽 줄은 지워지기만 하고 번역되지 않기 때문이다.
        var result: [PhotoTextParagraph] = []
        func append(_ chunk: [RecognizedPhotoLine], text: String) {
            let box = chunk.dropFirst().reduce(chunk[0].box) { $0.union($1.box) }
            // 글자 크기 기준은 실제 줄 높이(꼭짓점 기준)라 비스듬히 찍어도 커지지 않는다.
            let height = chunk.map(\.quad.height).reduce(0, +) / Double(chunk.count)
            result.append(PhotoTextParagraph(id: result.count, text: String(text.prefix(maximumParagraphCharacters)),
                                             box: box, lineHeight: height, lineCount: chunk.count,
                                             lines: chunk.map(\.box), quads: chunk.map(\.quad)))
        }
        for group in groups {
            var chunk: [RecognizedPhotoLine] = [], text = ""
            for line in group {
                let joined = chunk.isEmpty ? line.text : join(text, line.text)
                if !chunk.isEmpty, joined.count > maximumParagraphCharacters {
                    append(chunk, text: text)
                    chunk = [line]; text = line.text
                } else {
                    chunk.append(line); text = joined
                }
            }
            if !chunk.isEmpty { append(chunk, text: text) }
        }
        return result
    }

    /// 아래 줄을 문단에 붙일지. 간격·정렬은 윗줄 방향(기울기)을 기준으로 재서, 비스듬히 찍은 사진도 반듯한 사진과 같게 판단한다.
    static func canJoin(_ group: [RecognizedPhotoLine], _ lower: RecognizedPhotoLine) -> Bool {
        let a = group[group.count - 1].quad, b = lower.quad
        let small = min(a.height, b.height), large = max(a.height, b.height)
        // 글자 크기가 다르면 제목·주소·본문처럼 다른 덩어리다.
        guard small > 0, large / small <= 1.3 else { return false }
        // 윗줄 방향 단위벡터와, 그에 수직인 아래 방향.
        var directionX = a.topRight.x - a.topLeft.x, directionY = a.topRight.y - a.topLeft.y
        let length = (directionX * directionX + directionY * directionY).squareRoot()
        if length > 0.001 { directionX /= length; directionY /= length } else { directionX = 1; directionY = 0 }
        let normalX = -directionY, normalY = directionX
        func across(_ point: PhotoTextPoint, from origin: PhotoTextPoint) -> Double {
            (point.x - origin.x) * normalX + (point.y - origin.y) * normalY
        }
        func along(_ point: PhotoTextPoint) -> Double {
            (point.x - a.topLeft.x) * directionX + (point.y - a.topLeft.y) * directionY
        }
        let gap = across(b.topLeft, from: a.bottomLeft)
        guard gap >= -0.5 * small, gap <= 0.75 * large else { return false }
        let upperStart = along(a.bottomLeft), upperEnd = along(a.bottomRight)
        let lowerStart = along(b.topLeft), lowerEnd = along(b.topRight)
        guard min(upperEnd, lowerEnd) - max(upperStart, lowerStart) > 0 else { return false }
        if group.count >= 2 {
            // 이미 묶인 줄 간격보다 눈에 띄게 벌어지면 새 문단이다.
            let previous = group[group.count - 2].quad
            let previousGap = max(0, across(a.topLeft, from: previous.bottomLeft))
            guard gap <= previousGap * 1.5 + 0.2 * small else { return false }
        } else {
            // 한 줄짜리가 아래 줄보다 확 짧거나 간격이 넓으면 제목으로 보고 따로 둔다.
            guard gap <= 0.6 * large, upperEnd - upperStart >= 0.6 * (lowerEnd - lowerStart) else { return false }
        }
        let tolerance = 1.5 * large
        return abs(upperStart - lowerStart) <= tolerance
            || abs((upperStart + upperEnd) / 2 - (lowerStart + lowerEnd) / 2) <= tolerance
            || abs(upperEnd - lowerEnd) <= tolerance
    }

    /// 줄을 이어 붙인다. 한자·가나 사이에는 띄어쓰기를 넣지 않고, 영어 줄 끝 하이픈은 지운다.
    public static func join(_ upper: String, _ lower: String) -> String {
        guard let last = upper.last, let first = lower.first else { return upper + lower }
        if last == "-" {
            // 소문자로 이어지면 줄바꿈 하이픈으로 보고 지우고, 아니면(Self-Service) 하이픈을 남긴다.
            let wrapped = upper.count > 1 && upper.dropLast().last?.isLetter == true && first.isLowercase
            return (wrapped ? String(upper.dropLast()) : upper) + lower
        }
        if isCJK(last) || isCJK(first) { return upper + lower }
        return upper + " " + lower
    }

    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3000...0x303F, 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF,
                 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FA1F: true
            default: false
            }
        }
    }

    /// 읽는 순서: 위에서 아래로 줄을 나누고, 같은 줄(윗변 차이가 줄 높이의 절반 이하)은 왼쪽부터.
    public static func readingOrder(_ paragraphs: [PhotoTextParagraph]) -> [PhotoTextParagraph] {
        var rows: [[PhotoTextParagraph]] = []
        for paragraph in paragraphs.sorted(by: { $0.box.y < $1.box.y }) {
            if let first = rows.last?.first,
               abs(paragraph.box.y - first.box.y) <= 0.5 * max(first.lineHeight, paragraph.lineHeight) {
                rows[rows.count - 1].append(paragraph)
            } else {
                rows.append([paragraph])
            }
        }
        return rows.flatMap { row in row.sorted { $0.box.x < $1.box.x } }
    }

    /// 사용자가 읽고 싶은 본문(원고)만 고른다. 브라우저 탭·주소창·메뉴처럼 작고 짧은 화면 요소는 뺀다.
    /// 1) 여러 줄이거나 긴 문단을 본문으로 보고, 2) 본문 영역 바로 위·안에 있는 제목(본문 글자만큼 큰 짧은 줄)을 더한다.
    /// 본문을 못 찾으면 전부 읽는다.
    public static func contentParagraphs(_ paragraphs: [PhotoTextParagraph]) -> [PhotoTextParagraph] {
        let body = paragraphs.filter { $0.lineCount >= 2 || withoutLinks($0.text).count >= 30 }
        guard !body.isEmpty else { return paragraphs }
        let heights = body.map(\.lineHeight).sorted()
        let typical = heights[heights.count / 2]
        let main = body.filter { $0.lineHeight >= typical * 0.6 }
        guard let first = main.first else { return paragraphs }
        let region = main.dropFirst().reduce(first.box) { $0.union($1.box) }
        let top = region.y - typical * 4
        return paragraphs.filter { paragraph in
            if main.contains(where: { $0.id == paragraph.id }) { return true }
            let box = paragraph.box
            return paragraph.lineHeight >= typical * 0.8
                && box.y >= top && box.y <= region.maxY
                && box.midX >= region.x && box.midX <= region.maxX
        }
    }

    /// 빠르게 읽기 시작하도록 글을 나눈다. 첫 조각은 첫 문장(최대 `first`자)만, 나머지는 문장 단위로 `rest`자까지 묶는다.
    public static func speechSegments(_ text: String, first: Int = 90, rest: Int = 280) -> [String] {
        var sentences: [String] = [], current = ""
        for character in text {
            current.append(character)
            if ".!?。！？\n".contains(character) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { sentences.append(trimmed) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        // 너무 긴 문장은 띄어쓰기에서 잘라 한도 안에 둔다.
        func split(_ sentence: String, limit: Int) -> [String] {
            guard sentence.count > limit else { return [sentence] }
            var parts: [String] = [], piece = ""
            for word in sentence.split(separator: " ") {
                if !piece.isEmpty, piece.count + word.count + 1 > limit { parts.append(piece); piece = "" }
                piece += piece.isEmpty ? String(word) : " " + word
                while piece.count > limit { parts.append(String(piece.prefix(limit))); piece = String(piece.dropFirst(limit)) }
            }
            if !piece.isEmpty { parts.append(piece) }
            return parts
        }
        guard let opening = sentences.first else { return [] }
        let openingParts = split(opening, limit: first)
        var segments = [openingParts[0]]
        let pieces = Array(openingParts.dropFirst()) + sentences.dropFirst().flatMap { split($0, limit: rest) }
        var packed = ""
        for part in pieces {
            if !packed.isEmpty, packed.count + part.count + 1 > rest { segments.append(packed); packed = "" }
            packed = packed.isEmpty ? part : packed + " " + part
        }
        if !packed.isEmpty { segments.append(packed) }
        return segments
    }

    /// 자동으로 읽어 줄 글. 본문 문단만 읽는 순서대로 잇고, 링크·메일 주소는 읽지 않는다.
    public static func speechText(_ paragraphs: [PhotoTextParagraph], translations: [Int: String]) -> String {
        readingOrder(contentParagraphs(paragraphs)).compactMap { translations[$0.id].map(withoutLinks) }
            .filter { $0.contains(where: \.isLetter) }
            .joined(separator: "\n")
    }

    private static let linkPattern = try! NSRegularExpression(pattern:
        #"(?i)(?:https?://|www\.)\S+|[\w.+-]+@[\w-]+(?:\.[\w-]+)+|\b[\w-]+(?:\.[\w-]+)*\.(?:com|net|org|kr|co|io|jp|cn|me|ai|app|dev|edu|gov|info|biz|htm|html|php|aspx?)\b(?:/\S*)?"#)

    /// 링크·메일 주소를 지우고 남은 글.
    public static func withoutLinks(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let removed = linkPattern.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
        return removed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|·•"))
    }

    /// 번역해서 덮어쓸 문단인지. 링크·숫자만 있는 줄과 이미 번역 언어로 된 줄은 원문을 그대로 둔다.
    /// `source`가 정해져 있으면(자동 감지 아님) 그 언어가 번역 언어와 같을 때만 건너뛴다.
    public static func needsTranslation(_ text: String, target: PhotoTranslationTargetLanguage,
                                        source: PhotoTranslationSourceLanguage = .auto) -> Bool {
        let letters = withoutLinks(text).unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return false }
        func share(_ ranges: [ClosedRange<UInt32>]) -> Double {
            Double(letters.filter { scalar in ranges.contains { $0.contains(scalar.value) } }.count) / Double(letters.count)
        }
        // 글자 모양으로 바로 알 수 있는 언어는 비율로 본다.
        switch target.asSource {
        case .korean: return share([0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F]) < 0.5
        case .japanese: return share([0x3040...0x30FF]) < 0.2
        case .thai: return share([0x0E00...0x0E7F]) < 0.5
        case .russian: return share([0x0400...0x04FF]) < 0.5
        case .simplifiedChinese, .traditionalChinese:
            if share([0x4E00...0x9FFF, 0x3400...0x4DBF]) < 0.5 || share([0x3040...0x30FF]) > 0.05 { return true }
            // 간체·번체는 같은 한자 범위라 글자로 구분할 수 없다. 원문을 같은 중국어로 정한 경우만 건너뛰고,
            // 자동 감지이거나 다른 중국어로 정했으면 번역 모델에 맡긴다(간체↔번체 변환이 빠지지 않게).
            return source != target.asSource
        default: break
        }
        // 라틴 문자 언어끼리는 글자로 구분이 안 되므로 기기 언어 판별을 쓴다.
        guard share([0x0041...0x024F]) >= 0.8 else { return true }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(withoutLinks(text))
        guard let detected = recognizer.dominantLanguage?.rawValue else { return true }
        return !detected.hasPrefix(target.rawValue)
    }

    /// 번역문을 원문 줄 수 안에 나눠 담는다. 띄어쓰기에서 먼저 끊고, 한 단어가 너무 길면 글자 단위로 끊는다.
    /// 다 담지 못하면 nil. `measure`는 글자의 그려질 너비다.
    public static func wrap(_ text: String, width: Double, maxLines: Int, measure: (String) -> Double) -> [String]? {
        guard maxLines > 0, width > 0 else { return nil }
        var lines: [String] = [], current = ""
        for word in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            let candidate = current.isEmpty ? word : current + " " + word
            if measure(candidate) <= width { current = candidate; continue }
            if !current.isEmpty { lines.append(current); current = "" }
            if measure(word) <= width {
                current = word
            } else {
                for character in word {
                    // 글자 하나도 너비를 넘으면 이 글자 크기로는 담을 수 없다(더 작은 크기를 찾게 한다).
                    guard measure(String(character)) <= width else { return nil }
                    let next = current + String(character)
                    if current.isEmpty || measure(next) <= width { current = next }
                    else { lines.append(current); current = String(character) }
                }
            }
            if lines.count >= maxLines { return nil }
        }
        if !current.isEmpty { lines.append(current) }
        return lines.count <= maxLines ? lines : nil
    }

    /// 서버 요청 한 번에 보낼 문단 묶음. 글자 수와 개수 한도를 넘으면 나눈다.
    public static func batches(_ paragraphs: [PhotoTextParagraph],
                               maxCharacters: Int = maximumBatchCharacters,
                               maxCount: Int = maximumBatchCount) -> [[PhotoTextParagraph]] {
        var result: [[PhotoTextParagraph]] = [], current: [PhotoTextParagraph] = [], characters = 0
        for paragraph in paragraphs {
            let count = paragraph.text.count
            if !current.isEmpty, characters + count > maxCharacters || current.count >= maxCount {
                result.append(current); current = []; characters = 0
            }
            current.append(paragraph); characters += count
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// 서버 응답을 문단 번호에 맞춘다. 개수가 다르거나 빈 번역이 있으면 nil(실패로 처리).
    public static func translations(for batch: [PhotoTextParagraph], response: [String]) -> [Int: String]? {
        guard response.count == batch.count else { return nil }
        var result: [Int: String] = [:]
        for (paragraph, text) in zip(batch, response) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            result[paragraph.id] = trimmed
        }
        return result
    }
}
