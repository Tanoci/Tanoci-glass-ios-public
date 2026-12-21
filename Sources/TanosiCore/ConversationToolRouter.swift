import Foundation

/// Combines connected adapters only. One batch owns execution through actual
/// adapter retirement; reset invalidates receipts but cannot release that owner.
@MainActor public final class ConversationToolRouter: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    private let executors: [any ConversationToolExecuting]
    private var routes: [String: Int] = [:]
    private var generation = UUID()
    private var reserved = Set<String>()
    private var busy = false
    private let singleCallToolNames: Set<String>
    public init(executors: [any ConversationToolExecuting], instructions: String, singleCallToolNames: Set<String> = []) throws {
        self.executors = executors
        self.singleCallToolNames = singleCallToolNames
        var declarations: [[String: Any]] = []
        for (index, executor) in executors.enumerated() {
            for name in executor.configuration.names {
                guard routes[name] == nil else { throw VoiceFailure.invalidProtocol }
                routes[name] = index
            }
            guard let values = try JSONSerialization.jsonObject(with: executor.configuration.declarations) as? [[String: Any]] else { throw VoiceFailure.invalidProtocol }
            declarations.append(contentsOf: values)
        }
        configuration = try OmniToolConfiguration(declarations: JSONSerialization.data(withJSONObject: declarations), instructions: instructions,
            receiptToolNames:Set(executors.flatMap{$0.configuration.receiptToolNames}),verifyFailedReceipts:true)
        guard singleCallToolNames.isSubset(of: configuration.names) else { throw VoiceFailure.invalidProtocol }
    }
    public func reset() { generation = UUID(); reserved = []; executors.forEach { $0.reset() } }
    public func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard !calls.isEmpty, calls.count <= 16 else { throw VoiceFailure.invalidProtocol }
        if calls.count > 1, calls.contains(where: { singleCallToolNames.contains($0.name) }) {
            return try calls.map { .init(callID:$0.callID,json:try OmniProtocol.json(["ok":false,"status":"invalid_request","error":"single_device_call_required","message":"기기 작업은 한 번에 하나씩 요청해 주세요."])) }
        }
        if busy { return try calls.map { .init(callID: $0.callID, json: try OmniProtocol.json(["ok": false, "error": "tool_busy"])) } }
        busy = true; let ticket = generation
        defer { busy = false }
        var outputs: [OmniToolOutput] = []
        for call in calls {
            try Task.checkCancellation()
            guard generation == ticket else { throw CancellationError() }
            let error: String?
            if routes[call.name] == nil { error = "unsupported_tool" }
            else if reserved.contains(call.callID) { error = "duplicate" }
            else if reserved.count >= 1_024 { error = "session_limit" }
            else { error = nil }
            if let error {
                outputs.append(.init(callID: call.callID, json: try OmniProtocol.json(["ok": false, "error": error]))); continue
            }
            reserved.insert(call.callID)
            let result = try await executors[routes[call.name]!].execute(calls: [call], input: input)
            try Task.checkCancellation()
            guard generation == ticket else { throw CancellationError() }
            guard result.count == 1, result[0].callID == call.callID else { throw VoiceFailure.invalidProtocol }
            outputs.append(result[0])
        }
        return outputs
    }
}
