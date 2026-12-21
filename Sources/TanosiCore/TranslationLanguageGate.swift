import Foundation

/// Android's second, non-blocking source-language check. Source admission owns
/// final-source waiting and response cancellation; this gate only filters known
/// contradictory source/content events using explicit provider identities.
public struct TranslationLanguageGate: Sendable {
    public let wearer: Bool
    public let targetLanguage: String?
    private var rejected: Set<String> = []
    private var rejectedOrder: [String] = []
    private var sourceByOutput: [String: String] = [:]
    private var sourceOrder: [String] = []
    private var outputByResponse: [String: String] = [:]
    private var outputOrder: [String] = []
    private var sourceLengths: [String: Int] = [:]
    private var sourceLengthOrder: [String] = []
    private var rejectedResponses: Set<String> = []
    private var rejectedResponseOrder: [String] = []
    public init(wearer: Bool, targetLanguage: String? = nil) {
        self.wearer = wearer; self.targetLanguage = targetLanguage
    }
    public mutating func admit(_ event: TranslationEvent) -> Bool {
        switch event {
        case .source(let id, let text, let final, let language, _):
            if wearer {
                if sourceLengths[id] == nil { sourceLengthOrder.append(id) }
                sourceLengths[id] = text.count
                if sourceLengthOrder.count > 200 { sourceLengths.removeValue(forKey: sourceLengthOrder.removeFirst()) }
            }
            let code = language?.lowercased(with: Locale(identifier: "en_US_POSIX")).split(separator: "-", omittingEmptySubsequences: false).first.map(String.init)
            let units = text.utf16
            let letters = units.filter { UnicodeScalar($0).map { CharacterSet.letters.contains($0) } ?? false }.count
            let hangul = units.filter { (0xac00...0xd7a3).contains($0) }.count
            let clearKorean = hangul > 0 && hangul * 10 >= letters * 6
            let reject = wearer ? final && code != nil && code != "ko" && !clearKorean : final && clearKorean
            if reject && !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && rejected.insert(id).inserted {
                rejectedOrder.append(id)
                if rejectedOrder.count > 200 { rejected.remove(rejectedOrder.removeFirst()) }
            }
        case .sourceLinked(let source, let output):
            if sourceByOutput[output] == nil { sourceOrder.append(output) }; sourceByOutput[output] = source
            if sourceOrder.count > 200 { sourceByOutput.removeValue(forKey: sourceOrder.removeFirst()) }
        case .responseLinked(let response, let output): link(response, output)
        case .translated(let response, let output, let text, _, _, _):
            if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { link(response, output) }
            if wearer, let targetLanguage, !rejectedResponses.contains(response) {
                let units = text.utf16
                let hangul = units.contains { (0xAC00...0xD7A3).contains($0) }
                let han = units.contains { (0x3400...0x9FFF).contains($0) }
                let kana = units.contains { (0x3040...0x30FF).contains($0) }
                let latin = units.filter { (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }.count
            let otherLetters = units.contains { unit in
                UnicodeScalar(unit).map { CharacterSet.letters.contains($0) } == true &&
                !((0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit))
            }
                let sourceLength = outputByResponse[response].flatMap { sourceByOutput[$0] }.flatMap { sourceLengths[$0] }
                // shortcut: length catches runaway cross-talk, replace with provider alignment scores if available.
                let tooLong = sourceLength.map { $0 >= 4 && text.count > max(160, $0 * 5) } ?? false
                let wrongScript = hangul || (targetLanguage == "en" && otherLetters) || (targetLanguage == "ja" ? !han && !kana && latin >= 10 :
                    targetLanguage == "zh" ? !han && latin >= 10 : han || kana)
                if tooLong || wrongScript, rejectedResponses.insert(response).inserted {
                    rejectedResponseOrder.append(response)
                    if rejectedResponseOrder.count > 200 { rejectedResponses.remove(rejectedResponseOrder.removeFirst()) }
                }
            }
        case .audio(let response, let output, _):
            if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { link(response, output) }
        default: break
        }
        let source: String?
        switch event {
        case .source(let id, _, _, _, _): source = id
        case .translated(let response, _, _, _, _, _), .audio(let response, _, _): source = outputByResponse[response].flatMap { sourceByOutput[$0] }
        default: source = nil
        }
        let response: String?
        switch event {
        case .translated(let id, _, _, _, _, _), .audio(let id, _, _), .responseDone(let id, _): response = id
        default: response = nil
        }
        return !(response.map { rejectedResponses.contains($0) } ?? false) && (source.map { !rejected.contains($0) } ?? true)
    }
    private mutating func link(_ response: String, _ output: String) {
        if outputByResponse[response] == nil { outputOrder.append(response) }; outputByResponse[response] = output
        if outputOrder.count > 200 { outputByResponse.removeValue(forKey: outputOrder.removeFirst()) }
    }
}
