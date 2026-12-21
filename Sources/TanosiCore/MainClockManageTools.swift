import Foundation

/// One alarm or timer that Tanosi itself reserved with iOS (never entries made in Apple's Clock app).
public struct ClockEntrySummary: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let label: String
    public let kind: ClockRequest.Kind
    /// Next ring time when it is known.
    public let fireDate: Date?
    public let createdAt: Date?
    public init(id: UUID, label: String, kind: ClockRequest.Kind, fireDate: Date?, createdAt: Date? = nil) {
        self.id = id; self.label = label; self.kind = kind; self.fireDate = fireDate; self.createdAt = createdAt
    }
}

/// Spoken-request arguments of manage_clock. All four keys are required and must equal what the
/// user's own sentence resolves to, so the model can neither widen nor change a deletion.
public struct ClockManageRequest: Equatable, Sendable {
    public enum Action: String, Sendable { case list, cancel }
    public enum Target: String, Sendable { case all, day, time, name, latest }
    public enum KindFilter: String, Sendable { case alarm, timer, any }
    public let action: Action, target: Target, value: String, kind: KindFilter
    public init?(arguments: String) {
        // #377: Claude may leave out an empty value or the kind ("알람 목록 보여줘" failed on that): defaults fill them in.
        guard let args = StrictToolStringObject.parse(arguments, maximumUTF16: 1_000),
              Set(args.keys).isSubset(of: ["action", "target", "value", "kind"]),
              let action = args["action"].flatMap(Action.init), let target = args["target"].flatMap(Target.init) else { return nil }
        let value = args["value"] ?? ""
        var kind = args["kind"].flatMap(KindFilter.init) ?? (action == .list ? .any : .alarm)
        if action == .cancel, kind == .any { kind = .alarm }
        guard args["kind"] == nil || KindFilter(rawValue: args["kind"]!) != nil, value.utf16.count <= 80,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        switch target {
        case .all, .latest: guard value.isEmpty else { return nil }
        case .day: guard value.range(of: #"\A\+[0-2]\z"#, options: .regularExpression) != nil else { return nil }
        case .time: guard value.range(of: #"\A(?:\+[0-2] )?(?:[01][0-9]|2[0-3]):[0-5][0-9]\z"#, options: .regularExpression) != nil else { return nil }
        case .name: guard !value.isEmpty else { return nil }
        }
        if action == .list { guard [.all, .day].contains(target) else { return nil } }
        else if kind == .any || (kind == .timer && [.time, .name, .day].contains(target)) { return nil }
        self.action = action; self.target = target; self.value = value; self.kind = kind
    }
    var dayOffset: Int? { target == .day ? Int(value.dropFirst()) : target == .time && value.hasPrefix("+") ? Int(value.dropFirst().prefix(1)) : nil }
}

/// Lists or deletes Tanosi-owned iOS alarms. Listing is read-only; deletion needs the phone confirmation
/// that names every affected alarm, then removes exactly those IDs once.
@MainActor public final class MainClockManageTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    private let confirmation: DeviceActionConfirmation
    private let available: @MainActor () -> Bool
    private let entries: @MainActor () async throws -> [ClockEntrySummary]
    private let remove: @MainActor ([UUID]) async throws -> Set<UUID>
    private let now: @Sendable () -> Date
    private var epoch = UUID(), busy = false, calls = Set<String>(), inputs = Set<String>()
    public init(confirmation: DeviceActionConfirmation, available: @escaping @MainActor () -> Bool,
                entries: @escaping @MainActor () async throws -> [ClockEntrySummary],
                remove: @escaping @MainActor ([UUID]) async throws -> Set<UUID>,
                now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.confirmation = confirmation; self.available = available; self.entries = entries; self.remove = remove; self.now = now
        let declaration: [String: Any] = ["type": "function", "function": ["name": "manage_clock",
            "description": "타노시가 예약한 알람·타이머를 조회하거나 삭제합니다. 사용자가 말한 대상과 정확히 같을 때만 실행하며 시계 앱에서 직접 만든 알람은 다루지 않습니다.",
            "parameters": ["type": "object", "properties": [
                "action": ["type": "string", "enum": ["list", "cancel"]],
                "target": ["type": "string", "enum": ["all", "day", "time", "name", "latest"], "description": "all 전체, day 오늘/내일/모레, time 특정 시각, name 알람 이름, latest 방금 만든 것"],
                "value": ["type": "string", "description": "day: '+0' 오늘 '+1' 내일 '+2' 모레, time: 'HH:mm' 또는 '+N HH:mm', name: 알람 이름, 그 외 빈 문자열"],
                "kind": ["type": "string", "enum": ["alarm", "timer", "any"]]],
                "required": ["action", "target", "value", "kind"], "additionalProperties": false]]]
        configuration = try .init(declarations: JSONSerialization.data(withJSONObject: [declaration]),
            instructions: "알람 목록·삭제 요청은 manage_clock으로 처리하고 결과 message를 그대로 읽으세요. 삭제는 휴대폰 확인 뒤 실행되며 결과가 불확실하면 자동으로 다시 시도하지 마세요.", receiptToolNames: ["manage_clock"])
    }
    public func reset() { epoch = UUID(); calls = []; inputs = []; confirmation.cancelSession() }

    public func execute(calls batch: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard batch.count == 1, let call = batch.first,
              call.callID.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil,
              !input.itemID.isEmpty, input.itemID.utf16.count <= 256 else { throw VoiceFailure.invalidProtocol }
        func output(_ result: DeviceActionResult) throws -> [OmniToolOutput] { [.init(callID: call.callID, json: try result.json())] }
        guard call.name == "manage_clock", let request = ClockManageRequest(arguments: call.arguments) else {
            return try output(.init("invalid_request", "알람 목록·삭제 요청을 정확히 확인하지 못했어요."))
        }
        guard !input.transcript.contains("\0"), input.transcript.utf16.count <= 4_000,
              (ClaudeBrainMode.active || MainDeviceIntentPolicy.matches(input.transcript, tool: "manage_clock", arguments: call.arguments)) else {
            return try output(.init("explicit_action_required", "말씀하신 대상과 요청이 일치하지 않아 실행하지 않았어요. 알람 목록이나 삭제할 알람을 다시 말씀해 주세요."))
        }
        guard available() else { return try output(Self.failure(.unavailable)) }
        guard !busy else { return try output(Self.failure(.busy)) }
        guard !calls.contains(call.callID), !inputs.contains(input.itemID) else {
            return try output(.init("duplicate", "같은 발화의 알람 요청은 한 번만 처리해요. 자동으로 다시 실행하지 않아요."))
        }
        guard calls.count < 256 else { return try output(.init("session_limit", "대화를 다시 시작한 뒤 알람 요청을 해 주세요.")) }
        calls.insert(call.callID); inputs.insert(input.itemID); busy = true; let ticket = epoch
        defer { busy = false }
        func current() throws { try Task.checkCancellation(); guard epoch == ticket, available() else { throw CancellationError() } }
        do {
            let all = try await entries(); try current()
            let matched = Self.select(all, request: request, now: now())
            if request.action == .list { return try output(.init("completed", Self.listMessage(matched, request: request, now: now()))) }
            guard !matched.isEmpty else {
                return try output(.init("not_found", "삭제할 알람을 찾지 못했어요. 타노시가 예약한 알람만 삭제할 수 있고, 시계 앱에서 직접 만든 알람은 시계 앱에서 지워 주세요."))
            }
            let shown = matched.prefix(5).map { Self.describe($0, now: now()) }.joined(separator: ", ") + (matched.count > 5 ? " 외 \(matched.count - 5)개" : "")
            let result = try await confirmation.run(title: "알람 삭제", spoken: input.transcript, sharesPrivateData: false,
                details: [.init("삭제 대상", shown), .init("개수", "\(matched.count)개"),
                          .init("실행 범위", "타노시가 예약한 알람만 삭제합니다. 시계 앱의 알람은 건드리지 않고 되돌릴 수 없어요.")]) { [self] in
                try current()
                do {
                    let gone = try await remove(matched.map(\.id)); try current()
                    let missing = matched.filter { !gone.contains($0.id) }
                    if missing.isEmpty { return .init("completed", "\(matched.count)개를 삭제했어요: \(shown)") }
                    return .init("outcome_unknown", "\(matched.count - missing.count)개 삭제를 확인했고 \(missing.count)개는 삭제 여부를 확인하지 못했어요. 자동으로 다시 삭제하지 않아요. '내 알람 불러와'라고 말해 남은 알람을 확인해 주세요.")
                } catch is CancellationError { throw CancellationError() }
                catch let failure as ClockFailure { try current(); return Self.failure(failure) }
                catch { try current(); return .init("outcome_unknown", "삭제 결과를 확인하지 못했어요. 자동으로 다시 삭제하지 않아요. '내 알람 불러와'라고 말해 남은 알람을 확인해 주세요.") }
            }
            try current(); return try output(result)
        } catch is CancellationError { throw CancellationError() }
        catch let error as ClockFailure { try current(); return try output(Self.failure(error)) }
        catch { try current(); return try output(.init("failed", "알람 정보를 읽지 못해 실행하지 않았어요.")) }
    }

    // MARK: pure selection and wording (unit-tested)
    public static func select(_ entries: [ClockEntrySummary], request: ClockManageRequest, now: Date, calendar: Calendar = .current) -> [ClockEntrySummary] {
        var items = entries.filter { request.kind == .any || (request.kind == .alarm) == ($0.kind == .alarm) }
        func sameDay(_ date: Date?, _ offset: Int) -> Bool {
            guard let date, let day = calendar.date(byAdding: .day, value: offset, to: now) else { return false }
            return calendar.isDate(date, inSameDayAs: day)
        }
        switch request.target {
        case .all: break
        case .day: items = items.filter { sameDay($0.fireDate, request.dayOffset ?? 0) }
        case .time:
            let hhmm = request.value.suffix(5), hour = Int(hhmm.prefix(2)), minute = Int(hhmm.suffix(2))
            items = items.filter { entry in
                guard entry.kind == .alarm, let date = entry.fireDate else { return false }
                let parts = calendar.dateComponents([.hour, .minute], from: date)
                return parts.hour == hour && parts.minute == minute && (request.dayOffset.map { sameDay(date, $0) } ?? true)
            }
        case .name:
            let wanted = request.value.filter { !$0.isWhitespace }.lowercased()
            items = items.filter { $0.label.filter { !$0.isWhitespace }.lowercased() == wanted }
        case .latest:
            items = items.compactMap { entry in entry.createdAt.map { (entry, $0) } }.max { $0.1 < $1.1 }.map { [$0.0] } ?? []
        }
        return items.sorted { ($0.fireDate ?? .distantFuture, $0.label) < ($1.fireDate ?? .distantFuture, $1.label) }
    }
    static func describe(_ entry: ClockEntrySummary, now: Date, calendar: Calendar = .current) -> String {
        guard let date = entry.fireDate else { return entry.label }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0
        let clock = "\(hour < 12 ? "오전" : "오후") \(hour % 12 == 0 ? 12 : hour % 12):\(String(format: "%02d", minute))"
        var day = ""
        if !calendar.isDate(date, inSameDayAs: now) {
            if let t = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: t) { day = "내일 " }
            else if let t = calendar.date(byAdding: .day, value: 2, to: now), calendar.isDate(date, inSameDayAs: t) { day = "모레 " }
            else { let c = calendar.dateComponents([.month, .day], from: date); day = "\(c.month ?? 0)월 \(c.day ?? 0)일 " }
        }
        return "\(day)\(clock) \(entry.label)"
    }
    static func listMessage(_ items: [ClockEntrySummary], request: ClockManageRequest, now: Date) -> String {
        let scope = request.target == .day ? ["오늘", "내일", "모레"][request.dayOffset ?? 0] : "예약된"
        let noun = request.kind == .timer ? "타이머" : request.kind == .any ? "알람·타이머" : "알람"
        let footer = " 시계 앱에서 직접 만든 알람은 여기에 나오지 않아요."
        guard !items.isEmpty else { return "\(scope) 타노시가 예약한 \(noun)이 없어요.\(footer)" }
        let lines = items.prefix(10).map { Self.describe($0, now: now) }.joined(separator: ", ")
        return "\(scope) 타노시가 예약한 \(noun) \(items.count)개: \(lines)\(items.count > 10 ? " 외 \(items.count - 10)개." : ".")\(footer)"
    }
    private static func failure(_ failure: ClockFailure) -> DeviceActionResult {
        switch failure {
        case .unsupported: return .init("unsupported", "이 기기에서는 알람 관리를 지원하지 않아요. iOS 26 이상에서 사용할 수 있어요.")
        case .permissionDenied: return .init("permission_denied", "알람 권한이 없어 확인하지 못했어요. iPhone 설정에서 타노시의 알람 권한을 확인해 주세요.")
        case .unavailable: return .init("foreground_required", "앱의 AI 대화 화면을 열고 다시 요청해 주세요.")
        case .busy: return .init("busy", "이전 알람 요청을 마무리하고 있어요.")
        case .pastTime: return .init("past_time", "요청한 시각을 처리하지 못했어요.")
        }
    }
}
