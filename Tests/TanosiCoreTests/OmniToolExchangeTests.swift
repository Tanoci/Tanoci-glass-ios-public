import Foundation
import XCTest
@testable import TanosiCore

final class OmniToolExchangeTests: XCTestCase {
    private func config(_ names: [String] = ["navigation_state"]) throws -> OmniToolConfiguration {
        try OmniToolConfiguration(declarations: JSONSerialization.data(withJSONObject: names.map {
            ["type": "function", "function": ["name": $0, "parameters": ["type": "object", "properties": [:]]]] as [String: Any]
        }), instructions: "도구 결과를 확인한 뒤 답하세요.")
    }
    private func event(_ type: String, _ fields: [String: Any] = [:]) throws -> Data {
        var value = fields; value["type"] = type; return try JSONSerialization.data(withJSONObject: value)
    }
    private func call(_ id: String = "c1", name: String = "navigation_state", args: String = "{}") -> [String: Any] {
        ["type": "function_call", "call_id": id, "name": name, "arguments": args]
    }
    private func machine() throws -> OmniProtocol {
        var value = OmniProtocol(tools: try config())
        _ = try value.receive(event("session.created")); _ = try value.receive(event("session.updated"))
        _ = try value.receive(event("response.created", ["response": ["id": "r1"]])); return value
    }
    private func append(_ value: inout OmniProtocol, _ item: [String: Any]? = nil, response: String = "r1") throws -> [OmniAction] {
        var fields = item ?? call(); fields["response_id"] = response
        return try value.receive(event("response.function_call_arguments.done", fields))
    }
    private func done(_ value: inout OmniProtocol, status: String = "completed", output: [[String: Any]] = []) throws -> [OmniAction] {
        try value.receive(event("response.done", ["response": ["id": "r1", "status": status, "output": output]]))
    }
    private func output(_ id: String = "c1", _ json: String = "{\"ok\":true}") -> OmniToolOutput { .init(callID: id, json: json) }

