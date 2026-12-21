import Foundation

/// One Claude Messages request as JSON (system text, tool list and messages), sent through the app's relay.
public struct ClaudeBrainRequest: Sendable {
    public let system: String
    /// JSON array of `{name, description, input_schema}`.
    public let tools: Data
    /// JSON array of Messages API messages.
    public let messages: Data
}

/// The part of a Claude response the brain needs: the stop reason and the raw content blocks (JSON array),
/// thinking blocks included, so an unfinished answer is sent back unchanged.
public struct ClaudeBrainReply: Sendable {
    public let stopReason: String
    public let content: Data
    public init(stopReason: String, content: Data) { self.stopReason = stopReason; self.content = content }
}

public enum ClaudeBrainFailure: Error, Equatable, Sendable {
    /// The API refused the request (400): a history it will not accept.
    case badRequest
    /// The owner switched the brain off on the server.
    case disabled
    case unavailable
}

/// The AI conversation's brain (#377), the iOS port of Android's `ClaudeBrain.kt` (Play305/306).
///
/// Qwen Omni still hears the user (VAD and transcription) and the app still speaks with its own voice.
/// Claude takes the part of Qwen's replies: it sits between `OmniProtocol` and the socket.
/// - Outbound: the session's instructions and tools are kept for Claude (the exact prompt Qwen had,
///   with the user profile and past conversation) and Qwen gets no tools. User items, tool outputs and
///   `response.create` are answered by Claude instead of being sent to Qwen.
/// - Inbound: Qwen's own `response.*` events are dropped; a final transcript starts a Claude turn.
///   Claude's reply comes back as the same Qwen events (`response.created`, function calls, text, done),
///   so every existing rule of `OmniProtocol` and the app (tool gates, evidence repair, device receipts,
///   memory, search sources, speech) runs unchanged.
/// #377: on while Claude decides the conversation. Claude already corrects misheard words and joins
/// follow-up answers, so the tools take its reading instead of re-matching the raw transcript word by
/// word (the Qwen-era guard that refused correct calls). Phone confirmations and app checks stay.
@MainActor public enum ClaudeBrainMode {
    /// Each conversation (the main one and the map's) reports its own state. One flag that each of them set
    /// directly let the map's conversation, when it ended, switch Claude's handling off for the main one too.
    private static var owners = Set<ObjectIdentifier>()
    private static var forced = false
    /// True while any conversation is answered by Claude. Setting it directly is for tests.
    public static var active: Bool {
        get { forced || !owners.isEmpty }
        set { forced = newValue }
    }
    public static func set(_ owner: AnyObject, active: Bool) {
        if active { owners.insert(ObjectIdentifier(owner)) } else { owners.remove(ObjectIdentifier(owner)) }
    }
}

@MainActor public final class ClaudeRealtimeBrain {
    public typealias Send = @MainActor (ClaudeBrainRequest) async throws -> ClaudeBrainReply

    public enum Outbound: Equatable, Sendable {
        /// Send this (possibly rewritten) message to Qwen.
        case forward(String)
        /// Claude handled it; nothing goes to Qwen.
        case consumed
    }

    public static let failureMessage = "지금은 답을 만들지 못했어요. 다시 말씀해 주세요."
    public static let unclearMessage = "잘 알아듣지 못했어요. 한 번만 다시 말씀해 주세요."

    /// Qwen only transcribes; whatever it answers is dropped, so keep it as short as possible.
    static let listenOnlyInstructions = "사용자의 말에 '네' 한 단어로만 답하세요. 다른 말은 하지 마세요."

