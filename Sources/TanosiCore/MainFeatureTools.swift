import Foundation

/// Requests only existing preparation screens. The app releases the handoff
/// after the matching answer completes and its physical playback queue drains.
@MainActor public final class MainFeatureTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    private let canOpen: @MainActor () -> Bool
    private let open: @MainActor (AppFeature) -> Void
    private struct Pending { let feature: AppFeature; let input: OmniToolInput; var window = ConversationHandoffWindow(); var language: PartnerLanguage? = nil }
    /// #377: opens the screen with the requested interpretation language ("일본어 통역 시작") and starts it.
    public var openLanguage: (@MainActor (AppFeature, PartnerLanguage?) -> Void)?
    /// #377: true while TANOCI is in the background: the screen cannot open, so a notification is sent at once
    /// (tapping it opens the screen) and the conversation says so and goes on.
    public var notifyInstead: (@MainActor () -> Bool)?
    /// Whether the last request went out as a notification.
    public private(set) var notifiedLast = false
    private func deliver(_ feature: AppFeature, _ language: PartnerLanguage?) {
        if let openLanguage { openLanguage(feature, language) } else { open(feature) }
    }
    private var preparedLanguage: PartnerLanguage?
    private var pending: Pending?
    private var requestedInputs = Set<String>()
    public var hasPending: Bool { pending != nil }
    public init(canOpen: @escaping @MainActor () -> Bool, open: @escaping @MainActor (AppFeature) -> Void) throws {
        self.canOpen = canOpen; self.open = open
        let declaration: [String: Any] = ["type": "function", "function": ["name": "open_feature",
            "description": "명시적으로 요청한 translation·camera·navigation 준비 화면만 열기. navigation은 경로·외부지도를 시작하지 않으며 실패 뒤 자동 호출 금지. 촬영·녹화·알람·타이머 실행 대체 금지.",
            "parameters": ["type": "object", "properties": ["feature": ["type": "string", "enum": ["translation", "camera", "navigation"]],
                "language": ["type": "string", "enum": PartnerLanguage.allCases.map(\.rawValue), "description": "통역 상대 언어(예: 일본어 → japanese). 말한 경우에만 넣으면 그 언어로 통역을 바로 시작합니다."]],
                "additionalProperties": false, "required": ["feature"]]]]
        configuration = try .init(declarations: JSONSerialization.data(withJSONObject: [declaration]),
            instructions: "open_feature는 준비 화면 이동 요청입니다. 답변 종료 후 화면을 열며 촬영·통역·길 안내를 시작하지 않습니다.")
    }
    public func reset() { pending = nil; requestedInputs = [] }
    public func cancelPending() { pending = nil }
    public func requestScreen(_ feature: AppFeature, input: OmniToolInput) -> Bool {
        guard [.translation, .camera, .navigation, .gallery, .records, .settings, .live].contains(feature),
              pending == nil, !requestedInputs.contains(input.itemID), requestedInputs.count < 256, canOpen() else { return false }
        notifiedLast = notifyInstead?() == true
        if notifiedLast { requestedInputs.insert(input.itemID); deliver(feature, nil); return true }
        requestedInputs.insert(input.itemID); pending = .init(feature:feature,input:input); return true
    }
    public func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard !calls.isEmpty, calls.count <= 16, !input.itemID.isEmpty,
              !input.transcript.isEmpty, input.transcript.utf16.count <= 4_000 else { throw VoiceFailure.invalidProtocol }
        return try calls.map { call in
            var body: [String: Any]
            if call.name != "open_feature" { body = ["ok": false, "error": "unsupported_tool"] }
            else if !ClaudeBrainMode.active, MainDeviceIntentPolicy.resolve(input.transcript) != nil { body = ["ok": false, "error": "device_action_required"] }
            else if let values = StrictToolStringObject.parse(call.arguments, maximumUTF16: 2_000), values.keys.contains("feature"), Set(values.keys).isSubset(of: ["feature", "language"]),
                    let value = values["feature"], let feature = ClaudeBrainMode.active ? Self.feature(value) : Self.allowedFeature(value, spoken: input.transcript) {
                if requestedInputs.contains(input.itemID) { body = ["ok": false, "error": "duplicate"] }
                else if requestedInputs.count >= 256 { body = ["ok": false, "error": "session_limit"] }
                else if pending != nil || !canOpen() { body = ["ok": false, "error": "screen_unavailable"] }
                else {
                    let language = feature == .translation ? values["language"].flatMap(PartnerLanguage.init(rawValue:)) : nil
                    notifiedLast = notifyInstead?() == true
                    if notifiedLast {
                        requestedInputs.insert(input.itemID); deliver(feature, language)
                        let what = language.map { "\($0.label) 통역" } ?? (feature == .translation ? "통역" : "\(feature.title) 화면")
                        body = ["ok": true, "status": "notified",
                                "message": "앱이 백그라운드라 휴대폰에 알림을 보냈어요. \(what)을 쓰려면 알림을 눌러 주세요."]
                    } else {
                        requestedInputs.insert(input.itemID); pending = .init(feature: feature, input: input, language: language)
                        body = ["ok": true, "status": "requested", "note": language.map { "답변이 끝나면 대화를 마치고 \($0.label) 통역을 바로 시작합니다." }
                            ?? "준비 화면 열기 요청이며 답변 종료 후 이동합니다. 촬영·통역·길 안내 시작 완료가 아닙니다."]
                    }
                }
            } else { body = ["ok": false, "error": "explicit_action_required"] }
            return .init(callID: call.callID, json: try OmniProtocol.json(body))
        }
    }
    public func answerEnded(input: OmniToolInput?, now: Double) {
        guard var value = pending else { return }
        pending = value.window.answerEnded(sameInput: input == value.input, claude: ClaudeBrainMode.active, now: now) ? value : nil
    }
    public func takeReady(input: OmniToolInput?, now: Double, playing: Bool, turnBusy: Bool) -> AppFeature? {
        guard var value = pending else { return nil }
        switch value.window.decide(sameInput: input == value.input, claude: ClaudeBrainMode.active, now: now,
                                   playing: playing, turnBusy: turnBusy, available: canOpen()) {
        case .wait: pending = value; return nil
        case .drop: pending = nil; return nil
        case .take: pending = nil; preparedLanguage = value.language; return value.feature
        }
    }
    /// Called by the app only after the conversation's audio owner retires.
    @discardableResult public func openPrepared(_ feature: AppFeature) -> Bool {
        guard [.translation, .camera, .navigation, .gallery, .records, .settings, .live].contains(feature), canOpen() else { return false }
        if let openLanguage { openLanguage(feature, feature == .translation ? preparedLanguage : nil) } else { open(feature) }
        preparedLanguage = nil; return true
    }
    private static func feature(_ raw: String) -> AppFeature? {
        switch raw { case "translation": return .translation; case "camera": return .camera; case "navigation": return .navigation; default: return nil }
    }
    private static func allowedFeature(_ raw: String, spoken: String) -> AppFeature? {
        let target: String
        let feature: AppFeature
        switch raw {
        case "translation": target = "통역|번역"; feature = .translation
        case "camera": target = "사진|카메라"; feature = .camera
        case "navigation": target = #"길\s*안내|네비|내비|뚜벅이|보행"#; feature = .navigation
        default: return nil
        }
        func has(_ pattern: String) -> Bool { spoken.range(of: pattern, options: .regularExpression) != nil }
        guard has(target), !has(#"하지\s*마|말고|취소|아니|않|필요\s*없"#),
              has(#"해\s*(?:줘|주세요)|찾아\s*(?:줘|주세요)|가\s*(?:줘|주세요)|열어|켜\s*줘|시작|안내|데려다|가자"#),
              feature != .navigation || has("열어|화면|메뉴|보여") else { return nil }
        return feature
    }
}

/// #377: when a screen or song the conversation asked for may take over. One rule for `MainFeatureTools`
/// and `MainMusicTools` (it used to be written out twice).
/// - Qwen: within 10 s after the answer ended, waiting while it is still spoken (at most a minute).
/// - Claude: from the request, up to 5 s for the answer to be written and while it is spoken (at most a minute);
///   more speech meanwhile does not cancel it.
public struct ConversationHandoffWindow: Equatable, Sendable {
    public enum Decision: Equatable, Sendable { case wait, take, drop }
    public private(set) var answeredAt: Double?
    public private(set) var firstAnsweredAt: Double?
    public init() {}
    /// false: the request does not belong to this answer and is dropped.
    public mutating func answerEnded(sameInput: Bool, claude: Bool, now: Double) -> Bool {
        guard sameInput || claude, now.isFinite else { return false }
        if answeredAt == nil { answeredAt = now; firstAnsweredAt = now }
        return true
    }
    /// `available`: the destination can open now (checked by the Qwen rule only, as before).
    public mutating func decide(sameInput: Bool, claude: Bool, now: Double, playing: Bool, turnBusy: Bool, available: Bool = true) -> Decision {
        if claude {
            guard now.isFinite else { return .wait }
            guard let first = firstAnsweredAt ?? answeredAt else { answeredAt = now; firstAnsweredAt = now; return .wait }
            if now - first < 60, playing || (turnBusy && now - first < 5) { return .wait }
            return .take
        }
        guard let ended = answeredAt else { return .wait }
        if playing || turnBusy, sameInput, now.isFinite, now - (firstAnsweredAt ?? ended) < 60 { answeredAt = now; return .wait }
        guard sameInput, now.isFinite, now >= ended, now - ended < 10, available else { return .drop }
        guard !playing, !turnBusy else { return .wait }
        return .take
    }
}
