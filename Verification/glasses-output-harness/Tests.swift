import XCTest
import AVFoundation
import TanosiCore
@testable import GlassesOutputHarness

@MainActor final class GlassesOutputTests:XCTestCase {
    func testGlassesLiftFreezesUntilExplicitNextResponse() async throws {
        AVAudioSession.sharedInstance().reset();var enabled=true
        let output=ConversationGlassesOutput(speechEnhancementEnabled:{enabled});try await start(output)
        try output.play(Data([0xe8,3]));XCTAssertEqual(player.buffers.last!.floatChannelData![0][0],Float(1687)/32768)
        enabled=false;try output.play(Data([0xe8,3]))
        XCTAssertEqual(player.buffers.last!.floatChannelData![0][0],Float(1687)/32768)
        output.interruptOutput();output.beginResponse();try output.play(Data([0xe8,3]))
        XCTAssertEqual(player.buffers.last!.floatChannelData![0][0],Float(1000)/32768)
        XCTAssertTrue(output.stop())
    }
    func testTextPhonePlaybackNeverReadsGlassesEnhancement() async throws {
        let native=AVAudioSession.sharedInstance();native.reset();native.currentRoute.outputs=[.init(uid:"phone",portType:.builtInSpeaker)]
        var reads=0;let output=ConversationGlassesOutput(speechEnhancementEnabled:{reads+=1;return true})
        try await output.startPhone(onFailure:{_ in});output.beginResponse();try output.play(Data([0xe8,3]))
        XCTAssertEqual(reads,0);XCTAssertEqual(player.buffers.last!.floatChannelData![0][0],Float(1000)/32768)
        XCTAssertTrue(output.stop())
    }
    private func setup()->(ConversationGlassesOutput,AVAudioSession){let native=AVAudioSession.sharedInstance();native.reset();return (ConversationGlassesOutput(),native)}
    private func start(_ output:ConversationGlassesOutput) async throws {try await output.start(outputUID:"glasses",onFailure:{_ in})}
    private func wait(_ ready:()->Bool) async {for _ in 0..<1000 {if ready(){return};try? await Task.sleep(nanoseconds:1_000_000)};XCTFail("Missing checkpoint")}
    private var player:AVAudioPlayerNode {AVAudioPlayerNode.created.last!}
    func testExactA2DPRouteStartsPlaybackWithoutPhoneCaptureOrPermission() async throws {
        let (output,native)=setup();try await start(output)
        XCTAssertEqual(native.categories,[.playback]);XCTAssertEqual(native.permissionRequests,0)
        XCTAssertTrue(AVAudioEngine.created.allSatisfy{!$0.inputNode.hasTap});XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(output.stop());XCTAssertFalse(native.active)
    }
    func testPCM16ConversionAndActualCompletionReturnsByteBudget() async throws {
        let (output,_)=setup();try await start(output);try output.play(Data([0,128,0,0,255,127]))
        XCTAssertEqual(output.inputResumeAfter,.infinity)
        let buffer=player.buffers[0];XCTAssertEqual(buffer.frameLength,3)
        XCTAssertEqual(buffer.floatChannelData![0][0],-1);XCTAssertEqual(buffer.floatChannelData![0][1],0)
        XCTAssertEqual(buffer.floatChannelData![0][2],Float(32767)/32768);XCTAssertEqual(output.availablePlaybackBytes,191994)
        let completedAt=ProcessInfo.processInfo.systemUptime
        player.complete(0);await wait{!output.isPlaying};XCTAssertEqual(output.availablePlaybackBytes,192000)
        XCTAssertGreaterThanOrEqual(output.inputResumeAfter,completedAt+0.2);XCTAssertTrue(output.stop());XCTAssertEqual(output.inputResumeAfter,0)
    }
    func testPlaybackHasBoundedQueueAndRejectsMalformedPackets() async throws {
        let (output,_)=setup();try await start(output)
        for data in [Data(),Data([1]),Data(repeating:0,count:48002)] {XCTAssertThrowsError(try output.play(data))}
        XCTAssertTrue(player.buffers.isEmpty)
        for _ in 0..<4 {try output.play(Data(repeating:0,count:48000))}
        XCTAssertEqual(output.availablePlaybackBytes,0);XCTAssertThrowsError(try output.play(Data([0,0]))){XCTAssertEqual($0 as? VoiceFailure,.overloaded)}
        XCTAssertTrue(output.stop())
    }
    func testInterruptionDoesNotCountOldCompletionAgainstNewPlayback() async throws {
        let (output,_)=setup();try await start(output);try output.play(Data([1,0]));let old=player
        output.interruptOutput();XCTAssertFalse(output.isPlaying);try output.play(Data([2,0,3,0]))
        old.complete(0);for _ in 0..<50 {await Task.yield()};XCTAssertEqual(output.availablePlaybackBytes,191996)
        old.complete(1);await wait{!output.isPlaying};XCTAssertTrue(output.stop())
    }
    func testDisconnectedRouteRejectsNewAudioAndStopsQueuedPlaybackWithoutPhoneFallback() async throws {
        let (output,native)=setup();var failures:[VoiceFailure]=[]
        try await output.start(outputUID:"glasses",onFailure:{failures.append($0)});try output.play(Data([1,0]))
        native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        XCTAssertThrowsError(try output.play(Data([2,0])));XCTAssertEqual(failures,[.interrupted])
        XCTAssertFalse(output.isPlaying);XCTAssertFalse(player.isPlaying);XCTAssertEqual(player.buffers.count,1)
        XCTAssertEqual(native.categories,[.playback]);XCTAssertTrue(output.stop())
    }
    func testWrongA2DPIdentityNeverStartsPlaybackAndCancellationReleasesSession() async {
        let (output,native)=setup();native.currentRoute.outputs=[.init(uid:"someone-else",portType:.bluetoothA2DP)]
        let opening=Task{try await start(output)};await wait{native.active};opening.cancel()
        do{try await opening.value;XCTFail("Cancelled route preparation")}catch{XCTAssertTrue(error is CancellationError)}
        XCTAssertFalse(native.active);XCTAssertTrue(AVAudioPlayerNode.created.allSatisfy{!$0.isPlaying});XCTAssertEqual(native.deactivationAttempts,1)
    }
    func testDeactivationFailureKeepsOwnershipAndRejectsRestart() async throws {
        let (output,native)=setup();try await start(output);native.refuseDeactivation=true
        XCTAssertFalse(output.stop());XCTAssertTrue(native.active)
        do{try await start(output);XCTFail("Still owned")}catch{XCTAssertEqual(error as? VoiceFailure,.busy)}
        native.refuseDeactivation=false;XCTAssertTrue(output.stop());try await start(output);XCTAssertTrue(output.stop())
    }
    func testActivationFailureNeverDeactivatesUnownedSession() async {
        let (output,native)=setup();native.failActivate=true
        do{try await start(output);XCTFail("Expected failure")}catch{}
        XCTAssertEqual(native.deactivationAttempts,0);XCTAssertTrue(output.stop());XCTAssertEqual(native.deactivationAttempts,0)
    }
    func testLatePlaybackCompletionAfterNewSessionIsIgnored() async throws {
        let (output,_)=setup();try await start(output);try output.play(Data([1,0]));let old=player
        XCTAssertTrue(output.stop());try await start(output);try output.play(Data([2,0,3,0]));old.complete(0)
        for _ in 0..<50 {await Task.yield()};XCTAssertEqual(output.availablePlaybackBytes,191996);XCTAssertTrue(output.stop())
    }
    func testBorrowedCueRetirementStopsDevicesButKeepsNativeSessionUntilExplicitStop() async throws {
        let (output,native)=setup();try await start(output);try output.play(Data([1,0]))
        output.stopDevicesKeepingSession();XCTAssertTrue(native.active);XCTAssertEqual(native.deactivationAttempts,0)
        XCTAssertFalse(output.isPlaying);XCTAssertFalse(player.isPlaying);XCTAssertThrowsError(try output.play(Data([1,0])))
        XCTAssertTrue(output.stop());XCTAssertFalse(native.active)
    }
    func testMultipleOutputsAreNotAcceptedAsExactGlassesRoute() async {
        let (output,native)=setup();native.currentRoute.outputs.append(.init(uid:"speaker",portType:.builtInSpeaker))
        let opening=Task{try await start(output)};await wait{native.active};opening.cancel()
        do{try await opening.value;XCTFail("Not a unique glasses route")}catch{}
        XCTAssertTrue(AVAudioPlayerNode.created.allSatisfy{!$0.isPlaying});XCTAssertFalse(native.active)
    }
    func testRouteLossNotificationStopsAlreadyQueuedPlaybackWithoutWaitingForAnotherPacket() async throws {
        let (output,native)=setup();var failures:[VoiceFailure]=[]
        try await output.start(outputUID:"glasses",onFailure:{failures.append($0)});try output.play(Data([1,0]))
        native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        let posted=Task.detached {NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil)}
        await wait{failures.count==1};await posted.value
        XCTAssertEqual(failures,[.interrupted]);XCTAssertFalse(output.isPlaying);XCTAssertFalse(player.isPlaying);XCTAssertTrue(output.stop())
    }
    func testEngineFailureAfterActivationDeactivatesOwnedSessionAndCanRetry() async throws {
        let (output,native)=setup();AVAudioEngine.failStart=true
        do{try await start(output);XCTFail("Expected engine failure")}catch{}
        XCTAssertFalse(native.active);XCTAssertEqual(native.deactivationAttempts,1)
        AVAudioEngine.failStart=false;try await start(output);XCTAssertTrue(output.stop())
    }
}