    func testOmniToolsDefaultAdvertisesNoFunctions() throws {
        let object = try JSONSerialization.jsonObject(with: Data(OmniProtocol.sessionUpdate().utf8)) as! [String: Any]
        XCTAssertEqual(((object["session"] as! [String: Any])["tools"] as! [Any]).count, 0)
    }
    func testOmniToolsExplicitConfigurationIsAdvertised() throws {
        var value = OmniProtocol(tools: try config())
        guard case .send(let text) = try value.receive(event("session.created")).first else { return XCTFail() }
        let session = (try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any])["session"] as! [String: Any]
        let function = (session["tools"] as! [[String: Any]]).first?["function"] as! [String: Any]
        XCTAssertEqual(function["name"] as? String, "navigation_state")
        XCTAssertEqual(session["instructions"] as? String, "도구 결과를 확인한 뒤 답하세요.")
    }
    func testOmniToolsRejectInvalidDeclarationsAndDuplicateNames() throws {
        for names in [[""], ["a.b"], ["a", "a"], Array(repeating: "a", count: 25)] { XCTAssertThrowsError(try config(names)) }
        XCTAssertThrowsError(try OmniToolConfiguration(declarations: Data("[]".utf8), instructions: "x"))
        XCTAssertThrowsError(try OmniToolConfiguration(declarations: Data("{}".utf8), instructions: "x"))
        XCTAssertThrowsError(try OmniToolConfiguration(declarations: Data("[{\"type\":\"function\",\"name\":\"flat\",\"parameters\":{\"type\":\"object\"}}]".utf8), instructions: "x"))
    }
    func testOmniToolsEnforceAndroidUTF16ConfigurationBounds() throws {
        let bytes = try config().declarations
        XCTAssertThrowsError(try OmniToolConfiguration(declarations: bytes, instructions: String(repeating: "😀", count: 8_001)))
        XCTAssertThrowsError(try OmniToolConfiguration(declarations: Data((String(repeating: " ", count: 32_001) + "[]").utf8), instructions: "x"))
    }
    func testOmniToolsHoldFinalArgumentsUntilCompletedResponse() throws {
        var value = try machine(); XCTAssertEqual(try append(&value), [.interruptOutput])
        let result = try done(&value)
        XCTAssertEqual(result, [.responseEnded("r1"), .toolCalls(responseID: "r1", calls: [.init(responseID: "r1", callID: "c1", name: "navigation_state", arguments: "{}")])])
        XCTAssertTrue(value.turnInProgress)
    }
    func testOmniToolsFinalOutputFallbackAndDuplicateFinalAreOneCall() throws {
        var value = try machine(); _ = try append(&value)
        let result = try done(&value, output: [call(), call("c2")])
        guard case .toolCalls(_, let calls) = result.last else { return XCTFail() }
        XCTAssertEqual(calls.map(\.callID), ["c1", "c2"])
    }
    func testOmniToolsIgnoreArgumentDeltas() throws {
        var value = try machine()
        XCTAssertEqual(try value.receive(event("response.function_call_arguments.delta", ["response_id": "r1", "delta": "malformed"])), [])
        XCTAssertEqual(try done(&value), [.responseEnded("r1")])
    }
    func testOmniToolsIgnoreStaleResponseArguments() throws {
        var value = try machine(); XCTAssertEqual(try append(&value, response: "old"), [])
        XCTAssertEqual(try done(&value), [.responseEnded("r1")])
    }
    func testOmniToolsRejectUndeclaredToolAndNonobjectArguments() throws {
        for item in [call(name: "send_message"), call(args: "[]"), call(args: "{} {}"), call(args: "null")] {
            var value = try machine(); XCTAssertThrowsError(try append(&value, item))
        }
    }
    func testOmniToolsRejectConflictingDuplicateCall() throws {
        var value = try machine(); _ = try append(&value)
        XCTAssertThrowsError(try append(&value, call(args: "{\"x\":1}")))
    }
    func testOmniToolsBoundArgumentsAndCalls() throws {
        var value = try machine()
        XCTAssertThrowsError(try append(&value, call(args: "{\"x\":\"" + String(repeating: "😀", count: 8_000) + "\"}")))
        for n in 0..<16 { _ = try append(&value, call("c\(n)")) }
        XCTAssertThrowsError(try append(&value, call("overflow")))
    }
    func testOmniToolsCancelAndIncompleteNeverReleaseExecutionBatch() throws {
        for status in ["cancelled", "incomplete"] {
            var value = try machine(); _ = try append(&value)
            XCTAssertEqual(try done(&value, status: status, output: [call("c2")]), [.responseEnded("r1")])
            XCTAssertFalse(value.turnInProgress)
            XCTAssertThrowsError(try value.submitToolOutputs(responseID: "r1", outputs: [output()]))
        }
    }
    func testOmniToolsInterruptionInvalidatesHeldBatchAndLateOutputs() throws {
        var value = try machine(); _ = try append(&value); _ = try done(&value)
        _ = try value.receive(event("input_audio_buffer.speech_started"))
        XCTAssertThrowsError(try value.submitToolOutputs(responseID: "r1", outputs: [output()]))
        _ = try value.receive(event("response.created", ["response": ["id": "r2"]]))
        XCTAssertThrowsError(try append(&value, response: "r2"))
    }
    func testOmniToolsAllOutputsPrecedeSingleContinuationInCallOrder() throws {
        var value = try machine(); _ = try done(&value, output: [call(), call("c2")])
        let messages = try value.submitToolOutputs(responseID: "r1", outputs: [output("c2"), output()])
        let items = try messages.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        XCTAssertEqual(items.map { $0["type"] as! String }, ["conversation.item.create", "conversation.item.create", "response.create"])
        XCTAssertEqual((items[0]["item"] as! [String: Any])["call_id"] as? String, "c1")
        XCTAssertTrue(value.turnInProgress)
        XCTAssertThrowsError(try value.submitToolOutputs(responseID: "r1", outputs: [output(), output("c2")]))
    }
    func testOmniToolsRejectPartialDuplicateAndWrongResponseWithoutConsumingBatch() throws {
        var value = try machine(); _ = try done(&value, output: [call(), call("c2")])
        for outputs in [[output()], [output(), output()], [output(), output("other")]] {
            XCTAssertThrowsError(try value.submitToolOutputs(responseID: "r1", outputs: outputs))
        }
        XCTAssertThrowsError(try value.submitToolOutputs(responseID: "other", outputs: [output(), output("c2")]))
        XCTAssertEqual(try value.submitToolOutputs(responseID: "r1", outputs: [output(), output("c2")]).count, 3)
    }
    func testOmniToolsRejectMalformedAndOversizedOutputWithoutConsumingBatch() throws {
        var value = try machine(); _ = try done(&value, output: [call()])
        for text in ["[]", "{} false", "{", "{\"x\":\"" + String(repeating: "😀", count: 8_000) + "\"}"] {
            XCTAssertThrowsError(try value.submitToolOutputs(responseID: "r1", outputs: [output("c1", text)]))
        }
        XCTAssertEqual(try value.submitToolOutputs(responseID: "r1", outputs: [output()]).count, 2)
    }
    func testOmniToolsCannotSubmitBeforeResponseDone() throws {
        var value = try machine(); _ = try append(&value)
        XCTAssertThrowsError(try value.submitToolOutputs(responseID: "r1", outputs: [output()]))
    }
    func testOmniToolsCannotStartNewResponseOverUnsettledBatch() throws {
        var value = try machine(); _ = try done(&value, output: [call()])
        XCTAssertThrowsError(try value.receive(event("response.created", ["response": ["id": "r2"]])))
    }
    func testOmniToolsContinuationAllowsNextResponseAndNormalIdle() throws {
        var value = try machine(); _ = try done(&value, output: [call()])
        _ = try value.submitToolOutputs(responseID: "r1", outputs: [output()])
        _ = try value.receive(event("response.created", ["response": ["id": "r2"]]))
        _ = try value.receive(event("response.done", ["response": ["id": "r2", "status": "completed"]]))
        XCTAssertFalse(value.turnInProgress)
    }
    func testOmniToolsNoConfigurationRejectsUnsolicitedCall() throws {
        var value = OmniProtocol(); _ = try value.receive(event("session.created")); _ = try value.receive(event("session.updated"))
        _ = try value.receive(event("response.created", ["response": ["id": "r1"]]))
        XCTAssertThrowsError(try append(&value))
    }
    func testOmniToolsWaitingBatchHasDeadlineAndCannotIdleReconnect() throws {
        var watch = ConversationLiveness()
        watch.observe(.responseStarted("r1"), now: 0); watch.observe(.responseEnded("r1"), now: 10)
        watch.observe(.toolCalls(responseID: "r1", calls: []), now: 10)
        XCTAssertFalse(watch.expectsMicrophoneFrames)
        XCTAssertFalse(watch.beginIdleRecovery(now: 20, quiet: true, playing: false, cueBusy: false, ownsResources: true))
        XCTAssertEqual(watch.poll(now: 35_010), .responseIdle)
    }
    func testOmniToolsQueueBatchAdmissionIsAtomic() throws {
        var queue = VoiceSendQueue(limit: 10); let capture = UUID()
        try queue.append("pcm", captureID: capture)
        XCTAssertThrowsError(try queue.appendBatch(["1234", "5678"]))
        XCTAssertEqual(queue.byteCount, 3); XCTAssertEqual(queue.firstCaptureID, capture)
        try queue.appendBatch(["123", "4567"]); XCTAssertEqual(queue.byteCount, 10)
        queue.removeFirst(); XCTAssertEqual(queue.first, "123"); XCTAssertNil(queue.firstCaptureID)
    }
    func testOmniToolsQueueBatchMessageLimitIsAtomic() throws {
        var queue = VoiceSendQueue()
        XCTAssertThrowsError(try queue.appendBatch(Array(repeating: "x", count: 65)))
        XCTAssertNil(queue.first)
        try queue.appendBatch(Array(repeating: "x", count: 64))
        XCTAssertThrowsError(try queue.appendBatch(["y"]))
        XCTAssertEqual(queue.byteCount, 64)
    }
}
