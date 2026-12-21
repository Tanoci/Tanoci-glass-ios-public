import Foundation

public enum ConversationVoiceStopIntent {
    public static func matches(_ transcript: String) -> Bool {
        let normalized = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[\\s.,!?。！？]+", with: "", options: .regularExpression)
        return ["종료해줘", "대화종료해줘", "대화종료", "멈춰줘", "그만해줘", "그만해"].contains(normalized)
    }
}

/// "대기 모드", "대기 모드로 전환해", "대기모드 켜 줘"처럼 말로 대기모드로 넘기는 요청 (#366).
/// 질문·부정·인용("대기 모드가 뭐야", "대기 모드 말고")과 끄기("대기 모드 해제")는 요청이 아니다.
public enum ConversationStandbyIntent {
    public static func matches(_ transcript: String) -> Bool {
        let raw = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.count <= 30 else { return false }
        if raw.range(of: #"\?|？|하지\s*마|지\s*마|말고|취소|아니|않|뭐야|뭐지|어떻게|왜|라고|라는|["'“”‘’`]"#,
                     options: .regularExpression) != nil { return false }
        let text = raw.replacingOccurrences(of: #"[\s.,!。！~…]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:타노시야?|지금|바로|이제|그럼|그냥)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "좀", with: "")
        let ending = #"(?:전환|변경|바꿔|바꾸|들어가|돌아가|진입|켜|시작|사용|가|해|하|자|죠|줘|주|세요|요|래|게|할|기|고|싶어|합니다|해라)*"#
        return text.range(of: "^대기(?:모드|상태)(?:로|으로|를|에)?" + ending + "$", options: .regularExpression) != nil
            || text.range(of: "^대기(?:로|으로)?(?:전환|진입)" + ending + "$", options: .regularExpression) != nil
    }
}

public enum ConversationDeadlineFailure: Equatable, Sendable {
    case responseIdle, turnTooLong
    public var message: String {
        switch self {
        case .responseIdle: return "응답이 너무 오래 걸려 중단했어요. 다시 말씀해 주세요."
        case .turnTooLong: return "음성이 오래 이어져 대화를 멈췄어요. 다시 시작해 주세요."
        }
    }
}

/// MainOmniSession's response limits and idle-only reconnect admission.
/// No requests, PCM, captions or tool results are replayed by this policy.
public struct ConversationLiveness: Sendable {
    private enum Turn: Sendable { case idle, speaking, awaiting, responding(String) }
    private var turn: Turn = .idle
    private var idleDeadline: Int64?
    private var hardDeadline: Int64?
    private var lastReconnect: Int64?
    public private(set) var recovering = false
    public private(set) var closed = false
    public var expectsMicrophoneFrames: Bool {
        guard !closed, !recovering else { return false }
        switch turn { case .idle, .speaking: return true; case .awaiting, .responding: return false }
    }
    public init() {}
    public mutating func observe(_ action: OmniAction, now: Int64) {
        guard !closed, !recovering else { return }
        switch action {
        case .speechStarted:
            turn = .speaking; idleDeadline = nil; hardDeadline = Self.after(now, 180_000)
        case .speechStopped:
            turn = .awaiting; idleDeadline = Self.after(now, 35_000)
            if hardDeadline == nil { hardDeadline = Self.after(now, 180_000) }
        case .responseStarted(let id):
            turn = .responding(id); idleDeadline = Self.after(now, 35_000); hardDeadline = Self.after(now, 180_000)
        case .audio(let id, _), .outputText(let id, _), .responseProgress(let id):
            if case .responding(let active) = turn, active == id { idleDeadline = Self.after(now, 35_000) }
        case .toolCalls(_, let calls):
            // Android gives phone_action enough time for contact authorization,
            // the lookup confirmation and the separate final confirmation.
            let deviceTools: Set<String> = ["control_glasses", "set_clock", "manage_clock", "open_app_screen", "read_today_schedule", "create_calendar_event", "find_contacts", "save_note", "read_recent_notes"]
            let duration: Int64
            if calls.count == 1 && calls[0].name == "phone_action" { duration = 110_000 }
            else if calls.count == 1 && calls[0].name == "inspect_view" { duration = 100_000 }
            // Android weather budget includes the primary request and regional fallback.
            else if calls.count == 1 && calls[0].name == "current_weather" { duration = 50_000 }
            else if calls.count == 1 && calls[0].name == "current_location" { duration = 55_000 }
            // The executor can restore a user's nearby scope even when the
            // model supplied an unscoped query. Allow the regional 37s budget;
            // the web coordinator still owns its shorter physical deadline.
            else if calls.count == 1 && calls[0].name == "public_search" { duration = 39_000 }
            else if calls.count == 1 && calls[0].name == "navigate_place" { duration = 25_000 }
            else if calls.count == 1 && deviceTools.contains(calls[0].name) { duration = 65_000 }
            else { duration = 35_000 }
            turn = .awaiting; idleDeadline = Self.after(now, duration); hardDeadline = Self.after(now, 180_000)
        case .responseEnded(let id):
            if case .responding(let active) = turn, active == id {
                turn = .idle; idleDeadline = nil; hardDeadline = nil
            }
        default: break
        }
    }
    public mutating func poll(now: Int64) -> ConversationDeadlineFailure? {
        guard !closed, !recovering else { return nil }
        if let hardDeadline, now >= hardDeadline { close(); return .turnTooLong }
        if let idleDeadline, now >= idleDeadline { close(); return .responseIdle }
        return nil
    }
    /// Invoke only for the exact server response_idle_timeout code, never for
    /// a local response deadline, ping failure or generic transport exception.
    public mutating func beginIdleRecovery(now: Int64, quiet: Bool, playing: Bool,
                                          cueBusy: Bool, ownsResources: Bool) -> Bool {
        guard !closed, !recovering, case .idle = turn, quiet, !playing, !cueBusy,
              ownsResources, now >= 0 else { return false }
        if let lastReconnect, now < lastReconnect || now - lastReconnect < 60_000 { return false }
        lastReconnect = now; recovering = true; return true
    }
    public mutating func beginCongestionRecovery() -> Bool {
        guard !closed, !recovering else { return false }
        turn = .idle; idleDeadline = nil; hardDeadline = nil
        recovering = true
        return true
    }
    /// 네트워크 경로가 바뀌어 다시 연결할 때 (#365): 끊기기 전 발화의 응답은 새 연결에서 오지 않으므로
    /// 턴과 응답 마감시간을 비우고, 재연결이 끝날 때까지(recovered) 마이크 프레임을 기대하지 않는다.
    /// 재시도마다 다시 불러도 된다.
    public mutating func beginNetworkRecovery() {
        guard !closed else { return }
        turn = .idle; idleDeadline = nil; hardDeadline = nil
        recovering = true
    }
    public mutating func recovered() { guard !closed else { return }; recovering = false }
    public mutating func close() { closed = true; recovering = false; idleDeadline = nil; hardDeadline = nil }
    private static func after(_ now: Int64, _ duration: Int64) -> Int64 {
        min(max(0, now), Int64.max - duration) + duration
    }
}
