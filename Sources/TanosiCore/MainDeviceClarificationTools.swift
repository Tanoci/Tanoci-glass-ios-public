import Foundation

@MainActor public final class MainDeviceClarificationTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    public init() throws {
        let declaration: [String: Any] = ["type": "function", "function": ["name": MainDeviceIntentPolicy.clarificationTool,
            "description": "촬영·녹화가 복합/모호하거나 알람·타이머의 시각/기간이 없거나 오전·오후가 모호하거나 날짜·요일·반복/추가 조건이 지원되지 않으면 호출. 앱 작성 되묻기만 반환하며 기기 동작은 실행하지 않음.",
            "parameters": ["type": "object", "properties": [:], "additionalProperties": false, "required": []]]]
        configuration = try .init(declarations: JSONSerialization.data(withJSONObject: [declaration]),
            instructions: "clarification_required의 message를 그대로 되물으세요. 모호한 기기 요청의 시간이나 조건을 추측하지 마세요.")
    }
    public func reset() { }
    public func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard !calls.isEmpty, calls.count <= 16 else { throw VoiceFailure.invalidProtocol }
        return try calls.map { call in
            let body: [String: Any]
            if call.name != MainDeviceIntentPolicy.clarificationTool { body = ["ok": false, "error": "unsupported_tool"] }
            else if let intent = MainDeviceIntentPolicy.resolve(input.transcript), let message = intent.clarification,
                MainDeviceIntentPolicy.matches(input.transcript, tool: call.name, arguments: call.arguments) {
                body = ["ok": false, "status": "clarification_required", "error": "device_details_required", "message": message]
            } else { body = ["ok": false, "error": "explicit_device_clarification_required",
                             "message": "무엇을 몇 시·몇 분으로 맞출지, 어떤 기능을 실행할지 한 문장으로 다시 말씀해 주세요."] }
            return .init(callID: call.callID, json: try OmniProtocol.json(body))
        }
    }
}
