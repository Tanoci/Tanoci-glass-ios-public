import Foundation

/// A single public search's transient user context, ported from Android.
/// Inputs must be confirmed user turns; assistant text is never a history source.
public enum MainSearchContext {
    public struct Resolution: Equatable, Sendable {
        public let query: String?
        public let error: String?
        fileprivate init(_ query: String? = nil, error: String? = nil) { self.query = query; self.error = error }
    }
    public static func resolveForGuard(_ transcript: String, priorUserTurns: [String] = []) -> Resolution {
        resolve(transcript, toolQuery: transcript, priorUserTurns: priorUserTurns)
    }
    public static func resolve(_ transcript: String, toolQuery: String, priorUserTurns: [String] = []) -> Resolution {
        guard PublicSearchQueryPolicy.allowed(transcript), PublicSearchQueryPolicy.allowed(toolQuery) else { return .init(error: "public_query_required") }
        let literal = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let marketFollowup = SearchPattern.full(literal, market)
        if MainMarketSearchPolicy.requiresLookup(literal) && !marketFollowup { return checked(literal) }
        if SearchPattern.has(literal, commercial) && SearchPattern.has(literal, "^(?:그럼|그러면|그중|이중)")
            && !SearchPattern.has(literal, "음악|음원|영상|동영상|AI|인공지능|[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+") && !subjectless(literal) { return .init(error: "search_subject_required") }
        if !subjectless(literal) { return checked(preserveRequirements(toolQuery.trimmingCharacters(in: .whitespacesAndNewlines), literal)) }
        let platform = SearchPattern.has(literal, SearchPattern.github) ? "GitHub 공개 저장소" : ""
        if !marketFollowup && !SearchPattern.full(literal, rank) && !SearchPattern.full(literal, facet)
            && !subjectless(toolQuery) && meaningful(subject(toolQuery)) { return checked(preserveRequirements(toolQuery.trimmingCharacters(in: .whitespacesAndNewlines), literal)) }
        for previous in priorUserTurns.suffix(4).reversed() {
            let candidate = previous.trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate == literal || SearchPattern.full(SearchPattern.trimEnd(candidate, ".?!"), ack) { continue }
            // Do not walk past a newer private or personal topic to an older public one.
            guard PublicSearchQueryPolicy.allowed(candidate), !SearchPattern.has(candidate, personal) else { return .init(error: "public_query_required") }
            if subjectless(candidate) { continue }
            if marketFollowup {
                guard MainMarketSearchPolicy.requiresLookup(candidate), let company = MainMarketSearchPolicy.subject(candidate) else { return .init(error: "search_subject_required") }
                return checked(company + " 주가 시황 알려줘")
            }
            guard SearchPattern.has(candidate, "[?？]|알려|찾아|검색|추천|있어|있나|방법|뭐|어떻게|어디|순위|랭킹|일정") else { return .init(error: "search_subject_required") }
            let publicSubject = subject(candidate)
            guard meaningful(publicSubject) else { return .init(error: "search_subject_required") }
            let rankFacet = SearchPattern.first(literal, rank, group: 1), hobbyFacet = SearchPattern.first(literal, facet, group: 1)
            if hobbyFacet != nil && !SearchPattern.has(candidate, "낚시|캠핑|등산|서핑|스쿠버|낚시터") { return .init(error: "search_subject_required") }
            if rankFacet != nil && !SearchPattern.has(candidate, SearchPattern.sports) { return .init(error: "search_subject_required") }
            let resolved = [publicSubject, rankFacet ?? hobbyFacet ?? "", platform].filter { !$0.isEmpty }.joined(separator: " ")
            return checked(preserveRequirements(preserveRequirements(resolved, candidate), literal))
        }
        return .init(error: "search_subject_required")
    }

