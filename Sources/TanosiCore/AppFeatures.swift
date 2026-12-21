import Foundation

public enum AppFeature: String, CaseIterable, Codable, Sendable {
case home, conversation, settings, music, translation, navigation, overseasNavigation, camera, timeMachine, live, gallery, records
    public var title: String {
        switch self {
        case .home: return "홈"
        case .conversation: return "AI 대화"
        case .settings: return "설정"
        case .music: return "음악"
        case .translation: return "통역"
        case .navigation: return "뚜벅이 길 안내"
case .overseasNavigation: return "해외 길 안내"
        case .camera: return "카메라"
        case .timeMachine: return "타임머신 컷"
        case .live: return "유튜브 라이브"
        case .gallery: return "갤러리"
        case .records: return "회의 기록"
        }
    }
    public var primaryTab: AppFeature {
        switch self {
        case .conversation, .settings, .camera: return self
        default: return .home
        }
    }
    public static let primaryTabs: [Self] = [.home, .conversation, .camera, .settings]
    public static let homeCards: [Self] = [.translation, .timeMachine, .navigation, .overseasNavigation, .gallery, .records, .music, .live]
}

public struct AppNavigation: Equatable, Sendable {
    public private(set) var current: AppFeature = .home
    public init() {}
    public mutating func open(_ feature: AppFeature) { current = feature }
    public mutating func back() { current = current.primaryTab }
}

// Mirrors Android TranslationLanguage.kt. These are selectable settings,
// not a claim that the iOS voice provider is integrated or supports each voice.
public enum PartnerLanguage: String, CaseIterable, Codable, Sendable {
    case english, japanese, chinese, spanish, german, french, italian
    case portuguese, russian, polish, vietnamese, taiwaneseMandarin, thai, indonesian
    // #406: Qwen LiveTranslate speech output ∩ Google TTS, appended in Android's order (rawValue keeps saved settings).
    case arabic, turkish, hindi, malay, dutch, urdu, norwegian, swedish, danish, hebrew, finnish, icelandic, czech, filipino
    public static let allCases: [Self] = [.english, .japanese, .chinese, .spanish, .german, .french, .italian, .portuguese, .russian, .polish, .vietnamese, .indonesian,
                                          .arabic, .turkish, .hindi, .malay, .norwegian, .swedish, .danish, .finnish, .icelandic, .czech, .filipino]
    /// Hidden until partner speech is confirmed on a device: qwen3-asr-flash-realtime does not list these languages (#406).
    /// Debug builds show them in the language pickers so they can be tried.
    public static let unverifiedCases: [Self] = [.dutch, .urdu, .hebrew]
    public var label: String {
        switch self {
        case .english: return "영어"
        case .japanese: return "일본어"
        case .chinese: return "중국어"
        case .spanish: return "스페인어"
        case .german: return "독일어"
        case .french: return "프랑스어"
        case .italian: return "이탈리아어"
        case .portuguese: return "포르투갈어"
        case .russian: return "러시아어"
        case .polish: return "폴란드어"
        case .vietnamese: return "베트남어"
        case .taiwaneseMandarin: return "대만 표준중국어"
        case .thai: return "태국어"
        case .indonesian: return "인도네시아어"
        case .arabic: return "아랍어"
        case .turkish: return "터키어"
        case .hindi: return "힌디어"
        case .malay: return "말레이어"
        case .dutch: return "네덜란드어"
        case .urdu: return "우르두어"
        case .norwegian: return "노르웨이어"
        case .swedish: return "스웨덴어"
        case .danish: return "덴마크어"
        case .hebrew: return "히브리어"
        case .finnish: return "핀란드어"
        case .icelandic: return "아이슬란드어"
        case .czech: return "체코어"
        case .filipino: return "필리핀어"
        }
    }
    public var providerCode: String {
        switch self {
        case .english: return "en"
        case .japanese: return "ja"
        case .chinese, .taiwaneseMandarin: return "zh"
        case .spanish: return "es"
        case .german: return "de"
        case .french: return "fr"
        case .italian: return "it"
        case .portuguese: return "pt"
        case .russian: return "ru"
        case .polish: return "pl"
        case .vietnamese: return "vi"
        case .thai: return "th"
        case .indonesian: return "id"
        case .arabic: return "ar"
        case .turkish: return "tr"
        case .hindi: return "hi"
        case .malay: return "ms"
        case .dutch: return "nl"
        case .urdu: return "ur"
        case .norwegian: return "nb"
        case .swedish: return "sv"
        case .danish: return "da"
        case .hebrew: return "he"
        case .finnish: return "fi"
        case .icelandic: return "is"
        case .czech: return "cs"
        case .filipino: return "fil"
        }
    }
}