    /// Short rules Haiku needed in Android's comparison (act on clear requests instead of asking first),
    /// written for the iOS tools. Appended after the instructions Qwen already had.
    public static let principles = """

[Claude 실행 원칙 — 위 지시와 겹치면 이 원칙을 따르세요]
- 사용자가 원하는 것을 먼저 파악하고, 앱 기능으로 할 수 있으면 확인 질문 없이 알맞은 도구를 바로 호출해 끝까지 실행하세요. "할 수 없다", "명시적으로 요청해 달라"로 끝내지 마세요.
- 기능 연결: 날씨·기온·비·우산 → current_weather(현재 위치는 앱이 직접 확인하므로 current_location을 먼저 부르지 마세요). 주변 맛집·카페·장소·최신 정보 → public_search(앱이 위치를 직접 확인하므로 current_location을 먼저 부르지 말고 바로 호출. query는 "내 주변 공원", "근처 카페"처럼 짧은 장소 검색어로 쓰고, "저녁에 가기 좋은" 같은 조건은 검색 결과를 보고 고르세요). 길 안내·가는 길 → navigate_place. "사진 찍어줘", "이거 찍어줘", "촬영해"처럼 촬영만 원하면 → control_glasses(action=photo)(바로 찍고, 답이 끝나면 대화를 마치고 호출어 대기로 돌아갑니다. "찍었어요"처럼 한 문장으로 답하세요). "이거 뭐야", "분석해 줘", "앞에 있는 거 확인해", "읽어 줘"처럼 보이는 것을 알고 싶으면 → inspect_view(사진을 찍어 채팅에 첨부하고 설명합니다). 영상 → start_recording/stop_recording. 알람·타이머 → set_clock. 일정 → read_today_schedule/create_calendar_event. 메모 → save_note/read_recent_notes. 전화·문자 → phone_action. 통역·카메라 화면 → open_feature. 갤러리·설정 등 화면 → open_app_screen. 노래·음악 → music(제목이 없으면 제목 없이 play를 부르면 앱이 곡 목록과 함께 묻습니다. "랜덤·아무거나·셔플"은 action=random. 노래가 없으면 음악 화면에서 추가하라고 안내하세요). 지난 대화 → read_memory.
- 길 안내: 목적지가 나오면 바로 navigate_place(place_name)를 호출하세요. 음성 인식 오타는 사용자 위치와 문맥으로 바로잡은 실제 이름으로 넣으세요('다섯 역'→'다산역'). 앱이 주소를 찾고, 처음 한 번은 휴대폰에서 정보 전송 동의를 받은 뒤 보행 안내를 시작합니다. 결과가 choose_destination이면 candidates를 번호·이름·주소로 짧게 말하고 고르게 한 뒤, 고른 곳의 name과 address를 place_name·place_address로 다시 호출하세요. 찾은 곳이 없다는 결과면 이름을 바로잡아 한 번 더 시도하고, 그래도 없을 때만 정확한 이름을 물으세요. 출발지는 항상 현재 위치이니 묻지 마세요.
- 알람·타이머: 사용자가 시각이나 길이를 말했으면 되묻지 말고 set_clock을 호출하세요("지금부터 2분" = 120초 타이머). 오전·오후를 말하지 않았으면 메시지 앞의 [지금] 시각 이후 가장 가까운 시각으로 정해 바로 호출하세요(휴대폰 확인창에서 사용자가 확인합니다). 예약에 실패해도 사용자에게 시계 앱을 쓰라고 하지 말고, 사용자가 말한 시각으로 다시 호출하세요.
- open_feature(통역·카메라 등 화면 이동)는 답이 끝나야 화면이 바뀌니 "통역 화면으로 이동할게요"처럼 한 문장으로만 답하세요.
- 도구가 성공하면 결과 message 내용대로 짧게 말하세요. 실행하지 않은 일을 했다고 말하지 마세요. "이미 안내 중"이면 새로 시작했다고 말하지 마세요.
- 도구가 실패(ok=false)하면 message의 이유를 한두 문장으로 자연스럽게 전하고, 다른 도구로 해결할 수 있으면 바로 다시 시도하세요. 위치·권한 문제면 message에 있는 iPhone 설정 경로를 그대로 안내하세요.
- 사용자 맥락을 먼저 파악하세요. "여기 어디야", "지금 내가 있는 곳"은 current_location, 오늘·지금 날씨는 current_weather(날짜 없이), 근처 장소는 public_search처럼 원하는 결과를 주는 도구를 고르세요.
- 도구가 "필요하지 않다", "요청과 맞지 않다"며 거절하면 그 문구를 사용자에게 옮기지 말고, 사용자가 원한 결과를 줄 수 있는 도구로 바로 다시 시도하세요. 도구 이름(current_weather 등)이나 내부 사정은 말하지 마세요.
- 같은 요청이 반복돼도 지적하거나 귀찮은 티를 내지 말고 처음처럼 친절하게 다시 실행하세요.
- 사용자 말은 음성 인식 결과라 오타가 있을 수 있습니다(예: "열림"→"알림", "다선역"→"다산역"). 문맥상 분명하면 바로잡아 이해하세요. "기다내 해줘"·"잘 안 내해줘"는 "길 안내해줘", "열한 시 오십 분"은 11시 50분입니다. 한 요청이 두 문장으로 나뉘어 들려도 앞 문장과 합쳐서 이해하고 도구를 호출하세요.
- 음성으로 받은 사용자 말([지금: …]이 붙은 말)에 답할 때는 답의 맨 앞에 [들은 말: 사용자가 실제로 한 문장]을 한 번 붙이세요. 음성 인식 오류만 바로잡고 말투·표현은 그대로 두세요(정확하면 그대로). 도구를 부를 때도 먼저 적으세요. 이 표시는 채팅의 사용자 말로 쓰이고 답에서는 지워집니다.
- 날씨는 current_weather 결과 message의 순서와 표현(현재 날씨·기온, 최저 기온, 최고 기온, 비 올 확률, 조언)을 그대로 살려 말하세요. "N도에서 M도 사이"처럼 바꾸지 마세요.
- 사용자 말 아래에 "(다른 음성 인식 결과: …)"가 붙어 있으면 두 결과를 함께 보고 실제로 한 말을 판단하세요.
- 앱이 백그라운드여서 도구 결과가 "알림을 보냈어요"라고 하면, 휴대폰 알림을 누르면 시작된다고 한 문장으로 안내하세요. 통역은 "일본어 통역 시작"처럼 언어를 말하면 open_feature에 language를 넣으세요.
- 길 안내·알람 등 기능을 "시작할까요?"라고 되묻거나 "네"라고 말해 달라고 하지 마세요. 앱이 필요한 확인은 휴대폰 확인창으로 직접 받습니다. 도구를 호출하면 바로 실행됩니다.
- 항상 한국어 존댓말로 답하세요(사용자가 다른 언어를 요청한 경우만 예외). 답은 소리로 읽히니 표·목록·기호·마크다운 없이 한두 문장으로 말하세요.
"""

