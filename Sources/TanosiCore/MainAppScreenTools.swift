import Foundation

@MainActor public final class MainAppScreenTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    /// #377: true when the screen request just went out as a notification (TANOCI in the background).
    public var notified: (@MainActor () -> Bool)?
    private let confirmation: DeviceActionConfirmation
    private let stage: @MainActor (AppFeature, OmniToolInput) -> Bool
    private var calls = Set<String>(), utterances = Set<String>()
    public init(confirmation: DeviceActionConfirmation, stage: @escaping @MainActor (AppFeature, OmniToolInput) -> Bool) throws {
        self.confirmation = confirmation; self.stage = stage
        let declaration: [String:Any] = ["type":"function","function":["name":"open_app_screen",
            "description":"답변 종료 후 기존 기능의 준비 화면을 엽니다. 촬영·방송·길 안내를 시작하지 않습니다. navigation은 국내 경로 준비이며 중국 경로를 지원한다고 말하지 마세요.",
            "parameters":["type":"object","properties":["screen":["type":"string","enum":Self.screens.sorted()]],"additionalProperties":false,"required":["screen"]]]]
        configuration = try .init(declarations:JSONSerialization.data(withJSONObject:[declaration]),instructions:"휴대폰 확인 후 결과의 message를 그대로 읽으세요. requested는 화면 이동 접수이며 기능 실행이 아닙니다.",receiptToolNames:["open_app_screen"])
    }
    public func reset() { calls = []; utterances = []; confirmation.cancelSession() }
    private static let screens = Set(["camera","gallery","records","settings","navigation","live_stream","translation"])
    private static let labels = ["camera":"카메라","gallery":"앨범","records":"기록","settings":"설정","navigation":"국내 길 안내","live_stream":"라이브 방송","translation":"통역"]
    public func execute(calls batch: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard batch.count == 1, let call = batch.first else { throw VoiceFailure.invalidProtocol }
        let result: DeviceActionResult
        if call.name != "open_app_screen" { result = .init("invalid_request","지원하지 않는 기기 도구 요청이에요.") }
        else if input.transcript.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || input.transcript.utf16.count > 4_000 { result = .init("unconfirmed_input","사용자의 요청을 확인하지 못해 실행하지 않았어요.") }
        else if !ClaudeBrainMode.active, MainDeviceIntentPolicy.resolve(input.transcript) != nil { result = .init("invalid_request","기기 실행 요청을 화면 열기로 대신하지 않았어요.") }
        else if let args = StrictToolStringObject.parse(call.arguments,maximumUTF16:6_000), Set(args.keys) == ["screen"],
                let screen = args["screen"]?.trimmingCharacters(in:.whitespacesAndNewlines), Self.screens.contains(screen),
                let feature = AppFeature(rawValue:screen == "live_stream" ? "live" : screen) {
            let key = input.itemID + "|" + screen
            if calls.contains(call.callID) || utterances.contains(key) { result = .init("duplicate","같은 발화의 같은 요청은 한 번만 처리해요.") }
            else if calls.count >= 256 { result = .init("session_limit","기기 작업 한도에 도달했어요. 앱을 다시 열어 주세요.") }
            else {
                calls.insert(call.callID); utterances.insert(key)
                let label = Self.labels[screen] ?? screen
                result = try await confirmation.run(title:"앱 화면 열기",spoken:input.transcript,sharesPrivateData:false,
                    details:[.init("화면",label,sensitive:true),.init("실행 범위","답변 후 준비 화면만 엽니다. 기능을 자동 시작하지 않습니다.")]) { [stage, notified] in
                    stage(feature,input) ? (notified?() == true
                        ? .init("requested","앱이 백그라운드라 휴대폰에 알림을 보냈어요. \(label) 화면을 쓰려면 알림을 눌러 주세요.")
                        : .init("requested","답변 후 \(label) 준비 화면을 열도록 요청했어요. 아직 열리지 않았고 기능은 시작하지 않았어요.")) : .init("failed","화면을 여는 요청을 전달하지 못했어요.")
                }
            }
        } else { result = .init("invalid_request","항목이나 값을 확인한 뒤 다시 요청해 주세요.") }
        let json = result.status == "requested" ? try OmniProtocol.json(["ok":true,"status":result.status,"message":result.message,
            "result":["opened_confirmed":false,"feature_started":false]]) : try result.json()
        return [.init(callID:call.callID,json:json)]
    }
}
