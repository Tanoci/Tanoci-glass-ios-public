import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainNavigationToolsTests: XCTestCase {
    private func call(_ name: String = "navigation_state", id: String = "c1", args: String = "{}") -> OmniToolCall {
        .init(responseID: "r1", callID: id, name: name, arguments: args)
    }
    private func input(_ text: String = "길 안내 종료해 줘", id: String = "u1") -> OmniToolInput { .init(itemID: id, transcript: text) }
    private func object(_ text: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any] }
    private func event(_ type: String, _ fields: [String: Any] = [:]) throws -> Data {
        var data = fields; data["type"] = type; return try JSONSerialization.data(withJSONObject: data)
    }
    private func prepared(utterance: String? = "u1", final: String? = nil) throws -> OmniProtocol {
        let tools = try MainNavigationTools(state: { "{}" }, stop: { true })
        var machine = OmniProtocol(tools: tools.configuration)
        _ = try machine.receive(event("session.created")); _ = try machine.receive(event("session.updated"))
        if let utterance { _ = try machine.receive(event("input_audio_buffer.speech_started", ["item_id": utterance])) }
        if let final { _ = try machine.receive(event("conversation.item.input_audio_transcription.completed", ["item_id": utterance ?? "unknown", "transcript": final])) }
        _ = try machine.receive(event("response.created", ["response": ["id": "r1"]]))
        _ = try machine.receive(event("response.done", ["response": ["id": "r1", "status": "completed", "output": [["type": "function_call", "call_id": "c1", "name": "stop_navigation", "arguments": "{}"]]]]))
        return machine
    }

    func testNavigationToolsOnlyAdvertiseConnectedTwoFunctions() async throws {
        let tools = try MainNavigationTools(state: { "{}" }, stop: { true })
        XCTAssertEqual(tools.configuration.names, ["navigation_state", "stop_navigation"])
    }
    func testNavigationToolsStateUsesActualPortWithoutStopping() async throws {
        var reads = 0, stops = 0
        let tools = try MainNavigationTools(state: { reads += 1; return "{\"active\":true}" }, stop: { stops += 1; return true })
        let result = try await tools.execute(calls: [call()], input: input("다음 안내가 뭐야"))
        XCTAssertEqual(try object(result[0].json)["active"] as? Bool, true); XCTAssertEqual(reads, 1); XCTAssertEqual(stops, 0)
    }
    func testNavigationToolsStopRequiresAndroidExplicitIntent() async throws {
        for text in ["그만", "길 안내 종료하지 마", "네비 끄지 않고 계속", "길 안내 말고 음악 종료", "내비 아니야 종료하지 마"] {
            var stops = 0
            let tools = try MainNavigationTools(state: { "{}" }, stop: { stops += 1; return true })
            let output = try await tools.execute(calls: [call("stop_navigation")], input: input(text))
            XCTAssertEqual(stops, 0); XCTAssertEqual(try object(output[0].json)["error"] as? String, "explicit_stop_required")
        }
        for text in ["길 안내 종료해 줘", "보행 안내 그만", "내비 중지", "네비 꺼 줘"] { XCTAssertTrue(MainNavigationTools.explicitStop(text)) }
    }
    func testNavigationToolsStopReturnsActualPortFailure() async throws {
        let tools = try MainNavigationTools(state: { "{}" }, stop: { false })
        let outputs = try await tools.execute(calls: [call("stop_navigation")], input: input())
        XCTAssertEqual(try object(outputs[0].json)["ok"] as? Bool, false)
    }
    func testNavigationToolsSameCallAndSameUtteranceCannotRepeatStop() async throws {
        var stops = 0
        let tools = try MainNavigationTools(state: { "{}" }, stop: { stops += 1; return true })
        _ = try await tools.execute(calls: [call("stop_navigation")], input: input())
        for id in ["c1", "c2"] {
            let result = try await tools.execute(calls: [call("stop_navigation", id: id)], input: input())
            XCTAssertEqual(try object(result[0].json)["error"] as? String, "duplicate")
        }
        XCTAssertEqual(stops, 1)
        _ = try await tools.execute(calls: [call("stop_navigation", id: "c3")], input: input(id: "u2"))
        XCTAssertEqual(stops, 2)
    }
    func testNavigationToolsRejectArgumentsAndUnknownToolWithoutEffects() async throws {
        var accesses = 0
        let tools = try MainNavigationTools(state: { accesses += 1; return "{}" }, stop: { accesses += 1; return true })
        for args in ["{\"extra\":true}", "[]", "{} {}"] {
            let results = try await tools.execute(calls: [call("stop_navigation", id: args, args: args)], input: input())
            XCTAssertEqual(try object(results[0].json)["error"] as? String, "invalid_arguments")
        }
        let unknown = try await tools.execute(calls: [call("create_calendar_event")], input: input())
        XCTAssertEqual(try object(unknown[0].json)["error"] as? String, "unsupported_tool"); XCTAssertEqual(accesses, 0)
    }
    func testNavigationToolsMissingAndOverlongInputNeverExecutes() async throws {
        var reads = 0
        let tools = try MainNavigationTools(state: { reads += 1; return "{}" }, stop: { true })
        for text in ["", " \n ", String(repeating: "😀", count: 2_001)] {
            do { _ = try await tools.execute(calls: [call()], input: input(text)); XCTFail() } catch {}
        }
        XCTAssertEqual(reads, 0)
    }
    func testNavigationToolsResetDuringStopDropsLateResultAndKeepsOwnerBusy() async throws {
        var pending: CheckedContinuation<Bool, Never>?
        var stops = 0
        let tools = try MainNavigationTools(state: { "{}" }, stop: {
            stops += 1; return await withCheckedContinuation { pending = $0 }
        })
        let task = Task { try await tools.execute(calls: [call("stop_navigation")], input: input()) }
        while pending == nil { await Task.yield() }
        tools.reset()
        let busy = try await tools.execute(calls: [call("stop_navigation", id: "new")], input: input(id: "new"))
        XCTAssertEqual(try object(busy[0].json)["error"] as? String, "tool_busy")
        pending?.resume(returning: true)
        do { _ = try await task.value; XCTFail() } catch is CancellationError {} catch { XCTFail() }
        XCTAssertEqual(stops, 1)
    }
    func testNavigationToolsCorrelatedFinalInputArrivesAfterToolBatch() async throws {
        var machine = try prepared()
        XCTAssertNil(machine.confirmedToolInput(responseID: "r1"))
        _ = try machine.receive(event("conversation.item.input_audio_transcription.completed", ["item_id": "old", "transcript": "길 안내 종료해 줘"]))
        XCTAssertNil(machine.confirmedToolInput(responseID: "r1"))
        _ = try machine.receive(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "길 안내 종료해 줘"]))
        XCTAssertEqual(machine.confirmedToolInput(responseID: "r1"), input())
    }
    func testNavigationToolsMissingVADIdentityCannotBorrowFinalTranscript() async throws {
        let machine = try prepared(utterance: nil, final: "길 안내 종료해 줘")
        XCTAssertNil(machine.confirmedToolInput(responseID: "r1"))
    }
    func testNavigationToolsConflictingFinalInvalidatesAuthority() async throws {
        var machine = try prepared(final: "길 안내 종료해 줘")
        XCTAssertNotNil(machine.confirmedToolInput(responseID: "r1"))
        _ = try machine.receive(event("conversation.item.input_audio_transcription.completed", ["item_id": "u1", "transcript": "길 안내 종료하지 마"]))
        XCTAssertNil(machine.confirmedToolInput(responseID: "r1"))
    }
    func testNavigationToolsNewSpeechRevokesOldResponseAuthority() async throws {
        var machine = try prepared(final: "길 안내 종료해 줘")
        _ = try machine.receive(event("input_audio_buffer.speech_started", ["item_id": "u2"]))
        XCTAssertFalse(machine.toolResponseIsCurrent("r1")); XCTAssertNil(machine.confirmedToolInput(responseID: "r1"))
    }
    func testNavigationToolsMismatchedSpeechEndAndRecognitionFailureRevokeAuthority() async throws {
        var machine = try prepared(final: "길 안내 종료해 줘")
        _ = try machine.receive(event("input_audio_buffer.speech_stopped", ["item_id": "u2"]))
        _ = try machine.receive(event("conversation.item.input_audio_transcription.completed", ["item_id": "u2", "transcript": "길 안내 종료해 줘"]))
        XCTAssertNil(machine.confirmedToolInput(responseID: "r1"))
        machine = try prepared(final: "길 안내 종료해 줘")
        _ = try machine.receive(event("conversation.item.input_audio_transcription.failed", ["item_id": "u1"]))
        XCTAssertNil(machine.confirmedToolInput(responseID: "r1"))
    }
    func testNavigationToolsRunnerWaitsForLateReferenceAndExecutesOnce() async throws {
        var confirmed: OmniToolInput?, reads = 0
        let tools = try MainNavigationTools(state: { reads += 1; return "{}" }, stop: { true })
        let task = Task { try await OmniToolBatchRunner.run(calls: [call()], executor: tools, current: { true }, input: { confirmed }, referenceWaitSeconds: 1) }
        await Task.yield(); confirmed = input("어디까지 왔어")
        let outputs = try await task.value
        XCTAssertEqual(outputs.count, 1); XCTAssertEqual(reads, 1)
    }
    func testNavigationToolsRunnerMissingReferenceReturnsFailureWithoutExecution() async throws {
        var reads = 0
        let tools = try MainNavigationTools(state: { reads += 1; return "{}" }, stop: { true })
        let results = try await OmniToolBatchRunner.run(calls: [call()], executor: tools, current: { true }, input: { nil }, referenceWaitSeconds: 0)
        XCTAssertEqual(try object(results[0].json)["error"] as? String, "unconfirmed_input"); XCTAssertEqual(reads, 0)
    }
    func testNavigationToolsRunnerStaleBatchNeverExecutes() async throws {
        var reads = 0
        let tools = try MainNavigationTools(state: { reads += 1; return "{}" }, stop: { true })
        do { _ = try await OmniToolBatchRunner.run(calls: [call()], executor: tools, current: { false }, input: { self.input() }); XCTFail() }
        catch is CancellationError {} catch { XCTFail() }
        XCTAssertEqual(reads, 0)
    }
    func testNavigationToolsRunnerCancellationDuringReferenceWaitNeverExecutes() async throws {
        var reads = 0
        let tools = try MainNavigationTools(state: { reads += 1; return "{}" }, stop: { true })
        let task = Task { try await OmniToolBatchRunner.run(calls: [call()], executor: tools, current: { true }, input: { nil }) }
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {} catch { XCTFail() }
        XCTAssertEqual(reads, 0)
    }
    func testNavigationToolsSnapshotWithoutWalkReportsIdleNoCoordinates() async throws {
        let value = try object(NavigationConversationSnapshot.json(session: nil, preparing: true, nowMilliseconds: 0))
        XCTAssertEqual(value["active"] as? Bool, false); XCTAssertEqual(value["preparing"] as? Bool, true)
        XCTAssertEqual(value["position_usable"] as? Bool, false); XCTAssertTrue(value["remaining_meters"] is NSNull)
        XCTAssertNil(value["latitude"]); XCTAssertNil(value["longitude"])
    }
    @MainActor private final class GPS: WalkingLocationTracking {
        var fix: (@MainActor (WalkingFix) -> Void)?
        func start(onFix: @escaping @MainActor (WalkingFix) -> Void, onFailure: @escaping @MainActor (NavigationFailure) -> Void) throws { fix = onFix }
        func validate() throws {}
        func stop() {}
    }
    @MainActor private final class Speaker: WalkingSpeaking {
        var onFailure: (@MainActor () -> Void)?
        func speakLatest(_ text: String, completion: @escaping @MainActor () -> Void) { completion() }
        func stop() {}
        func close() async {}
    }
    func testNavigationToolsSnapshotFreshThenStaleWithholdsDirectionsAndAddress() async throws {
        let start = try NavigationPoint(latitude: 37.5, longitude: 127)
        let end = try NavigationPoint(latitude: 37.501, longitude: 127)
        let route = NavigationRoute(mode: .walk, totalDistanceMeters: 111, totalTimeSeconds: 60,
            steps: [.init(guidance: "직진하세요.", kind: .walking, distanceMeters: 111, timeSeconds: 60,
                          points: [start, end], stops: [], vehicles: [])], landingURL: nil, transfers: nil, fareWon: nil)
        let gps = GPS(), speaker = Speaker()
        let session = WalkingGuidanceSession(route: route,
            destination: .init(id: "fixture", name: "합성 목적지", address: "비공개 주소", latitude: end.latitude, longitude: end.longitude),
            location: gps, speaker: speaker, now: { 1_000 })
        session.start(); gps.fix?(.init(point: start, accuracyMeters: 4, elapsedMilliseconds: 1_000))
        let freshText = try NavigationConversationSnapshot.json(session: session, nowMilliseconds: 1_000)
        let fresh = try object(freshText)
        XCTAssertEqual(fresh["position_usable"] as? Bool, true); XCTAssertEqual(fresh["next_instruction"] as? String, session.guidance.instruction)
        XCTAssertNotNil(fresh["next_instruction"] as? String)
        XCTAssertFalse(freshText.contains("비공개 주소")); XCTAssertFalse(freshText.contains("37.5")); XCTAssertNil(fresh["track"])
        let stale = try object(NavigationConversationSnapshot.json(session: session, nowMilliseconds: 11_001))
        XCTAssertEqual(stale["position_usable"] as? Bool, false); XCTAssertTrue(stale["next_instruction"] is NSNull)
        XCTAssertTrue(stale["remaining_meters"] is NSNull)
        session.stop(); await session.waitUntilStopped()
        let stopped = try object(NavigationConversationSnapshot.json(session: session, nowMilliseconds: 1_000))
        XCTAssertEqual(stopped["active"] as? Bool, false); XCTAssertTrue(stopped["next_instruction"] is NSNull)
    }
}
