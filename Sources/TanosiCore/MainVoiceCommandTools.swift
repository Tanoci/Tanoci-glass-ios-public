import Foundation

/// TANOCI AI's tool for the glasses manual's voice commands (#337) said in other words ("타임머신 좀 켜 볼래?").
/// The exact manual phrases never reach the model: `ConversationVoiceCommand` runs them first.
@MainActor public final class MainVoiceCommandTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    /// Runs the command and returns (done, what to tell the user).
    private let run: @MainActor (ConversationVoiceCommand) async -> (ok: Bool, message: String)
    private var handledInputs = Set<String>()

    static let actions: [String: ConversationVoiceCommand] = [
        "follow_up_on": .followUpOn, "follow_up_off": .followUpOff,
        "time_machine_on": .timeMachineOn, "time_machine_off": .timeMachineOff, "time_machine_save": .timeMachineSave,
    ]

    public init(run: @escaping @MainActor (ConversationVoiceCommand) async -> (ok: Bool, message: String)) throws {
        self.run = run
        let phrases = ConversationVoiceCommand.allCases.map { "\(Self.name($0)): \($0.phraseList)" }.joined(separator: "; ")
        let declaration: [String: Any] = ["type": "function", "function": ["name": "voice_command",
            "description": "안경 설명서의 음성 명령 실행. 사용자가 명시적으로 요청할 때만. follow_up_on=계속 이어서 대화, follow_up_off=한 번씩만 대답하고 호출어 대기, time_machine_on=타임머신 컷 켜기, time_machine_off=타임머신 끄기, time_machine_save=지나간(지난 약 30초) 영상 저장. 설명서 명령어: " + phrases,
            "parameters": ["type": "object", "properties": ["action": ["type": "string", "enum": Array(Self.actions.keys).sorted()]],
                           "additionalProperties": false, "required": ["action"]]]]
        configuration = try .init(declarations: JSONSerialization.data(withJSONObject: [declaration]),
            instructions: "연속 대화·한 번씩만 대화·타임머신 켜기/끄기/지난 영상 저장 요청은 voice_command로 실행합니다. 결과의 message를 그대로 짧게 전하세요.")
    }

    static func name(_ command: ConversationVoiceCommand) -> String {
        actions.first { $0.value == command }?.key ?? command.rawValue
    }

    public func reset() { handledInputs = [] }

    public func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard !calls.isEmpty, calls.count <= 4, !input.itemID.isEmpty else { throw VoiceFailure.invalidProtocol }
        var outputs: [OmniToolOutput] = []
        for call in calls {
            var body: [String: Any]
            if call.name != "voice_command" { body = ["ok": false, "error": "unsupported_tool"] }
            else if let values = StrictToolStringObject.parse(call.arguments, maximumUTF16: 200), Set(values.keys) == ["action"],
                    let command = values["action"].flatMap({ Self.actions[$0] }) {
                // One command per user turn: a repeated call in the same turn does nothing.
                if !handledInputs.insert(input.itemID + call.name).inserted { body = ["ok": false, "error": "duplicate"] }
                else if ConversationVoiceCommand.ranRecently(command, itemID: input.itemID) {
                    // The app already ran this very request when it heard the manual's words.
                    body = ["ok": true, "message": command.reply, "note": "already_done"]
                } else {
                    if handledInputs.count > 256 { handledInputs.removeAll() }
                    let result = await run(command)
                    if result.ok { ConversationVoiceCommand.noteRun(command, itemID: input.itemID) }
                    body = ["ok": result.ok, "message": result.message]
                }
            } else { body = ["ok": false, "error": "invalid_arguments"] }
            outputs.append(.init(callID: call.callID, json: try OmniProtocol.json(body)))
        }
        return outputs
    }
}
