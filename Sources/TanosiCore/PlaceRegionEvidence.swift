import Foundation

/// Literal Android city/province vocabulary; no spelling repair, inferred parent
/// city, phone position lookup or privacy admission is performed here.
public enum KoreanPublicRegionPolicy {
    private static let city = #"^(?:서울|부산|대구|인천|광주|대전|울산|세종|제주|경기|강원|충청북|충청남|충북|충남|전라북|전라남|전북|전남|경상북|경상남|경북|경남|수원|성남|용인|남양주|구리|고양|하남|의정부|의왕|과천|안양|안산|부천|김포|파주|화성|평택|시흥|광명|이천|여주|춘천|원주|강릉|속초|청주|충주|천안|아산|공주|전주|익산|군산|순천|여수|목포|포항|경주|구미|안동|창원|진주|김해|거제)(?:(?:특별시|광역시|특별자치시|특별자치도|시|도)?)(?:$|\s|(?=맛집|치킨집))"#
    public static func cityOrProvincePrefix(_ value: String) -> String? {
        SearchPattern.first(value, city)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public static func regionPrefix(_ value: String) -> String? {
        if let short = SearchPattern.first(value, #"^다산(?=\s|맛집|치킨집|$)"#) { return short }
        guard let first = cityOrProvincePrefix(value) else { return nil }
        var parts = [first], remainder = String(value.dropFirst(first.count))
        for _ in 0..<3 {
            guard remainder.first?.isWhitespace == true else { break }
            let nextText = String(remainder.drop(while: { $0.isWhitespace }))
            guard let next = cityOrProvincePrefix(nextText) ?? SearchPattern.first(nextText,
                #"^([가-힣]{1,20}(?:시|군|구|읍|면|동))(?=\s|맛집|식당|음식점|레스토랑|카페|치킨|술집|$)"#, group: 1) else { break }
            parts.append(next); remainder = String(nextText.dropFirst(next.count))
        }
        return parts.joined(separator: " ")
    }
    public static func isNeighbourhoodShortName(_ value: String) -> Bool { value == "다산" }
    public static func completeRegionParts(_ value: String) -> [String]? {
        let normalized = SearchPattern.replace(value.trimmingCharacters(in: .whitespacesAndNewlines), #"\s+"#, " ")
        return regionPrefix(normalized) == normalized ? normalized.split(separator: " ").map(String.init) : nil
    }
}

public enum PlaceRegionEvidence {
    public static func matches(_ value: String, region: String) -> Bool {
        if KoreanPublicRegionPolicy.isNeighbourhoodShortName(region) {
            return ["동", "읍", "면"].contains { containsPhrase(value, region + $0, administrative: true) }
        }
        if let parts = KoreanPublicRegionPolicy.completeRegionParts(region), parts.count > 1 {
            return parts.allSatisfy { containsPhrase(value, $0, administrative: true) }
        }
        return containsPhrase(value, region, administrative: true)
    }
    /// Every requested component must occur in a single registered address. A
    /// city in one field and another city's same-named dong cannot be combined.
    public static func matchesAddress(address: String, roadAddress: String, region: String) -> Bool {
        matches(address, region: region) || matches(roadAddress, region: region)
    }
    /// A neighbouring shop mentioned in somebody else's review is not a review
    /// of this business. Keep the full branch name in the title and an address
    /// district (or available lower/upper component) in title/snippet evidence.
    public static func related(name: String, address: String, document: KakaoWebDocument) -> Bool {
        let combined = document.title + " " + document.snippet
        let words = SearchPattern.replace(address, #"\s+"#, " ").split(separator: " ").map(String.init)
        let regions = words.filter { $0.utf16.count >= 3 && SearchPattern.full($0, #"[가-힣0-9]+(?:구|군|동|읍|면|리|로|길)"#) }
        let fallback = words.filter { $0.utf16.count >= 3 && ($0.hasSuffix("시") || $0.hasSuffix("도")) }
        let districts = regions.filter { $0.hasSuffix("구") || $0.hasSuffix("군") }
        let location = !districts.isEmpty ? districts : (!regions.isEmpty ? regions : fallback)
        return containsPhrase(document.title, name) && containsPhrase(combined, name)
            && location.contains { matches(combined, region: $0) }
    }
    static func containsPhrase(_ value: String, _ phrase: String, administrative: Bool = false) -> Bool {
        let key = SearchPattern.replace(phrase.precomposedStringWithCompatibilityMapping.lowercased(), #"[^\p{L}\p{N}]"#)
        guard key.utf16.count >= 2 else { return false }
        let spaced = key.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s*"#)
        let suffix = administrative ? "(?:특별시|광역시|특별자치시|특별자치도|시|도)?" : ""
        let boundary = #"(?:(?![\p{L}\p{N}])|(?=(?:에서는|에서|으로|은|는|이|가|을|를|에|의|로)(?![\p{L}\p{N}])))"#
        let clean = SearchPattern.replace(value.precomposedStringWithCompatibilityMapping.lowercased(), #"[^\p{L}\p{N}]+"#, " ")
        return SearchPattern.has(clean, #"(?<![\p{L}\p{N}])"# + spaced + suffix + boundary)
    }
}
