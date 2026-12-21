import Foundation
import XCTest
@testable import TanosiCore

final class OmniProtocolTests: XCTestCase {
    func testOmniIdleExpirationRequiresExactCodeAfterReadiness() throws {
        var value = OmniProtocol()
        XCTAssertThrowsError(try value.receive(event("error", ["error": ["code": "response_idle_timeout"]])))
        value = try prepared()
        XCTAssertEqual(try value.receive(event("error", ["error": ["code": "response_idle_timeout", "message": "private"]])), [.idleConnectionExpired])
        XCTAssertEqual(try value.receive(event("error", ["code": "response_idle_timeout"])), [.idleConnectionExpired])
        for code in ["response_idle_timeout ", "RESPONSE_IDLE_TIMEOUT", "transport_failure", ""] {
            XCTAssertThrowsError(try value.receive(event("error", ["error": ["code": code, "message": "response_idle_timeout"]])))
        }
    }
    func testOmniLivenessSignalsDoNotReplayDuplicateOrStaleResponses() throws {
        var value = try prepared()
        XCTAssertEqual(try value.receive(event("response.created", ["response": ["id": "r"]])), [.responseStarted("r")])
        XCTAssertEqual(try value.receive(event("response.created", ["response": ["id": "r"]])), [])
        XCTAssertEqual(try value.receive(event("input_audio_buffer.speech_started")), [.interruptOutput, .speechStarted])
        XCTAssertEqual(try value.receive(event("input_audio_buffer.speech_stopped")), [.speechStopped])
        XCTAssertEqual(try value.receive(event("response.done", ["response": ["id": "r", "status": "cancelled"]])), [])
    }
    func testOmniFreshRecoverySessionContainsNoPreviousTextAudioOrResponseRequest() throws {
        var old = try prepared(); try begin(&old)
        _ = try old.receive(event("response.text.delta", ["response_id": "r1", "delta": "private previous answer"]))
        var fresh = OmniProtocol()
        let messages = try fresh.receive(event("session.created"))
        XCTAssertEqual(messages, [.send(try OmniProtocol.sessionUpdate())])
        XCTAssertFalse(String(describing: messages).contains("private previous"))
        XCTAssertFalse(String(describing: messages).contains("response.create"))
        XCTAssertEqual(try fresh.receive(event("session.updated")), [.ready])
        XCTAssertEqual(try fresh.receive(audio("r1")), [])
    }
    func testOmniNavigationRemainsBusyAcrossSpeechStopAndResponseLatency() throws {
        var machine = try prepared()
        XCTAssertFalse(machine.turnInProgress)
        _ = try machine.receive(event("input_audio_buffer.speech_started"))
        XCTAssertTrue(machine.turnInProgress)
        _ = try machine.receive(event("input_audio_buffer.speech_stopped"))
        XCTAssertTrue(machine.turnInProgress)
        _ = try machine.receive(event("conversation.item.input_audio_transcription.completed", ["item_id": "u", "transcript": "질문"]))
        XCTAssertTrue(machine.turnInProgress)
        try begin(&machine)
        _ = try machine.receive(event("response.done", ["response": ["id": "r1", "status": "completed"]]))
        XCTAssertFalse(machine.turnInProgress)
    }
    func testOmniStaleDoneDoesNotMakeNewUserTurnIdle() throws {
        var machine = try prepared(); try begin(&machine)
        _ = try machine.receive(event("input_audio_buffer.speech_started"))
        _ = try machine.receive(event("response.done", ["response": ["id": "r1", "status": "cancelled"]]))
        XCTAssertTrue(machine.turnInProgress)
        try begin(&machine, "r2")
        _ = try machine.receive(event("response.done", ["response": ["id": "r2", "status": "completed"]]))
        XCTAssertFalse(machine.turnInProgress)
    }
    func testOmniResponseWithoutVADStillBlocksNavigationAndResetClearsBusy() throws {
        var machine = try prepared(); try begin(&machine)
        XCTAssertTrue(machine.turnInProgress)
        machine = OmniProtocol()
        _ = try machine.receive(event("input_audio_buffer.speech_started"))
        XCTAssertFalse(machine.turnInProgress); XCTAssertFalse(machine.ready)
    }
    private func event(_ type: String, _ fields: [String: Any] = [:]) throws -> Data {
        var value = fields; value["type"] = type
        return Data(try OmniProtocol.json(value).utf8)
    }
    private func prepared() throws -> OmniProtocol {
        var machine = OmniProtocol()
        _ = try machine.receive(event("session.created"))
        _ = try machine.receive(event("session.updated"))
        return machine
    }
    private func begin(_ machine: inout OmniProtocol, _ id: String = "r1") throws {
        _ = try machine.receive(event("response.created", ["response": ["id": id]]))
    }
    private func audio(_ id: String, _ pcm: Data = Data([0, 0, 255, 127])) throws -> Data {
        try event("response.audio.delta", ["response_id": id, "delta": pcm.base64EncodedString()])
    }