    private let send: Send
    private let receiptMessage: @MainActor () -> String?
    private let onError: @MainActor (String) -> Void
    private let maxCallsPerTurn: Int
    private let keepTurns: Int
    /// Delivers a synthetic Qwen event to the receive loop. Set per transport.
    public var emit: (@MainActor (Data) -> Void)?

    private var system = ""
    private var tools = Data("[]".utf8)
    /// Finished turns, kept without thinking blocks (Play306: dropping an old turn must stay safe).
    private var turns: [[[String: Any]]] = []
    private var current: [[String: Any]] = []
    private var pendingUser: [[String: Any]] = []
    private var callsThisTurn = 0
    private var listeningItemID: String?
    /// The transcript whose answer is about to start; speaking again retires it.
    private var answering: UUID?
    private var work: Task<Void, Never>?

    /// #377: the on-device transcript of a sentence (by input item), awaited briefly before answering.
    public var localTranscript: (@MainActor (String) async -> String?)?
    /// #377: the chat line of that sentence shows this text instead of the server transcript.
    public var onTranscript: (@MainActor (String, String) -> Void)?
    /// The voice sentence of this turn and the text its chat line shows, for Claude's corrected reading.
    private var heardItemID: String?
    private var heardShown = ""

    public init(send: @escaping Send, receiptMessage: @escaping @MainActor () -> String? = { nil },
                maxCallsPerTurn: Int = 6, keepTurns: Int = 8, onError: @escaping @MainActor (String) -> Void = { _ in }) {
        self.send = send; self.receiptMessage = receiptMessage
        self.maxCallsPerTurn = maxCallsPerTurn; self.keepTurns = keepTurns; self.onError = onError
    }

