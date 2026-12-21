import XCTest
import AVFoundation
import TanosiCore
@testable import PhotoSpeechHarness

@MainActor final class PhotoSpeechHarnessTests: XCTestCase {
    private func setup() -> (PhotoResultSpeech, PhotoSpeechSession, ActivityCoordinator) {
        AVSpeechSynthesizer.instances = []; AVSpeechSynthesisVoice.available = true
        AVAudioSession.instance = AVAudioSession()
        let adapter = PhotoResultSpeech(), owner = ActivityCoordinator()
        return (adapter, PhotoSpeechSession(port: adapter, activities: owner), owner)
    }
    private func until(_ predicate: @MainActor () -> Bool) async {
        for _ in 0..<1_000 {
            if predicate() { return }; try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(predicate())
    }
    private func synth() async -> AVSpeechSynthesizer? {
        await until { AVSpeechSynthesizer.instances.last?.phrases.isEmpty == false }
        return AVSpeechSynthesizer.instances.last
    }
    private func requireSynth() async throws -> AVSpeechSynthesizer { let value = await synth(); return try XCTUnwrap(value) }
    func testExactAdapterUsesKoreanDefaultRateAndSequentialChunks() async throws {
        let (_, session, _) = setup()
        session.speak(String(repeating: "가", count: 501))
        let engine = try await requireSynth()
        XCTAssertEqual(engine.phrases.count, 1); XCTAssertEqual(session.phase, .waiting)
        XCTAssertEqual(engine.phrases[0].voice?.language, "ko-KR")
        XCTAssertEqual(engine.phrases[0].rate, AVSpeechUtteranceDefaultSpeechRate)
        XCTAssertTrue(engine.usesApplicationAudioSession)
        XCTAssertEqual(AVAudioSession.instance.mode, .spokenAudio)
        engine.start(); XCTAssertEqual(session.phase, .speaking)
        engine.finish(); await until { engine.phrases.count == 2 }
        XCTAssertEqual(engine.phrases.map(\.speechString).joined(), String(repeating: "가", count: 501))
        engine.finish(); await until { session.phase == .finished }
        XCTAssertFalse(AVAudioSession.instance.active); XCTAssertNil(engine.delegate)
    }
    func testExactAdapterStopWaitsForPhysicalSpeakerRetirement() async throws {
        let (_, session, owner) = setup(); session.speak("답변")
        let engine = try await requireSynth(); engine.holdsStop = true
        session.stop(); try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(session.phase, .stopping)
        XCTAssertThrowsError(try owner.acquire(.records, resources: [.speaker]))
        XCTAssertTrue(AVAudioSession.instance.active)
        engine.isSpeaking = false
        await until { session.phase == .idle }
        XCTAssertFalse(AVAudioSession.instance.active)
    }
    func testExactAdapterUnexpectedCancelIsFailure() async throws {
        let (_, session, _) = setup(); session.speak("답변")
        let engine = try await requireSynth(); engine.cancel()
        await until { session.phase == .failed }
        XCTAssertEqual(session.failure, .interrupted)
    }
    func testExactAdapterMissingKoreanVoiceDoesNotActivateAudio() async {
        let (_, session, _) = setup(); AVSpeechSynthesisVoice.available = false
        session.speak("답변"); await until { session.phase == .failed }
        XCTAssertEqual(session.failure, .unavailable)
        XCTAssertTrue(AVSpeechSynthesizer.instances.isEmpty); XCTAssertFalse(AVAudioSession.instance.active)
    }
    func testExactAdapterActivationFailureRetiresDelegateAndLease() async throws {
        let (_, session, owner) = setup(); AVAudioSession.instance.failActivation = true
        session.speak("답변"); await until { session.phase == .failed }
        XCTAssertEqual(session.failure, .unavailable)
        XCTAssertNil(AVSpeechSynthesizer.instances.last?.delegate)
        let lease = try owner.acquire(.records, resources: [.speaker]); owner.release(lease)
    }
    func testExactAdapterRouteDisconnectInterruptsWithoutResuming() async throws {
        let (_, session, _) = setup(); session.speak("답변")
        _ = try await requireSynth()
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        await until { session.phase == .failed }
        XCTAssertEqual(session.failure, .interrupted); XCTAssertEqual(AVSpeechSynthesizer.instances.count, 1)
    }
    func testExactAdapterInterruptionEndDoesNotRestartSpeech() async throws {
        let (_, session, _) = setup(); session.speak("답변")
        _ = try await requireSynth()
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        await until { session.phase == .failed }
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue])
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(session.phase, .failed); XCTAssertEqual(AVSpeechSynthesizer.instances.count, 1)
    }
    func testExactAdapterMediaResetDiscardsStaleSpeakingObject() async throws {
        let (_, session, owner) = setup(); session.speak("답변")
        let engine = try await requireSynth(); engine.holdsStop = true
        AVAudioSession.instance.active = false // the OS destroyed the old session
        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        await until { session.phase == .failed }
        XCTAssertTrue(engine.isSpeaking); XCTAssertNil(engine.delegate)
        XCTAssertEqual(session.failure, .interrupted)
        let lease = try owner.acquire(.records, resources: [.speaker]); owner.release(lease)
    }
    func testExactAdapterRetriesSessionDeactivationBeforeLeaseRelease() async throws {
        let (_, session, owner) = setup(); session.speak("답변")
        let engine = try await requireSynth(); AVAudioSession.instance.deactivationFailures = 1
        engine.finish(); await until { AVAudioSession.instance.deactivationCalls == 1 }
        XCTAssertThrowsError(try owner.acquire(.records, resources: [.speaker]))
        await until { session.phase == .failed }
        XCTAssertEqual(AVAudioSession.instance.deactivationCalls, 2)
        XCTAssertFalse(AVAudioSession.instance.active)
    }
    func testExactAdapterPausedOutputStillHoldsLeaseAndStaleDelegateCannotFinishNewAnswer() async throws {
        let (adapter, session, owner) = setup(); session.speak("이전 답변")
        let old = try await requireSynth(), phrase = try XCTUnwrap(old.phrases.first)
        old.holdsStop = true; old.isSpeaking = false; old.isPaused = true
        session.speak("새 답변"); try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(AVSpeechSynthesizer.instances.count, 1)
        XCTAssertThrowsError(try owner.acquire(.records, resources: [.speaker]))
        old.isPaused = false
        await until { AVSpeechSynthesizer.instances.count == 2 }
        let current = try XCTUnwrap(AVSpeechSynthesizer.instances.last)
        adapter.speechSynthesizer(old, didFinish: phrase)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(session.phase, .waiting)
        current.finish(); await until { session.phase == .finished }
    }
}
