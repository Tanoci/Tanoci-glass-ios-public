import Foundation

/// The socket reader remains free to receive a late final reference transcript.
/// A transcript from another utterance never grants authority to this batch.
public enum OmniToolBatchRunner {
    @MainActor public static func run(calls: [OmniToolCall], executor: any ConversationToolExecuting,
                                     current: @escaping @MainActor () -> Bool,
                                     input: @escaping @MainActor () -> OmniToolInput?,
                                     referenceWaitSeconds: Double = 2) async throws -> [OmniToolOutput] {
        guard !calls.isEmpty, calls.count <= 16, referenceWaitSeconds.isFinite,
              (0...2).contains(referenceWaitSeconds) else { throw VoiceFailure.invalidProtocol }
        let deadline = ProcessInfo.processInfo.systemUptime + referenceWaitSeconds
        var confirmed = input()
        while confirmed == nil && current() && ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 20_000_000)
            confirmed = input()
        }
        try Task.checkCancellation()
        guard current() else { throw CancellationError() }
        guard let confirmed else {
            let body = try OmniProtocol.json(["ok": false, "error": "unconfirmed_input",
                "message": "요청한 말씀을 확인하지 못해 실행하지 않았습니다. 다시 말씀해 주세요."])
            return calls.map { .init(callID: $0.callID, json: body) }
        }
        let outputs = try await executor.execute(calls: calls, input: confirmed)
        try Task.checkCancellation()
        guard current(), input() == confirmed else { throw CancellationError() }
        return outputs
    }
}
