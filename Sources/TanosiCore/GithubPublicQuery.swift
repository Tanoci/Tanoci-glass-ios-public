import Foundation

public struct GithubPublicPlan: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let searchTerms: String, exactRepository: String?
    fileprivate let targets: [String], family: String?
    public func matches(name: String, description: String, topics: String, readme: String) -> Bool {
        if let exactRepository { return name.caseInsensitiveCompare(exactRepository) == .orderedSame }
        let text = "\(name) \(description) \(topics) \(readme)".precomposedStringWithCompatibilityMapping.lowercased()
        switch family {
        case "music_generation":
            return (SearchPattern.has(name + " " + topics, "music|audio|음악|음원")
                || SearchPattern.has(description, "(?:music|audio|음악|음원).{0,45}(?:generat|synthesi|composition|작곡|생성)|(?:generat|synthesi|작곡|생성).{0,45}(?:music|audio|음악|음원)")
                || SearchPattern.has(readme, "^.{0,20}(?:musicgen|music|audio|음악|음원)"))
                && SearchPattern.has(text, "generat|synthesi|musicgen|composition|작곡|생성")
                && SearchPattern.has(text, #"\bai\b|model|neural|transformer|machine.learning|deep.learning|musicgen|모델|인공지능"#)
        case "hermes_agent": return SearchPattern.has(name, "hermes|헤르메스") && SearchPattern.has(text, "agent|에이전트")
        default: return targets.allSatisfy { target in
            SearchPattern.has(target, "[가-힣]") ? text.contains(target) : SearchPattern.has(text, "(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: target) + "(?![a-z0-9])")
        }
        }
    }
    public var description: String { "GithubPublicPlan(publicSubject=[withheld], exactRepository=[withheld])" }
    public var debugDescription: String { description }
}

/// Only app-owned GitHub qualifiers can cross the request boundary.
public enum GithubPublicQuery {
    public static func validFullName(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && SearchPattern.full(parts[0], "[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?")
            && !parts[0].contains("--") && SearchPattern.full(parts[1], "[A-Za-z0-9_.-]{1,100}") && ![".", ".."].contains(parts[1])
    }
    public static func allowedSearchTerms(_ value: String) -> Bool {
        let suffix = " is:public archived:false"
        if value.hasPrefix("repo:"), value.hasSuffix(suffix) { return validFullName(String(value.dropFirst(5).dropLast(suffix.count))) }
        return value.range(of: #"\A[A-Za-z0-9가-힣_. -]{1,160} in:name,description(?:,readme)? is:public archived:false\z"#, options: .regularExpression) != nil
    }
    public static func plan(_ raw: String) -> GithubPublicPlan? {
        guard PublicSearchQueryPolicy.allowed(raw), !SearchPattern.has(raw, "@|https?://|private|비공개|프라이빗|로그인|토큰|credential|password|clone|실행해|설치해") else { return nil }
        let text = raw.precomposedStringWithCompatibilityMapping.lowercased()
        let exact = SearchPattern.first(text, #"(?<![A-Za-z0-9_.-])([A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100})(?![A-Za-z0-9_./-])"#, group: 1).flatMap { validFullName($0) ? $0 : nil }
        guard SearchPattern.has(text, SearchPattern.github) || exact != nil else { return nil }
        if let exact { return .init(searchTerms: "repo:\(exact) is:public archived:false", exactRepository: exact, targets: [], family: nil) }
        if SearchPattern.has(text, "음악|음원|music|audio"), SearchPattern.has(text, "만드|만들|생성|작곡|generat|synthesi") {
            return .init(searchTerms: "music generation in:name,description is:public archived:false", exactRepository: nil, targets: [], family: "music_generation")
        }
        if SearchPattern.has(text, "hermes|헤르메스"), SearchPattern.has(text, "agent|에이전트") {
            return .init(searchTerms: "hermes agent in:name,description,readme is:public archived:false", exactRepository: nil, targets: [], family: "hermes_agent")
        }
        var cleaned = SearchPattern.replace(text, SearchPattern.github, " ")
        cleaned = SearchPattern.replace(cleaned, #"readme|리드미|공개\s*저장소|저장소|레포지토리|프로젝트|검색|찾아\s*(줘|주세요)|알려\s*(줘|주세요)|확인\s*(해줘|해주세요)|관련|추천|접근\s*(가능|가능해)?|내용|기능|에서|에는|있는|있나|있어|해줄래|좀"#, " ")
        cleaned = SearchPattern.replace(cleaned, "[?!.]", " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, SearchPattern.full(cleaned, "[a-z0-9가-힣_. -]+") else { return nil }
        let targets = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { $0.utf16.count >= 2 }
        guard !targets.isEmpty, targets.count <= 8, targets.joined(separator: " ").utf16.count <= 160 else { return nil }
        return .init(searchTerms: targets.joined(separator: " ") + " in:name,description,readme is:public archived:false", exactRepository: nil, targets: targets, family: nil)
    }
}

public struct GithubPublicRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let path: String, searchTerms: String?
    private init(path: String, searchTerms: String?) { self.path = path; self.searchTerms = searchTerms }
    public static func search(_ terms: String) throws -> Self {
        guard (1...256).contains(terms.utf16.count), GithubPublicQuery.allowedSearchTerms(terms) else { throw PublicSearchFailure.invalidQuery }
        return .init(path: "/search/repositories", searchTerms: terms)
    }
    public static func readme(_ fullName: String) throws -> Self {
        guard GithubPublicQuery.validFullName(fullName) else { throw PublicSearchFailure.invalidQuery }
        return .init(path: "/repos/\(fullName)/readme", searchTerms: nil)
    }
    public var url: URL {
        var components = URLComponents(string: "https://api.github.com" + path)!
        if let searchTerms { components.queryItems = [.init(name: "q", value: searchTerms), .init(name: "per_page", value: "5")] }
        return components.url!
    }
    public var description: String { "GithubPublicRequest(path=[public endpoint], query=[withheld])" }
    public var debugDescription: String { description }
}
public struct GithubPublicResponse: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let status: Int, body: Data
    public init(status: Int, body: Data = Data()) { self.status = status; self.body = body }
    public var description: String { "GithubPublicResponse(status=\(status), body=[withheld])" }
    public var debugDescription: String { description }
}
public protocol GithubPublicTransport: Sendable {
    /// Fixed anonymous GET, bounded bytes/time, no redirect, cookie, cache or retry.
    /// Cancellation must terminate the physical request.
    func get(_ request: GithubPublicRequest) async throws -> GithubPublicResponse
}
