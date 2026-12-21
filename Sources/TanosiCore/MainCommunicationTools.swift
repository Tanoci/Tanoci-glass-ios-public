import Foundation

/// Session-only slots matching Android MainCommunicationTools. Arguments propose
/// fields; the current, finalized utterance is the authority for new fields.
/// The injected lookup must obtain private-data consent. The injected perform
/// must re-resolve the contact and obtain final native confirmation before handoff.
@MainActor public final class MainCommunicationTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    private struct Pending {
        let kind: String
        var recipient = "", text = "", contacts: [ContactPhone] = [], selected: ContactPhone?
        var updated: TimeInterval
    }
    private var pending: Pending?, epoch = UUID(), busy = false
    private var calls = Set<String>(), turns = Set<String>()
    private let lookup: @MainActor (String, String) async throws -> [ContactPhone]?
    private let perform: @MainActor (String, ContactPhone, String, String) async throws -> DeviceActionResult
    private let now: @MainActor () -> TimeInterval
    private let resetActions: @MainActor () -> Void
    public init(lookup: @escaping @MainActor (String, String) async throws -> [ContactPhone]?,
                perform: @escaping @MainActor (String, ContactPhone, String, String) async throws -> DeviceActionResult,
                now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, resetActions: @escaping @MainActor () -> Void = {}) throws {
        self.lookup = lookup; self.perform = perform; self.now = now
        self.resetActions = resetActions
        let properties: [String: Any] = [
            "kind": ["type": "string", "enum": ["call", "sms"]],
            "recipient": ["type": "string", "description": "사용자가 말한 이름 또는 번호. 모르면 빈 문자열. 선택 답변에는 기존 이름을 유지하거나 빈 문자열."],
            "text": ["type": "string", "description": "사용자가 말한 문자 본문 그대로. 모르면 빈 문자열. 전화는 빈 문자열."],
            "choice": ["type": "string", "description": "동명이인 선택 답변 원문. 없으면 빈 문자열."]]
        let declaration: [String: Any] = ["type": "function", "function": ["name": "phone_action",
            "description": "전화 걸기·문자 보내기 요청과 그 후속 답변. 정보가 빠져도 호출하면 앱이 되묻습니다. 연락처/최종 실행은 휴대폰 확인 필요. 문자는 작성 화면만 열며 마지막 전송은 사용자가 합니다.",
            "parameters": ["type": "object", "properties": properties, "required": ["kind", "recipient", "text", "choice"], "additionalProperties": false]]]
        configuration = try .init(declarations: JSONSerialization.data(withJSONObject: [declaration]),
            instructions: "전화·문자와 선택·본문 후속 답변은 phone_action을 사용하세요. 모르는 이름·번호·본문을 추측하지 마세요. 결과 message를 그대로 읽고 요청 또는 작성 화면 열기를 실제 연결·전송 완료라고 말하지 마세요.", receiptToolNames: ["phone_action"])
    }
    public var hasPending: Bool {
        guard let pending else { return false }
        let age = now() - pending.updated
        return age.isFinite && age >= 0 && age < 120
    }
    public func requiredTool(for text: String) -> String? { Self.intent(text) != nil || hasPending ? "phone_action" : nil }
    public func clear() { pending = nil; epoch = UUID() }
    public func reset() { clear(); calls = []; turns = []; resetActions() }
    public func execute(calls batch: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard batch.count == 1, let call = batch.first else { throw VoiceFailure.invalidProtocol }
        let result = try await execute(call, input)
        return [.init(callID: call.callID, json: try result.json())]
    }
    private func execute(_ call: OmniToolCall, _ input: OmniToolInput) async throws -> DeviceActionResult {
        func ask(_ text: String) -> DeviceActionResult { .init("completed", text) }
        func reject() -> DeviceActionResult { .init("invalid_request", "요청 내용을 확인하지 못했어요. 누구에게 전화하거나 어떤 문자를 보낼지 다시 말씀해 주세요.") }
        let spoken = input.transcript
        guard call.name == "phone_action", Self.matches(call.callID, #"\A[A-Za-z0-9_:-]{1,128}\z"#),
              !input.itemID.isEmpty, !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              spoken.utf16.count <= 4_000, !spoken.contains("\0") else { return reject() }
        guard !busy else { return .init("busy", "다른 전화·문자 요청을 처리하고 있어요.") }
        guard !calls.contains(call.callID), !turns.contains(input.itemID) else { return .init("duplicate", "같은 요청은 한 번만 처리해요.") }
        guard calls.count < 256 else { return .init("session_limit", "대화를 다시 시작한 뒤 요청해 주세요.") }
        calls.insert(call.callID); turns.insert(input.itemID)
        if Self.cancelled(spoken) { clear(); return ask("취소했어요. 전화하거나 문자를 보내지 않았어요.") }
        guard let args = Self.parse(call.arguments) else { return reject() }
        if !hasPending { pending = nil }
        let explicit = Self.intent(spoken), kind = args["kind"]!
        guard ClaudeBrainMode.active || pending != nil || explicit != nil, ["call", "sms"].contains(kind), explicit == nil || explicit == kind else { return reject() }
        if explicit != nil && pending?.kind != kind { clear() }
        var draft = pending ?? Pending(kind: kind, updated: now())
        guard draft.kind == kind else { return reject() }
        let recipient = args["recipient"]!, body = args["text"]!
        guard ClaudeBrainMode.active || ((recipient.isEmpty || recipient == draft.recipient || Self.contains(spoken, recipient)) &&
              (body.isEmpty || body == draft.text || Self.contains(spoken, body))), kind != "call" || body.isEmpty else { return reject() }
        if !recipient.isEmpty && recipient != draft.recipient {
            draft.recipient = recipient; draft.contacts = []; draft.selected = nil; draft.text = ""
        }
        if !body.isEmpty { draft.text = body }
        draft.updated = now(); pending = draft
        if draft.recipient.isEmpty { return ask(kind == "call" ? "누구에게 전화할까요? 이름이나 번호를 말씀해 주세요." : "누구에게 문자를 보낼까요?") }
        if kind == "sms" && draft.text.isEmpty { return ask("어떤 내용을 문자로 보낼까요?") }
        busy = true; let ticket = epoch; defer { busy = false }
        func current() throws { try Task.checkCancellation(); guard epoch == ticket else { throw CancellationError() } }
        do {
            if draft.contacts.isEmpty {
                if Self.safeNumber(draft.recipient) {
                    draft.contacts = [.init(identifier: Self.directNumberIdentifier, name: "말씀하신 번호", number: draft.recipient, label: "직접 입력")]
                } else {
                    guard !draft.recipient.contains(where: { "*#;,%:".contains($0) }),
                          !draft.recipient.allSatisfy({ $0.isNumber || "+- ()".contains($0) }) else { return reject() }
                    let found = try await lookup(draft.recipient, spoken); try current()
                    guard let found else { clear(); return .init("cancelled", "연락처 확인이 완료되지 않아 실행하지 않았어요.") }
                    guard found.count <= 50, found.allSatisfy(\.valid), !found.contains(where: { $0.identifier == Self.directNumberIdentifier }) else {
                        throw ContactAccessFailure.unavailable
                    }
                    var numbers = Set<String>()
                    draft.contacts = Array(found.filter { Self.safeNumber($0.number) && numbers.insert(Self.digits($0.number)).inserted }.prefix(8))
                }
                if draft.contacts.isEmpty { clear(); return ask("일치하는 연락처를 찾지 못했어요. 이름이나 번호를 다시 말씀해 주세요.") }
                if draft.contacts.count == 1 { draft.selected = draft.contacts[0] }
                else { pending = draft; return ask(Self.choices(draft.contacts)) }
            }
            if draft.selected == nil {
                let chosen = Self.selection(spoken, contacts: draft.contacts)
                let choice = args["choice"]!
                guard let chosen, choice.isEmpty || Self.contains(spoken, choice) else { pending = draft; return ask(Self.choices(draft.contacts)) }
                draft.selected = chosen
            }
            try current()
            // Consume before final confirmation; a cancelled composer cannot leave
            // a selected draft that a later model call silently executes again.
            pending = nil
            let result = try await perform(kind, draft.selected!, draft.text, spoken)
            try current(); return result
        } catch is CancellationError { clear(); throw CancellationError() }
        catch { try current(); clear(); return .init("failed", "전화·문자 요청을 완료하지 못했어요. 휴대폰에서 확인해 주세요.") }
    }
    /// Reserved identity for a number explicitly present in the user's utterance.
    public static let directNumberIdentifier = "tanosi:spoken-number"
    nonisolated public static func safeNumber(_ text: String) -> Bool {
        matches(text, #"\A\+?[0-9 ()-]{3,24}\z"#) && (3...15).contains(digits(text).count)
    }
    nonisolated private static func digits(_ text: String) -> String { String(text.filter { $0.isASCII && $0.isNumber }) }
    nonisolated private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
    nonisolated private static func normalize(_ text: String) -> String { String(text.unicodeScalars.filter { CharacterSet.letters.union(.decimalDigits).contains($0) }).lowercased() }
    nonisolated private static func contains(_ text: String, _ part: String) -> Bool { let normalized = normalize(part); return !normalized.isEmpty && normalize(text).contains(normalized) }
    nonisolated private static func smsImperative(_ text: String) -> Bool { matches(text, #"(문자|SMS|sms).{0,100}(보내\s*(줘|주세요)|전송해\s*(줘|주세요)|써\s*줘|작성해\s*줘)[.!?\s]*\z"#) }
    nonisolated public static func cancelled(_ text: String) -> Bool {
        matches(text.trimmingCharacters(in: .whitespacesAndNewlines), #"\A(?:(아니|그거|전화|문자|발신|전송)\s*)*취소(해\s*줘|해\s*주세요|해|해주세요|해요)?[.!?\s]*\z"#) ||
        (!smsImperative(text) && matches(text, #"하지\s*마|걸지\s*마|보내지\s*마"#))
    }
    nonisolated public static func intent(_ text: String) -> String? {
        guard text.utf16.count <= 4_000, !cancelled(text), !matches(text, #"\A\s*(만약|예를\s*들어)"#) else { return nil }
        if smsImperative(text) { return "sms" }
        guard !matches(text, #"번역|예문|뜻|방법|어떻게|검색|찾아봐|라고\s*(말|하면|했)|라면|만약|수\s*있"#) else { return nil }
        let call = matches(text, #"전화.{0,12}(걸어|걸게|해\s*줘|해주세요|연결|부탁|넣어|해\s*(?:요|봐)?[.!\s]*$)|통화.{0,8}(해\s*줘|연결)"#)
        let sms = matches(text, #"(문자|SMS|sms).{0,100}(보내|전송|써\s*줘|작성)"#)
        return call == sms ? nil : (call ? "call" : "sms")
    }
    nonisolated private static func parse(_ raw: String) -> [String: String]? {
        guard let fields = StrictToolStringObject.parse(raw, maximumUTF16: 4_000), Set(fields.keys) == ["kind", "recipient", "text", "choice"] else { return nil }
        let trimmed = fields.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard trimmed["recipient"]!.utf16.count <= 100, trimmed["text"]!.utf16.count <= 1_000, trimmed["choice"]!.utf16.count <= 100,
              !trimmed.values.contains(where: { $0.contains("\0") }) else { return nil }
        return trimmed
    }
    nonisolated private static func choices(_ contacts: [ContactPhone]) -> String {
        contacts.enumerated().map { index, contact in
            "\(index + 1)번 \(MeetingMemoryContext.prefix(contact.name, units: 50)) \(MeetingMemoryContext.prefix(contact.label, units: 20)) 끝자리 \(digits(contact.number).suffix(4))"
        }.joined(separator: ", ") + ". 몇 번 연락처인가요?"
    }
    nonisolated private static func selection(_ spoken: String, contacts: [ContactPhone]) -> ContactPhone? {
        // Consume the entire numeric choice. A suffix of '12번' is not '2번'.
        // Multiple differing choices require another answer, not a guessed pick.
        let expression = try! NSRegularExpression(pattern: #"([+-]?[0-9]+(?:\.[0-9]+)?)\s*번(?!호)"#)
        let matches = expression.matches(in: spoken, range: NSRange(spoken.startIndex..., in: spoken))
        var indices = Set<Int>()
        for match in matches {
            guard let range = Range(match.range(at: 1), in: spoken), let number = Int(spoken[range]), number > 0, number <= contacts.count else { return nil }
            indices.insert(number - 1)
        }
        for (index, ordinal) in ["첫", "두", "세", "네", "다섯", "여섯", "일곱", "여덟"].enumerated() {
            if Self.matches(spoken, "(?<![가-힣])" + ordinal + #"\s*번째"#) {
                guard contacts.indices.contains(index) else { return nil }; indices.insert(index)
            }
        }
        if !indices.isEmpty { return indices.count == 1 ? contacts[indices.first!] : nil }
        let named = contacts.filter { contains(spoken, $0.name) }
        return named.count == 1 ? named[0] : nil
    }
}
