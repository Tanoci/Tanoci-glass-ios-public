import Foundation

/// Validated declaration bytes, not a permission or execution grant. The app
/// must supply only tools whose execution and consent adapters are connected.
public struct OmniToolConfiguration: Sendable {
    let declarations: Data
    let names: Set<String>
    let instructions: String
    let receiptToolNames: Set<String>
    let verifyFailedReceipts: Bool
    /// #377 Claude: a failed result goes back to the model (it can search again, ask, or explain) instead of
    /// being read out word for word. Successful device results are still read exactly as verified.
    private(set) var failuresGoToModel = false
    public init(declarations: Data, instructions: String, receiptToolNames: Set<String> = [], verifyFailedReceipts: Bool = false) throws {
        guard declarations.count <= 128_000, let declarationText = String(data: declarations, encoding: .utf8),
              declarationText.utf16.count <= 32_000, instructions.utf16.count <= 16_000,
              !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let values = try JSONSerialization.jsonObject(with: declarations) as? [[String: Any]],
              // #377: 24 tools were in use; the AI conversation's music tool makes 25.
              !values.isEmpty, values.count <= 32 else { throw VoiceFailure.invalidProtocol }
        var names = Set<String>()
        for value in values {
            guard value["type"] as? String == "function", let function = value["function"] as? [String: Any],
                  value["name"] == nil, value["parameters"] == nil, let name = function["name"] as? String,
                  Self.validName(name), names.insert(name).inserted,
                  let parameters = function["parameters"] as? [String: Any],
                  parameters["type"] as? String == "object" else { throw VoiceFailure.invalidProtocol }
        }
        self.declarations = declarations; self.names = names; self.instructions = instructions
        guard receiptToolNames.isSubset(of:names) else { throw VoiceFailure.invalidProtocol }
        self.receiptToolNames=receiptToolNames;self.verifyFailedReceipts=verifyFailedReceipts
    }
    /// The same tools for the Claude brain (#377): only successful protected results are read verbatim.
    public func forClaudeBrain() -> OmniToolConfiguration {
        var copy = self; copy.failuresGoToModel = true; return copy
    }
    /// Tool names and JSON schemas, so the same tools can also be offered to Claude through MCP.
    public var functionDeclarations: [(name: String, description: String, parameters: [String: Any])] {
        guard let values = try? JSONSerialization.jsonObject(with: declarations) as? [[String: Any]] else { return [] }
        return values.compactMap { value in
            guard let function = value["function"] as? [String: Any], let name = function["name"] as? String,
                  let parameters = function["parameters"] as? [String: Any] else { return nil }
            return (name, function["description"] as? String ?? "", parameters)
        }
    }
    private static func validName(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45
        }
    }
}

public struct OmniToolCall: Equatable, Sendable {
    public let responseID: String
    public let callID: String
    public let name: String
    public let arguments: String
    public init(responseID: String, callID: String, name: String, arguments: String) {
        self.responseID = responseID; self.callID = callID; self.name = name; self.arguments = arguments
    }
}

public struct OmniToolOutput: Equatable, Sendable {
    public let callID: String
    public let json: String
    public init(callID: String, json: String) { self.callID = callID; self.json = json }
}

/// One response owns one bounded batch. Arguments are held until completed;
/// deltas never execute. All result items precede exactly one continuation.
struct OmniToolExchange: Sendable {
    private let names: Set<String>
    private var responseID: String?
    private var calls: [OmniToolCall] = []
    private var usedCalls = Set<String>()
    private var completed = false
    private(set) var continuationPending = false
    var waitingForOutputs: Bool { completed && !calls.isEmpty }
    var hasCalls: Bool { !calls.isEmpty }
    var busy: Bool { waitingForOutputs || continuationPending }
    init(names: Set<String> = []) { self.names = names }

    mutating func begin(_ id: String) throws {
        guard !waitingForOutputs else { throw VoiceFailure.invalidProtocol }
        responseID = id; calls = []; completed = false; continuationPending = false
    }
    mutating func append(response id: String, item: [String: Any]) throws {
        guard id == responseID, !completed else { return }
        guard let callID = item["call_id"] as? String, !callID.isEmpty, callID.utf8.count <= 256,
              let name = item["name"] as? String, names.contains(name),
              let arguments = item["arguments"] as? String, arguments.utf16.count <= 16_000,
              let bytes = arguments.data(using: .utf8),
              (try JSONSerialization.jsonObject(with: bytes)) is [String: Any] else { throw VoiceFailure.invalidProtocol }
        let call = OmniToolCall(responseID: id, callID: callID, name: name, arguments: arguments)
        if let old = calls.first(where: { $0.callID == callID }) {
            guard old == call else { throw VoiceFailure.invalidProtocol }
            return
        }
        // Keep session-wide IDs, including interrupted calls, to prevent replay.
        guard !usedCalls.contains(callID), usedCalls.count < 1_024, calls.count < 16 else { throw VoiceFailure.invalidProtocol }
        usedCalls.insert(callID); calls.append(call)
    }
    mutating func finish(response id: String, status: String, output: Any?) throws -> [OmniToolCall] {
        guard id == responseID, !completed else { return [] }
        guard status == "completed" else { cancel(); return [] }
        if let output {
            guard let values = output as? [[String: Any]], values.count <= 128 else { throw VoiceFailure.invalidProtocol }
            for item in values where item["type"] as? String == "function_call" { try append(response: id, item: item) }
        }
        completed = true
        return calls
    }
    mutating func submit(response id: String, outputs: [OmniToolOutput]) throws -> [String] {
        guard id == responseID, waitingForOutputs, outputs.count == calls.count,
              Set(outputs.map(\.callID)).count == outputs.count,
              Set(outputs.map(\.callID)) == Set(calls.map(\.callID)) else { throw VoiceFailure.invalidProtocol }
        // Validate and serialize the complete batch before consuming it. A
        // transport failure after admission is terminal, never an execution retry.
        var messages: [String] = []
        for call in calls {
            guard let output = outputs.first(where: { $0.callID == call.callID }),
                  output.json.utf16.count <= 16_000,
                  let bytes = output.json.data(using: .utf8),
                  (try JSONSerialization.jsonObject(with: bytes)) is [String: Any] else { throw VoiceFailure.invalidProtocol }
            messages.append(try OmniProtocol.json(["type": "conversation.item.create", "item": [
                "type": "function_call_output", "call_id": call.callID, "output": output.json]]))
        }
        messages.append(try OmniProtocol.json(["type": "response.create"]))
        calls = []; completed = false; continuationPending = true
        return messages
    }
    mutating func cancel() { responseID = nil; calls = []; completed = false; continuationPending = false }
}
