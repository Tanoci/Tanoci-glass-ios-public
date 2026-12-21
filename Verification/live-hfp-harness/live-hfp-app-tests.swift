import Foundation
import XCTest
import AVFoundation
import TanosiCore
@testable import LiveHFPAudioHarness

final class LiveHFPAudioAppTests:XCTestCase {
    @MainActor private func setup()->(GlassesLiveAudio,ActivityCoordinator,AVAudioSession) {
        AVAudioSession.shared=AVAudioSession();AVAudioEngine.latest=nil;AVAudioConverter.fail=false
        let activities=ActivityCoordinator();return (GlassesLiveAudio(activities:activities),activities,AVAudioSession.shared)
    }
    @MainActor private func settle() async { try? await Task.sleep(nanoseconds:30_000_000) }
    @MainActor private func released(_ activities:ActivityCoordinator) throws {
        let lease=try activities.acquire(.live,resources:[.microphone,.speaker]);activities.release(lease)
    }
    @MainActor func testHFPAppStartWaitsForRealPCMAndReleasesAfterClose() async throws {
        let (audio,activities,session)=setup();var ready=false;var packets=0
        let start=Task { try await audio.start { if case .pcm = $0 { packets+=1 } };ready=true }
        await settle();XCTAssertFalse(ready);XCTAssertTrue(session.active)
        XCTAssertThrowsError(try activities.acquire(.live,resources:[.microphone]))
        AVAudioEngine.latest!.inputNode.emit();try await start.value
        XCTAssertTrue(ready);XCTAssertEqual(packets,1)
        await audio.close();XCTAssertFalse(session.active);try released(activities)
    }
    @MainActor func testHFPAppNoM08NeverStartsEngine() async throws {
        let (audio,activities,session)=setup();session.availableInputs=[AVAudioSessionPortDescription("phone","iPhone",.builtInMic)]
        do { try await audio.start { _ in };XCTFail() } catch { XCTAssertEqual(error as? LiveHFPFailure,.missing) }
        XCTAssertNil(AVAudioEngine.latest);XCTAssertFalse(session.active);try released(activities)
    }
    @MainActor func testHFPAppMultipleM08InputsFailBeforeCapture() async throws {
        let (audio,activities,session)=setup();session.availableInputs?.append(AVAudioSessionPortDescription("second","M08E",.bluetoothHFP))
        do { try await audio.start { _ in };XCTFail() } catch { XCTAssertEqual(error as? LiveHFPFailure,.ambiguous) }
        XCTAssertNil(AVAudioEngine.latest);try released(activities)
    }
    @MainActor func testHFPAppCancellationWhileWaitingForPCMStopsHardware() async throws {
        let (audio,activities,session)=setup();let start=Task { try await audio.start { _ in } }
        await settle();let engine=AVAudioEngine.latest!;start.cancel()
        do { try await start.value;XCTFail() } catch {}
        XCTAssertFalse(engine.isRunning);XCTAssertNil(engine.inputNode.callback);XCTAssertFalse(session.active);try released(activities)
    }
    @MainActor func testHFPAppRouteLossPurgesPendingPCMAndFailsOnlyOnce() async throws {
        let (audio,activities,session)=setup();var packets=0;var failures=0
        let start=Task { try await audio.start { switch $0 {case .pcm:packets+=1;case .failed:failures+=1} } }
        await settle();let engine=AVAudioEngine.latest!;engine.inputNode.emit();try await start.value
        engine.inputNode.emit()
        session.currentRoute.inputs=[AVAudioSessionPortDescription("phone","iPhone",.builtInMic)]
        NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil)
        await settle();await audio.close();engine.inputNode.emit()
        XCTAssertEqual(packets,1);XCTAssertEqual(failures,1);try released(activities)
    }
    @MainActor func testHFPAppConverterFailureNeverMarksReady() async throws {
        let (audio,activities,_)=setup();var packets=0
        let start=Task { try await audio.start { if case .pcm = $0 { packets+=1 } } }
        await settle();AVAudioConverter.fail=true;AVAudioEngine.latest!.inputNode.emit()
        do { try await start.value;XCTFail() } catch {}
        XCTAssertEqual(packets,0);try released(activities)
    }
    @MainActor func testHFPAppInvalidHardwareTimestampFailsWithoutFallback() async throws {
        let (audio,activities,_)=setup();let start=Task { try await audio.start { _ in } }
        await settle();AVAudioEngine.latest!.inputNode.emit(valid:false)
        do { try await start.value;XCTFail() } catch {}
        try released(activities)
    }
    @MainActor func testHFPAppDeniedPermissionDoesNotActivateSession() async throws {
        let (audio,activities,session)=setup();session.recordPermission = .denied
        do { try await audio.start { _ in };XCTFail() } catch { XCTAssertEqual(error as? LiveHFPFailure,.permissionDenied) }
        XCTAssertEqual(session.activations,0);try released(activities)
    }
    @MainActor func testHFPAppLatePermissionAfterCloseCannotActivateAudio() async throws {
        let (audio,activities,session)=setup();session.recordPermission = .undetermined
        let start=Task { try await audio.start { _ in } };await settle();await audio.close()
        session.permissionReply?(true)
        do { try await start.value;XCTFail() } catch {}
        XCTAssertEqual(session.activations,0);try released(activities)
    }
    @MainActor func testHFPAppDeactivationFailureRetainsResourceLease() async throws {
        let (audio,activities,session)=setup();let start=Task { try await audio.start { _ in } }
        await settle();AVAudioEngine.latest!.inputNode.emit();try await start.value
        session.refuseDeactivation=true;var closed=false
        let stop=Task { await audio.close();closed=true };await settle()
        XCTAssertFalse(closed);XCTAssertThrowsError(try activities.acquire(.live,resources:[.microphone]))
        session.refuseDeactivation=false;await stop.value;XCTAssertTrue(closed);try released(activities)
    }
}