    public var keptTurns: Int { turns.count }
    public var configured: Bool { !system.isEmpty }

    /// Stops the answer being written (stop, reconnect). The finished history stays.
    public func cancel() {
        work?.cancel(); work = nil
        pendingUser = []; listeningItemID = nil; answering = nil
        if current.last?["role"] as? String != "assistant" || Self.hasToolUse(current.last) { current = [] }
    }

    // MARK: - Outbound (app → Qwen)

    public func outbound(_ text: String) -> Outbound {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = object["type"] as? String else { return .forward(text) }
        switch type {
        case "session.update":
            guard var session = object["session"] as? [String: Any] else { return .forward(text) }
            system = (session["instructions"] as? String ?? "") + Self.principles
            tools = Self.claudeTools(session["tools"])
            session["tools"] = [Any]()
            session["instructions"] = Self.listenOnlyInstructions
            var update = object; update["session"] = session
            guard let data = try? JSONSerialization.data(withJSONObject: update, options: [.sortedKeys]),
                  let rewritten = String(data: data, encoding: .utf8) else { return .forward(text) }
            return .forward(rewritten)
        case "conversation.item.create":
            guard let item = object["item"] as? [String: Any] else { return .consumed }
            if item["type"] as? String == "function_call_output", let callID = item["call_id"] as? String {
                pendingUser.append(["type": "tool_result", "tool_use_id": callID, "content": item["output"] as? String ?? "{}"])
            } else if item["role"] as? String == "user" {
                let value = (item["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
                // A typed message carries its own item ID and starts a new turn; the evidence repair has none.
                if item["id"] != nil { beginTurn() }
                if !value.isEmpty { pendingUser.append(["type": "text", "text": item["id"] != nil ? Self.stamped(value) : value]) }
            }
            return .consumed
        case "response.create":
            respond()
            return .consumed
        case "response.cancel":
            work?.cancel(); work = nil
            return .consumed
        default:
            return .forward(text)
        }
    }

    // MARK: - Inbound (Qwen → app)

    /// Whether a real Qwen event goes on to `OmniProtocol`. A final transcript starts Claude's answer.
    public func inbound(_ data: Data) -> Bool {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { return true }
        if type.hasPrefix("response.") { return false } // Qwen's own reply; Claude answers instead.
        switch type {
        case "input_audio_buffer.speech_started":
            // The user speaks again: the answer being written is retired with the old turn.
            work?.cancel(); work = nil; answering = nil; pendingUser = []
            listeningItemID = event["item_id"] as? String
        case "conversation.item.input_audio_transcription.completed":
            guard let id = event["item_id"] as? String, listeningItemID == nil || id == listeningItemID else { break }
            listeningItemID = nil
            let transcript = (event["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            beginTurn()
            answerAfterDelivery(itemID: id, heard: transcript)
        case "conversation.item.input_audio_transcription.failed":
            guard let id = event["item_id"] as? String, listeningItemID == nil || id == listeningItemID else { break }
            listeningItemID = nil
            beginTurn()
            answerAfterDelivery(itemID: id, heard: "")
        default: break
        }
        return true
    }

    /// Answers once OmniProtocol has taken the transcript (this event is delivered first).
    /// #377: the phone's on-device Korean recognition of the same sentence is awaited briefly; the clearer one
    /// is shown in the chat and sent to Claude, with the other as a hint when they differ.
    private func answerAfterDelivery(itemID: String, heard: String) {
        let token = UUID(); answering = token
        // #377: just calling the name ("타노시", "타노시야") during a conversation is answered at once, without Claude.
        if Self.isNameCall(heard) { answering = nil; answerNameCall(heard); return }
        Task { @MainActor [weak self] in
            guard let self, self.answering == token else { return }
            let local = await self.localTranscript?(itemID)
            if let local, Self.isNameCall(local) { self.answering = nil; self.answerNameCall(local); return }
            guard self.answering == token else { return }
            self.answering = nil
            if let choice = Self.choose(server: heard, local: local) {
                if choice.shown != heard { self.onTranscript?(itemID, choice.shown) }
                self.heardItemID = itemID; self.heardShown = choice.shown
                self.pendingUser.append(["type": "text", "text": Self.stamped(choice.sent)])
            } else if !heard.isEmpty || !(local ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Not read as Korean: ask again instead of answering a misheard sentence.
                self.emitResponse(text: Self.unclearMessage, calls: [])
                return
            }
            self.respond()
        }
    }

    /// Removes the "[들은 말: …]" lead from Claude's text and returns it.
    static func extractHeard(_ blocks: inout [[String: Any]]) -> String? {
        var heard: String?
        var index = 0
        while index < blocks.count {
            guard blocks[index]["type"] as? String == "text", let text = blocks[index]["text"] as? String,
                  let match = text.range(of: #"^\s*\[들은 말:\s*([^\]\n]{1,300})\]\s*"#, options: .regularExpression) else { index += 1; continue }
            if heard == nil {
                let tag = String(text[match])
                heard = tag.replacingOccurrences(of: #"^\s*\[들은 말:\s*|\]\s*$"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let rest = String(text[match.upperBound...])
            if rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.remove(at: index); continue }
            blocks[index]["text"] = rest; index += 1
        }
        return heard.flatMap { $0.isEmpty ? nil : $0 }
    }

    public static let nameCallReply = "네, 말씀하세요."
    /// "타노시", "타노시야", "타노시 있어?" and common mishearings, with nothing else asked.
    nonisolated static func isNameCall(_ text: String) -> Bool {
        let key = text.lowercased().filter { $0.isLetter || $0.isNumber }
        return key.range(of: #"^(?:헤이|하이|야|저기)?(?:타노시|타노씨|다노시|타노시이|타노스|tanoci|tanosi)(?:야|아|요|님|씨)?(?:있어|있니|있어요|듣고있어|들려|들려요)?$"#,
                         options: .regularExpression) != nil
    }
    private func answerNameCall(_ heard: String) {
        // Kept in the history so a following "아까 뭐라 했지" still makes sense.
        current = [["role": "user", "content": [["type": "text", "text": Self.stamped(heard)]]],
                   ["role": "assistant", "content": [["type": "text", "text": Self.nameCallReply]]]]
        pendingUser = []
        emitResponse(text: Self.nameCallReply, calls: [])
    }

    /// The text shown for the sentence and the text Claude gets. nil when neither reads as Korean speech.
    nonisolated static func choose(server rawServer: String, local rawLocal: String?) -> (shown: String, sent: String)? {
        let server = rawServer.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = (rawLocal ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        func korean(_ text: String) -> Bool {
            !text.isEmpty && KoreanTranscript.acceptable(text) && text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
        }
        func key(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber } }
        let serverOK = !server.isEmpty && KoreanTranscript.acceptable(server)
        if korean(local) {
            let sent = serverOK && key(server) != key(local) ? "\(local)\n(다른 음성 인식 결과: \(server))" : local
            return (local, sent)
        }
        return serverOK ? (server, server) : nil
    }

    // MARK: - Turns

    /// Keeps the finished turn (its last reply is plain text) and starts a new one.
    private func beginTurn() {
        work?.cancel(); work = nil
        if current.first?["role"] as? String == "user", current.last?["role"] as? String == "assistant",
           !Self.hasToolUse(current.last) {
            turns.append(current.compactMap(Self.withoutThinking))
            while turns.count > keepTurns { turns.removeFirst() }
        }
        current = []; pendingUser = []; callsThisTurn = 0; heardItemID = nil
    }

    private func respond() {
        let blocks = pendingUser; pendingUser = []
        guard !blocks.isEmpty else { emitResponse(text: nil, calls: []); return }
        if current.last?["role"] as? String == "user", var content = current.last?["content"] as? [[String: Any]] {
            // A reply was cancelled before it came back: keep one user message.
            content += blocks; current[current.count - 1] = ["role": "user", "content": content]
        } else {
            current.append(["role": "user", "content": blocks])
        }
        // A device result must be read out exactly as verified (OmniProtocol checks the words).
        if blocks.contains(where: { $0["type"] as? String == "tool_result" }), let message = receiptMessage() {
            current.append(["role": "assistant", "content": [["type": "text", "text": message]]])
            emitResponse(text: message, calls: [])
            return
        }
        work?.cancel()
        work = Task { @MainActor [weak self] in await self?.run() }
    }

    private func run() async {
        guard callsThisTurn < maxCallsPerTurn else { fail(); return }
        callsThisTurn += 1
        var reply: ClaudeBrainReply
        do {
            reply = try await send(try request(turns.flatMap { $0 } + current))
        } catch ClaudeBrainFailure.badRequest {
            // A history the API will not accept must not break every later turn: start over once.
            onError("bad_request history=\(turns.count)")
            guard !Task.isCancelled else { return }
            guard !turns.isEmpty else { fail(); return }
            turns = []
            do { reply = try await send(try request(current)) }
            catch { if !Task.isCancelled { onError(Self.label(error)); fail() }; return }
        } catch {
            if !Task.isCancelled { onError(Self.label(error)); fail() }
            return
        }
        guard !Task.isCancelled else { return }
        guard reply.stopReason != "refusal",
              let raw = try? JSONSerialization.jsonObject(with: reply.content) as? [[String: Any]] else { fail(); return }
        var blocks = raw.compactMap(Self.sanitized)
        // #377: Claude's reading of the voice sentence ("[들은 말: …]") replaces the misheard chat line.
        if let heard = Self.extractHeard(&blocks), let id = heardItemID {
            heardItemID = nil
            if heard != heardShown { onTranscript?(id, heard) }
        }
        let uses = blocks.filter { $0["type"] as? String == "tool_use" }
        current.append(["role": "assistant", "content": blocks])
        if reply.stopReason == "tool_use", !uses.isEmpty {
            let calls = uses.compactMap { use -> (id: String, name: String, arguments: String)? in
                guard let id = use["id"] as? String, let name = use["name"] as? String,
                      let data = try? JSONSerialization.data(withJSONObject: use["input"] ?? [String: Any](), options: [.sortedKeys]),
                      let arguments = String(data: data, encoding: .utf8) else { return nil }
                return (id, name, arguments)
            }
            guard calls.count == uses.count else { fail(); return }
            emitResponse(text: nil, calls: calls)
            return
        }
        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { fail(); return }
        emitResponse(text: String(text.prefix(4_000)), calls: [])
    }

    private func fail() {
        // The failed turn is not kept: the next one starts clean.
        current = []
        emitResponse(text: Self.failureMessage, calls: [])
    }

    private func request(_ messages: [[String: Any]]) throws -> ClaudeBrainRequest {
        guard !system.isEmpty, JSONSerialization.isValidJSONObject(messages) else { throw ClaudeBrainFailure.unavailable }
        return .init(system: system, tools: tools, messages: try JSONSerialization.data(withJSONObject: messages))
    }

    /// One whole reply as the Qwen events `OmniProtocol` reads, delivered together.
    /// #377: the response being delivered asks for tools (no audio of its own follows).
    public private(set) var emittingToolCalls = false
    private func emitResponse(text: String?, calls: [(id: String, name: String, arguments: String)]) {
        guard let emit else { return }
        emittingToolCalls = !calls.isEmpty
        let id = "claude_" + UUID().uuidString.lowercased()
        var events: [[String: Any]] = [["type": "response.created", "response": ["id": id, "status": "in_progress"]]]
        for call in calls {
            events.append(["type": "response.function_call_arguments.done", "response_id": id,
                           "item_id": "item_" + call.id, "call_id": call.id, "name": call.name, "arguments": call.arguments])
        }
        if let text {
            events.append(["type": "response.text.done", "response_id": id, "item_id": id + "_text", "text": text])
        }
        events.append(["type": "response.done", "response": ["id": id, "status": "completed", "output": [Any]()]])
        for event in events {
            if let data = try? JSONSerialization.data(withJSONObject: event) { emit(data) }
        }
    }

    // MARK: - Helpers

    private static func label(_ error: Error) -> String {
        if let failure = error as? ClaudeBrainFailure { return "\(failure)" }
        return String(describing: type(of: error))
    }

    /// The phone's date and time before each new sentence, so "11시 50분" or "내일" is read against now (#377).
    /// It goes only to Claude; the chat line and the tool checks keep the user's own words.
    static func stamped(_ text: String, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR"); formatter.timeZone = .current
        formatter.dateFormat = "yyyy년 M월 d일 EEEE a h시 m분"
        return "[지금: \(formatter.string(from: now))]\n\(text)"
    }

    private static func hasToolUse(_ message: [String: Any]?) -> Bool {
        (message?["content"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "tool_use" }
    }

    /// Only the fields the API takes back, per block type.
    static func sanitized(_ block: [String: Any]) -> [String: Any]? {
        switch block["type"] as? String {
        case "text": return (block["text"] as? String).map { ["type": "text", "text": $0] }
        case "tool_use":
            guard let id = block["id"] as? String, let name = block["name"] as? String else { return nil }
            return ["type": "tool_use", "id": id, "name": name, "input": block["input"] ?? [String: Any]()]
        case "thinking":
            guard let signature = block["signature"] as? String else { return nil }
            return ["type": "thinking", "thinking": block["thinking"] as? String ?? "", "signature": signature]
        case "redacted_thinking": return (block["data"] as? String).map { ["type": "redacted_thinking", "data": $0] }
        default: return nil
        }
    }

    /// An assistant message without thinking blocks; nil when nothing else is left (Play306).
    static func withoutThinking(_ message: [String: Any]) -> [String: Any]? {
        guard message["role"] as? String == "assistant", let blocks = message["content"] as? [[String: Any]] else { return message }
        let kept = blocks.filter { !["thinking", "redacted_thinking"].contains($0["type"] as? String ?? "") }
        return kept.isEmpty ? nil : ["role": "assistant", "content": kept]
    }

    /// The session's tools (OpenAI-style declarations, as Qwen gets them) as Claude tools.
    static func claudeTools(_ declarations: Any?) -> Data {
        let tools: [[String: Any]] = (declarations as? [[String: Any]] ?? []).compactMap { value in
            guard let function = value["function"] as? [String: Any], let name = function["name"] as? String,
                  let parameters = function["parameters"] as? [String: Any] else { return nil }
            return ["name": name, "description": function["description"] as? String ?? "", "input_schema": parameters]
        }
        return (try? JSONSerialization.data(withJSONObject: tools, options: [.sortedKeys])) ?? Data("[]".utf8)
    }
}

/// Merges the Qwen socket with the brain's synthetic events into one ordered stream for the receive loop.
@MainActor public final class ClaudeBrainInbox {
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator
    private var pump: Task<Void, Never>?

    public init(brain: ClaudeRealtimeBrain, receive: @escaping @MainActor () async throws -> Data) {
        var made: AsyncThrowingStream<Data, Error>.Continuation!
        let stream = AsyncThrowingStream<Data, Error> { made = $0 }
        continuation = made
        iterator = stream.makeAsyncIterator()
        let continuation = continuation
        brain.emit = { _ = continuation.yield($0) }
        pump = Task { @MainActor [weak brain] in
            do {
                while !Task.isCancelled {
                    let data = try await receive()
                    guard let brain else { return }
                    if brain.inbound(data) { _ = continuation.yield(data) }
                }
            } catch { continuation.finish(throwing: error) }
        }
    }

    public func next() async throws -> Data {
        // A local copy: an isolated stored property cannot be passed inout across the await.
        var current = iterator
        let data = try await current.next()
        iterator = current
        guard let data else { throw CancellationError() }
        return data
    }

    public func close() {
        pump?.cancel(); pump = nil
        continuation.finish()
    }
}

/// #377: the voice conversation takes Korean only. Japanese kana, or more Chinese characters than Hangul,
/// means the recognizer misread Korean speech; English words and numbers are fine.
public enum KoreanTranscript {
    public static func acceptable(_ text: String) -> Bool {
        var hangul = 0, hanzi = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return false
            case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: hanzi += 1
            default: break
            }
        }
        return hanzi == 0 || hangul > hanzi * 2
    }
}
