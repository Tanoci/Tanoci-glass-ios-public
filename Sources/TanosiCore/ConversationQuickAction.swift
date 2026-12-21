import Foundation

public enum ConversationQuickAction: String, Identifiable, Sendable {
    case photo
    case translation

    public var id: String { rawValue }

    public static func detect(_ utterance: String) -> Self? {
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        guard !text.isEmpty,
              !matches(#"하지\s*마|말고|취소|아니|않|필요\s*없|예문|문장|표현|뜻|방법|어떻게|만약|가정|라고|라는|["'“”‘’`]|\?|？|뭐야|무엇|동영상|영상|비디오"#) else { return nil }

        if matches(#"^(?:지금\s*|바로\s*)?(?:통역\s*(?:모드\s*)?|번역\s*모드\s*)(?:좀\s*)?(?:활성화|켜\s*(?:줘|주세요)?|시작\s*(?:해\s*)?(?:줘|주세요)?|해\s*(?:줘|주세요))(?:요)?[.!。\s]*$"#) {
            return .translation
        }
        if matches(#"^(?:지금\s*|바로\s*)?번역\s*(?:을\s*)?(?:좀\s*)?(?:시작\s*(?:해\s*)?(?:줘|주세요)?|켜\s*(?:줘|주세요)?|활성화)(?:요)?[.!。\s]*$"#) {
            return .translation
        }
        if matches(#"^(?:지금\s*|바로\s*)?(?:(?:사진\s*한\s*장|사진(?:을|를)?|포토|카메라|한\s*장)\s*)?(?:좀\s*)?(?:촬영|찍)(?:해|어)?\s*(?:줘|주세요|주라)?(?:요)?[.!。\s]*$|^셔터\s*눌러\s*(?:줘|주세요)[.!。\s]*$|^사진(?:을|를)?[.!。\s]*$"#) {
            return .photo
        }
        if matches(#"^(?:지금\s*|바로\s*)?(?:(?:안경|사진|카메라)(?:으로|로|을|를)?\s*)?(?:촬(?:영|령)|카메라)\s*(?:을\s*)?(?:시작|켜)(?:해|하|해요|합니다)?\s*(?:줘|주세요)?(?:요)?[.!。\s]*$"#) { return .photo }
        return nil
    }
}