    func testOmniConfigurationMatchesPCMContractWithoutToolsOrAutomaticGreeting() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try OmniProtocol.sessionUpdate().utf8)) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "session.update")
        let session = try XCTUnwrap(object["session"] as? [String: Any])
        let audio = try XCTUnwrap(session["audio"] as? [String: Any])
        let input = try XCTUnwrap(audio["input"] as? [String: Any])
        let format = try XCTUnwrap(input["format"] as? [String: Any])
        XCTAssertEqual(session["modalities"] as? [String], ["text"])
        XCTAssertNil(audio["output"])
        XCTAssertEqual(format["sample_rate"] as? Int, 16_000)
        XCTAssertEqual(format["sample_format"] as? String, "s16le")
        XCTAssertEqual(format["channels"] as? Int, 1)
        XCTAssertEqual((session["input_audio_transcription"] as? [String: Any])?["language"] as? String, "ko")
        let turnDetection = try XCTUnwrap(session["turn_detection"] as? [String: Any])
        XCTAssertEqual(turnDetection["type"] as? String, "server_vad")
        XCTAssertEqual(turnDetection["threshold"] as? Double, 0.2)
        XCTAssertEqual(turnDetection["prefix_padding_ms"] as? Int, 500)
        XCTAssertEqual(turnDetection["silence_duration_ms"] as? Int, 500)
        XCTAssertEqual((session["tools"] as? [Any])?.count, 0)
        XCTAssertNil(session["native_search"])
        var machine = OmniProtocol()
        let initial = try machine.receive(event("session.created"))
        XCTAssertEqual(initial, [.send(try OmniProtocol.sessionUpdate())])
    }

    func testOmniReadinessRequiresCreatedThenAcknowledgementAndIsIdempotent() throws {
        var machine = OmniProtocol()
        XCTAssertEqual(try machine.receive(event("session.updated")), [])
        XCTAssertFalse(machine.ready)
        XCTAssertEqual(try machine.receive(event("session.created")).count, 1)
        XCTAssertFalse(machine.ready)
        XCTAssertEqual(try machine.receive(event("session.created")), [])
        XCTAssertEqual(try machine.receive(event("session.updated")), [.ready])
        XCTAssertTrue(machine.ready)
        XCTAssertEqual(try machine.receive(event("session.updated")), [])
    }

    func testOmniDropsOutputBeforeAcknowledgement() throws {
        var machine = OmniProtocol()
        try begin(&machine)
        XCTAssertEqual(try machine.receive(audio("r1")), [])
        _ = try machine.receive(event("session.created"))
        XCTAssertEqual(try machine.receive(audio("r1")), [])
    }

    func testOmniMicrophonePayloadRejectsEmptyOddAndOversizedFrames() throws {
        for bytes in [Data(), Data([1]), Data(count: 3_202)] {
            XCTAssertThrowsError(try OmniProtocol.appendAudio(bytes)) { XCTAssertEqual($0 as? VoiceFailure, .invalidProtocol) }
        }
        let pcm = Data(repeating: 42, count: 3_200)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try OmniProtocol.appendAudio(pcm).utf8)) as? [String: String])
        XCTAssertEqual(object["type"], "input_audio_buffer.append")
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(object["audio"])), pcm)
    }

    func testOmniAudioBelongsOnlyToActiveResponseAndCannotReplayAfterCompletion() throws {
        var machine = try prepared(); try begin(&machine)
        let pcm = Data([0, 0, 255, 127])
        XCTAssertEqual(try machine.receive(audio("other")), [])
XCTAssertEqual(try machine.receive(audio("r1", pcm)), [.audio(responseID: "r1", pcm: pcm)])
        XCTAssertEqual(try machine.receive(event("response.done", ["response": ["id": "r1", "status": "completed"]])), [.responseEnded("r1")])
        try begin(&machine) // Duplicate response must not re-open its stream.
        XCTAssertEqual(try machine.receive(audio("r1")), [])
    }

    func testOmniStaleDoneCannotCloseCurrentResponse() throws {
        var machine = try prepared(); try begin(&machine, "new")
        XCTAssertEqual(try machine.receive(event("response.done", ["response": ["id": "old", "status": "completed"]])), [])
XCTAssertEqual(try machine.receive(audio("new")).count, 1)
    }

    func testOmniRejectsOverlappingNewResponseButAcceptsDuplicateCreated() throws {
        var machine = try prepared(); try begin(&machine)
        XCTAssertNoThrow(try begin(&machine))
        XCTAssertThrowsError(try begin(&machine, "r2")) { XCTAssertEqual($0 as? VoiceFailure, .invalidProtocol) }
    }

    func testOmniBargeInFlushesPlaybackAndIgnoresOldResponseEvents() throws {
        var machine = try prepared(); try begin(&machine)
        XCTAssertEqual(try machine.receive(event("input_audio_buffer.speech_started")), [.interruptOutput, .speechStarted])
        XCTAssertEqual(try machine.receive(audio("r1")), [])
        XCTAssertEqual(try machine.receive(event("response.audio_transcript.delta", ["response_id": "r1", "delta": "늦은 자막"])), [])
        try begin(&machine, "r2")
XCTAssertEqual(try machine.receive(audio("r2")).count, 1)
        XCTAssertEqual(try machine.receive(event("input_audio_buffer.speech_started")), [.interruptOutput, .speechStarted])
        XCTAssertEqual(try machine.receive(audio("r2")), [])
        try begin(&machine, "r3")
XCTAssertEqual(try machine.receive(audio("r3")).count, 1)
    }

    func testOmniTranscriptAccumulatesReconcilesAndRejectsExcess() throws {
        var machine = try prepared(); try begin(&machine)
        XCTAssertEqual(try machine.receive(event("response.audio_transcript.delta", ["response_id": "r1", "delta": "안녕"])), [.outputText(id: "r1", text: "안녕")])
        XCTAssertEqual(try machine.receive(event("response.audio_transcript.delta", ["response_id": "r1", "delta": "하세요"])), [.outputText(id: "r1", text: "안녕하세요")])
        XCTAssertEqual(try machine.receive(event("response.audio_transcript.done", ["response_id": "r1", "transcript": "안녕하세요."])), [.outputText(id: "r1", text: "안녕하세요.")])
        XCTAssertThrowsError(try machine.receive(event("response.text.delta", ["response_id": "r1", "delta": String(repeating: "가", count: 12_000)])))
        // Combining marks can occupy one Character but arbitrarily many bytes.
        XCTAssertThrowsError(try machine.receive(event("response.text.delta", ["response_id": "r1", "delta": String(repeating: "\u{0301}", count: 24_001)])))
    }

