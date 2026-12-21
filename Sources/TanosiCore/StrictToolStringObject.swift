import Foundation

/// Small JSON object reader for command arguments. JSONSerialization alone
/// discards duplicate keys, including differently escaped spellings of a key.
public enum StrictToolStringObject {
    public static func parse(_ text: String, maximumUTF16: Int) -> [String: String]? {
        guard text.utf16.count <= maximumUTF16 else { return nil }
        let bytes = Array(text.utf8); var index = 0
        func whitespace() { while index < bytes.count && [9, 10, 13, 32].contains(bytes[index]) { index += 1 } }
        func consume(_ value: UInt8) -> Bool {
            whitespace(); guard index < bytes.count, bytes[index] == value else { return false }
            index += 1; return true
        }
        func string() -> String? {
            whitespace(); let start = index
            guard index < bytes.count, bytes[index] == 34 else { return nil }; index += 1
            while index < bytes.count {
                if bytes[index] == 34 {
                    index += 1
                    return try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index]))
                }
                if bytes[index] == 92 { index += 1; guard index < bytes.count else { return nil } }
                index += 1
            }
            return nil
        }
        guard consume(123) else { return nil }
        var result: [String: String] = [:]
        whitespace()
        if index < bytes.count, bytes[index] == 125 { index += 1 }
        else {
            while true {
                guard let key = string(), result[key] == nil, consume(58), let value = string() else { return nil }
                result[key] = value
                whitespace(); guard index < bytes.count else { return nil }
                if bytes[index] == 125 { index += 1; break }
                guard consume(44) else { return nil }
            }
        }
        whitespace(); return index == bytes.count ? result : nil
    }
}
