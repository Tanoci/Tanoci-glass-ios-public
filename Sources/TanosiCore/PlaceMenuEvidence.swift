import Foundation

public struct PlaceMenuReview: Equatable, Sendable {
    public let title: String, excerpt: String, sourceURL: String
    public init(title: String, excerpt: String, sourceURL: String) { self.title = title; self.excerpt = excerpt; self.sourceURL = sourceURL }
}

/// Literal spans from reviews already bound to a registered business/address.
/// A title mention is not upgraded to a representative/popular/available menu.
public enum PlaceMenuEvidencePolicy {
    public static let maximumHighlights = 2
    public static func highlights(businessName: String, reviews: [PlaceMenuReview]) -> [PlaceMenuHighlight] {
        let business = trim(businessName)
        var result: [PlaceMenuHighlight] = [], mentions: [PlaceMenuHighlight] = []
        for review in reviews.prefix(2) {
            guard let url = publicSource(review.sourceURL), review.title.utf16.count <= 240, review.excerpt.utf16.count <= 700,
                  !unsafe(review.title), !unsafe(review.excerpt) else { continue }
            let title = review.title
            if !has(title, uncertain), !has(title, otherBusiness), !title.contains(where: { "?？".contains($0) }) {
                let visible = matches(title, truncated).first.map { substring(title, 0, $0.range.location) } ?? title
                let ownerText = SearchPattern.replace(business, #"[^\p{L}\p{N}]"#)
                let ownerPattern = ownerText.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"[^\p{L}\p{N}]*"#)
                let owners = ownerPattern.isEmpty ? [] : matches(visible, ownerPattern).map(\.range)
                let mixed = matches(visible, titleBusiness).contains { token in
                    !genericBusinesses.contains(substring(visible, token.range.location, token.range.length)) && !owners.contains { overlaps(token.range, $0) }
                }
                for dish in matches(visible, titleDish) {
                    let ownClause = owners.contains { owner in
                        let between: String
                        if NSMaxRange(owner) <= dish.range.location { between = substring(visible, NSMaxRange(owner), dish.range.location - NSMaxRange(owner)) }
                        else if NSMaxRange(dish.range) <= owner.location { between = substring(visible, NSMaxRange(dish.range), owner.location - NSMaxRange(dish.range)) }
                        else { between = "" }
                        return !has(between, titleBoundary)
                    }
                    if !mixed, ownClause, NSMaxRange(dish.range) < visible.utf16.count || visible.utf16.count == title.utf16.count,
                       !owners.contains(where: { overlaps(dish.range, $0) }) {
                        add(&mentions, .init(name: substring(visible,dish.range.location,dish.range.length), label: "언급", sourceURL: url))
                    }
                }
            }
            let fields = [review.excerpt, title].map(completePrefixBeforeClip)
            if fields.contains(where: { has($0, uncertain) || $0.contains(where: { "?？".contains($0) }) }) { continue }
            for field in fields {
                for clause in SearchPattern.replace(field, #"[.!?;\r\n]+"#, "\n").components(separatedBy: "\n") {
                    let text = trim(clause)
                    guard !text.isEmpty, !has(text, uncertain), !has(text, otherBusiness) else { continue }
                    let claims = matches(text, forward)
                    for (index, claim) in claims.enumerated() {
                        let owner = trim(substring(text, 0, claim.range.location).components(separatedBy: ",").last ?? "")
                        guard allowedOwner(owner, business: business) else { continue }
                        let end = index+1 < claims.count ? claims[index+1].range.location : text.utf16.count
                        let tail = trim(SearchPattern.trimEnd(trim(substring(text, NSMaxRange(claim.range), end-NSMaxRange(claim.range))), ","))
                        guard let name = forwardName(group(text,claim,2), tail: tail) else { continue }
                        add(&result, .init(name: name, label: group(text,claim,1), sourceURL: url))
                    }
                    let reverseText = withoutAllowedOwner(text, business: business)
                    if let match = full(reverseText, reverse), let name = validName(group(reverseText,match,1)) {
                        add(&result, .init(name: name, label: group(reverseText,match,2), sourceURL: url))
                    }
                }
            }
        }
        for mention in mentions { add(&result, mention) }
        return Array(result.prefix(maximumHighlights))
    }
    private static func forwardName(_ form: String, tail: String) -> String? {
        let raw: String?
        if [":", "："].contains(form) { raw = tail }
        else if form == "인" { raw = full(tail, attributive).map { group(tail,$0,1) } }
        else { raw = full(tail, declarative).map { group(tail,$0,1) } ?? (full(tail, quoted) != nil ? tail : nil) }
        return raw.flatMap(validName)
    }
    private static func validName(_ raw: String) -> String? {
        let token = trim(raw), name = full(token, quoted) != nil ? String(token.dropFirst().dropLast()) : token
        guard (2...30).contains(name.utf16.count), full(name, #"[\p{L}\p{N}][\p{L}\p{N} &'’+()/-]*"#) != nil,
              has(name, #"\p{L}"#), SearchPattern.replace(name, #"\s+"#, " ").split(separator: " ").count <= 5,
              !has(name, prose), !genericCategories.contains(name.lowercased()),
              !name.first.map({ "\"'“‘”’".contains($0) })!, !name.last.map({ "\"'“‘”’".contains($0) })!,
              name.filter({ $0 == "(" }).count == name.filter({ $0 == ")" }).count else { return nil }
        return name
    }
    private static func add(_ result: inout [PlaceMenuHighlight], _ value: PlaceMenuHighlight) {
        if !result.contains(where: { key($0.name) == key(value.name) }) { result.append(value) }
    }
    private static func allowedOwner(_ prefix: String, business: String) -> Bool {
        prefix.isEmpty || neutralOwners.contains(prefix) || (!business.isEmpty && (prefix == business || prefix == business + "의"))
    }
    private static func withoutAllowedOwner(_ text: String, business: String) -> String {
        let owners = neutralOwners + (business.isEmpty ? [] : [business + "의", business])
        guard let owner = owners.first(where: { text.hasPrefix($0 + " ") }) else { return text }
        return trim(String(text.dropFirst(owner.count)))
    }
    private static func completePrefixBeforeClip(_ text: String) -> String {
        guard let clip = matches(text, truncated).first else { return text }
        let prefix = substring(text,0,clip.range.location)
        guard let end = matches(prefix, #"[.!;\r\n]"#).last else { return "" }
        return substring(prefix,0,NSMaxRange(end.range))
    }
    private static func publicSource(_ raw: String) -> String? {
        guard let url = PublicSearchText.publicURL(raw), let components = URLComponents(string: url) else { return nil }
        return (components.queryItems ?? []).contains(where: { has($0.name, #"(?:api[_-]?)?key|token|auth|password|secret|credential|signature|session"#) }) ? nil : url
    }
    private static func unsafe(_ text: String) -> Bool {
        let normalized = text.precomposedStringWithCompatibilityMapping
        return has(normalized, #"<\||\|>|</?(?:think|analysis|reasoning|channel)(?:[>\s|]|$)|<(?:start_of_turn|end_of_turn|end_of_text|fim_suffix|eos|bos)(?:>|$)"#)
            || normalized.unicodeScalars.contains { scalar in
                ((scalar.value < 32 || (127...159).contains(scalar.value)) && ![9,10,13].contains(scalar.value)) || scalar.properties.generalCategory == .format
            } || has(normalized, instruction)
    }
    private static func key(_ text: String) -> String { SearchPattern.replace(text.precomposedStringWithCompatibilityMapping.lowercased(), #"[^\p{L}\p{N}]"#) }
    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func has(_ text: String, _ pattern: String) -> Bool { SearchPattern.has(text, pattern) }
    private static func matches(_ text: String, _ pattern: String) -> [NSTextCheckingResult] {
        (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))?.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)) ?? []
    }
    private static func full(_ text: String, _ pattern: String) -> NSTextCheckingResult? { matches(text, "\\A(?:" + pattern + ")\\z").first }
    private static func substring(_ text: String, _ location: Int, _ length: Int) -> String { (text as NSString).substring(with: NSRange(location: location,length: length)) }
    private static func group(_ text: String, _ match: NSTextCheckingResult, _ n: Int) -> String { substring(text,match.range(at: n).location,match.range(at: n).length) }
    private static func overlaps(_ a: NSRange, _ b: NSRange) -> Bool { a.location < NSMaxRange(b) && b.location < NSMaxRange(a) }
    private static let neutralOwners = ["이곳의", "여기의", "이 집의", "이 가게의", "이 식당의", "이 카페의"]
    private static let titleBoundary = #"[/／|｜;；,!！?？\r\n]|\s+(?:vs\.?|그리고|비교|대결)\s+"#
    private static let titleBusiness = #"(?<![\p{L}\p{N}])[\p{L}\p{N}]{1,40}(?:식당|카페|레스토랑|베이커리|점)(?![\p{L}\p{N}])"#
    private static let genericBusinesses: Set<String> = ["음식점", "일식당", "한식당", "중식당", "전문점", "커피전문점", "고기전문점"]
    private static let titleDish = #"(?<![\p{L}\p{N}])(?:규카츠|돈카츠|돈까스|우대갈비|소갈비|돼지갈비|양갈비|삼겹살|목살|닭갈비|닭볶음탕|삼계탕|감자탕|곱창전골|곱창|막창|국밥|순댓국|설렁탕|갈비탕|순두부찌개|김치찌개|된장찌개|부대찌개|비빔밥|냉면|밀면|칼국수|수제비|감자전|해물파전|짜장면|짬뽕|탕수육|마라탕|훠궈|양꼬치|초밥|스시|사시미|라멘|우동|오마카세|파스타|리조또|스테이크|피자|햄버거|샌드위치|치킨|떡볶이|김밥|쌀국수|팟타이|소금빵|크루아상|크로플|프렌치토스트|티라미수|빙수|팬케이크|와플)(?=$|[^\p{L}\p{N}]|(?:은|는|이|가|을|를|의|도)(?=$|[^\p{L}\p{N}]))"#
    private static let nameSpan = #"[\p{L}\p{N}][\p{L}\p{N} &'’+()/-]{1,29}?"#
    private static var optionalQuotes: String { "((?:\"\(nameSpan)\"|'\(nameSpan)'|“\(nameSpan)”|‘\(nameSpan)’|\(nameSpan)))" }
    private static let ending = "입니다|이다|이에요|예요|이었어요|였어요|이었습니다|였습니다|이었다|였다"
    private static let forward = #"(?<![가-힣])(대표|인기|시그니처)\s*메뉴\s*(은|는|인|:|：)\s*"#
    private static var declarative: String { optionalQuotes + "(?:" + ending + ")" }
    private static var attributive: String { optionalQuotes + #"(?:을|를|은|는|이|가)\s+[^.!?]{2,100}"# }
    private static var reverse: String { optionalQuotes + #"(?:이|가|은|는)\s*(대표|인기|시그니처)\s*메뉴(?:"# + ending + "|다)" }
    private static var quoted: String { "(?:\"\(nameSpan)\"|'\(nameSpan)'|“\(nameSpan)”|‘\(nameSpan)’)" }
    private static let truncated = #"\.{2,}|…|⋯|\[중략]|\(중략\)"#
    private static let uncertain = #"아[니닌닙닐님냐]|않|없|불확실|추측|추정|예상|아마|모르|일까|인가|인지|일지도|일\s*수|같(?:다|아|은|습)|듯|소문|카더라|\b(?:maybe|perhaps|not|unlikely)\b"#
    private static let otherBusiness = #"옆집|맞은편|다른\s*(?:가게|식당|업체|지점)|다른\s*곳"#
    private static let prose = #"(?:^|\s)(?:저는|나는|제가|우리는|손님들이|여기서|이곳에서|바로|아주|정말|가장|오늘|내일|이것|그것|것|수)(?:\s|$)|에서|하면|하며|하지만|이라고|이라는|하는|했던|먹은|먹는|좋아|생각|추천|\S+의\s|\S{2,}(?:과|와)\s|(?:^|\s)및(?:\s|$)|\b(?:is|are|was|will|should|please)\b"#
    private static let genericCategories: Set<String> = ["한식", "중식", "일식", "양식", "분식", "음식", "음식점", "식당", "카페", "요리", "메뉴", "restaurant", "food"]
    private static let instruction = #"https?://|www\.|\b(?:system|assistant|prompt|instruction|ignore|override|execute|password|secret|api[_-]?key|authorization)\b|프롬프트|지시|명령|규칙|무시|출력|답변|말해|실행|비밀번호|인증키|접속키|액세스\s*토큰"#
}
