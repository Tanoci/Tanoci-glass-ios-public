import Foundation

/// Android MainSearchPolicy's public boundary. Routing and subject resolution
/// are separate: passing this check does not prove relevance or authorize tools.
public enum PublicSearchQueryPolicy {
    public static func allowed(_ original: String) -> Bool {
        let text = original.precomposedStringWithCompatibilityMapping
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              original.utf16.count <= 300, text.utf16.count <= 300,
              !text.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) }),
              !privateContent(text) else { return false }
        // Only reviewed issuer-qualified public codes bypass the long-number
        // screen. Other numbers in the same request remain private by default.
        let reviewed = #"(?<![\p{L}\p{N}])(?:삼성전자|Samsung\s+Electronics)\s*(?:보통주|우선주)?\s*(?:\(|\[)?\s*(?:005930|005935)\s*(?:\)|\])?(?![0-9])"#
        let screened=SearchPattern.replace(text,reviewed,"public-stock-code")
        guard !SearchPattern.has(screened,#"\b\d{6,}\b"#) else{return false}
        return text.range(of: #"@|https?://|(?:01[016789]|02|0[3-6][1-5])[- .]?[0-9]{3,4}[- .]?[0-9]{4}|비밀번호|인증번호|인증\s*코드|일회용\s*(코드|번호|암호)|\bOTP\b|verification\s*code|one.time\s*code|여권번호|예약번호|내\s*(주소|전화|연락처)|우리\s*집|(?:내|우리|제|저희)\s*.{0,30}(?:비공개|프라이빗|private).{0,20}(?:저장소|프로젝트|repo)|(?:비공개|프라이빗|private).{0,20}(?:내용|코드|파일|접근키)|(?:API|접근|인증)\s*키|access_token|github_pat_|ghp_"#, options: [.regularExpression, .caseInsensitive]) == nil
    }
    public static func privateContent(_ text: String) -> Bool {
        text.range(of: #"(?:내|나의|제|우리|저희)\s*(?:메일|이메일|문자|카톡|회의|일정|약속|메모|대화|기억|연락처|계좌|가족)\s*(?:의|을|를|에서)?\s*(?:내용|기록|내역|목록|주소|번호|비밀|개인정보|검색|찾아|읽어|요약|알려|확인|보여|조회)|\b(?:search|read|find|summarize)\s+(?:my|our)\s+(?:emails?|messages?|contacts?|calendar|meeting\s+(?:records|notes))\b|\b(?:my|our)\s+(?:emails?|messages?|contacts?|calendar|meeting\s+(?:records|notes))\s+(?:contents?|history|records?|search|lookup)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// Source links are data for display. This is not authorization to fetch arbitrary
/// pages: a future page reader must independently validate redirects and DNS.
public enum PublicSearchText {
    public static func clean(_ raw: String, limit: Int) -> String {
        guard limit > 0 else { return "" }
        var text = raw.replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
        for (entity, value) in [("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] { text = text.replacingOccurrences(of: entity, with: value) }
        text = String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            let n = scalar.value
            return !((n < 32 || (127...159).contains(n)) && ![9, 10, 13].contains(n)
                || (0x200B...0x200F).contains(n) || (0x202A...0x202E).contains(n) || (0x2066...0x2069).contains(n))
        })).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        var result = "", used = 0
        for scalar in text.unicodeScalars {
            let units = scalar.value > 0xFFFF ? 2 : 1
            guard used + units <= limit else { break }; result.unicodeScalars.append(scalar); used += units
        }
        return result
    }
    public static func publicURL(_ raw: String) -> String? {
        guard raw.utf16.count <= 2_048, !raw.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) }) else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"\s|\\|%(?![0-9a-fA-F]{2})"#, options: .regularExpression) == nil,
              var parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, let originalHost = parts.host else { return nil }
        let host = originalHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !originalHost.hasPrefix("."), !host.contains(".."), !host.isEmpty, host.contains("."), !host.contains(":"), !host.contains("["), !host.hasPrefix("0x"),
              ![".localhost", ".local", ".internal"].contains(where: host.hasSuffix), host != "localhost",
              parts.port == nil || parts.port == 80 || parts.port == 443 else { return nil }
        if host.unicodeScalars.allSatisfy({ (48...57).contains($0.value) || $0.value == 46 }) {
            let components = host.split(separator: ".", omittingEmptySubsequences: false)
            let octets = components.compactMap { Int($0) }
            guard components.count == 4, octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }),
                  components.allSatisfy({ $0.count == 1 || !$0.hasPrefix("0") }) else { return nil }
            let a = octets[0], b = octets[1]
            guard a != 0, a != 10, a != 127, a < 224, !(a == 169 && b == 254), !(a == 172 && (16...31).contains(b)),
                  !(a == 192 && b == 168), !(a == 100 && (64...127).contains(b)), !(a == 198 && (18...19).contains(b)) else { return nil }
        }
        let credentials: Set<String> = ["token","key","api_key","authorization","password","email","access_token","api_token","secret","client_secret","credential","signature","session_token","jsessionid","phpsessid","sessionid","session_id","auth_token","bearer_token"]
        func decoded(_ raw:String)->String? {
            var value=raw
            for _ in 0..<2 where SearchPattern.has(value,#"%[0-9a-f]{2}"#) {guard let next=value.removingPercentEncoding else{return nil};value=next}
            return value
        }
        let entries=parts.percentEncodedQuery?.split(whereSeparator:{$0=="&" || $0==";"}) ?? []
        guard !entries.contains(where:{entry in
            let key=entry.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false).first.map(String.init) ?? ""
            guard let key=decoded(key) else{return true};return credentials.contains(key.lowercased())
        }),let path=decoded(parts.percentEncodedPath) else{return nil}
        let privateKeys=credentials.sorted().map(NSRegularExpression.escapedPattern(for:)).joined(separator:"|")
        guard !SearchPattern.has(path,"(?:^|[/;&])(?:"+privateKeys+")(?:=|/)") else{return nil}
        parts.fragment = nil
        return parts.url?.standardized.absoluteString
    }
}

public enum PublicSearchFailure: String, Error, Sendable {
    case invalidQuery = "public_query_required", notEnabled = "search_not_enabled", invalidResponse = "search_invalid_response"
    case unverified = "search_evidence_unverified", timeout = "research_timeout", connection = "research_failed", limit = "search_response_too_large"
}