    private static let rank = #"^(?:그럼|그러면)?\s*(순위표?|랭킹|성적|일정)(?:은|는|이|가)?\s*(?:어때|어떻게\s*돼|알려\s*줘|알려\s*주세요|찾아\s*줘|검색해\s*줘)?[?？.!。]*$"#
    private static let facet = #"^(?:그럼|그러면)?\s*(?:거기|그곳|이곳)?\s*(?:에서|의|은|는)?\s*(어종|조황|미끼|채비|물때|입장료|규정|준비물)(?:은|는|이|가)?\s*(?:뭐야|어때|어떻게\s*돼|알려\s*줘|알려\s*주세요|찾아\s*줘|검색해\s*줘)?[?？.!。]*$"#
    private static let market = #"^(?:그럼|그러면|그래서)?\s*(?:(?:그|이|저)\s*(?:회사|종목)(?:은|는|의)?\s*(?:주가|현재가|시세)?\s*(?:지금|현재)?\s*(?:얼마야|뭐야|어때|알려\s*줘)?|(?:지금|현재)\s*얼마야|(?:주가|현재가|시세)(?:은|는|이|가)?\s*(?:얼마야|뭐야|어때|알려\s*줘)?)[?？.!。]*$"#
    private static let commercial = "상업|상용|commercial|라이선스|license"
    private static let requirementsOnly = #"(?:상업적(?:으로)?|상업용|상용|무료|유료|오픈소스|공개|라이선스|프로젝트|저장소|모델|AI|사용|이용|가능(?:한)?|할|수|있(?:는)?|것(?:들)?|걸|거|으로|로|에|도|만|은|는|\s)+"#
    private static let ack = "네|네네|예|응|그래|알겠어|알겠어요|좋아|좋아요|맞아|맞아요|고마워|고마워요|감사합니다|오케이"
    private static let personal = #"(?:^|\s)(?:내|우리|제|저희|나는|난|제가|저는)\s|예약|여권|비밀번호|연락처|계좌|대화\s*(?:기록|내용)|메일\s*(?:내용|읽)"#
    private static let request = #"(?:검색|찾아|알아|확인)(?:해|봐)?\s*(?:줘(?:요)?|주세요|줄래(?:요)?)?\s*[?？.!。]*$"#
    private static func checked(_ query: String) -> Resolution {
        PublicSearchQueryPolicy.allowed(query) ? .init(query) : .init(error: "public_query_required")
    }
    private static func subjectless(_ text: String) -> Bool {
        let residual = subject(text), trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !meaningful(residual) || SearchPattern.full(trimmed, rank) || SearchPattern.full(trimmed, facet) || SearchPattern.full(trimmed, market)
            || SearchPattern.has(text, commercial) && SearchPattern.full(residual, requirementsOnly)
    }
    private static func meaningful(_ text: String) -> Bool {
        text.unicodeScalars.filter { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) }.count >= 2
            && !SearchPattern.full(SearchPattern.replace(text, #"\s+"#), "그거|그것|그걸|그내용|이거|이것|이걸|거기|그곳|공개저장소|저장소|프로젝트|repository|repo")
    }
    private static func subject(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        value = SearchPattern.replace(value, #"^(?:그럼|그러면|그거|그걸|그것|이거|이걸|거기서|거기에서)\s*"#)
        value = SearchPattern.replace(value, SearchPattern.github, " ")
        value = SearchPattern.replace(value, #"^\s*(?:에서|에|으로)\s*"#)
        value = SearchPattern.replace(value, #"(?:에서|에|으로)\s*(?=(?:검색|찾아|알아|확인))"#, " ")
        value = SearchPattern.replace(value, request)
        value = SearchPattern.replace(value, #"\s*(?:알려|추천해)\s*(?:줘(?:요)?|주세요|줄래(?:요)?)\s*[?？.!。]*$"#)
        value = SearchPattern.replace(value, #"\s*(?:있어|있나|있나요|있을까|뭐야|뭐지)\s*[?？.!。]*$"#)
        value = SearchPattern.trimEnd(value.trimmingCharacters(in: .whitespacesAndNewlines), "?？.!。").trimmingCharacters(in: .whitespacesAndNewlines)
        value = SearchPattern.replace(value, #"(?<=[A-Za-z0-9])[이가은는]$"#)
        return SearchPattern.replace(value, #"\s+"#, " ")
    }
    private static func preserveRequirements(_ query: String, _ original: String) -> String {
        var result = query, seen = Set<String>()
        for freshness in SearchPattern.matches(original, #"실시간|오늘|어제|내일|지금|현재|최신|최근|20[0-9]{2}[-./년]\s*[0-9]{1,2}(?:[-./월]\s*[0-9]{1,2}일?)?"#) where seen.insert(freshness).inserted && !query.contains(freshness) { result += " " + freshness }
        if SearchPattern.has(original, SearchPattern.github) && !SearchPattern.has(query, SearchPattern.github) { result += " GitHub 공개 저장소" }
        if SearchPattern.has(original, commercial) && !SearchPattern.has(query, commercial) { result += " 상업적 사용 라이선스 확인" }
        if PublicSearchLeaguePolicy.footballRanking(original), let league = PublicSearchLeaguePolicy.footballLeague(original), !SearchPattern.has(query, league.pattern), let name = SearchPattern.first(original, league.pattern) { result += " " + name + " 순위" }
        if SearchPattern.has(original, SearchPattern.music) && !SearchPattern.has(query, SearchPattern.music) { result += " 음악 생성 AI" }
        return result
    }
}

/// Four confirmed user turns, in insertion order; private topics remain local
/// barriers. No persistence, logging, assistant messages or provider access.
@MainActor public final class MainSearchTurnContext {
    private var turns: [(id: String, text: String)] = []
    public init() {}
    public func confirm(turnID: String, text: String) {
        guard !turnID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var bounded = "", count = 0
        for scalar in text.unicodeScalars {
            let size = scalar.value > 0xFFFF ? 2 : 1
            if count + size > 600 { break }
            bounded.unicodeScalars.append(scalar); count += size
        }
        if let index = turns.firstIndex(where: { $0.id == turnID }) { turns[index].text = bounded }
        else { turns.append((turnID, bounded)) }
        if turns.count > 4 { turns.removeFirst(turns.count - 4) }
    }
    public func recent() -> [String] { turns.map(\.text) }
    public func clear() { turns.removeAll() }
}
