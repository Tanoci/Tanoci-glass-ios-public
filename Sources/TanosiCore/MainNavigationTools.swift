import Foundation

public struct OmniToolInput: Equatable, Sendable {
    public let itemID: String
    public let transcript: String
    public init(itemID: String, transcript: String) { self.itemID = itemID; self.transcript = transcript }
}

@MainActor public protocol ConversationToolExecuting: AnyObject {
    var configuration: OmniToolConfiguration { get }
    func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput]
    func reset()
}

/// Android's route-state tool exports derived guidance, never GPS coordinates,
/// track points or the destination address. Stale positions withhold directions.
public enum NavigationConversationSnapshot {
    @MainActor public static func json(session: WalkingGuidanceSession?, preparing: Bool = false,
                                      message: String? = nil, nowMilliseconds: Int64) throws -> String {
        let active = session?.phase == .running || session?.phase == .arriving
        let fresh = session?.lastFix.map { WalkingFixFreshness.isFresh($0, nowMilliseconds: nowMilliseconds) } ?? false
        let guidance = session?.guidance
        let usable = session?.phase == .running && fresh && guidance?.uncertain == false && guidance?.offRoute == false
        func nullable<T>(_ value: T?) -> Any { value.map { $0 as Any } ?? NSNull() }
        return try OmniProtocol.json([
            "ok": true, "active": active, "service_ready": active,
            "destination": nullable(session?.destination.name), "preparing": preparing,
            "message": nullable(message ?? session?.message), "status": nullable(guidance?.status),
            "location_fresh": fresh, "position_usable": usable, "off_route": nullable(guidance?.offRoute),
            "remaining_meters": nullable(usable ? guidance?.remainingDistanceMeters : nil),
            "next_instruction": nullable(usable ? guidance?.instruction : nil),
            "next_instruction_meters": nullable(usable ? guidance?.nextInstructionDistanceMeters : nil),
            "note": "현재 보행 네비 상태입니다. 위치가 오래됐거나 불확실하면 방향·남은 거리를 단정하지 마세요. GPS는 바라보는 방향이나 횡단보도 신호를 알 수 없습니다. active/service_ready가 false이면 안내 중이라고 말하지 마세요. 인터넷 검색 대신 이 상태로 길 질문에 답하세요."
        ])
    }
}

@MainActor public final class MainNavigationTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    private let state: @MainActor () throws -> String
    private let stop: @MainActor () async -> Bool
    private var generation = UUID()
    private var calls = Set<String>()
    private var stoppedInputs = Set<String>()
    private var busy = false
    public init(state: @escaping @MainActor () throws -> String, stop: @escaping @MainActor () async -> Bool) throws {
        self.state = state; self.stop = stop
        let declarations: [[String: Any]] = [
            ("navigation_state", "실제 보행 안내 상태·다음 안내·남은 거리·위치 신뢰도 조회. 길 상태 질문에는 추측하지 말고 호출."),
            ("stop_navigation", "사용자가 명시적으로 요청할 때만 보행 안내 종료. 대화는 계속 유지.")
        ].map { name, description in ["type": "function", "function": ["name": name, "description": description,
            "parameters": ["type": "object", "properties": [:], "additionalProperties": false, "required": []]]] }
        configuration = try OmniToolConfiguration(declarations: JSONSerialization.data(withJSONObject: declarations), instructions:
            "당신은 타노시입니다. 사용자의 말에 자연스러운 한국어로 간결하게 답하세요. 다른 언어를 명시적으로 요청하면 따르세요. 길 안내 상태 질문에는 navigation_state를 호출하세요. position_usable=false이면 방향·거리를 추측하지 마세요. GPS는 시선·신호·횡단 여부를 알 수 없습니다. 길 안내 종료는 사용자가 명시적으로 요청했을 때만 stop_navigation을 호출하고 실제 결과를 확인하세요. 종료 뒤에도 대화는 계속됩니다. 실시간 검색, 새 길 안내 시작, 위치 검색, 카메라, 일정, 전화 및 다른 외부 작업은 연결되지 않았습니다. 확인하지 않은 최신 정보나 실행하지 않은 작업을 완료했다고 말하지 마세요.")
    }
    public func reset() { generation = UUID(); calls = []; stoppedInputs = [] }
    public func execute(calls batch: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard !batch.isEmpty, batch.count <= 16, !input.itemID.isEmpty,
              !input.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              input.transcript.utf16.count <= 4_000 else { throw VoiceFailure.invalidProtocol }
        if busy { return try batch.map { .init(callID: $0.callID, json: try failure("tool_busy")) } }
        let ticket = generation; busy = true
        defer { busy = false }
        var result: [OmniToolOutput] = []
        for call in batch {
            try Task.checkCancellation()
            guard generation == ticket else { throw CancellationError() }
            let body: String
            if calls.contains(call.callID) { body = try failure("duplicate") }
            else if calls.count >= 256 { body = try failure("session_limit") }
            else {
                calls.insert(call.callID) // Reserve before any suspension/side effect.
                guard let object = try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8)) as? [String: Any], object.isEmpty else {
                    result.append(.init(callID: call.callID, json: try failure("invalid_arguments"))); continue
                }
                switch call.name {
                case "navigation_state": body = try state()
                case "stop_navigation":
                    if !Self.explicitStop(input.transcript) { body = try failure("explicit_stop_required") }
                    else if !stoppedInputs.insert(input.itemID).inserted { body = try failure("duplicate") }
                    else {
                        let stopped = await stop()
                        try Task.checkCancellation()
                        guard generation == ticket else { throw CancellationError() }
                        body = try OmniProtocol.json(["ok": stopped,
                            "note": stopped ? "보행 안내 종료 결과입니다. 대화는 종료하지 않습니다." : "안내 종료를 확인하지 못했습니다. 현재 상태를 확인하세요."])
                    }
                default: body = try failure("unsupported_tool")
                }
            }
            result.append(.init(callID: call.callID, json: body))
        }
        return result
    }
    public static func explicitStop(_ text: String) -> Bool {
        func contains(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        return contains("길\\s*안내|네비|내비|보행\\s*안내") && contains("종료|꺼\\s*줘|그만|중지|취소") && !contains("하지\\s*마|말고|않|아니")
    }
    private func failure(_ code: String) throws -> String { try OmniProtocol.json(["ok": false, "error": code]) }
}
