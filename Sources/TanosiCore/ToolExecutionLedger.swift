import Foundation

public enum ToolReceipt: Equatable {
    case requested, systemHandoff, completed, cancelled, unsupported, failed
}

public struct ToolCallKey: Hashable {
    public let generation: UUID
    public let responseID: String
    public let callID: String
    public init(generation: UUID, responseID: String, callID: String) {
        self.generation = generation; self.responseID = responseID; self.callID = callID
    }
}

/// Reserves before awaiting execution. Never retries an uncertain side effect.
/// This is a receipt/dedup primitive, not a complete intent or permission policy.
@MainActor public final class ToolExecutionLedger {
    public private(set) var generation = UUID()
    private var reserved = Set<ToolCallKey>()
    private var receipts: [ToolCallKey: ToolReceipt] = [:]
    private var closedResponses = Set<String>()
    private var followedResponses = Set<String>()
    public init() {}
    public func reset() {
        generation = UUID(); reserved.removeAll(); receipts.removeAll()
        closedResponses.removeAll(); followedResponses.removeAll()
    }
    public func reserve(_ key: ToolCallKey, explicitRequest: Bool, authorized: Bool) -> Bool {
        guard key.generation == generation, explicitRequest, authorized,
              !key.callID.isEmpty, !key.responseID.isEmpty, reserved.count < 1_024,
              !closedResponses.contains(key.responseID), !reserved.contains(key),
              !reserved.contains(where: { $0.callID == key.callID }) else { return false }
        reserved.insert(key); return true
    }
    public func settle(_ key: ToolCallKey, receipt: ToolReceipt) {
        guard key.generation == generation, reserved.contains(key), receipts[key] == nil else { return }
        receipts[key] = receipt
    }
    public func receipt(for key: ToolCallKey) -> ToolReceipt? { receipts[key] }
    public func closeResponse(_ responseID: String, generation ticket: UUID) {
        guard ticket == generation, reserved.contains(where: { $0.responseID == responseID }) else { return }
        closedResponses.insert(responseID)
    }
    public func takeFollowup(responseID: String, generation ticket: UUID) -> Bool {
        guard ticket == generation, closedResponses.contains(responseID),
              !followedResponses.contains(responseID) else { return false }
        let calls = reserved.filter { $0.responseID == responseID }
        guard !calls.isEmpty, calls.allSatisfy({ receipts[$0] != nil }) else { return false }
        followedResponses.insert(responseID); return true
    }
}
