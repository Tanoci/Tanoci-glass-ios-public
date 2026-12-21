import Foundation

public enum CorpusSearchFailure: String, Error, Sendable {
    case invalidResponse = "corpus_invalid_response", invalidLease = "corpus_invalid_lease"
    case sourceNotAllowed = "corpus_source_not_allowed", expired = "corpus_source_expired", incompleteLicense = "corpus_incomplete_license"
}

public struct CorpusAccessLease: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let token: String, expiresAtMS: Int64
    fileprivate init(token: String, expiresAtMS: Int64) { self.token = token; self.expiresAtMS = expiresAtMS }
    public var description: String { "CorpusAccessLease(credential=[redacted], expiresAtMS=\(expiresAtMS))" }
    public var debugDescription: String { description }
}

/// Android's fixed reviewed corpus contract. The stored source is not a current
/// web page, exchange quote, unrestricted content license or semantic verifier.
public enum CorpusSearchContract {
    public static let baseURL = "https://z4hyloa05u6axs-8000.proxy.runpod.net"
    public static let maximumResponseBytes = 65_536
    public static func endpointAllowed(_ value: String) -> Bool { value.isEmpty || value == baseURL }
    public static func validToken(_ token: String) -> Bool { SearchPattern.full(token, #"s1\.[A-Za-z0-9_-]{16,256}"#) && token.hasPrefix("s1.") }

    public static func lease(_ data: Data, nowMS: Int64) throws -> CorpusAccessLease {
        guard validClock(nowMS), data.count <= 8_192, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = root["token"] as? String, validToken(token), let expires = integer(root["expiresAt"]),
              expires > nowMS + 5_000, expires <= nowMS + 900_000 else { throw CorpusSearchFailure.invalidLease }
        return .init(token: token, expiresAtMS: expires)
    }

    public static func evidence(_ data: Data, nowMS: Int64, query: String? = nil) throws -> [String: Any] {
        guard validClock(nowMS), data.count <= maximumResponseBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], integer(root["schemaVersion"]) == 1,
              root["provider"] as? String == "tanoci-corpus", root["coverage"] as? String == "limited",
              SearchJSON.boolean(root["fallbackRecommended"]) != nil, let items = root["results"] as? [Any], items.count <= 5 else { throw CorpusSearchFailure.invalidResponse }
        var sources: [MainSearchSource] = [], excerpts: [String] = [], seen = Set<String>()
        for item in items {
            guard let row = item as? [String: Any] else { throw CorpusSearchFailure.invalidResponse }
            let url = try text(row, "url", maximum: 1_024), sector = try text(row, "sector", maximum: 20)
            guard let reviewed = ReviewedPublicSources.source(url), reviewed.sector == sector, seen.insert(url).inserted else { throw CorpusSearchFailure.sourceNotAllowed }
            let title = try text(row, "title", maximum: 300), excerpt = try text(row, "text", maximum: 1_200)
            let checkedAt = try text(row, "checkedAt", maximum: 40)
            guard let checked = milliseconds(checkedAt), let expires = integer(row["expiresAt"]), checked <= nowMS + 300_000,
                  checked >= 0, expires > nowMS, expires > checked,
                  expires - checked <= reviewed.ttlMS else { throw CorpusSearchFailure.expired }
            let license = try text(row, "license", maximum: 40), terms = try text(row, "termsUrl", maximum: 1_024)
            guard license == reviewed.license, terms == reviewed.termsURL else { throw CorpusSearchFailure.sourceNotAllowed }
            let attribution = try text(row, "attribution", maximum: 500), notice = try text(row, "licenseNotice", maximum: 4_096, optional: true)
            guard license != "MIT" || normalizeNotice(notice) == normalizeNotice(nodeMITNotice) else { throw CorpusSearchFailure.incompleteLicense }
            // Validate EVERY row's structure, lifetime and terms before relevance.
            // An irrelevant row is not an exemption from admission validation.
            if let query, !CorpusQueryRelevance.matches(query: query, url: url, title: title, text: excerpt) { continue }
            sources.append(.init(title: title, url: url, publishedAt: reviewed.publishedAt, retrievedAtMS: checked,
                license: license, termsURL: terms, attribution: attribution, licenseNotice: notice.isEmpty ? nil : notice,
                checkedAt: checkedAt, expiresAtMS: expires))
            let publication = reviewed.publishedAt.map { "; 발표일: \($0); 오늘 뉴스나 현재 물가가 아님" } ?? ""
            excerpts.append("\(title)\n[수집본 확인 시각: \(checkedAt); 원문 실시간 재조회 아님\(publication)]\n\(excerpt)")
        }
        var result: [String: Any] = ["ok": !excerpts.isEmpty, "provider": "tanoci_corpus",
            "evidence": "[한국 자료 우선의 허용된 분야별 제한 수집본; 개발은 글로벌 공식 문서도 제공. 전체 웹·최신 버전·오늘 뉴스·실시간 정보 아님; 발표일/조사시점과 수집시각 구분]\n" + excerpts.joined(separator: "\n\n"),
            "sources": sources.map(\.json), "source_count": sources.count, "cache_hit": true, "search_executed": true,
            "corpus_coverage": "limited", "fallback_recommended": true, "semantic_verification": false,
            "additional_check_needed": ["제한된 수집 범위 밖의 정보는 별도 검색 필요"]]
        if excerpts.isEmpty { result["error"] = "corpus_no_results" }
        return result
    }
    private static func validClock(_ value: Int64) -> Bool { value >= 0 && value <= Int64.max - 604_800_000 }
    private static func integer(_ value: Any?) -> Int64? {
        // JSONDecoder<Int64> alone accepts 1.0. Preserve Android's integer-only
        // protocol: reject JSON floating tokens, numeric strings and booleans.
        guard let number = value as? NSNumber, ["s", "i", "l", "q", "S", "I", "L", "Q"].contains(String(cString: number.objCType)) else { return nil }
        return SearchJSON.integer(value)
    }
    private static func milliseconds(_ text: String) -> Int64? {
        guard SearchJSON.instant(text) != nil else { return nil }
        let format = ISO8601DateFormatter(); var date = format.date(from: text)
        if date == nil { format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; date = format.date(from: text) }
        guard let date else { return nil }; let value = date.timeIntervalSince1970 * 1_000
        guard value.isFinite, value >= 0, value < Double(Int64.max - 604_800_000) else { return nil }
        return Int64(value.rounded(.towardZero))
    }
    private static func text(_ row: [String: Any], _ field: String, maximum: Int, optional: Bool = false) throws -> String {
        if optional && row[field] == nil { return "" }
        guard let raw = row[field] as? String, raw.utf16.count <= maximum,
              optional || !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CorpusSearchFailure.invalidResponse }
        if ["url", "termsUrl", "checkedAt", "sector", "license"].contains(field) {
            guard raw == raw.trimmingCharacters(in: .whitespacesAndNewlines), !raw.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) }) else { throw CorpusSearchFailure.invalidResponse }
            return raw
        }
        // Artwork metadata uses one field per line. Collapsing those lines would
        // turn artistDisplayName into the artist plus every following field.
        let clean = field == "text" ? raw.components(separatedBy: .newlines).map { PublicSearchText.clean($0, limit: maximum) }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) : PublicSearchText.clean(raw, limit: maximum)
        guard optional || !clean.isEmpty else { throw CorpusSearchFailure.invalidResponse }; return clean
    }
    private static func normalizeNotice(_ text: String) -> String { SearchPattern.replace(text.trimmingCharacters(in: .whitespacesAndNewlines), #"\s+"#, " ") }

    /// Exact required notice from Android HermesProtocol / reviewed Node registry.
    public static let nodeMITNotice = """
    Copyright Node.js contributors. All rights reserved.
    Copyright Joyent, Inc. and other Node contributors. All rights reserved.

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to
    deal in the Software without restriction, including without limitation the
    rights to use, copy, modify, merge, publish, distribute, sublicense, and/or
    sell copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in
    all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
    FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
    IN THE SOFTWARE.
    """
}