extension GlassesOutputTests {
    func testTextPhonePlaybackOnlyDoesNotRequestPermissionOrInstallTap() async throws {
        let (output,native)=setup();native.recordPermission = .denied
        native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        try await output.startPhone(onFailure:{_ in})
        XCTAssertEqual(native.categories,[.playback]);XCTAssertEqual(native.permissionRequests,0)
        XCTAssertTrue(AVAudioEngine.created.allSatisfy{!$0.inputNode.hasTap})
        try output.play(Data([2,0]));XCTAssertTrue(output.isPlaying);player.complete(0)
        await wait{!output.isPlaying};XCTAssertTrue(output.stop());XCTAssertFalse(native.active)
    }
    func testTextPhoneOutputRouteLossNeverLeaksIntoNewBluetoothDevice() async throws {
        let (output,native)=setup();native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        var failed=false;try await output.startPhone(onFailure:{_ in failed=true})
        native.currentRoute.outputs=[.init(uid:"unattributed",portType:.bluetoothA2DP)]
        XCTAssertThrowsError(try output.play(Data([2,0])));XCTAssertTrue(failed)
        XCTAssertTrue(player.buffers.isEmpty);XCTAssertTrue(output.stop())
    }
    func testTextPhoneOutputRetainsNativeSessionUntilDeactivationSucceeds() async throws {
        let (output,native)=setup();native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        try await output.startPhone(onFailure:{_ in});native.refuseDeactivation=true
        XCTAssertFalse(output.stop());XCTAssertTrue(native.active)
        do {try await output.startPhone(onFailure:{_ in});XCTFail("retirement pending")} catch {}
        native.refuseDeactivation=false;XCTAssertTrue(output.stop());XCTAssertFalse(native.active)
    }
}
