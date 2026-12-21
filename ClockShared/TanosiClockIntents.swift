import AppIntents
import Foundation

struct StopMeetingRecordingIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "회의 기록 종료"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stopMeetingRecording, object: nil)
        return .result()
    }
}

/// "대화 종료" on the AI voice conversation's Live Activity (#383). The glasses' left button does not reach the app
/// while the conversation uses the glasses microphone, so this is the way to end it from the Lock Screen.
struct StopVoiceConversationIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "AI 대화 종료"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stopVoiceConversation, object: nil)
        return .result()
    }
}

/// "촬영" on the time machine's Live Activity (#392): the same start as the 촬영하기 button.
struct StartTimeMachineClipIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "타임머신 촬영"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .startTimeMachineClip, object: nil)
        return .result()
    }
}

/// "촬영 종료": saves the clip with the past video before it, the same as the app's 촬영 종료 및 저장 (#392).
struct FinishTimeMachineClipIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "타임머신 촬영 종료"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .finishTimeMachineClip, object: nil)
        return .result()
    }
}

/// "끄기": turns the time machine off (#392).
struct StopTimeMachineIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "타임머신 끄기"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stopTimeMachine, object: nil)
        return .result()
    }
}

/// ▲▼ on the interpretation Live Activity (#408): the activity cannot scroll like the app, so these move its
/// window of sentences one back (up) or one forward (down). A new sentence brings it back to the newest.
struct ScrollTranslationActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "통역 문장 넘기기"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @Parameter(title: "이전 문장") var up: Bool

    init() { up = true }
    init(up: Bool) { self.up = up }

    @MainActor func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .scrollTranslationActivity, object: nil, userInfo: ["up": up])
        return .result()
    }
}

/// "종료" on the interpretation Live Activity (#408): the same end as the app's 통역 종료 button.
struct StopTranslationIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "통역 종료"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stopTranslation, object: nil)
        return .result()
    }
}

extension Notification.Name {
    static let stopTranslation = Notification.Name("tanosi.translation.stop")
    static let scrollTranslationActivity = Notification.Name("tanosi.translation.scroll-activity")
    static let stopMeetingRecording = Notification.Name("tanosi.meeting.stop-recording")
    static let stopVoiceConversation = Notification.Name("tanosi.voice.stop-conversation")
    static let startTimeMachineClip = Notification.Name("tanosi.time-machine.start-clip")
    static let finishTimeMachineClip = Notification.Name("tanosi.time-machine.finish-clip")
    static let stopTimeMachine = Notification.Name("tanosi.time-machine.stop")
}

#if canImport(AlarmKit)
import AlarmKit

@available(iOS 26.0, *)
struct TanosiPauseClock: LiveActivityIntent {
    static var title: LocalizedStringResource = "타이머 일시정지"
    static var isDiscoverable: Bool { false }
    @Parameter(title:"알람 ID") var alarmID: String
    init() {}
    init(_ id: UUID) { alarmID = id.uuidString }
    @MainActor func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString:alarmID) else { throw ClockIntentError.invalidID }
        try AlarmManager.shared.pause(id:id); return .result()
    }
}
@available(iOS 26.0, *)
struct TanosiResumeClock: LiveActivityIntent {
    static var title: LocalizedStringResource = "타이머 계속"
    static var isDiscoverable: Bool { false }
    @Parameter(title:"알람 ID") var alarmID: String
    init() {}
    init(_ id: UUID) { alarmID = id.uuidString }
    @MainActor func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString:alarmID) else { throw ClockIntentError.invalidID }
        try AlarmManager.shared.resume(id:id); return .result()
    }
}
@available(iOS 26.0, *)
struct TanosiCancelClock: LiveActivityIntent {
    static var title: LocalizedStringResource = "타이머 종료"
    static var isDiscoverable: Bool { false }
    @Parameter(title:"알람 ID") var alarmID: String
    init() {}
    init(_ id: UUID) { alarmID = id.uuidString }
    @MainActor func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString:alarmID) else { throw ClockIntentError.invalidID }
        try AlarmManager.shared.cancel(id:id); return .result()
    }
}
private enum ClockIntentError: Error { case invalidID }
#endif
