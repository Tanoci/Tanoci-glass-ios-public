import Foundation

/// Android HermesOmniBridge's explicit first-person interest boundary. This is
/// not consent to enroll, enable personalization or infer a preference from use.
public enum MainPersonalizationIntent {
    private static let labels = ["tech":"기술|개발|테크","arts":"예술|미술","shopping":"쇼핑","news":"뉴스",
        "people":"인물","travel":"여행","finance":"금융|주식|경제","sports":"스포츠|야구|축구|농구|배구",
        "fishing":"낚시","music":"음악|작곡"]
    public static func explicitInterest(_ text: String, interest: String) -> Bool {
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, text.utf16.count <= 300, let label = labels[interest],
              !SearchPattern.has(text,#"["'“”‘’]|하지|말아|말고|아니|않|없|무관심|싫|취소|삭제|그만|친구|그가|그녀|다른 사람|라고|라면|하면|방법|어떻게|얼마|가격|시세|샀|보유"#) else { return false }
        var normalized = SearchPattern.replace(text,#"\s+"#," ").trimmingCharacters(in:.whitespacesAndNewlines)
        while let last = normalized.last, [".","!","。"].contains(last) { normalized.removeLast() }
        let matched = Set(labels.filter { SearchPattern.has(normalized,"(\($0.value))") }.keys)
        return matched == [interest] && SearchPattern.full(normalized,"(저는|나는|제가|내가) (요즘 |평소 |정말 |특히 )?(\(label))(에|을|를|이|가| 분야에)? (관심|좋아).{0,40}(기억해 ?줘|기억해 ?주세요|기억해주세요|저장해 ?줘|저장해 ?주세요)")
    }
    public static func arguments(name: String, raw: String, confirmedUtterance: String) -> [String: String]? {
        guard let fields = StrictToolStringObject.parse(raw,maximumUTF16:1_024) else { return nil }
        switch name {
        case "read_personalization","prepare_personalized_sources": return fields.isEmpty ? fields : nil
        case "remember_interest":
            guard Set(fields.keys) == ["interest"], let interest = fields["interest"], explicitInterest(confirmedUtterance,interest:interest) else { return nil }; return fields
        default: return nil
        }
    }
}
