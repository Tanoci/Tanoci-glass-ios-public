import Foundation

public struct ClockRequest: Equatable, Sendable {
    public enum Kind: String, Sendable { case alarm, timer }
    public let kind: Kind, value: String, label: String
    public init?(kind: String, value: String, label: String) {
        guard let type = Kind(rawValue:kind), !label.isEmpty, label.utf16.count <= 80,
              !label.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { return nil }
        switch type {
        // alarm: "HH:mm" (next occurrence) or "+N HH:mm" (N=0 today, 1 tomorrow, 2 day after tomorrow).
        case .alarm: guard value.range(of:#"\A(?:\+[0-2] )?(?:[01][0-9]|2[0-3]):[0-5][0-9]\z"#,options:.regularExpression) != nil else { return nil }
        case .timer: guard value.range(of:#"\A[1-9][0-9]{0,4}\z"#,options:.regularExpression) != nil,
                          let seconds = Int(value), (1...86_400).contains(seconds) else { return nil }
        }
        self.kind = type; self.value = value; self.label = label
    }
    public init?(arguments: String) {
        guard let args = StrictToolStringObject.parse(arguments,maximumUTF16:1_000),
              Set(args.keys) == ["kind","value","label"], let kind = args["kind"], let value = args["value"], let label = args["label"] else { return nil }
        self.init(kind:kind,value:value,label:label)
    }
    public var seconds: Int? { kind == .timer ? Int(value) : nil }
    public var hour: Int? { kind == .alarm ? Int(value.suffix(5).prefix(2)) : nil }
    public var minute: Int? { kind == .alarm ? Int(value.suffix(2)) : nil }
    /// nil: next occurrence of the time. 0/1/2: today/tomorrow/day after tomorrow.
    public var dayOffset: Int? { kind == .alarm && value.hasPrefix("+") ? Int(value.dropFirst().prefix(1)) : nil }
    public var description: String {
        if kind == .timer {
            // #377: "5분 타이머", "1시간 30분 타이머" instead of "300초 타이머".
            let total = Int(value) ?? 0, hours = total / 3_600, minutes = total % 3_600 / 60, seconds = total % 60
            let parts = [hours > 0 ? "\(hours)시간" : nil, minutes > 0 ? "\(minutes)분" : nil, seconds > 0 ? "\(seconds)초" : nil].compactMap { $0 }
            return (parts.isEmpty ? "\(value)초" : parts.joined(separator: " ")) + " 타이머"
        }
        let day = dayOffset.map { ["오늘 ","내일 ","모레 "][$0] } ?? ""
        return "\(day)\(value.suffix(5)) 알람"
    }
}
/// One tool call may carry several alarms: alarm `value` = items joined by ";" (2...5, all distinct).
public enum ClockBatch {
    public static let maximum = 5
    public static func requests(arguments: String) -> [ClockRequest]? {
        guard let args = StrictToolStringObject.parse(arguments,maximumUTF16:1_000),
              Set(args.keys) == ["kind","value","label"], let kind = args["kind"], let value = args["value"], let label = args["label"] else { return nil }
        guard kind == "alarm", value.contains(";") else { return ClockRequest(kind:kind,value:value,label:label).map { [$0] } }
        let items = value.components(separatedBy:";")
        guard (2...maximum).contains(items.count), Set(items).count == items.count else { return nil }
        let requests = items.compactMap { ClockRequest(kind:"alarm",value:$0,label:label) }
        return requests.count == items.count ? requests : nil
    }
}
public enum ClockFailure: Error, Equatable, Sendable { case unsupported, permissionDenied, unavailable, busy, pastTime }
public enum ClockScheduleOutcome: Equatable, Sendable { case scheduled, unknown }

/// Exactly the Android clock grammar/confirmed request. Scheduling is a single
/// commit: failures or lost receipts never trigger a second OS request.
@MainActor public final class MainClockTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    private let confirmation: DeviceActionConfirmation
    private let available: @MainActor () -> Bool
    private let prepare: @MainActor () async throws -> Void
    private let schedule: @MainActor (ClockRequest) async throws -> ClockScheduleOutcome
    private let cancel: @MainActor () -> Void
    private var epoch = UUID(), busy = false, calls = Set<String>(), inputs = Set<String>()
    /// #377: earlier confirmed user sentences of this conversation, so a short answer to a question
    /// ("2분으로" after "타이머 맞춰줘") completes the request. The phone confirmation still shows it.
    private let priorUserTurns: @MainActor () -> [String]
    public init(confirmation: DeviceActionConfirmation, available: @escaping @MainActor () -> Bool,
                prepare: @escaping @MainActor () async throws -> Void,
                schedule: @escaping @MainActor (ClockRequest) async throws -> ClockScheduleOutcome,
                cancel: @escaping @MainActor () -> Void,
                priorUserTurns: @escaping @MainActor () -> [String] = { [] }) throws {
        self.confirmation = confirmation; self.available = available; self.prepare = prepare; self.schedule = schedule; self.cancel = cancel
        self.priorUserTurns = priorUserTurns
        let declaration: [String:Any] = ["type":"function","function":["name":"set_clock",
            "description":"명시적 알람·타이머(오늘·내일·모레 날짜, 몇 분 뒤 포함)를 휴대폰 확인 후 iOS에 예약합니다. AlarmKit을 지원하지 않는 환경은 실행하지 않습니다. 실제 울림은 검증하지 않습니다.",
            "parameters":["type":"object","properties":["kind":["type":"string","enum":["alarm","timer"]],
                "value":["type":"string","description":"timer: 1~86400초(\"30분 뒤 알람\"도 초로 환산). alarm: 24시간 HH:mm, 사용자가 오늘/내일/모레를 말했으면 '+0 HH:mm'/'+1 HH:mm'/'+2 HH:mm'"],"label":["type":"string","description":"사용자가 말한 알람 이름 + ' 알람', 없으면 타노시 알람 또는 타노시 타이머"]],
                "required":["kind","value","label"],"additionalProperties":false]]]
        configuration = try .init(declarations:JSONSerialization.data(withJSONObject:[declaration]),
            instructions:"정확한 요청과 휴대폰 확인 뒤 시계를 예약합니다. 결과 message만 그대로 읽으세요. outcome_unknown이면 자동 재시도하지 마세요. 예약은 실제 울림 확인이 아닙니다.",receiptToolNames:["set_clock"])
    }
    public func reset() { epoch = UUID(); calls = []; inputs = []; confirmation.cancelSession(); cancel() }
    public func execute(calls batch: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard batch.count == 1, let call = batch.first,
              call.callID.range(of:#"\A[A-Za-z0-9_-]{1,128}\z"#,options:.regularExpression) != nil,
              !input.itemID.isEmpty, input.itemID.utf16.count <= 256 else { throw VoiceFailure.invalidProtocol }
        func output(_ result: DeviceActionResult) throws -> [OmniToolOutput] { [.init(callID:call.callID,json:try result.json())] }
        guard call.name == "set_clock", let modelRequests = ClockBatch.requests(arguments:call.arguments) else {
            return try output(.init("invalid_request","알람 시각이나 타이머 길이를 정확히 확인하지 못했어요."))
        }
        guard !input.transcript.contains("\0"), input.transcript.utf16.count <= 4_000 else {
            return try output(.init("explicit_action_required","말씀하신 시각·기간과 요청이 일치하지 않아 예약하지 않았어요. 알람 시각이나 타이머 길이를 다시 말씀해 주세요."))
        }
        let spoken = Self.spokenRequest(input.transcript, prior: priorUserTurns(), arguments: call.arguments)
        guard ClaudeBrainMode.active || MainDeviceIntentPolicy.matches(spoken,tool:"set_clock",arguments:call.arguments) else {
            return try output(.init("explicit_action_required","말씀하신 시각·기간과 요청이 일치하지 않아 예약하지 않았어요. 알람 시각이나 타이머 길이를 다시 말씀해 주세요."))
        }
        // The name comes from what the user actually said, never from the model's guess.
        guard let spokenLabel = MainDeviceIntentPolicy.resolve(spoken)?.expectedArguments["label"]
                ?? (ClaudeBrainMode.active ? (modelRequests.first?.kind.rawValue == "timer" ? "타노시 타이머" : "타노시 알람") : nil) else {
            return try output(.init("explicit_action_required","말씀하신 시각·기간과 요청이 일치하지 않아 예약하지 않았어요. 알람 시각이나 타이머 길이를 다시 말씀해 주세요."))
        }
        let requests = modelRequests.compactMap { ClockRequest(kind:$0.kind.rawValue,value:$0.value,label:spokenLabel) }
        guard requests.count == modelRequests.count, let request = requests.first else {
            return try output(.init("explicit_action_required","말씀하신 시각·기간과 요청이 일치하지 않아 예약하지 않았어요. 알람 시각이나 타이머 길이를 다시 말씀해 주세요."))
        }
        guard available() else { return try output(Self.failure(.unavailable)) }
        guard !busy else { return try output(Self.failure(.busy)) }
        guard !calls.contains(call.callID), !inputs.contains(input.itemID) else { return try output(.init("duplicate","같은 발화의 시계 요청은 한 번만 처리해요. 자동으로 다시 예약하지 않아요.")) }
        guard calls.count < 256 else { return try output(.init("session_limit","대화를 다시 시작한 뒤 시계 요청을 해 주세요.")) }
        calls.insert(call.callID); inputs.insert(input.itemID); busy = true; let ticket = epoch
        defer { busy = false }
        func current() throws { try Task.checkCancellation(); guard epoch == ticket, available() else { throw CancellationError() } }
        do {
            try await prepare(); try current()
            let multiple = requests.count > 1
            let result = try await confirmation.run(title:"타이머·알람",spoken:spoken,sharesPrivateData:false,
                details:[.init("종류",request.kind == .timer ? "타이머" : multiple ? "알람 \(requests.count)개" : "알람"),
                         .init("시각·기간",requests.map(\.description).joined(separator:", ")),.init("이름",request.label),
                         .init("실행 범위",multiple ? "이 기기의 iOS 알람을 순서대로 한 개씩 예약합니다. 중간에 실패하면 멈추고 자동으로 다시 예약하지 않습니다. 실제로 울렸는지는 확인하지 않습니다."
                                                    : "이 기기의 iOS 알람을 한 번 예약합니다. 실제로 울렸는지는 확인하지 않습니다.")]) { [self] in
                try current()
                var done = 0
                for item in requests {
                    do {
                        let outcome = try await schedule(item); try current()
                        guard outcome == .scheduled else { return Self.partial(done: done,total: requests.count,fallback: Self.unknown) }
                        done += 1
                    } catch is CancellationError { throw CancellationError() }
                    catch let failure as ClockFailure { try current(); return Self.partial(done: done,total: requests.count,fallback: Self.failure(failure)) }
                    catch { try current(); return Self.partial(done: done,total: requests.count,fallback: Self.unknown) }
                }
                let what = requests.map(\.description).joined(separator:", ")
                // #377: plain words; where it is scheduled is not the user's concern.
                if multiple { return .init("completed","\(what) 알람 \(requests.count)개를 예약했어요.") }
                return .init("completed","\(request.description)\(request.kind == .timer ? "를 맞췄어요." : "을 예약했어요.")")
            }
            try current(); return try output(result)
        } catch is CancellationError { throw CancellationError() }
        catch let error as ClockFailure { try current(); return try output(Self.failure(error)) }
        catch { try current(); return try output(.init("failed","시계 예약을 준비하지 못해 실행하지 않았어요.")) }
    }
    /// A multi-alarm request stops at the first failure; say exactly how many were already accepted.
    private static func partial(done: Int, total: Int, fallback: DeviceActionResult) -> DeviceActionResult {
        guard total > 1, done > 0 else { return fallback }
        return .init(fallback.status,
                     "\(total)개 중 앞의 \(done)개는 예약했어요. 나머지는 예약하지 않았고 자동으로 다시 예약하지 않아요. \(fallback.message)")
    }
    private static var unknown: DeviceActionResult { .init("outcome_unknown","시계 예약 결과를 확인하지 못했어요. 자동으로 다시 예약하지 않아요. '내 알람 불러와'라고 말해 예약 상태를 확인해 주세요.") }
    /// The current sentence when it is a complete request; otherwise a short answer ("2분으로", "오전 7시")
    /// joined to the latest earlier alarm/timer sentence, with that sentence's own time removed.
    nonisolated static func spokenRequest(_ raw: String, prior rawPrior: [String], arguments: String) -> String {
        func ok(_ text: String) -> Bool { MainDeviceIntentPolicy.matches(text, tool: "set_clock", arguments: arguments) }
        func tidy(_ text: String) -> String {
            text.replacingOccurrences(of: #"[.,!?~]"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        }
        let current = KoreanClockNumbers.normalized(raw)
        if ok(current) { return current }
        // "11시 50분 알림" without 오전/오후: the time Claude chose (shown on the phone confirmation) gives the period.
        if let periodic = Self.withPeriod(current, arguments: arguments), ok(periodic) { return periodic }
        guard current.count <= 40, current.range(of: #"알람|타이머"#, options: .regularExpression) == nil,
              let previous = rawPrior.suffix(3).reversed().map(KoreanClockNumbers.normalized).first(where: {
                  $0.range(of: #"알람|타이머|알림|깨워"#, options: .regularExpression) != nil }) else { return raw }
        // "네", "맞아요", "오전으로 진행해", "그걸로 맞추는 거" → only the time words remain.
        let answer = tidy(current
            .replacingOccurrences(of: #"^\s*(?:네|응|예|어|맞아요?|맞습니다|그래요?|좋아요?|그럼)[.,!\s]*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*(?:으로|로|에)?\s*(?:진행\s*해?|해|맞추는\s*거|맞춰|설정해|예약해|부탁해)?\s*(?:줘|주세요|요)?\s*[.!]?\s*$"#, with: "", options: .regularExpression))
        var candidates: [String] = []
        if let period = answer.range(of: #"^(?:오전|오후|아침|저녁|밤|새벽|낮)$"#, options: .regularExpression).map({ String(answer[$0]) }) {
            // Only the period was missing: put it in front of the earlier time.
            candidates.append(previous.replacingOccurrences(of: #"(?:오전|오후|아침|저녁|밤|새벽|낮)?\s*(?<![0-9])([0-9]{1,2}\s*시(?!간))"#,
                                                            with: "\(period) $1", options: .regularExpression))
        }
        if answer.range(of: #"[0-9]"#, options: .regularExpression) != nil {
            let withoutTime = previous.replacingOccurrences(of: #"(?:오전|오후|아침|저녁|밤|새벽|낮)?\s*[0-9]+\s*(?:시간|시|분|초)(?:\s*[0-9]+\s*(?:분|초))*"#,
                                                             with: " ", options: .regularExpression)
            candidates += ["\(withoutTime) \(answer)", "\(answer) \(withoutTime)"]
        }
        for candidate in candidates.map(tidy) {
            if ok(candidate) { return candidate }
            if let periodic = Self.withPeriod(candidate, arguments: arguments), ok(periodic) { return periodic }
        }
        return raw
    }
    /// Adds 오전/오후 from the alarm time in the arguments when the sentence named the hour without one.
    nonisolated static func withPeriod(_ text: String, arguments: String) -> String? {
        guard text.range(of: #"오전|오후|아침|저녁|밤|새벽|낮"#, options: .regularExpression) == nil,
              let request = ClockRequest(arguments: arguments), request.kind == .alarm, let hour = request.hour,
              let match = text.range(of: #"(?<![0-9])([0-9]{1,2})\s*시(?!간)"#, options: .regularExpression) else { return nil }
        let spokenHour = Int(text[match].filter(\.isNumber)) ?? -1
        guard spokenHour == hour || spokenHour + 12 == hour || (spokenHour == 12 && hour == 0) else { return nil }
        return text.replacingCharacters(in: match, with: (hour < 12 ? "오전 " : "오후 ") + text[match])
    }
    private static func failure(_ failure: ClockFailure) -> DeviceActionResult {
        switch failure {
        case .unsupported: return .init("unsupported","이 기기에서는 알람·타이머 예약을 지원하지 않아요. iOS 26 이상에서 사용할 수 있어요. 예약하지 않았어요.")
        case .permissionDenied: return .init("permission_denied","알람 권한이 없어 예약하지 않았어요. iPhone 설정에서 타노시의 알람 권한을 확인해 주세요.")
        case .unavailable: return .init("foreground_required","앱의 AI 대화 화면을 열고 시계 요청을 다시 해 주세요.")
        case .busy: return .init("busy","이전 시계 요청을 마무리하고 있어요.")
        case .pastTime: return .init("past_time","이미 지난 시각이라 예약하지 않았어요. 내일 또는 앞으로의 시각으로 다시 말씀해 주세요.")
        }
    }
}

/// #377: the recognizer often writes clock numbers in Sino-Korean words ("십일 시 오십 분", "이 분").
/// They become digits before the clock rules read them; native numbers ("열한 시") are left as they are.
public enum KoreanClockNumbers {
    private static let digits: [Character: Int] = ["일": 1, "이": 2, "삼": 3, "사": 4, "오": 5, "육": 6, "칠": 7, "팔": 8, "구": 9]
    public static func normalized(_ text: String) -> String {
        var result = text
        // Two or more syllables ("십일", "오십", "이십오") before 시/분/초, or one syllable before 분/초 ("이 분").
        let pattern = #"(?<![가-힣])((?:[이삼사오육칠팔구]?십[일이삼사오육칠팔구]?)|[일이삼사오육칠팔구](?=\s*(?:분|초)))\s*(시(?!간)|분|초)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let whole = Range(match.range, in: result), let wordRange = Range(match.range(at: 1), in: result),
                  let unitRange = Range(match.range(at: 2), in: result), let value = number(String(result[wordRange])) else { continue }
            result.replaceSubrange(whole, with: "\(value)\(result[unitRange])")
        }
        return result
    }
    static func number(_ word: String) -> Int? {
        guard !word.isEmpty else { return nil }
        guard let ten = word.firstIndex(of: "십") else { return word.count == 1 ? digits[word.first!] : nil }
        let tens = word[..<ten].first.flatMap { digits[$0] } ?? 1
        let ones = word[word.index(after: ten)...].first.flatMap { digits[$0] } ?? 0
        return tens * 10 + ones
    }
}
