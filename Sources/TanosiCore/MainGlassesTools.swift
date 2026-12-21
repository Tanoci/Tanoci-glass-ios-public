import Foundation

/// Both identifiers must still match immediately before the SDK command. A
/// reconnect to the same peripheral does not preserve an old confirmation.
public struct GlassesControlTarget: Equatable, Sendable {
    public let device: UUID, connection: UUID
    public init(device: UUID, connection: UUID) { self.device = device; self.connection = connection }
}
public struct GlassesControlSnapshot: Equatable, Sendable {
    public let target: GlassesControlTarget?
    public let recording: Bool?
    public let batteryPercent: Int?
    public init(target: GlassesControlTarget?, recording: Bool? = nil, batteryPercent: Int? = nil) {
        self.target = target
        // Disconnected/unknown data must never become an apparent idle receipt.
        self.recording = target == nil ? nil : recording
        self.batteryPercent = target == nil ? nil : batteryPercent.flatMap { (0...100).contains($0) ? $0 : nil }
    }
}
public enum GlassesControlAction: String, CaseIterable, Sendable {
    case photo, startRecording = "start_recording", stopRecording = "stop_recording"
    public var label: String {
        switch self {
        case .photo: return "사진 촬영"
        case .startRecording: return "저장된 설정으로 녹화 시작"
        case .stopRecording: return "녹화 정지"
        }
    }
    public var requestedMessage: String {
        switch self {
        case .photo: return "안경에 일반 사진 촬영·저장을 요청했어요. 실제 저장 완료는 아직 확인하지 않았고 휴대폰으로 자동 가져오지는 않아요."
        case .startRecording: return "저장된 촬영 설정으로 안경에 녹화를 요청했어요. 실제 녹화 시작은 아직 확인하지 않았어요."
        case .stopRecording: return "안경에 녹화 정지를 요청했어요. 실제 정지 상태는 아직 확인하지 않았어요."
        }
    }
}
/// A typed dispatch result deliberately has no `completed` case: a void SDK
/// write or uncorrelated ACK cannot establish a saved file or recording state.
public enum GlassesControlDispatch: Equatable, Sendable {
    case requested, disconnected, busy, privacyLocked, settingsUnavailable, outcomeUnknown, unavailable
    public func result(for action: GlassesControlAction) -> DeviceActionResult {
        switch self {
        case .requested: return .init("requested", action.requestedMessage)
        case .disconnected: return .init("failed", "안경 연결이 바뀌어 요청하지 않았어요. 연결 상태를 확인한 뒤 다시 말씀해 주세요.")
        case .busy: return .init("busy", "안경이 다른 촬영·녹음·전송을 처리하고 있어 요청하지 않았어요.")
        case .privacyLocked: return .init("privacy_locked", "카메라 잠금이 켜져 있어 촬영·녹화를 시작하지 않았어요.")
        case .settingsUnavailable: return .init("failed", "저장한 촬영 설정을 확인하지 못해 녹화를 시작하지 않았어요. 설정 → 영상 설정을 확인해 주세요.")
        case .outcomeUnknown: return .init("outcome_unknown", "안경 명령의 전달 결과를 확인하지 못했어요. 자동으로 다시 실행하지 않으며 안경에서 상태를 확인해 주세요.")
        case .unavailable: return .init("unavailable", "이 환경에서는 실제 안경 명령을 사용할 수 없어요.")
        }
    }
}