func testOmniDisplayedAnswerFollowsSpokenTranscriptAcrossItems() throws {
var machine = try prepared(); try begin(&machine)
XCTAssertEqual(try machine.receive(event("response.text.delta", ["response_id": "r1", "delta": "다른 답변"])), [.outputText(id: "r1", text: "다른 답변")])
XCTAssertEqual(try machine.receive(event("response.audio_transcript.delta", ["response_id": "r1", "item_id": "a1", "delta": "실제 "])), [.outputText(id: "r1", text: "실제 ")])
XCTAssertEqual(try machine.receive(event("response.text.done", ["response_id": "r1", "text": "다른 답변입니다."])), [])
XCTAssertEqual(try machine.receive(event("response.audio_transcript.done", ["response_id": "r1", "item_id": "a1", "transcript": "실제 "])), [.outputText(id: "r1", text: "실제 ")])
XCTAssertEqual(try machine.receive(event("response.audio_transcript.delta", ["response_id": "r1", "item_id": "a2", "delta": "답변입니다."])), [.outputText(id: "r1", text: "실제 답변입니다.")])
}
func testOmniFailedResponseIsNotTreatedAsCompletion() throws {
        var machine = try prepared(); try begin(&machine)
        XCTAssertThrowsError(try machine.receive(event("response.done", ["response": ["id": "r1", "status": "failed"]]))) {
            XCTAssertEqual($0 as? VoiceFailure, .invalidProtocol)
        }
    }

