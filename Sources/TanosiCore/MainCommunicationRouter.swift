import Foundation

/// A pending SMS body or contact choice belongs to the phone flow, even when it
/// mentions search, translation or another device action. Never execute another
/// tool as a substitute for that flow.
@MainActor public final class MainCommunicationRouter: ConversationToolExecuting {
    public var configuration: OmniToolConfiguration { base.configuration }
    private let base: any ConversationToolExecuting
    private let communication: MainCommunicationTools
    public init(base: any ConversationToolExecuting, communication: MainCommunicationTools) {
        self.base = base; self.communication = communication
    }
    public func reset() { base.reset() }
    public func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard !calls.isEmpty, calls.count <= 16 else { throw VoiceFailure.invalidProtocol }
        if communication.requiredTool(for: input.transcript) != nil,
           calls.count != 1 || calls.first?.name != "phone_action" {
            let result = try OmniProtocol.json(["ok": false, "status": "invalid_request", "error": "communication_requires_phone_action",
                "message": "전화·문자 요청이나 그 후속 답변으로 확인했어요. 다른 기능은 실행하지 않았어요. 전화·문자 요청으로 다시 처리해 주세요."])
            return calls.map { .init(callID: $0.callID, json: result) }
        }
        return try await base.execute(calls: calls, input: input)
    }
}