/// Android control_glasses grammar and confirmation boundary. Injected hardware
/// adapter must recheck link identity, privacy and media ownership at dispatch.
@MainActor public final class MainGlassesTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    /// #377: called for a photo request; true when the app takes the photo itself after the conversation.
    public var photoAfterAnswer: (@MainActor (GlassesControlTarget) -> Bool)?
    private let confirmation: DeviceActionConfirmation
    private let available: @MainActor () -> Bool
    private let snapshot: @MainActor () -> GlassesControlSnapshot
    private let dispatch: @MainActor (GlassesControlTarget, GlassesControlAction) async throws -> GlassesControlDispatch
    private var calls = Set<String>(), utterances = Set<String>()
    private var epoch = UUID(), owner: UUID?
    /// 앱 설정 (#365): 대화 맥락상 사진 촬영 요청이면(백그라운드 포함) 휴대폰 확인 없이 바로 촬영한다.
    /// 녹화 시작·정지는 기존처럼 명시적 요청과 확인을 유지한다.
    private let contextualPhoto: Bool
    public init(confirmation: DeviceActionConfirmation,
                available: @escaping @MainActor () -> Bool,
                snapshot: @escaping @MainActor () -> GlassesControlSnapshot,
                contextualPhoto: Bool = false,
                dispatch: @escaping @MainActor (GlassesControlTarget, GlassesControlAction) async throws -> GlassesControlDispatch) throws {
        self.confirmation = confirmation; self.available = available; self.snapshot = snapshot; self.dispatch = dispatch
        self.contextualPhoto = contextualPhoto
        let declaration: [String: Any] = ["type": "function", "function": ["name": "control_glasses",
            "description": "안경 상태 조회 또는 일반 사진 저장·저장된 촬영 설정으로 녹화 시작·녹화 정지 요청. AI 사진 분석과 다릅니다. requested는 완료가 아닙니다.",
            "parameters": ["type": "object", "properties": ["action": ["type": "string", "enum": ["status", "photo", "start_recording", "stop_recording"]]],
                "additionalProperties": false, "required": ["action"]]]]
        configuration = try .init(declarations: JSONSerialization.data(withJSONObject: [declaration]),
            instructions: (contextualPhoto ? "사진은 대화 맥락상 지금 보이는 장면을 남기려는 요청이면 명시적으로 찍어 달라고 하지 않아도 바로 action=photo로 호출하세요(휴대폰 확인 없음). 녹화 실행에는 사용자의 명시적 요청과 휴대폰 확인이 필요합니다. " : "사진·녹화 실행에는 사용자의 명시적 요청과 휴대폰 확인이 필요합니다. ") + "반환한 message를 그대로 읽으세요. requested는 명령 요청이며 촬영·저장·녹화 완료가 아닙니다. 사진을 자동 가져오거나 AI에 보내지 않습니다. 실패·취소·전달 불명 후 자동 재시도하지 마세요.",
            receiptToolNames: ["control_glasses"])
    }
    /// 부정·취소·인용·가정·녹화 요청이 아니고, 다른 기기 동작으로 해석되지 않으면 모델의 맥락 판단을 따른다.
    static func contextualPhotoAllowed(_ transcript: String) -> Bool {
        let q = transcript.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        guard !q.isEmpty,
              q.range(of: #"["'“”‘’`]|하지마|지마|말고|취소|찍지|촬영하지|필요없|안찍|라고|라는|만약|라면|영상|동영상|녹화|수있|수없|가능|되나|되니|할줄|있나|있니|냐\??$"#, options: .regularExpression) == nil
        else { return false }
        if let resolved = MainDeviceIntentPolicy.resolve(transcript) {
            return resolved.tool == "control_glasses" && resolved.clarification == nil
        }
        return true
    }
    public func reset() { epoch = UUID(); calls = []; utterances = []; confirmation.cancelSession() }

    public func execute(calls batch: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard batch.count == 1, let call = batch.first,
              call.callID.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil,
              !input.itemID.isEmpty, input.itemID.utf16.count <= 256 else { throw VoiceFailure.invalidProtocol }
        func output(_ result: DeviceActionResult, data: [String: Any]? = nil) throws -> [OmniToolOutput] {
            var body: [String: Any] = ["ok": result.ok, "status": result.status, "message": result.message]
            if let data { body["result"] = data }
            return [.init(callID: call.callID, json: try OmniProtocol.json(body))]
        }
        guard call.name == "control_glasses" else { return try output(.init("invalid_request", "지원하지 않는 안경 요청이에요.")) }
        guard !input.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              input.transcript.utf16.count <= 4_000, !input.transcript.contains("\0") else {
            return try output(.init("unconfirmed_input", "사용자의 요청을 확인하지 못해 실행하지 않았어요."))
        }
        guard let args = StrictToolStringObject.parse(call.arguments, maximumUTF16: 2_000), Set(args.keys) == ["action"],
              let value = args["action"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              value == "status" || GlassesControlAction(rawValue: value) != nil else {
            return try output(.init("invalid_request", "안경 동작 하나만 명확하게 요청해 주세요."))
        }
        let action = GlassesControlAction(rawValue: value)
        let contextual = contextualPhoto && action == .photo && Self.contextualPhotoAllowed(input.transcript)
        guard ClaudeBrainMode.active || contextual || (action == nil ? MainDeviceIntentPolicy.resolve(input.transcript) == nil :
                MainDeviceIntentPolicy.matches(input.transcript, tool: call.name, arguments: call.arguments)) else {
            return try output(.init("explicit_action_required", "사용자가 요청한 촬영·녹화 동작과 일치하지 않아 실행하지 않았어요."))
        }
        guard owner == nil else { return try output(.init("busy", "다른 안경 요청을 처리하고 있어요.")) }
        guard available() else { return try output(.init("foreground_required", "앱의 AI 대화 화면을 열고 다시 요청해 주세요.")) }
        guard !calls.contains(call.callID), !utterances.contains(input.itemID) else {
            return try output(.init("duplicate", "같은 발화의 안경 요청은 한 번만 처리해요."))
        }
        guard calls.count < 256 else { return try output(.init("session_limit", "안경 요청 한도에 도달했어요. 대화를 다시 시작해 주세요.")) }
        calls.insert(call.callID); utterances.insert(input.itemID)
        let state = snapshot()
        guard let action else {
            let connected = state.target != nil
            let recording = state.recording.map { $0 ? "녹화 중" : "녹화 중 아님" } ?? "확인되지 않음"
            let battery = state.batteryPercent.map { " 배터리는 \($0) 퍼센트예요." } ?? " 배터리 잔량은 확인되지 않았어요."
            return try output(.init("completed", "안경은 \(connected ? "연결되어 있어요" : "연결되어 있지 않아요"). 앱에 표시된 녹화 상태는 \(recording)이에요." + battery),
                data: ["connected": connected, "recording": state.recording as Any? ?? NSNull(), "battery_percent": state.batteryPercent as Any? ?? NSNull()])
        }
        guard let target = state.target else { return try output(.init("failed", "안경이 연결되지 않아 요청하지 않았어요.")) }
        // #377: the app may end the conversation after this answer (back to standby); true means it also takes
        // the photo itself then.
        if action == .photo, photoAfterAnswer?(target) == true {
            return try output(.init("requested", "답변이 끝나면 대화를 마치고 안경으로 사진을 찍어요. 찍은 뒤에는 호출어 대기로 돌아가요."))
        }
        let ticket = epoch, id = UUID(); owner = id
        defer { if owner == id { owner = nil } }
        if contextualPhoto && action == .photo {
            let outcome: GlassesControlDispatch
            do { outcome = try await dispatch(target, action) }
            catch is CancellationError { throw CancellationError() }
            catch { outcome = .outcomeUnknown }
            try Task.checkCancellation(); guard epoch == ticket else { throw CancellationError() }
            // #377: with Claude the long receipt ("실제 저장 완료는 아직 확인하지 않았고…") is too much to hear:
            // a short line, then "대기모드로 전환합니다" follows when the answer ends.
            let result = ClaudeBrainMode.active && photoAfterAnswer != nil && outcome == .requested
                ? DeviceActionResult("requested", "사진을 찍었어요.") : outcome.result(for: action)
            return try output(result, data: result.status == "requested" ? ["hardware_completion_verified": false] : nil)
        }
        let result = try await confirmation.run(title: "안경 기능", spoken: input.transcript, sharesPrivateData: false,
            details: [.init("안경 기능", action.label), .init("실행 범위", action == .photo ? "일반 사진을 안경에 저장하도록 요청합니다. 휴대폰으로 가져오거나 AI로 전송하지 않습니다." : "명령 요청이며 실제 녹화 상태는 안경에서 확인해야 합니다.")]) { [weak self] in
            guard let self else { throw CancellationError() }
            try Task.checkCancellation(); guard self.epoch == ticket else { throw CancellationError() }
            guard self.available() else { return .init("foreground_required", "앱의 AI 대화 화면을 열고 다시 요청해 주세요.") }
            guard self.snapshot().target == target else { return GlassesControlDispatch.disconnected.result(for: action) }
            let outcome: GlassesControlDispatch
            do { outcome = try await self.dispatch(target, action) }
            catch is CancellationError { throw CancellationError() }
            catch { outcome = .outcomeUnknown }
            try Task.checkCancellation(); guard self.epoch == ticket else { throw CancellationError() }
            return outcome.result(for: action)
        }
        try Task.checkCancellation(); guard epoch == ticket else { throw CancellationError() }
        // A successful dispatch still does not establish a hardware completion.
        return try output(result, data: result.status == "requested" ? ["hardware_completion_verified": false] : nil)
    }
}
