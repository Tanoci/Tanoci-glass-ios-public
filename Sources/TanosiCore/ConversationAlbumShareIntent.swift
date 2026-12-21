import Foundation

public struct ConversationAlbumShareIntent: Equatable, Identifiable, Sendable {
    public let albumName: String
    public let recipientName: String?
    public var id: String { albumName + "\u{0}" + (recipientName ?? "") }

    public static func isOneCharacterDifferent(_ first: String, _ second: String) -> Bool {
        let left = Array(first), right = Array(second)
        return left.count == right.count && zip(left, right).filter { $0.0 != $0.1 }.count == 1
    }

    public static func detect(_ utterance: String) -> Self? {
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let politeQuestion = text.range(of: #"(?:줄래|할래|줄\s*수\s*있어|줄\s*수\s*있나요|주세요|주시겠어요)\s*[?？]$"#, options: .regularExpression) != nil
        guard !text.isEmpty,
              (!text.contains(where: { "?？".contains($0) }) || politeQuestion),
              !["하지 마", "말고", "취소", "방법", "예문", "예를 들", "만약", "라고", "어떻게", "안 보내", "안 공유"].contains(where: text.contains) else { return nil }

        // shortcut: 명시적인 한국어 공유 명령만 인식, 실기기에서 누락된 표현이 확인되면 확장.
        let delivery = #"(?:(?:카카오톡|카톡|문자|메시지|메일)(?:으로|로)\s*)?(?:공유|보내|전달|전송)\s*(?:좀\s*)?(?:하자|할래|해\s*(?:줘|주세요|줘요|주라|줄래|줄\s*수\s*있어|줄\s*수\s*있나요)?|줘|주세요|줘요|주라|줄래|자|하고\s*싶어|고\s*싶어|부탁해)?[.!。?？\s]*$"#
        let patterns = [
            (#"^(.+?)\s+([^\s]+?)(?:한테|에게|께)\s*"# + delivery, 1, 2),
            (#"^([^\s]+?)(?:한테|에게|께)\s+(.+?)\s*"# + delivery, 2, 1)
        ]
        for (pattern, albumGroup, recipientGroup) in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
                  let albumRange = Range(match.range(at: albumGroup), in: text),
                  let recipientRange = Range(match.range(at: recipientGroup), in: text) else { continue }
            let rawAlbum = String(text[albumRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let album: String
            if rawAlbum.hasPrefix("\"") || rawAlbum.hasPrefix("“") || rawAlbum.hasPrefix("'") {
                album = rawAlbum.replacingOccurrences(of: #"(?:\s*앨범)?(?:을|를|의)?\s*$"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ "))
            } else {
                album = rawAlbum.replacingOccurrences(of: #"(?:\s*(?:앨범(?:을|의)?|영상|비디오))+$"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"^(?:내|나의|우리)\s+"#, with: "", options: .regularExpression)
            }
            let recipient = String(text[recipientRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !album.isEmpty, !recipient.isEmpty else { continue }
            return Self(albumName: album, recipientName: recipient)
        }
        let albumOnly = #"^(.+?)\s*앨범(?:의|을)?\s*(?:영상|비디오)?(?:을|를)?\s*(?:좀\s*)?"# + delivery
        if let expression = try? NSRegularExpression(pattern: albumOnly),
           let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let albumRange = Range(match.range(at: 1), in: text) {
            let album = String(text[albumRange]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ "))
                .replacingOccurrences(of: #"^(?:내|나의|우리)\s+"#, with: "", options: .regularExpression)
            if !album.isEmpty { return Self(albumName: album, recipientName: nil) }
        }
        return nil
    }
}

public enum ConversationAlbumFindIntent {
    public static func detect(_ utterance: String) -> String? {
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: { "?？".contains($0) }),
              !["하지 마", "말고", "취소", "방법", "예문"].contains(where: text.contains),
              let expression = try? NSRegularExpression(pattern: #"^(.+?)\s+앨범(?:을|좀)?\s*(?:찾아|열어|보여)(?:\s*(?:줘|주세요|줘요|달라|달라고))?[.!。\s]*$"#),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        let name = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ "))
        return name.isEmpty ? nil : name
    }
}