func testOmniRejectsMalformedAudioAndOversizedInboundMessage() throws {
        for delta in ["!invalid!", Data([1]).base64EncodedString(), Data(count: 48_002).base64EncodedString()] {
            var machine = try prepared(); try begin(&machine)
XCTAssertThrowsError(try machine.receive(event("response.audio.delta", ["response_id": "r1", "delta": delta])))
        }
        var machine = try prepared()
        XCTAssertThrowsError(try machine.receive(Data(repeating: 32, count: 262_145)))
        XCTAssertThrowsError(try machine.receive(Data("{".utf8)))
    }

    func testOmniInputCaptionsRequireBoundedIdentityAndText() throws {
        var machine = try prepared()
        XCTAssertEqual(try machine.receive(event("conversation.item.input_audio_transcription.completed", ["item_id": "stale", "transcript": "이전 질문"])), [])
        _ = try machine.receive(event("input_audio_buffer.speech_started", ["item_id": "u1"]))
        XCTAssertEqual(try machine.receive(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "질문"])), [.inputText(id: "u1", text: "질문")])
        for id in ["", String(repeating: "가", count: 86)] {
            XCTAssertThrowsError(try machine.receive(event("conversation.item.input_audio_transcription.completed", ["item_id": id, "transcript": "질문"])))
        }
        XCTAssertThrowsError(try machine.receive(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": String(repeating: "a", count: 12_001)])))
    }

    func testVoiceQueueUsesUTF8BudgetAndPreservesFIFOAfterRejectedAppend() throws {
        var queue = VoiceSendQueue(limit: 7)
        try queue.append("가"); try queue.append("abcd")
        XCTAssertEqual(queue.byteCount, 7)
        XCTAssertThrowsError(try queue.append("x")) { XCTAssertEqual($0 as? VoiceFailure, .overloaded) }
        XCTAssertEqual(queue.first, "가")
        queue.removeFirst(); XCTAssertEqual(queue.first, "abcd"); XCTAssertEqual(queue.byteCount, 4)
        queue.removeFirst(); queue.removeFirst()
        XCTAssertNil(queue.first); XCTAssertEqual(queue.byteCount, 0)
        try queue.append("새")
        XCTAssertEqual(queue.first, "새")
    }

    func testVoiceQueueHasMessageCountBoundEvenForTinyPayloads() throws {
        var queue = VoiceSendQueue()
        for _ in 0..<64 { try queue.append("x") }
        XCTAssertThrowsError(try queue.append("x")) { XCTAssertEqual($0 as? VoiceFailure, .overloaded) }
        XCTAssertEqual(queue.byteCount, 64)
        queue.removeFirst(); XCTAssertNoThrow(try queue.append("y"))
    }

    func testVoiceQueueAllowsTranslationSizedBackpressureWindow() throws {
        var queue = VoiceSendQueue(limit: 1_000_000, messageLimit: 256)
        for _ in 0..<200 { try queue.append(String(repeating: "x", count: 4_000)) }
        XCTAssertEqual(queue.byteCount, 800_000)
        XCTAssertNoThrow(try queue.append("recent frame"))
        XCTAssertThrowsError(try queue.append(String(repeating: "x", count: 220_000))) {
            XCTAssertEqual($0 as? VoiceFailure, .overloaded)
        }
    }

    func testOmniUnknownEventsCannotExecuteToolsAndProviderErrorsAreSanitized() throws {
        var machine = try prepared()
        XCTAssertEqual(try machine.receive(event("response.function_call_arguments.done", ["name": "external_action", "arguments": "{}"])), [])
        XCTAssertThrowsError(try machine.receive(event("error", ["error": ["message": "synthetic provider body"]]))) {
            XCTAssertEqual($0 as? VoiceFailure, .invalidProtocol)
            XCTAssertFalse(String(describing: $0).contains("synthetic provider body"))
        }
    }
    func testStandardTranscriptDeltasAppearBeforeFinalText() throws {
        var machine = try prepared()
        _ = try machine.receive(event("input_audio_buffer.speech_started", ["item_id": "spoken-1"]))
        XCTAssertEqual(try machine.receive(event("conversation.item.input_audio_transcription.delta",
            ["item_id": "spoken-1", "delta": "부산동 "])),
            [.inputDraft(id: "spoken-1", text: "부산동 ")])
        XCTAssertEqual(try machine.receive(event("conversation.item.input_audio_transcription.delta",
            ["item_id": "spoken-1", "delta": "체육관"])),
            [.inputDraft(id: "spoken-1", text: "부산동 체육관")])
        XCTAssertEqual(try machine.receive(event("conversation.item.input_audio_transcription.completed",
            ["item_id": "spoken-1", "transcript": "부산동 체육관"])),
            [.inputText(id: "spoken-1", text: "부산동 체육관")])
    }
    func testInterimTranscriptIsDisplayedAndFinalTranscriptReplacesIt() throws {
        var machine = try prepared()
        _ = try machine.receive(event("input_audio_buffer.speech_started", ["item_id": "item-1"]))
        XCTAssertEqual(try machine.receive(event("conversation.item.input_audio_transcription.delta",
            ["item_id": "item-1", "text": "", "stash": "오늘 저녁"])),
            [.inputDraft(id: "item-1", text: "오늘 저녁")])
        XCTAssertEqual(try machine.receive(event("conversation.item.input_audio_transcription.delta",
            ["item_id": "item-1", "text": "오늘 ", "stash": "저녁 메뉴 추천해 줘"])),
            [.inputDraft(id: "item-1", text: "오늘 저녁 메뉴 추천해 줘")])
        XCTAssertEqual(try machine.receive(event("conversation.item.input_audio_transcription.completed",
            ["item_id": "item-1", "transcript": "오늘 저녁 메뉴 추천해 줘."])),
            [.inputText(id: "item-1", text: "오늘 저녁 메뉴 추천해 줘.")])
        XCTAssertEqual(try machine.receive(event("conversation.item.input_audio_transcription.delta",
            ["item_id": "item-1", "text": "늦은 ", "stash": "초안"])), [])
    }
}
