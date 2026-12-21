import Foundation
import XCTest
@testable import TanosiCore

/// #377: the Claude brain answers in Qwen's place; the same cases as Android's `ClaudeBrainTest` (Play305/306).
@MainActor final class ClaudeRealtimeBrainTests: XCTestCase {
    private var requests: [ClaudeBrainRequest] = []
    private var replies: [Result<ClaudeBrainReply, Error>] = []
    private var emitted: [[String: Any]] = []
    private var receipt: String?

    override func setUp() async throws {
        requests = []; replies = []; emitted = []; receipt = nil
    }

    func testSessionPromptGoesToClaudeAndQwenGetsNoTools() throws {
        let brain = makeBrain()
        guard case .forward(let rewritten) = brain.outbound(sessionUpdate()) else { return XCTFail("session.update must reach Qwen") }
        let session = try XCTUnwrap(json(rewritten)["session"] as? [String: Any])
        XCTAssertEqual((session["tools"] as? [Any])?.count, 0)
        XCTAssertEqual(session["instructions"] as? String, ClaudeRealtimeBrain.listenOnlyInstructions)
        XCTAssertNotNil(session["input_audio_transcription"], "Qwen still transcribes")
        XCTAssertTrue(brain.configured)
    }

    func testTranscriptIsAnsweredByClaudeAsQwenEvents() async throws {
        let brain = makeBrain()
        _ = brain.outbound(sessionUpdate())
        replies = [.success(reply("end_turn", [["type": "thinking", "thinking": "", "signature": "s1"],
                                                ["type": "text", "text": "안녕하세요."]]))]
        XCTAssertTrue(brain.inbound(event("input_audio_buffer.speech_started", ["item_id": "u1"])))
        XCTAssertTrue(brain.inbound(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "안녕"])))
        try await waitForDone()

        let request = try XCTUnwrap(requests.first)
        XCTAssertTrue(request.system.hasPrefix("당신은 타노시입니다. 원래 지시문"), "the prompt Qwen had is kept as is")
        XCTAssertTrue(request.system.contains("Claude 실행 원칙"))
        let tools = try XCTUnwrap(JSONSerialization.jsonObject(with: request.tools) as? [[String: Any]])
        XCTAssertEqual(tools.first?["name"] as? String, "current_weather")
        XCTAssertEqual((tools.first?["input_schema"] as? [String: Any])?["type"] as? String, "object")
        XCTAssertEqual(messages(request).count, 1)

        XCTAssertEqual(emitted.map { $0["type"] as? String }, ["response.created", "response.text.done", "response.done"])
        XCTAssertEqual(emitted[1]["text"] as? String, "안녕하세요.")
    }

    func testQwenOwnRepliesAreDropped() {
        let brain = makeBrain()
        XCTAssertFalse(brain.inbound(event("response.created", ["response": ["id": "q"]])))
        XCTAssertFalse(brain.inbound(event("response.text.delta", ["response_id": "q", "delta": "네"])))
        XCTAssertTrue(brain.inbound(event("session.updated")))
        XCTAssertEqual(brain.outbound(#"{"type":"input_audio_buffer.append","audio":"AA=="}"#),
                       .forward(#"{"type":"input_audio_buffer.append","audio":"AA=="}"#))
    }

    func testToolCallRunsInTheAppAndItsResultGoesBackToClaude() async throws {
        let brain = makeBrain()
        _ = brain.outbound(sessionUpdate())
        replies = [
            .success(reply("tool_use", [["type": "thinking", "thinking": "", "signature": "s1"],
                                        ["type": "tool_use", "id": "toolu_1", "name": "current_weather", "input": ["city": "서울"]]])),
            .success(reply("end_turn", [["type": "text", "text": "서울은 맑아요."]])),
        ]
        _ = brain.inbound(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "서울 날씨"]))
        try await waitForDone()
        XCTAssertEqual(emitted[1]["type"] as? String, "response.function_call_arguments.done")
        XCTAssertEqual(emitted[1]["call_id"] as? String, "toolu_1")
        XCTAssertEqual(emitted[1]["name"] as? String, "current_weather")
        XCTAssertEqual(try json(XCTUnwrap(emitted[1]["arguments"] as? String))["city"] as? String, "서울")

        // OmniProtocol sends the tool output and asks for the next response, exactly as for Qwen.
        emitted = []
        XCTAssertEqual(brain.outbound(#"{"type":"conversation.item.create","item":{"type":"function_call_output","call_id":"toolu_1","output":"{\"ok\":true}"}}"#), .consumed)
        XCTAssertEqual(brain.outbound(#"{"type":"response.create"}"#), .consumed)
        try await waitForDone()
        let sent = messages(try XCTUnwrap(requests.last))
        XCTAssertEqual(sent.map { $0["role"] as? String }, ["user", "assistant", "user"])
        let thinking = (sent[1]["content"] as? [[String: Any]])?.first
        XCTAssertEqual(thinking?["type"] as? String, "thinking", "within an answer the thinking block goes back unchanged")
        let result = (sent[2]["content"] as? [[String: Any]])?.first
        XCTAssertEqual(result?["type"] as? String, "tool_result")
        XCTAssertEqual(result?["tool_use_id"] as? String, "toolu_1")
        XCTAssertEqual(emitted[1]["text"] as? String, "서울은 맑아요.")
    }

    func testKeptTurnsCarryNoThinkingSoOldTurnsCanBeDropped() async throws {
        let brain = makeBrain(keepTurns: 1)
        _ = brain.outbound(sessionUpdate())
        for (index, text) in ["첫째", "둘째", "셋째"].enumerated() {
            replies = [.success(reply("end_turn", [["type": "thinking", "thinking": "", "signature": "s\(index)"],
                                                    ["type": "text", "text": "답 \(index)"]]))]
            emitted = []
            _ = brain.inbound(event("conversation.item.input_audio_transcription.completed", ["item_id": "u\(index)", "transcript": text]))
            try await waitForDone()
        }
        XCTAssertEqual(brain.keptTurns, 1)
        let sent = messages(try XCTUnwrap(requests.last))
        XCTAssertEqual(sent.count, 3, "one kept turn (user + assistant) and the new question")
        let first = (sent[0]["content"] as? [[String: Any]])?.first?["text"] as? String
        XCTAssertTrue(first?.hasPrefix("[지금: ") == true, "Claude reads each sentence against the phone's time")
        XCTAssertTrue(first?.hasSuffix("\n둘째") == true)
        let kept = sent[1]["content"] as? [[String: Any]] ?? []
        XCTAssertFalse(kept.contains { $0["type"] as? String == "thinking" })
    }

    func testARejectedHistoryIsClearedAndTheTurnRetriedOnce() async throws {
        let brain = makeBrain()
        _ = brain.outbound(sessionUpdate())
        replies = [.success(reply("end_turn", [["type": "text", "text": "첫 답"]]))]
        _ = brain.inbound(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "하나"]))
        try await waitForDone()
        emitted = []
        replies = [.failure(ClaudeBrainFailure.badRequest), .success(reply("end_turn", [["type": "text", "text": "다시 답"]]))]
        _ = brain.inbound(event("conversation.item.input_audio_transcription.completed", ["item_id": "u2", "transcript": "둘"]))
        try await waitForDone()
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(messages(requests[1]).count, 3)
        XCTAssertEqual(messages(requests[2]).count, 1, "the retry carries only the current turn")
        XCTAssertEqual(emitted[1]["text"] as? String, "다시 답")
        XCTAssertEqual(brain.keptTurns, 0, "the rejected history is gone")
    }

    func testAFailureIsSpokenAndTheTurnIsNotKept() async throws {
        let brain = makeBrain()
        _ = brain.outbound(sessionUpdate())
        replies = [.failure(ClaudeBrainFailure.unavailable)]
        _ = brain.inbound(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "하나"]))
        try await waitForDone()
        XCTAssertEqual(emitted[1]["text"] as? String, ClaudeRealtimeBrain.failureMessage)
        replies = [.success(reply("refusal", []))]
        emitted = []
        _ = brain.inbound(event("conversation.item.input_audio_transcription.completed", ["item_id": "u2", "transcript": "둘"]))
        try await waitForDone()
        XCTAssertEqual(emitted[1]["text"] as? String, ClaudeRealtimeBrain.failureMessage)
        XCTAssertEqual(brain.keptTurns, 0)
    }

    func testADeviceReceiptIsReadVerbatimWithoutAskingClaude() async throws {
        let brain = makeBrain()
        _ = brain.outbound(sessionUpdate())
        replies = [.success(reply("tool_use", [["type": "tool_use", "id": "toolu_1", "name": "current_weather", "input": [:] as [String: Any]]]))]
        _ = brain.inbound(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "알람 맞춰"]))
        try await waitForDone()
        emitted = []; receipt = "알람을 7시로 맞췄어요."
        _ = brain.outbound(#"{"type":"conversation.item.create","item":{"type":"function_call_output","call_id":"toolu_1","output":"{\"ok\":true}"}}"#)
        _ = brain.outbound(#"{"type":"response.create"}"#)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(emitted[1]["text"] as? String, "알람을 7시로 맞췄어요.")
    }

    func testSpeakingAgainRetiresTheAnswerBeingWritten() async throws {
        let brain = makeBrain()
        _ = brain.outbound(sessionUpdate())
        replies = [.success(reply("end_turn", [["type": "text", "text": "늦은 답"]]))]
        _ = brain.inbound(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "하나"]))
        _ = brain.inbound(event("input_audio_buffer.speech_started", ["item_id": "u2"]))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(emitted.isEmpty)
        // A late transcript of the old utterance does not start an answer either.
        _ = brain.inbound(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "하나"]))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(emitted.isEmpty)
    }

    func testOmniProtocolReadsClaudeAnswerAsAnOrdinaryTurn() async throws {
        let declarations: [[String: Any]] = [["type": "function", "function": ["name": "current_weather", "description": "날씨",
            "parameters": ["type": "object", "properties": ["city": ["type": "string"]]]]]]
        let configuration = try OmniToolConfiguration(declarations: JSONSerialization.data(withJSONObject: declarations), instructions: "타노시 지시문")
        var machine = OmniProtocol(tools: configuration)
        let brain = makeBrain()
        var forwarded: [String] = []
        for action in try machine.receive(event("session.created")) {
            if case .send(let text) = action, case .forward(let out) = brain.outbound(text) { forwarded.append(out) }
        }
        XCTAssertEqual(forwarded.count, 1)
        _ = try machine.receive(event("session.updated"))

        replies = [.success(reply("end_turn", [["type": "text", "text": "반가워요."]]))]
        var actions: [OmniAction] = []
        for raw in [event("input_audio_buffer.speech_started", ["item_id": "u1"]),
                    event("input_audio_buffer.speech_stopped", ["item_id": "u1"]),
                    event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "안녕"])] {
            if brain.inbound(raw) { actions += try machine.receive(raw) }
        }
        try await waitForDone()
        for value in emitted { actions += try machine.receive(JSONSerialization.data(withJSONObject: value)) }
        XCTAssertTrue(actions.contains(.inputText(id: "u1", text: "안녕")))
        XCTAssertTrue(actions.contains { if case .responseEnded = $0 { return true }; return false })
        XCTAssertEqual(machine.completedTurn?.answer, "반가워요.")
        XCTAssertFalse(machine.turnInProgress)
        XCTAssertTrue(requests.first?.system.hasPrefix("타노시 지시문") == true)
    }

    func testOnlyKoreanTranscriptsReachClaude() {
        XCTAssertTrue(KoreanTranscript.acceptable("오늘 서울 날씨 어때?"))
        XCTAssertTrue(KoreanTranscript.acceptable("GPT랑 Claude 차이 알려줘 3개만"))
        XCTAssertFalse(KoreanTranscript.acceptable("わかんない 11時ありまちな"))
        XCTAssertFalse(KoreanTranscript.acceptable("今天天气怎么样"))
    }

    func testDevicePhrasesFromReportsAreUnderstood() {
        for text in ["다산역까지 길 안내", "다산역 가는 길 알려줘", "1번", "두 번째로 가줘", "다산역 길안내"] {
            XCTAssertTrue(MainNavigatePlaceTools.explicitNavigation(text), text)
        }
        for text in ["길 안내해줘?", "가는 방법 알려줘", "어디로 가줘", "길 안내 취소"] {
            XCTAssertFalse(MainNavigatePlaceTools.explicitNavigation(text), text)
        }
        let timer = #"{"kind":"timer","value":"120","label":"타노시 타이머"}"#
        XCTAssertEqual(MainClockTools.spokenRequest("2분으로", prior: ["타이머 맞춰줘"], arguments: timer), "타이머 맞춰줘 2분")
        XCTAssertEqual(MainClockTools.spokenRequest("2분으로", prior: ["지금부터 3분 타이머 맞춰줘"], arguments: timer), "지금부터 타이머 맞춰줘 2분")
        XCTAssertEqual(MainClockTools.spokenRequest("2분으로", prior: ["오늘 날씨 어때"], arguments: timer), "2분으로")
        XCTAssertFalse(MainDeviceIntentPolicy.visualRequest("말로 사진 촬영을 할 수 있냐"))

        // The device report (12-02 11:46): "오늘 11시 50분 알림 맞춰줘" → "오전으로 진행해." → "맞아요. 십일 시 오십 분에 맞추는 거."
        let alarm = #"{"kind":"alarm","value":"+0 11:50","label":"타노시 알람"}"#
        let asked = ["오늘 11시 50분 알림 맞춰줘."]
        for answer in ["오전으로 진행해.", "맞아요. 십일 시 오십 분에 맞추는 거."] {
            let spoken = MainClockTools.spokenRequest(answer, prior: asked, arguments: alarm)
            XCTAssertTrue(MainDeviceIntentPolicy.matches(spoken, tool: "set_clock", arguments: alarm), "\(answer) → \(spoken)")
        }
        XCTAssertTrue(MainDeviceIntentPolicy.matches(MainClockTools.spokenRequest("오늘 11시 50분 알림 맞춰줘.", prior: [], arguments: alarm),
                                                     tool: "set_clock", arguments: alarm), "the hour Claude chose gives 오전")
        XCTAssertEqual(KoreanClockNumbers.normalized("십일 시 오십 분"), "11시 50분")
        XCTAssertEqual(KoreanClockNumbers.normalized("이 분 타이머"), "2분 타이머")
        XCTAssertEqual(KoreanClockNumbers.normalized("이 시간에 열한 시"), "이 시간에 열한 시")
    }

    func testMusicIsPlayedAfterTheAnswerAndAnEmptyLibraryIsExplained() async throws {
        var songs: [String] = []
        var started: [MainMusicTools.Start] = []
        let tools = try MainMusicTools(titles: { songs }, current: { nil }, pause: {}, start: { started.append($0); return "" })
        let input = OmniToolInput(itemID: "u1", transcript: "아이유 노래 틀어줘")
        func call(_ args: String) -> OmniToolCall { .init(responseID: "r", callID: "c\(started.count)\(args.count)", name: "music", arguments: args) }
        func body(_ output: [OmniToolOutput]) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output[0].json.utf8)) as? [String: Any])
        }
        let empty = try body(await tools.execute(calls: [call(#"{"action":"play"}"#)], input: input))
        XCTAssertEqual(empty["ok"] as? Bool, false)
        XCTAssertEqual(empty["message"] as? String, "앱에 넣은 노래가 없어요. 음악 화면에서 노래를 먼저 추가해 주세요.")
        XCTAssertFalse(tools.hasPending)

        songs = ["아이유 - 밤편지", "봄날"]
        let requested = try body(await tools.execute(calls: [call(#"{"action":"play","title":"밤편지"}"#)], input: input))
        XCTAssertEqual(requested["status"] as? String, "requested")
        XCTAssertNil(tools.takeReady(input: input, now: 1, playing: false, turnBusy: false), "not before the answer ends")
        tools.answerEnded(input: input, now: 1)
        XCTAssertNil(tools.takeReady(input: input, now: 1.2, playing: true, turnBusy: false), "not while the answer is still playing")
        XCTAssertEqual(tools.takeReady(input: input, now: 1.5, playing: false, turnBusy: false), .title("아이유 - 밤편지"))
        XCTAssertFalse(tools.hasPending)

        let ask = OmniToolInput(itemID: "u2", transcript: "노래 틀어줘")
        let choose = try body(await tools.execute(calls: [call(#"{"action":"play"}"#)], input: ask))
        XCTAssertEqual(choose["status"] as? String, "choose_song")
        XCTAssertTrue((choose["message"] as? String)?.contains("랜덤 재생") == true)
        XCTAssertFalse(tools.hasPending)
        let random = OmniToolInput(itemID: "u3", transcript: "랜덤 재생해")
        _ = try await tools.execute(calls: [call(#"{"action":"random"}"#)], input: random)
        tools.answerEnded(input: random, now: 5)
        XCTAssertEqual(tools.takeReady(input: random, now: 5.5, playing: false, turnBusy: false), .random)
    }

    // MARK: - Helpers

    private func makeBrain(keepTurns: Int = 8) -> ClaudeRealtimeBrain {
        let brain = ClaudeRealtimeBrain(send: { [unowned self] request in
            self.requests.append(request)
            guard !self.replies.isEmpty else { throw ClaudeBrainFailure.unavailable }
            return try self.replies.removeFirst().get()
        }, receiptMessage: { [unowned self] in self.receipt }, keepTurns: keepTurns)
        brain.emit = { [unowned self] data in
            if let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { self.emitted.append(value) }
        }
        return brain
    }

    private func waitForDone(file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if emitted.last?["type"] as? String == "response.done" { return }
            await Task.yield()
        }
        XCTFail("no response.done", file: file, line: line)
    }

    private func sessionUpdate() -> String {
        let update: [String: Any] = ["type": "session.update", "session": [
            "modalities": ["text"], "input_audio_transcription": ["model": "qwen3-asr-flash-realtime"],
            "instructions": "당신은 타노시입니다. 원래 지시문",
            "tools": [["type": "function", "function": ["name": "current_weather", "description": "날씨",
                                                         "parameters": ["type": "object", "properties": [:] as [String: Any]]]]]]]
        return String(data: try! JSONSerialization.data(withJSONObject: update), encoding: .utf8)!
    }

    private func reply(_ stop: String, _ blocks: [[String: Any]]) -> ClaudeBrainReply {
        ClaudeBrainReply(stopReason: stop, content: try! JSONSerialization.data(withJSONObject: blocks))
    }

    private func event(_ type: String, _ fields: [String: Any] = [:]) -> Data {
        var value = fields; value["type"] = type
        return try! JSONSerialization.data(withJSONObject: value)
    }

    private func json(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func messages(_ request: ClaudeBrainRequest) -> [[String: Any]] {
        (try? JSONSerialization.jsonObject(with: request.messages) as? [[String: Any]]) ?? []
    }
}

/// #377 device report: with Claude the tools take its reading of a misheard or split request
/// ("오후 1시 50분" after an 11:50 question, "다산역으로 기다내 해줘", "네") instead of refusing it.
@MainActor final class ClaudeBrainModeToolTests: XCTestCase {
    override func tearDown() { ClaudeBrainMode.active = false; super.tearDown() }

    private func status(_ outputs: [OmniToolOutput]) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(outputs.first).json.utf8)) as? [String: Any])
    }

    func testClockTakesClaudesTimeToThePhoneConfirmation() async throws {
        let confirmation = DeviceActionConfirmation(available: { true })
        let clock = try MainClockTools(confirmation: confirmation, available: { true }, prepare: {},
                                       schedule: { _ in .scheduled }, cancel: {})
        let call = OmniToolCall(responseID: "r", callID: "c", name: "set_clock",
                                arguments: try OmniProtocol.json(["kind": "alarm", "value": "23:50", "label": "x"]))
        let input = OmniToolInput(itemID: "u", transcript: "오후 1시 50분.")
        let refused = try status(await clock.execute(calls: [call], input: input))
        XCTAssertEqual(refused["status"] as? String, "explicit_action_required")

        ClaudeBrainMode.active = true
        let task = Task { try await clock.execute(calls: [call], input: .init(itemID: "u2", transcript: "오후 1시 50분.")) }
        for _ in 0..<100 { if confirmation.state != nil { break }; await Task.yield() }
        let shown = try XCTUnwrap(confirmation.state)
        XCTAssertTrue(shown.details.contains { $0.value.contains("23:50") })
        confirmation.confirm(id: shown.id)
        let done = try status(await task.value)
        XCTAssertEqual(done["status"] as? String, "completed")
    }

    func testScreenOpensWithoutTheExactWordsAndNoiseDoesNotMatter() async throws {
        let tools = try MainFeatureTools(canOpen: { true }, open: { _ in })
        let call = OmniToolCall(responseID: "r", callID: "c", name: "open_feature", arguments: #"{"feature":"translation"}"#)
        ClaudeBrainMode.active = true
        let input = OmniToolInput(itemID: "u", transcript: "일본어로 바꿔 줘")
        let requested = try status(try await tools.execute(calls: [call], input: input))
        XCTAssertEqual(requested["status"] as? String, "requested")
        tools.answerEnded(input: nil, now: 10)
        XCTAssertEqual(tools.takeReady(input: nil, now: 12, playing: false, turnBusy: false), .translation)
    }

    func testNavigationDoesNotAskToConfirmAGarbledRequest() async throws {
        let conversation = MainPublicSearchConversation()
        var guided: String?
        let tools = try MainNavigatePlaceTools(conversation: conversation, available: { true }, places: { nil },
            start: { _ in XCTFail(); throw CancellationError() }, cancel: {},
            guideMapPlace: { name, _, _ in guided = name; return .init(destination: name, confirmed: true) })
        let call = OmniToolCall(responseID: "r", callID: "c", name: "navigate_place", arguments: #"{"place_name":"다산역"}"#)
        ClaudeBrainMode.active = true
        let result = try status(try await tools.execute(calls: [call], input: .init(itemID: "u", transcript: "다산역으로 기다내 해줘.")))
        XCTAssertEqual(guided, "다산역")
        XCTAssertNotEqual(result["error"] as? String, "explicit_navigation_required")
    }
}

/// #377 device report 4: background actions, interpretation language, station first, on-device transcript.
@MainActor final class ClaudeBrainBackgroundTests: XCTestCase {
    override func tearDown() { ClaudeBrainMode.active = false; super.tearDown() }
    private func object(_ outputs: [OmniToolOutput]) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(outputs.first).json.utf8)) as? [String: Any])
    }

    func testOnDeviceTranscriptIsShownAndServerTextIsAHint() {
        let both = ClaudeRealtimeBrain.choose(server: "다산역까지 길었네요 좀.", local: "다산역까지 길 안내해 줘")
        XCTAssertEqual(both?.shown, "다산역까지 길 안내해 줘")
        XCTAssertEqual(both?.sent, "다산역까지 길 안내해 줘\n(다른 음성 인식 결과: 다산역까지 길었네요 좀.)")
        XCTAssertEqual(ClaudeRealtimeBrain.choose(server: "안녕", local: "안녕.")?.sent, "안녕.")
        XCTAssertEqual(ClaudeRealtimeBrain.choose(server: "안녕", local: nil)?.shown, "안녕")
        XCTAssertEqual(ClaudeRealtimeBrain.choose(server: "こんにちは", local: "곤니치와")?.shown, "곤니치와")
        XCTAssertNil(ClaudeRealtimeBrain.choose(server: "こんにちは", local: nil))
    }

    func testStationComesBeforeShopsNamedAfterIt() {
        XCTAssertEqual(NavigationCandidateRanking.rank(query: "다산역", name: "다산역 8호선", category: "교통,수송 > 지하철,전철 > 수도권8호선"), 0)
        XCTAssertEqual(NavigationCandidateRanking.rank(query: "다산역", name: "다산역", category: ""), 0)
        XCTAssertEqual(NavigationCandidateRanking.rank(query: "다산역", name: "최고당돈가스 다산역점", category: "음식점 > 돈까스"), 2)
        XCTAssertEqual(NavigationCandidateRanking.rank(query: "다산역", name: "다산역점 노랑통닭", category: "음식점"), 1)
    }

    func testBackgroundApprovalRunsWithoutTheDialogAndReportsTheResult() async throws {
        let confirmation = DeviceActionConfirmation(available: { false })
        var reported: [String] = []
        confirmation.backgroundApproval = { $0 == "타이머·알람" }
        confirmation.backgroundCompleted = { title, result in reported.append(title + ":" + result.message) }
        let done = try await confirmation.run(title: "타이머·알람", spoken: "알람", sharesPrivateData: false, details: []) {
            .init("completed", "예약했어요.")
        }
        XCTAssertEqual(done.status, "completed"); XCTAssertNil(confirmation.state)
        XCTAssertEqual(reported, ["타이머·알람:예약했어요."])
        let refused = try await confirmation.run(title: "전화 발신", spoken: "전화", sharesPrivateData: false, details: []) {
            XCTFail("ran"); return .init("completed", "")
        }
        XCTAssertEqual(refused.status, "foreground_required")
    }

    func testInterpretationStartsInTheSpokenLanguage() async throws {
        var opened: [(AppFeature, PartnerLanguage?)] = []
        let tools = try MainFeatureTools(canOpen: { true }, open: { _ in XCTFail() })
        tools.openLanguage = { opened.append(($0, $1)) }
        ClaudeBrainMode.active = true
        let call = OmniToolCall(responseID: "r", callID: "c", name: "open_feature", arguments: #"{"feature":"translation","language":"japanese"}"#)
        let input = OmniToolInput(itemID: "u", transcript: "일본어 통역 시작해")
        let body = try object(try await tools.execute(calls: [call], input: input))
        XCTAssertEqual(body["status"] as? String, "requested")
        tools.answerEnded(input: input, now: 1)
        let feature = try XCTUnwrap(tools.takeReady(input: input, now: 2, playing: false, turnBusy: false))
        XCTAssertTrue(tools.openPrepared(feature))
        XCTAssertEqual(opened.first?.0, .translation); XCTAssertEqual(opened.first?.1, .japanese)
    }

    func testBackgroundGuidanceBecomesANotification() async throws {
        let tools = try MainNavigatePlaceTools(conversation: MainPublicSearchConversation(), available: { true }, places: { nil },
            start: { _ in throw CancellationError() }, cancel: {},
            guideMapPlace: { name, _, _ in throw NavigationDeferred(destination: name) })
        ClaudeBrainMode.active = true
        let call = OmniToolCall(responseID: "r", callID: "c", name: "navigate_place", arguments: #"{"place_name":"다산역"}"#)
        let body = try object(try await tools.execute(calls: [call], input: .init(itemID: "u", transcript: "다산역까지 길 안내해 줘")))
        XCTAssertEqual(body["status"] as? String, "notified")
        XCTAssertTrue((body["message"] as? String ?? "").contains("알림"))
    }
}

/// #377 device report 5: Claude's reading of the sentence, far walks, interpretation surviving more speech.
@MainActor final class ClaudeBrainFollowUpTests: XCTestCase {
    override func tearDown() { ClaudeBrainMode.active = false; NavigationDistanceConsent.confirmed = false; super.tearDown() }
    private func object(_ outputs: [OmniToolOutput]) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(outputs.first).json.utf8)) as? [String: Any])
    }

    func testHeardLeadIsTakenOutOfTheAnswer() {
        var blocks: [[String: Any]] = [["type": "text", "text": "[들은 말: 다산역까지 길 안내해 줘]\n다산역으로 안내할게요."],
                                       ["type": "tool_use", "id": "t", "name": "navigate_place", "input": [:]]]
        XCTAssertEqual(ClaudeRealtimeBrain.extractHeard(&blocks), "다산역까지 길 안내해 줘")
        XCTAssertEqual(blocks.first?["text"] as? String, "다산역으로 안내할게요.")
        var onlyTag: [[String: Any]] = [["type": "text", "text": "[들은 말: 알람 맞춰 줘]"], ["type": "tool_use", "id": "t"]]
        XCTAssertEqual(ClaudeRealtimeBrain.extractHeard(&onlyTag), "알람 맞춰 줘")
        XCTAssertEqual(onlyTag.count, 1)
        var none: [[String: Any]] = [["type": "text", "text": "안녕하세요."]]
        XCTAssertNil(ClaudeRealtimeBrain.extractHeard(&none))
        XCTAssertEqual(none.first?["text"] as? String, "안녕하세요.")
    }

    func testFarWalkIsAskedFirstAndConfirmedOnTheSecondCall() async throws {
        var confirmations: [Bool] = []
        let tools = try MainNavigatePlaceTools(conversation: MainPublicSearchConversation(), available: { true }, places: { nil },
            start: { _ in throw CancellationError() }, cancel: {},
            guideMapPlace: { name, _, _ in
                confirmations.append(NavigationDistanceConsent.confirmed)
                if !NavigationDistanceConsent.confirmed { throw NavigationFar(destination: name, address: "서울 중구", meters: 5_200, walkable: true) }
                return .init(destination: name, confirmed: true)
            })
        ClaudeBrainMode.active = true
        let ask = try object(try await tools.execute(calls: [.init(responseID: "r", callID: "c1", name: "navigate_place",
            arguments: #"{"place_name":"서울역"}"#)], input: .init(itemID: "u1", transcript: "서울역까지 길 안내해 줘")))
        XCTAssertEqual(ask["status"] as? String, "confirm_distance")
        XCTAssertTrue((ask["message"] as? String ?? "").contains("5.2km"))
        _ = try await tools.execute(calls: [.init(responseID: "r", callID: "c2", name: "navigate_place",
            arguments: #"{"place_name":"서울역","place_address":"서울 중구","confirm_far":"yes"}"#)], input: .init(itemID: "u2", transcript: "네 걸어갈게요"))
        XCTAssertEqual(confirmations, [false, true]); XCTAssertFalse(NavigationDistanceConsent.confirmed)
    }

    func testInterpretationOpensAfterTheAnswerEvenIfMoreSpeechArrives() async throws {
        let tools = try MainFeatureTools(canOpen: { true }, open: { _ in })
        ClaudeBrainMode.active = true
        let call = OmniToolCall(responseID: "r", callID: "c", name: "open_feature", arguments: #"{"feature":"translation","language":"japanese"}"#)
        _ = try await tools.execute(calls: [call], input: .init(itemID: "u", transcript: "일본어 통역 시작해 줘"))
        XCTAssertNil(tools.takeReady(input: nil, now: 1, playing: false, turnBusy: true))   // window starts
        XCTAssertNil(tools.takeReady(input: nil, now: 3, playing: false, turnBusy: true))   // answer being written
        XCTAssertNil(tools.takeReady(input: nil, now: 4, playing: true, turnBusy: false))   // answer being spoken
        XCTAssertEqual(tools.takeReady(input: .init(itemID: "other", transcript: "네"), now: 7, playing: false, turnBusy: true), .translation)
    }
}

/// #377 device report 6: a screen asked for in the background goes out as a notification right away.
@MainActor final class BackgroundScreenNotificationTests: XCTestCase {
    override func tearDown() { ClaudeBrainMode.active = false; super.tearDown() }

    func testBackgroundInterpretationIsNotifiedAndSaidAtOnce() async throws {
        var delivered: [(AppFeature, PartnerLanguage?)] = []
        let tools = try MainFeatureTools(canOpen: { true }, open: { _ in XCTFail() })
        tools.openLanguage = { delivered.append(($0, $1)) }
        tools.notifyInstead = { true }
        ClaudeBrainMode.active = true
        let call = OmniToolCall(responseID: "r", callID: "c", name: "open_feature", arguments: #"{"feature":"translation","language":"japanese"}"#)
        let output = try await tools.execute(calls: [call], input: .init(itemID: "u", transcript: "일본어 통역 시작해 줘"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(output.first).json.utf8)) as? [String: Any])
        XCTAssertEqual(body["status"] as? String, "notified")
        XCTAssertEqual(body["message"] as? String, "앱이 백그라운드라 휴대폰에 알림을 보냈어요. 일본어 통역을 쓰려면 알림을 눌러 주세요.")
        XCTAssertEqual(delivered.first?.1, .japanese); XCTAssertFalse(tools.hasPending)
    }
}

/// #377: calling the name during a conversation is answered at once.
final class ClaudeNameCallTests: XCTestCase {
    func testNameCallsAndOtherSentences() {
        for text in ["타노시", "타노시.", "타노시야!", "다노시", "타노시 있어?", "헤이 타노시"] {
            XCTAssertTrue(ClaudeRealtimeBrain.isNameCall(text), text)
        }
        for text in ["타노시 날씨 알려줘", "타노시가 뭐야", "안녕", ""] {
            XCTAssertFalse(ClaudeRealtimeBrain.isNameCall(text), text)
        }
    }
}

/// #377 cleanup: the one handoff rule shared by screens and songs.
final class ConversationHandoffWindowTests: XCTestCase {
    func testQwenRuleWaitsForTheSpokenAnswerThenTakesWithinTenSeconds() {
        var window = ConversationHandoffWindow()
        XCTAssertEqual(window.decide(sameInput: true, claude: false, now: 1, playing: false, turnBusy: false), .wait) // answer not ended
        XCTAssertTrue(window.answerEnded(sameInput: true, claude: false, now: 2))
        XCTAssertEqual(window.decide(sameInput: true, claude: false, now: 3, playing: true, turnBusy: false), .wait)
        XCTAssertEqual(window.decide(sameInput: true, claude: false, now: 4, playing: false, turnBusy: false, available: false), .drop)
        var late = ConversationHandoffWindow(); _ = late.answerEnded(sameInput: true, claude: false, now: 0)
        XCTAssertEqual(late.decide(sameInput: true, claude: false, now: 12, playing: false, turnBusy: false), .drop)
        var ok = ConversationHandoffWindow(); _ = ok.answerEnded(sameInput: true, claude: false, now: 0)
        XCTAssertEqual(ok.decide(sameInput: true, claude: false, now: 3, playing: false, turnBusy: false), .take)
        var other = ConversationHandoffWindow()
        XCTAssertFalse(other.answerEnded(sameInput: false, claude: false, now: 1))
    }
    func testClaudeRuleStartsAtTheRequestAndIgnoresOtherSpeech() {
        var window = ConversationHandoffWindow()
        XCTAssertEqual(window.decide(sameInput: false, claude: true, now: 10, playing: false, turnBusy: true), .wait)
        XCTAssertEqual(window.decide(sameInput: false, claude: true, now: 13, playing: false, turnBusy: true), .wait)
        XCTAssertEqual(window.decide(sameInput: false, claude: true, now: 14, playing: true, turnBusy: false), .wait)
        XCTAssertEqual(window.decide(sameInput: false, claude: true, now: 16, playing: false, turnBusy: true), .take)
        XCTAssertEqual(window.decide(sameInput: false, claude: true, now: 71, playing: true, turnBusy: false), .take)
    }
}

/// #377: "지금 내가 있는 곳 어디야" is answered with Claude even though the wording check would refuse it.
@MainActor final class ClaudeLocationContextTests: XCTestCase {
    override func tearDown() { ClaudeBrainMode.active = false; super.tearDown() }
    func testWhereAmIIsNotRefusedWithClaude() async throws {
        let tools = try MainCurrentLocationTools(available: { true }, read: {
            .init(state: .init(permission: .precise, servicesEnabled: true, foreground: true, backgroundGranted: false, sessionReady: false, canRequestPermission: false),
                  region: .init(countryCode: "KR", areas: [nil, "경기도", nil, "남양주시", "다산동"], subLocality: "다산동", street: nil))
        }, cancel: {})
        ClaudeBrainMode.active = true
        let out = try await tools.execute(calls: [.init(responseID: "r", callID: "c", name: "current_location", arguments: "{}")],
                                          input: .init(itemID: "u", transcript: "지금 내가 위치하고 있는 곳 어디야 지역"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(out.first).json.utf8)) as? [String: Any])
        XCTAssertNotEqual(body["error"] as? String, "explicit_location_request_required")
    }
}

/// #377 device report: the map's conversation ending must not switch Claude's handling off for the main one.
@MainActor final class ClaudeBrainModeOwnersTests: XCTestCase {
    func testEachConversationReportsItsOwnState() {
        let main = NSObject(), map = NSObject()
        ClaudeBrainMode.set(main, active: true)
        ClaudeBrainMode.set(map, active: false)
        XCTAssertTrue(ClaudeBrainMode.active)
        ClaudeBrainMode.set(main, active: false)
        XCTAssertFalse(ClaudeBrainMode.active)
    }
}

/// #377 device report: "저녁에 가기 좋은 공원 추천해 내 주변" searched as a whole sentence found nothing nearby.
final class NearbyQueryTests: XCTestCase {
    func testClaudeQueryKeepsNearbyScope() {
        XCTAssertEqual(MainPublicSearchTools.nearbyQuery("공원", spoken: "저녁에 가기 좋은 공원 추천해 내 주변"), "내 주변 공원")
        XCTAssertEqual(MainPublicSearchTools.nearbyQuery("근처 카페", spoken: "근처 카페 알려줘"), "근처 카페")
        XCTAssertEqual(MainPublicSearchTools.nearbyQuery("성남 공원", spoken: "성남 공원 알려줘"), "성남 공원")
    }
}
