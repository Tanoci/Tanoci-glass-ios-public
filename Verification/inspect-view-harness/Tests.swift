import Foundation
import XCTest
import TanosiCore
@testable import InspectViewHarness

@MainActor final class InspectViewTests: XCTestCase {
    private final class State {
        var available = true, locked = false
        var target: GlassesControlTarget? = .init(device:UUID(),connection:UUID())
        var events: [String] = [], permission: (@Sendable () async -> Bool)?
    }
    private let raw = Data([1,2,3,4]), jpeg = Data([255,216,3,4])
    private func make(_ s: State,
        capture: (@MainActor (GlassesControlTarget) async throws -> Data)? = nil,
        normalize: (@MainActor (Data) async throws -> Data)? = nil,
        analyze: PhoneInspectView.Analyze? = nil) -> PhoneInspectView {
        .init(available:{s.available},privacyLocked:{s.locked},target:{s.target},
            capture:capture ?? { target in XCTAssertEqual(target,s.target); s.events.append("capture"); return self.raw },
            normalize:normalize ?? { data in XCTAssertEqual(data,self.raw); s.events.append("normalize"); return self.jpeg },
            analyze:analyze ?? { data, question, permission in
                XCTAssertEqual(data,self.jpeg); XCTAssertEqual(question,"이거 뭐야?"); s.events.append("analyze"); s.permission = permission
                let allowed = await permission(); XCTAssertTrue(allowed); return try .init(text:"일부 글자가 흐릿합니다.")
            })
    }
    private func failure(_ p: PhoneInspectView, _ expected: GlassesVisualPhotoFailure) async {
        do { _ = try await p.run("이거 뭐야?"); XCTFail("unexpected success") } catch { XCTAssertEqual(error as? GlassesVisualPhotoFailure,expected) }
    }
    func testFreshCaptureThenNormalizeThenIsolatedAnalysis() async throws {
        let s = State()
        var preview: Data?
        let actual = make(s); let result = try await actual.run("이거 뭐야?", onPhoto: { preview = $0 })
        XCTAssertEqual(result.text,"일부 글자가 흐릿합니다."); XCTAssertEqual(s.events,["capture","normalize","analyze"]); XCTAssertFalse(actual.isBusy)
        XCTAssertEqual(preview,jpeg)
        let expired = await s.permission?(); XCTAssertEqual(expired,false)
    }
    func testPreflightUnavailablePrivacyAndMissingTargetDoNoIO() async {
        for expected in [GlassesVisualPhotoFailure.unavailable,.privacyLocked,.disconnected] {
            let s = State(); s.available = expected != .unavailable; s.locked = expected == .privacyLocked; if expected == .disconnected { s.target = nil }
            await failure(make(s),expected); XCTAssertTrue(s.events.isEmpty)
        }
    }
    func testWaitsForSDKConnectionBeforeFreshCapture() async throws {
        let s = State(); let target = s.target; s.target = nil
        let p = make(s)
        let task = Task { try await p.run("이거 뭐야?") }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(p.isBusy)
        s.target = target
        let result = try await task.value
        XCTAssertEqual(result.text,"일부 글자가 흐릿합니다.")
        XCTAssertEqual(s.events,["capture","normalize","analyze"])
    }
    func testCancellationDuringConnectionWaitNeverCaptures() async {
        let s = State(); s.target = nil
        let p = make(s)
        let task = Task { try await p.run("이거 뭐야?") }
        while !p.isBusy { await Task.yield() }
        p.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {} catch { XCTFail("wrong error") }
        XCTAssertTrue(s.events.isEmpty)
        XCTAssertFalse(p.isBusy)
    }
    func testReconnectToSameDeviceAfterCaptureCannotNormalizeOrSend() async {
        let s = State(); let p = make(s,capture:{ target in s.target = .init(device:target.device,connection:UUID()); return self.raw })
        await failure(p,.disconnected); XCTAssertTrue(s.events.isEmpty)
    }
    func testPrivacyLockAfterCaptureCannotNormalizeOrSend() async {
        let s = State(); let p = make(s,capture:{ _ in s.locked = true; return self.raw })
        await failure(p,.privacyLocked); XCTAssertTrue(s.events.isEmpty)
    }
    func testForegroundLossAfterNormalizationCannotSend() async {
        let s = State(); let p = make(s,normalize:{ _ in s.available = false; return self.jpeg })
        await failure(p,.unavailable); XCTAssertEqual(s.events,["capture"])
    }
    func testPrivacyLockAfterNormalizationCannotSend() async {
        let s = State(); let p = make(s,normalize:{ _ in s.locked = true; return self.jpeg })
        await failure(p,.privacyLocked); XCTAssertEqual(s.events,["capture"])
    }
    func testCaptureFailureHasNoStoredPhotoFallback() async {
        let s = State(); let p = make(s,capture:{ _ in throw GlassesVisualPhotoFailure.timeout })
        await failure(p,.timeout); XCTAssertTrue(s.events.isEmpty)
    }
    func testDecodeFailureNeverSendsOriginalBytes() async {
        let s = State(); let p = make(s,normalize:{ _ in throw GlassesVisualPhotoFailure.invalidImage })
        await failure(p,.invalidImage); XCTAssertEqual(s.events,["capture"])
    }
    func testAnalysisFailureReleasesFacadeWithoutAutomaticRecapture() async {
        let s = State(); let p = make(s,analyze:{ _,_,_ in throw VisualAnalysisFailure.provider })
        do { _ = try await p.run("이거 뭐야?"); XCTFail() } catch { XCTAssertEqual(error as? VisualAnalysisFailure,.provider) }
        XCTAssertEqual(s.events,["capture","normalize"]); XCTAssertFalse(p.isBusy)
    }
    func testResetKeepsPhysicalOwnerUntilLateCaptureRetiresThenAllowsNewRequest() async throws {
        let s = State(); var wait: CheckedContinuation<Data,Never>?, first = true
        let p = make(s,capture:{ _ in if first { first = false; return await withCheckedContinuation { wait = $0 } }; s.events.append("capture"); return self.raw })
        let task = Task { try await p.run("이거 뭐야?") }; while wait == nil { await Task.yield() }; p.cancel(); XCTAssertTrue(p.isBusy)
        await failure(p,.busy); wait?.resume(returning:raw)
        do { _ = try await task.value; XCTFail() } catch is CancellationError {} catch { XCTFail("wrong error") }
        XCTAssertTrue(s.events.isEmpty); XCTAssertFalse(p.isBusy); _ = try await p.run("이거 뭐야?"); XCTAssertEqual(s.events,["capture","normalize","analyze"])
    }
    func testCallerCancellationReachesCaptureAndWaitsForRetirement() async {
        let s = State(); var started = false, retired = false
        let p = make(s,capture:{ _ in started = true; defer { retired = true }; try await Task.sleep(nanoseconds:5_000_000_000); return self.raw })
        let task = Task { try await p.run("이거 뭐야?") }; while !started { await Task.yield() }; task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {} catch { XCTFail("wrong error") }
        XCTAssertTrue(retired); XCTAssertTrue(s.events.isEmpty); XCTAssertFalse(p.isBusy)
    }
    func testEveryAnalysisSendCanRecheckForegroundPrivacyAndConnection() async throws {
        let s = State(); let original = s.target
        let p = make(s,analyze:{ _,_,allowed in
            var value = await allowed(); XCTAssertTrue(value)
            s.available = false; value = await allowed(); XCTAssertFalse(value); s.available = true
            s.locked = true; value = await allowed(); XCTAssertFalse(value); s.locked = false
            s.target = .init(device:original!.device,connection:UUID()); value = await allowed(); XCTAssertFalse(value); s.target = original
            return try .init(text:"ok")
        }); _ = try await p.run("이거 뭐야?")
    }
    func testResetRevokesEscapedAnalysisPermissionBeforeResult() async throws {
        let s = State(); var wait: CheckedContinuation<VisualAnalysisEvidence,Never>?
        let p = make(s,analyze:{ _,_,allowed in s.permission = allowed; return await withCheckedContinuation { wait = $0 } })
        let task = Task { try await p.run("이거 뭐야?") }; while wait == nil { await Task.yield() }; p.cancel()
        let allowed = await s.permission?(); XCTAssertEqual(allowed,false); await failure(p,.busy)
        wait?.resume(returning:try .init(text:"late")); do { _ = try await task.value; XCTFail() } catch is CancellationError {} catch { XCTFail("wrong error") }
    }
    func testLastBoundaryRejectsEvidenceWhenConnectionChangesDuringAnalysis() async {
        let s = State(); let p = make(s,analyze:{ _,_,_ in s.target = nil; return try .init(text:"stale") })
        await failure(p,.disconnected); XCTAssertFalse(p.isBusy)
    }
}
