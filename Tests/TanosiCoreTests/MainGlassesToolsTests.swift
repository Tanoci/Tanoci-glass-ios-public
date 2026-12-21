import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainGlassesToolsTests: XCTestCase {
    @MainActor private final class Fixture {
        var active = true
        var state = GlassesControlSnapshot(target: .init(device: UUID(), connection: UUID()))
        var sent: [(GlassesControlTarget, GlassesControlAction)] = []
        var outcome: GlassesControlDispatch = .requested
        lazy var confirmation = DeviceActionConfirmation(available: { [unowned self] in active })
        func tools() throws -> MainGlassesTools {
            try .init(confirmation: confirmation, available: { [unowned self] in active },
                snapshot: { [unowned self] in state }, dispatch: { [unowned self] target, action in
                    sent.append((target, action)); return outcome
                })
        }
    }
    private func call(_ action: String = "photo", id: String = "c") -> OmniToolCall {
        .init(responseID: "r", callID: id, name: "control_glasses", arguments: "{\"action\":\"\(action)\"}")
    }
    private func input(_ text: String = "사진 찍어줘", id: String = "u") -> OmniToolInput { .init(itemID: id, transcript: text) }
    private func body(_ values: [OmniToolOutput]) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(values[0].json.utf8)) as! [String: Any]
    }
    private func ready(_ c: DeviceActionConfirmation) async throws -> UUID {
        for _ in 0..<10_000 { if let id = c.state?.id { return id }; await Task.yield() }
        XCTFail("missing confirmation"); throw VoiceFailure.timeout
    }
    func testNormalPhotoRequiresConfirmationAndReportsRequestOnly() async throws {
        let f = Fixture(), t = try f.tools()
        let work = Task { try await t.execute(calls: [call()], input: input()) }
        let id = try await ready(f.confirmation)
        XCTAssertTrue(f.sent.isEmpty)
        XCTAssertTrue(f.confirmation.state!.details.contains { $0.value.contains("AI로 전송하지") })
        XCTAssertFalse(f.confirmation.state!.description.contains("Qwen"))
        f.confirmation.confirm(id: id)
        let result = try body(await work.value)
        XCTAssertEqual(f.sent.count, 1); XCTAssertEqual(f.sent[0].1, .photo)
        XCTAssertEqual(result["status"] as? String, "requested")
        XCTAssertEqual(result["message"] as? String, GlassesControlAction.photo.requestedMessage)
        XCTAssertEqual((result["result"] as? [String: Any])?["hardware_completion_verified"] as? Bool, false)
    }
    func testVideoStartUsesStoredSettingsWithoutModelOptions() async throws {
        let f = Fixture(), t = try f.tools()
        let work = Task { try await t.execute(calls: [call("start_recording")], input: input("영상 촬영해줘")) }
        let id = try await ready(f.confirmation)
        XCTAssertTrue(f.confirmation.state!.details.contains { $0.value == "저장된 설정으로 녹화 시작" })
        f.confirmation.confirm(id: id)
        let result = try body(await work.value)
        XCTAssertEqual(f.sent.first?.1, .startRecording); XCTAssertEqual(result["status"] as? String, "requested")
        XCTAssertTrue((result["message"] as! String).contains("아직 확인하지"))
    }
    func testExplicitStopDispatchesEvenWhenCachedRecordingIsUnknown() async throws {
        let f = Fixture(), t = try f.tools()
        let work = Task { try await t.execute(calls: [call("stop_recording")], input: input("녹화 종료해줘")) }
        f.confirmation.confirm(id: try await ready(f.confirmation))
        let result = try body(await work.value)
        XCTAssertEqual(f.sent.first?.1, .stopRecording); XCTAssertEqual(result["status"] as? String, "requested")
    }
    func testStatusDoesNotPromptAndUnknownRecordingRemainsNull() async throws {
        let f = Fixture(), t = try f.tools()
        let result = try body(await t.execute(calls: [call("status")], input: input("안경 상태 알려줘")))
        let data = result["result"] as! [String: Any]
        XCTAssertEqual(result["status"] as? String, "completed")
        XCTAssertEqual(data["connected"] as? Bool, true); XCTAssertTrue(data["recording"] is NSNull)
        XCTAssertTrue(data["battery_percent"] is NSNull); XCTAssertEqual(Set(data.keys), ["connected", "recording", "battery_percent"])
        XCTAssertNil(f.confirmation.state); XCTAssertTrue(f.sent.isEmpty)
    }
    func testDisconnectedStatusErasesOldRecordingAndBattery() async throws {
        let f = Fixture(); f.state = .init(target: nil, recording: true, batteryPercent: 75)
        let t = try f.tools(), result = try body(await t.execute(calls: [call("status")], input: input("안경 연결됐어?")))
        let data = result["result"] as! [String: Any]
        XCTAssertEqual(data["connected"] as? Bool, false)
        XCTAssertTrue(data["recording"] is NSNull); XCTAssertTrue(data["battery_percent"] is NSNull)
    }
    func testStatusExposesOnlyValidBatteryAndObservedRecording() async throws {
        let f = Fixture(), target = f.state.target!
        for (index, battery) in [-1, 0, 100, 101].enumerated() {
            f.state = .init(target: target, recording: index.isMultiple(of: 2), batteryPercent: battery)
            let t = try f.tools(), result = try body(await t.execute(calls: [call("status")], input: input("안경 상태")))
            let data = result["result"] as! [String: Any]
            XCTAssertEqual(data["recording"] as? Bool, index.isMultiple(of: 2))
            if (0...100).contains(battery) { XCTAssertEqual(data["battery_percent"] as? Int, battery) }
            else { XCTAssertTrue(data["battery_percent"] is NSNull) }
        }
    }
    func testStatusCannotReplaceAnExplicitCapture() async throws {
        let f = Fixture(), t = try f.tools()
        let result = try body(await t.execute(calls: [call("status")], input: input()))
        XCTAssertEqual(result["status"] as? String, "explicit_action_required"); XCTAssertNil(f.confirmation.state)
    }
    func testWrongNegatedQuotedAndAnalysisRequestsDoNotCapture() async throws {
        for text in ["사진 찍지 마", "영상 촬영해줘", "사진 찍는 방법 알려줘", "'사진 찍어줘'를 번역해줘", "이 사진 설명해줘", "엄마에게 사진 찍어줘라고 문자 보내줘", "사진 3장 찍어줘", "사진 찍고 영상 촬영해줘"] {
            let f = Fixture(), t = try f.tools()
            let result = try body(await t.execute(calls: [call()], input: input(text)))
            XCTAssertEqual(result["status"] as? String, "explicit_action_required", text)
            XCTAssertTrue(f.sent.isEmpty); XCTAssertNil(f.confirmation.state)
        }
    }
    func testMalformedAndExtendedArgumentsNeverReachConfirmation() async throws {
        for args in ["{}", "[]", "{\"action\":1}", "{\"action\":\"photo\",\"action\":\"photo\"}", "{\"action\":\"photo\",\"purpose\":\"visual_analysis\"}", "{\"action\":\"start_recording\",\"seconds\":\"30\"}", "{\"action\":\"delete\"}"] {
            let f = Fixture(), t = try f.tools()
            let c = OmniToolCall(responseID: "r", callID: "c", name: "control_glasses", arguments: args)
            let result = try body(await t.execute(calls: [c], input: input()))
            XCTAssertEqual(result["status"] as? String, "invalid_request", args); XCTAssertNil(f.confirmation.state)
        }
    }
    func testUnconfirmedInputDoesNotPresentOrExecute() async throws {
        for text in ["", "  ", "사진\0찍어줘", String(repeating: "가", count: 4_001)] {
            let f = Fixture(), t = try f.tools()
            let result = try body(await t.execute(calls: [call()], input: input(text)))
            XCTAssertEqual(result["status"] as? String, "unconfirmed_input"); XCTAssertNil(f.confirmation.state)
        }
    }
    func testInvalidBatchAndIdentityThrowBeforeAnyExecution() async throws {
        let f = Fixture(), t = try f.tools()
        for (batch, utterance) in [([], input()), ([call(), call(id: "d")], input()), ([call(id: "bad id")], input()), ([call()], input(id: ""))] {
            do { _ = try await t.execute(calls: batch, input: utterance); XCTFail() } catch {}
        }
        XCTAssertTrue(f.sent.isEmpty); XCTAssertNil(f.confirmation.state)
    }
    func testDisconnectedCaptureFailsBeforePrompt() async throws {
        let f = Fixture(); f.state = .init(target: nil)
        let t = try f.tools(), result = try body(await t.execute(calls: [call()], input: input()))
        XCTAssertEqual(result["status"] as? String, "failed"); XCTAssertNil(f.confirmation.state); XCTAssertTrue(f.sent.isEmpty)
    }
    func testForegroundRequiredBeforeStatusReadOrConfirmation() async throws {
        var reads = 0
        let c = DeviceActionConfirmation(available: { false })
        let t = try MainGlassesTools(confirmation: c, available: { false }, snapshot: { reads += 1; return .init(target: nil) }, dispatch: { _, _ in XCTFail(); return .requested })
        let result = try body(await t.execute(calls: [call("status")], input: input("안경 상태")))
        XCTAssertEqual(result["status"] as? String, "foreground_required"); XCTAssertEqual(reads, 0)
    }
    func testCancellationConsumesUtteranceAndDoesNotDispatch() async throws {
        let f = Fixture(), t = try f.tools()
        let work = Task { try await t.execute(calls: [call()], input: input()) }
        f.confirmation.cancel(id: try await ready(f.confirmation))
        let result = try body(await work.value)
        let retry = try body(await t.execute(calls: [call(id: "retry")], input: input()))
        XCTAssertEqual(result["status"] as? String, "cancelled"); XCTAssertEqual(retry["status"] as? String, "duplicate")
        XCTAssertTrue(f.sent.isEmpty)
    }
    func testCallIDCannotExecuteAgainForNewUtterance() async throws {
        let f = Fixture(), t = try f.tools()
        _ = try await t.execute(calls: [call("status")], input: input("안경 상태"))
        let result = try body(await t.execute(calls: [call()], input: input(id: "different")))
        XCTAssertEqual(result["status"] as? String, "duplicate"); XCTAssertTrue(f.sent.isEmpty)
    }
    func testReconnectToSameDeviceInvalidatesOldConfirmation() async throws {
        let f = Fixture(), t = try f.tools()
        let work = Task { try await t.execute(calls: [call()], input: input()) }
        let id = try await ready(f.confirmation)
        f.state = .init(target: .init(device: f.state.target!.device, connection: UUID()))
        f.confirmation.confirm(id: id)
        let result = try body(await work.value)
        XCTAssertEqual(result["status"] as? String, "failed"); XCTAssertTrue(f.sent.isEmpty)
    }
    func testDisconnectDuringConfirmationDoesNotDispatch() async throws {
        let f = Fixture(), t = try f.tools()
        let work = Task { try await t.execute(calls: [call()], input: input()) }
        let id = try await ready(f.confirmation); f.state = .init(target: nil); f.confirmation.confirm(id: id)
        let result = try body(await work.value)
        XCTAssertEqual(result["status"] as? String, "failed"); XCTAssertTrue(f.sent.isEmpty)
    }
    func testAdapterRejectionsAndUnknownOutcomeDoNotBecomeSuccess() async throws {
        for outcome in [GlassesControlDispatch.disconnected, .busy, .privacyLocked, .settingsUnavailable, .outcomeUnknown, .unavailable] {
            let f = Fixture(); f.outcome = outcome; let t = try f.tools()
            let work = Task { try await t.execute(calls: [call()], input: input()) }
            f.confirmation.confirm(id: try await ready(f.confirmation))
            let result = try body(await work.value)
            XCTAssertEqual(result["ok"] as? Bool, false); XCTAssertNil(result["result"])
            XCTAssertEqual(result["status"] as? String, outcome.result(for: .photo).status)
            let retry = try body(await t.execute(calls: [call(id: "retry")], input: input()))
            XCTAssertEqual(retry["status"] as? String, "duplicate"); XCTAssertEqual(f.sent.count, 1)
        }
    }
    func testAdapterExceptionIsUnknownAndDoesNotLeakRawError() async throws {
        let f = Fixture()
        let t = try MainGlassesTools(confirmation: f.confirmation, available: { true }, snapshot: { f.state }, dispatch: { _, _ in throw NSError(domain: "private-sdk-data", code: 1) })
        let work = Task { try await t.execute(calls: [call()], input: input()) }
        f.confirmation.confirm(id: try await ready(f.confirmation))
        let output = try await work.value, result = try body(output)
        XCTAssertEqual(result["status"] as? String, "outcome_unknown"); XCTAssertFalse(output[0].json.contains("private-sdk-data"))
    }
    func testResetCancelsPendingConfirmation() async throws {
        let f = Fixture(), t = try f.tools()
        let work = Task { try await t.execute(calls: [call()], input: input()) }
        _ = try await ready(f.confirmation); t.reset()
        do { _ = try await work.value; XCTFail() } catch is CancellationError {}
        XCTAssertTrue(f.sent.isEmpty); XCTAssertNil(f.confirmation.state)
    }
    func testResetDuringSDKAwaitKeepsOwnerAndDropsLateReceipt() async throws {
        let f = Fixture(); var pending: CheckedContinuation<GlassesControlDispatch, Never>?
        let t = try MainGlassesTools(confirmation: f.confirmation, available: { true }, snapshot: { f.state }, dispatch: { _, _ in await withCheckedContinuation { pending = $0 } })
        let work = Task { try await t.execute(calls: [call()], input: input()) }
        f.confirmation.confirm(id: try await ready(f.confirmation))
        for _ in 0..<10_000 { if pending != nil { break }; await Task.yield() }
        XCTAssertNotNil(pending); t.reset()
        let result = try body(await t.execute(calls: [call(id: "new")], input: input(id: "new")))
        XCTAssertEqual(result["status"] as? String, "busy")
        pending?.resume(returning: .requested)
        do { _ = try await work.value; XCTFail() } catch is CancellationError {}
        let next = try body(await t.execute(calls: [call("status")], input: input("안경 상태")))
        XCTAssertEqual(next["status"] as? String, "completed")
    }
    func testTaskCancellationDoesNotInferConfirmation() async throws {
        let f = Fixture(), t = try f.tools()
        let work = Task { try await t.execute(calls: [call()], input: input()) }
        _ = try await ready(f.confirmation); work.cancel()
        do { _ = try await work.value; XCTFail() } catch is CancellationError {}
        XCTAssertTrue(f.sent.isEmpty); XCTAssertNil(f.confirmation.state)
    }
    func testConcurrentRequestCannotReplaceExistingConfirmation() async throws {
        let f = Fixture(), t = try f.tools()
        let work = Task { try await t.execute(calls: [call()], input: input()) }
        let id = try await ready(f.confirmation)
        let result = try body(await t.execute(calls: [call("stop_recording", id: "other")], input: input("녹화 종료해줘", id: "other")))
        XCTAssertEqual(result["status"] as? String, "busy"); XCTAssertEqual(f.confirmation.state?.id, id)
        f.confirmation.cancel(id: id); _ = try await work.value; XCTAssertTrue(f.sent.isEmpty)
    }
    func testSessionLimitIsBoundedAndResetAllowsNewRead() async throws {
        let f = Fixture(), t = try f.tools()
        for n in 0..<256 { _ = try await t.execute(calls: [call("status", id: "c\(n)")], input: input("안경 상태", id: "u\(n)")) }
        let limited = try body(await t.execute(calls: [call("status", id: "overflow")], input: input("안경 상태", id: "overflow")))
        XCTAssertEqual(limited["status"] as? String, "session_limit")
        t.reset(); let reset = try body(await t.execute(calls: [call("status")], input: input("안경 상태")))
        XCTAssertEqual(reset["status"] as? String, "completed")
    }
}
