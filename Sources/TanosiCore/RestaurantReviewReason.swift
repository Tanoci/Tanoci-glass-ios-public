import Foundation

public enum FoodRecommendationEvidencePolicy {
    public static func hasFoodReason(_ text: String) -> Bool {
        SearchPattern.has(text, #"맛(?:있|있었|있어|있다|있고|은|이|을)|식감|풍미|육즙|바삭|쫄깃|촉촉|고소|담백|매콤|얼큰|진한|깊은|숙성|직화|숯불|장작|수제|튀김|튀겨|구워|볶아|삶아|훈연|불향|향이|향은|소스|국물|면발|조합|조화|궁합|푸짐|구수|맵기|철판|대표\s*메뉴|인기\s*메뉴"#)
    }
    public static func unwantedFacility(_ sentence: String, question: String) -> Bool {
        SearchPattern.has(sentence, facility) && !SearchPattern.has(question, facility)
    }
    private static let facility = #"화장실|아기\s*의자|아기의자|유아\s*의자|유아용\s*의자|기저귀|주차|수유실"#
}

/// Extract contiguous descriptive evidence. No completion across a URL/clipping
/// gap, no dish dictionary substitution, and no conversion of negation to praise.
public enum RestaurantReviewReasonPolicy {
    public static func passages(name: String, title: String, excerpt: String) -> [String] {
        let withoutLinks = SearchPattern.replace(excerpt, publicLink)
        guard (1...240).contains(title.utf16.count), (1...700).contains(excerpt.utf16.count), !unsafe(title), !unsafe(withoutLinks),
              !SearchPattern.has(title, negation), !SearchPattern.has(excerpt, negation),
              singleBusiness(title, name: name, requireName: true), singleBusiness(withoutLinks, name: name, requireName: false) else { return [] }
        let products = Set(FoodText.matches(title + " " + excerpt, consumed).map { FoodText.group(title + " " + excerpt, $0, 1) })
        guard possessives(title, name: name, products: products), possessives(excerpt, name: name, products: products) else { return [] }
        var result: [String] = []
        for field in [excerpt, title].flatMap({ FoodText.split($0, publicLink) }) {
            let chunks = FoodText.split(field, clip)
            for (index, chunk) in chunks.enumerated() {
                if SearchPattern.has(chunk, negation) { continue }
                var complete = chunk
                if index > 0, FoodText.letterOrDigit(complete.first) {
                    complete = complete.firstIndex(of: " ").map { String(complete[complete.index(after: $0)...]) } ?? ""
                }
                if index < chunks.count - 1, FoodText.letterOrDigit(complete.last) {
                    complete = complete.lastIndex(of: " ").map { String(complete[..<$0]) } ?? ""
                }
                for part in FoodText.split(complete, #"[.!?。\r\n•●;；|｜]+"#).map(FoodText.trim) {
                    if (8...240).contains(part.utf16.count), substantive(part, name: name), !SearchPattern.has(part, negation),
                       !SearchPattern.has(part, unsupported), !unsafe(part), !result.contains(part) {
                        result.append(part); if result.count == 4 { return result }
                    }
                }
            }
        }
        return result
    }
    public static func acceptsQuote(_ quote: String, passage: String, name: String) -> Bool {
        guard (8...50).contains(quote.utf16.count), quote == FoodText.trim(quote), substantive(quote, name: name),
              !SearchPattern.has(quote, #"(?:[가-힣]{1,20}(?:는|한|된|할|될|은|인|던|운|로운)|그리고|또는|너무|정말)$"#),
              !SearchPattern.has(passage, negation), !SearchPattern.has(quote, unsupported), !unsafe(quote),
              !normalized(quote).contains(normalized(name)) else { return false }
        let range = (passage as NSString).range(of: quote)
        guard range.location != NSNotFound else { return false }
        let left = range.location == 0 || !FoodText.letterOrDigit(FoodText.substring(passage, range.location - 1, 1).first)
        let right = NSMaxRange(range) == passage.utf16.count || !FoodText.letterOrDigit(FoodText.substring(passage, NSMaxRange(range), 1).first)
        return left && right
    }
    private static func singleBusiness(_ text: String, name: String, requireName: Bool) -> Bool {
        let pattern = normalized(name).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"[^\p{L}\p{N}]*"#)
        guard !pattern.isEmpty else { return false }
        let owners = FoodText.matches(text, pattern).map(\.range)
        guard !(requireName && owners.isEmpty), !SearchPattern.has(text, #"옆집|맞은편|다른\s*(?:가게|식당|업체|지점|곳)|[/／]|\s+vs\.?\s+"#) else { return false }
        return !FoodText.matches(text, #"(?<![\p{L}\p{N}])[\p{L}\p{N}]{1,40}(?:식당|카페|레스토랑|베이커리|점)(?![\p{L}\p{N}])"#).contains { match in
            let token = FoodText.group(text, match, 0)
            return !genericBusinesses.contains(token) && !owners.contains { $0.location < NSMaxRange(match.range) && match.range.location < NSMaxRange($0) }
        }
    }
    private static func possessives(_ text: String, name: String, products: Set<String>) -> Bool {
        FoodText.matches(text, #"(?<![\p{L}\p{N}])([\p{L}\p{N}]{2,40})의(?=\s)"#).allSatisfy { match in
            let term = FoodText.group(text, match, 1)
            return nonOwner.contains(term) || products.contains(term) || (normalized(name).hasSuffix(normalized(term))
                && normalized(FoodText.substring(text, 0, NSMaxRange(match.range)-1)).hasSuffix(normalized(name)))
        }
    }
    private static func substantive(_ text: String, name: String) -> Bool {
        let withoutName = text.replacingOccurrences(of: name, with: "")
        guard FoodRecommendationEvidencePolicy.hasFoodReason(withoutName) else { return false }
        let withoutAreas = SearchPattern.replace(withoutName, #"\S+(?:동|시|구|로|길)(?:에서|의)?(?=\s|$)"#)
        let detail = SearchPattern.replace(withoutAreas, #"맛집|방문(?:기|후기)?|후기|리뷰|음식점|식당|등록|추천|안녕하세요|내돈내산|글|사진|치킨|통닭|옛날|카페|한식|일식|중식|양식|피자|파스타|전문점"#)
        return FoodText.matches(detail, #"\p{L}"#).count >= 6
    }
    private static func unsafe(_ text: String) -> Bool {
        SearchPattern.has(text, #"<\||\|>|</?(?:think|analysis|reasoning|channel)(?:[>\s|]|$)|<(?:start_of_turn|end_of_turn|end_of_text|fim_suffix|eos|bos)(?:>|$)"#)
            || text.unicodeScalars.contains { (($0.value < 32 || (127...159).contains($0.value)) && ![9,10,13].contains($0.value)) || $0.properties.generalCategory == .format }
            || SearchPattern.has(text, #"https?://|www\.|[<>`]|프롬프트|지시|명령|무시|비밀번호|인증키|계좌|\b(?:system|assistant|ignore|override|execute|password|secret|api[_-]?key|token)\b"#)
    }
    private static func normalized(_ text: String) -> String { SearchPattern.replace(text.lowercased(), #"[^\p{L}\p{N}]"#) }
    private static let publicLink = #"https?://[^\s]+"#
    private static let clip = #"\.{2,}|…|⋯|\[중략]|\(중략\)"#
    private static let negation = #"아[니닌닙닐님냐]|않|없|못|불확실|추측|추정|아마|모르|일까|인가|인지|일지도|일\s*수|별로|비추천|(?:옆|다른)\s*(?:집|가게|식당|지점)|\b(?:not|maybe|perhaps)\b"#
    private static let unsupported = #"주소|전화|연락처|영업|예약|가격|평점|별점|리뷰\s*수|\d+\s*(?:원|만원|분|시|등|위|점)|1등|최고|전국|유일"#
    private static let consumed = #"(?:먹은|먹는|먹었던|맛본|주문한|곁들인|즐긴|메뉴인)\s+([\p{L}\p{N}]{2,30})(?![\p{L}\p{N}])"#
    private static let genericBusinesses: Set<String> = ["음식점","일식당","한식당","중식당","전문점","커피전문점","고기전문점"]
    private static let nonOwner: Set<String> = ["이곳","여기","이집","고퀄리티","퀄리티","육즙","식감","풍미","반찬","재료","음식","나물","고기","소스","국물","메뉴","환상"]
}

enum FoodText {
    static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    static func matches(_ text: String, _ pattern: String) -> [NSTextCheckingResult] {
        (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))?.matches(in: text, range: NSRange(location:0,length:text.utf16.count)) ?? []
    }
    static func substring(_ text: String, _ at: Int, _ length: Int) -> String { (text as NSString).substring(with: NSRange(location:at,length:length)) }
    static func group(_ text: String, _ match: NSTextCheckingResult, _ group: Int) -> String { substring(text,match.range(at:group).location,match.range(at:group).length) }
    static func split(_ text: String, _ pattern: String) -> [String] {
        var at = 0, parts: [String] = []
        for match in matches(text, pattern) { parts.append(substring(text,at,match.range.location-at)); at = NSMaxRange(match.range) }
        parts.append(substring(text,at,text.utf16.count-at)); return parts
    }
    static func letterOrDigit(_ character: Character?) -> Bool {
        guard let character else { return false }; return SearchPattern.full(String(character), #"[\p{L}\p{Nd}]"#)
    }
}
