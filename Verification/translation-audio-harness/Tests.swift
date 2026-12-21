import XCTest
import AVFoundation
import TanosiCore
@testable import TranslationAudioHarness

@MainActor final class TranslationAudioTests: XCTestCase {
    private final class Socket: TranslationConnection {
        func start(configuration: TranslationConfiguration,installationID: String,
                   onEvent: @escaping @MainActor (TranslationEvent)->Void,
                   onFailure: @escaping @MainActor (VoiceFailure)->Void) async throws {onEvent(.ready)}
        func send(_ data: Data) throws {}
        func finish() async throws {}
        func cancel() {}
    }
    private final class Glasses: TranslationGlassesInput {
        func start(onPCM: @escaping @MainActor (Data)->Void,onFailure: @escaping @MainActor (VoiceFailure)->Void) async throws {}
        func stop() async {}
    }
    private func session(_ audio: TranslationAudioSession,_ activities: ActivityCoordinator) throws -> LiveTranslationSession {
        try LiveTranslationSession(partnerLanguage:"en",installationID:"synthetic",audio:audio,glasses:Glasses(),
            activities:activities,connectionFactory:{Socket()},outputTailNanoseconds:0)
    }
    private func setup() -> (TranslationAudioSession,AVAudioSession) {
        let native = AVAudioSession.sharedInstance();native.reset();TranslationPCMPlayer.releaseGate = nil
        return (TranslationAudioSession(),native)
    }
    private func start(_ audio: TranslationAudioSession) async throws {
        try await audio.start(glassesOutputUID:"glasses",onPCM:{_ in},onFailure:{_ in})
    }
    private func wait(_ condition: ()->Bool) async {
        for _ in 0..<1000 {if condition(){return};try? await Task.sleep(nanoseconds:1_000_000)}
        XCTFail("Missing checkpoint")
    }
    private func rejectedStart(_ audio: TranslationAudioSession) async {
        do {try await start(audio);XCTFail("Must retain retirement ownership")}
        catch {XCTAssertEqual(error as? VoiceFailure,.busy)}
    }
    func testSuccessfulStopClosesInputBeforeDeactivationAndCanRestart() async throws {
        let (audio,native)=setup();try await start(audio)
        XCTAssertTrue(native.active);XCTAssertTrue(AVAudioEngine.created[0].inputNode.hasTap)
        await audio.stop()
        XCTAssertFalse(native.active);XCTAssertFalse(AVAudioEngine.created[0].inputNode.hasTap);XCTAssertFalse(AVAudioEngine.created[0].isRunning)
        XCTAssertEqual(native.deactivationAttempts,1)
        try await start(audio);await audio.stop();XCTAssertEqual(native.deactivationAttempts,2)
    }
    func testDeactivationFailureKeepsStopPendingAndPreventsNewSession() async throws {
        let (audio,native)=setup();try await start(audio);native.refuseDeactivation=true;var stopped=false
        let close=Task {await audio.stop();stopped=true}
        await wait{native.deactivationAttempts>=2}
        XCTAssertFalse(stopped);XCTAssertTrue(native.active);XCTAssertFalse(AVAudioEngine.created[0].isRunning)
        await rejectedStart(audio);XCTAssertThrowsError(try audio.makeSpeaker(route:.glasses))
        native.refuseDeactivation=false;await close.value
        XCTAssertTrue(stopped);XCTAssertFalse(native.active)
        try await start(audio);await audio.stop()
    }
    func testCancelledStopCallerStillWaitsForPhysicalDeactivation() async throws {
        let (audio,native)=setup();try await start(audio);native.refuseDeactivation=true;var stopped=false
        let close=Task {await audio.stop();stopped=true}
        await wait{native.deactivationAttempts==1};close.cancel()
        await wait{native.deactivationAttempts>=2};XCTAssertFalse(stopped);await rejectedStart(audio)
        native.refuseDeactivation=false;await close.value;XCTAssertTrue(stopped);XCTAssertFalse(native.active)
    }
    func testConcurrentStopCallersShareOneRetirement() async throws {
        let (audio,native)=setup();try await start(audio);native.refuseDeactivation=true;var first=false,second=false
        let a=Task {await audio.stop();first=true};await wait{native.deactivationAttempts==1}
        let b=Task {await audio.stop();second=true}
        for _ in 0..<40 {await Task.yield()}
        XCTAssertFalse(first);XCTAssertFalse(second);XCTAssertEqual(native.deactivationAttempts,1)
        native.refuseDeactivation=false;await a.value;await b.value
        XCTAssertTrue(first&&second);XCTAssertEqual(native.deactivationAttempts,2)
        await audio.stop();XCTAssertEqual(native.deactivationAttempts,2)
    }
    func testPlayerReleaseCompletesBeforeSessionDeactivation() async throws {
        let (audio,native)=setup();try await start(audio)
        let player=try XCTUnwrap(audio.makeSpeaker(route:.glasses) as? TranslationPCMPlayer)
        var held:CheckedContinuation<Void,Never>?,stopped=false
        TranslationPCMPlayer.releaseGate={await withCheckedContinuation{held=$0}}
        let close=Task {await audio.stop();stopped=true};await wait{held != nil}
        XCTAssertEqual(player.stops,1);XCTAssertEqual(player.releases,1);XCTAssertEqual(native.deactivationAttempts,0);XCTAssertFalse(stopped)
        await rejectedStart(audio);held?.resume();held=nil;await close.value
        XCTAssertEqual(native.deactivationAttempts,1);XCTAssertTrue(stopped)
    }
    func testStartFailureAfterActivationRetainsOwnerUntilDeactivated() async throws {
        let (audio,native)=setup();AVAudioEngine.failStart=true;native.refuseDeactivation=true;var returned=false
        let opening=Task {do {try await start(audio);XCTFail("Expected engine failure")} catch {};returned=true}
        await wait{native.deactivationAttempts==1};XCTAssertTrue(native.active);XCTAssertFalse(returned);await rejectedStart(audio)
        native.refuseDeactivation=false;await opening.value
        XCTAssertTrue(returned);XCTAssertFalse(native.active);AVAudioEngine.failStart=false
        try await start(audio);await audio.stop()
    }
    func testActivationFailureDoesNotDeactivateAnotherOwnersSession() async throws {
        let (audio,native)=setup();native.failActivate=true
        do {try await start(audio);XCTFail("Expected activation failure")} catch {}
        XCTAssertEqual(native.activationAttempts,1);XCTAssertEqual(native.deactivationAttempts,0)
        await audio.stop();XCTAssertEqual(native.deactivationAttempts,0)
    }
    func testStopWhilePermissionPendingFencesLateStartWithoutDeactivation() async throws {
        let (audio,native)=setup();native.recordPermission = .undetermined;native.holdPermission=true;var returned=false
        let opening=Task {do {try await start(audio);XCTFail("Cancelled start")} catch {};returned=true}
        await wait{native.permissionReply != nil};await audio.stop()
        let reply=native.permissionReply;native.permissionReply=nil;reply?(true);await opening.value
        XCTAssertTrue(returned);XCTAssertEqual(native.activationAttempts,0);XCTAssertEqual(native.deactivationAttempts,0)
    }
    func testRealCoordinatorRetainsAudioLeaseUntilNativeAdapterRetires() async throws {
        let (audio,native)=setup(), activities=ActivityCoordinator(), owner=try session(audio,activities)
        try await owner.start(glassesOutputUID:"glasses",audible:false);XCTAssertEqual(owner.phase,.active)
        native.refuseDeactivation=true
        let close=Task {await owner.stop(drain:false)};await wait{native.deactivationAttempts==1};close.cancel()
        await wait{native.deactivationAttempts>=2}
        XCTAssertEqual(owner.phase,.stopping)
        XCTAssertThrowsError(try activities.acquire(.conversation,resources:[.microphone,.speaker]))
        native.refuseDeactivation=false;await close.value
        XCTAssertEqual(owner.phase,.closed);XCTAssertFalse(native.active)
        let replacement=try activities.acquire(.conversation,resources:[.microphone,.speaker]);activities.release(replacement)
    }
    func testRealCoordinatorFailedStartDoesNotReleaseLeaseBeforeNativeCleanup() async throws {
        let (audio,native)=setup(), activities=ActivityCoordinator(), owner=try session(audio,activities)
        AVAudioEngine.failStart=true;native.refuseDeactivation=true;var returned=false
        let opening=Task {do {try await owner.start(glassesOutputUID:"glasses",audible:false);XCTFail("Expected failure")} catch {};returned=true}
        await wait{native.deactivationAttempts>=1}
        XCTAssertFalse(returned);XCTAssertThrowsError(try activities.acquire(.conversation,resources:[.microphone,.speaker]))
        native.refuseDeactivation=false;await opening.value
        XCTAssertTrue(returned);XCTAssertEqual(owner.phase,.closed)
        let replacement=try activities.acquire(.conversation,resources:[.microphone,.speaker]);activities.release(replacement)
    }
}