public enum TravelMode: String, CaseIterable, Codable, Sendable {
    case walk, transit
    public var label: String { self == .walk ? "도보" : "버스·지하철" }
}
public enum MeetingKind: String, CaseIterable, Codable, Sendable {
    case meeting, voiceMemo
    public var label: String { self == .meeting ? "회의 기록" : "음성 메모" }
}
public enum BroadcastPrivacy: String, CaseIterable, Codable, Sendable {
    case centerPresenter, allFaces
    public var label: String { self == .centerPresenter ? "중앙 모델 한 명만 원본으로 (권장)" : "보이는 얼굴 모두 블러" }
}
public struct FeaturePreferences: Codable, Equatable, Sendable {
    public var partnerLanguage: PartnerLanguage = .english
    public var speakTranslation = true
    public var travelMode: TravelMode = .walk
    public var meetingKind: MeetingKind = .meeting
    public var keepMeetingAudio = true
public var meetingConsentAccepted: Bool?
public var promptMeetingConsentEachTime: Bool?
    public var broadcastPrivacy: BroadcastPrivacy = .centerPresenter
    /// "계속 대화" (nil or true, the default) or "한 번씩만" (false), set by voice command (#337). Optional so settings saved
    /// before it existed still load.
    public var voiceFollowUp: Bool?
    public var followUpEnabled: Bool { voiceFollowUp ?? true }
    public init() {}
}

public enum SharedResource: String, Hashable, Sendable { case microphone, speaker, camera, glassesMedia, textRecognition }
public struct ActivityLease: Equatable, Sendable {
    public let id: UUID
    public let feature: AppFeature
    public let resources: Set<SharedResource>
}
public enum ActivityFailure: Error, Equatable { case busy(AppFeature), invalidRequest }

/// All acquisition is atomic. A stale completion cannot release a newer lease.
/// Hardware owners must release only AFTER their adapter has stopped resources.
@MainActor public final class ActivityCoordinator {
    private var leases: [UUID: ActivityLease] = [:]
    private var speakerInterruptionHandlers: [UUID: @MainActor () -> Void] = [:]
    public init() {}
    public func acquire(_ feature: AppFeature, resources: Set<SharedResource>) throws -> ActivityLease {
        guard !resources.isEmpty else { throw ActivityFailure.invalidRequest }
        if feature != .music && resources.contains(.speaker) {
            for handler in speakerInterruptionHandlers.values { handler() }
        }
        if let owner = leases.values.first(where: { !$0.resources.isDisjoint(with: resources) }) {
            throw ActivityFailure.busy(owner.feature)
        }
        let lease = ActivityLease(id: UUID(), feature: feature, resources: resources)
        leases[lease.id] = lease
        return lease
    }
    public func release(_ lease: ActivityLease) { if leases[lease.id] == lease { leases.removeValue(forKey: lease.id) } }
    public func owns(_ lease: ActivityLease) -> Bool { leases[lease.id] == lease }
    public func isAvailable(_ resource: SharedResource) -> Bool {
        !leases.values.contains { $0.resources.contains(resource) }
    }
    public func onSpeakerRequested(_ handler: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        speakerInterruptionHandlers[id] = handler
        return id
    }
}

public extension AppFeature {
    /// Opening one of these stops the AI conversation, which gives its microphone and speaker to it (#377).
    /// Not the time machine: the conversation keeps running with it (#337). Not interpretation: the conversation
    /// keeps running on its screen and steps aside only when interpretation actually starts (`yieldAudio`).
    static let takesConversationAudio: Set<AppFeature> = [.music, .navigation, .overseasNavigation, .live, .records]
    /// Leaving one of these brings back the conversation's wake-word standby when the conversation handed over to it
    /// (#377). Not music: it keeps playing after its screen.
    static let returnsConversationAudio: Set<AppFeature> = [.translation, .navigation, .overseasNavigation, .live, .records, .camera]
}
