import XCTest
import Foundation
import AVFoundation
import TanosiCore
@testable import PhoneAudioHarness

@MainActor final class PhoneAudioTests: XCTestCase {
    func testA2DPSpeechEnhancementFreezesUntilNextResponseAndDoesNotTouchCapture() async throws {
        let native=AVAudioSession.sharedInstance();native.reset();var enabled=true
        let audio=PhoneConversationAudio(speechEnhancementEnabled:{enabled});var captured:[Data]=[]
        try await start(audio,pcm:{captured.append($0)})
        let input=Data([0xe8,3]);capture(input);await wait{!captured.isEmpty}
        XCTAssertEqual(captured,[input]);try audio.play(input)
        XCTAssertEqual(player.buffers.last!.floatChannelData![0][0],Float(1687)/32768)
        enabled=false;try audio.play(input)
        XCTAssertEqual(player.buffers.last!.floatChannelData![0][0],Float(1687)/32768)
        audio.interruptOutput();audio.beginResponse();try audio.play(input)
        XCTAssertEqual(player.buffers.last!.floatChannelData![0][0],Float(1000)/32768)
        XCTAssertTrue(audio.stop())
    }
    func testPhoneSpeakerIgnoresEnhancementPreference() async throws {
        let native=AVAudioSession.sharedInstance();native.reset();var reads=0
        let audio=PhoneConversationAudio(speechEnhancementEnabled:{reads+=1;return true})
        try await start(audio,nil);audio.beginResponse();try audio.play(Data([0xe8,3]))
        XCTAssertEqual(reads,0);XCTAssertEqual(player.buffers.last!.floatChannelData![0][0],Float(1000)/32768)
        XCTAssertTrue(audio.stop())
    }
    private func setup() -> (PhoneConversationAudio,AVAudioSession) { let native = AVAudioSession.sharedInstance();native.reset();return (PhoneConversationAudio(),native) }
    private func start(_ audio: PhoneConversationAudio,_ uid: String? = "glasses",pcm: @escaping @MainActor (Data)->Void = {_ in},fail: @escaping @MainActor (VoiceFailure)->Void = {_ in}) async throws {
        try await audio.start(outputUID:uid,onPCM:pcm,onFailure:fail)
    }
    private func wait(_ ready: ()->Bool) async { for _ in 0..<1500 { if ready() { return };try? await Task.sleep(nanoseconds:1_000_000) };XCTFail("Missing checkpoint") }
    private func ticks() async { for _ in 0..<50 { await Task.yield() } }
    private var engine: AVAudioEngine { AVAudioEngine.created.last! }
    private var player: AVAudioPlayerNode { AVAudioPlayerNode.created.last! }
    private func capture(_ data: Data, frames: UInt32 = 8192) {
        let buffer = AVAudioPCMBuffer(pcmFormat:engine.inputNode.outputFormat(forBus:0),frameCapacity:frames)!
        buffer.frameLength = frames;buffer.fixturePCM = data;engine.inputNode.callback?(buffer,AVAudioTime())
    }
    func testPhoneSpeakerUsesNormalOutputModeAndBuiltInMicrophone() async throws {
        let (audio,native)=setup();try await start(audio,nil)
        XCTAssertEqual(native.modes,[.default]);XCTAssertEqual(native.selectedOptions,[[.defaultToSpeaker,.allowBluetoothA2DP]]);XCTAssertEqual(native.overrides,[.speaker])
        XCTAssertEqual(native.currentRoute.inputs[0].uid,"phone");XCTAssertEqual(native.currentRoute.outputs[0].portType,.builtInSpeaker)
        XCTAssertTrue(engine.inputNode.hasTap);XCTAssertTrue(audio.stop());XCTAssertFalse(native.active)
    }
    func testA2DPKeepsBuiltInMicrophoneWithIndependentOutput() async throws {
        let (audio,native)=setup();try await start(audio)
        XCTAssertEqual(native.modes,[.default]);XCTAssertEqual(native.selectedOptions,[.allowBluetoothA2DP]);XCTAssertEqual(native.overrides,[.none])
        XCTAssertEqual(native.currentRoute.inputs[0].uid,"phone");XCTAssertEqual(native.currentRoute.outputs[0].uid,"glasses")
        XCTAssertTrue(engine.inputNode.hasTap);XCTAssertTrue(audio.stop())
    }
    func testPermissionDenialAndDelayedGrantDoNotActivateAudio() async throws {
        let (audio,native)=setup();native.recordPermission = .denied;let denied=await audio.requestPermission();XCTAssertFalse(denied)
        native.recordPermission = .undetermined;native.holdPermission=true;let work=Task{await audio.requestPermission()}
        await wait{native.permissionReply != nil};XCTAssertFalse(native.active);native.permissionReply?(true)
        let allowed=await work.value;XCTAssertTrue(allowed);XCTAssertEqual(native.activationAttempts,0)
    }
    func testWrongA2DPRouteCannotSilentlySelectSpeakerAndCancellationRetires() async {
        let (audio,native)=setup();native.currentRoute.outputs=[.init(uid:"different",portType:.bluetoothA2DP)]
        let work=Task{try await start(audio)};await wait{native.active};work.cancel()
        do{try await work.value;XCTFail("wrong route")}catch{}
        XCTAssertFalse(native.active);XCTAssertEqual(native.overrides,[.none]);XCTAssertFalse(AVAudioEngine.created.contains{$0.inputNode.hasTap})
    }
    func testMultipleOutputsAreRejectedBeforeCaptureStarts() async {
        let (audio,native)=setup();native.currentRoute.outputs.append(.init(uid:"speaker",portType:.builtInSpeaker))
        let work=Task{try await start(audio)};await wait{native.active};work.cancel();_ = try? await work.value
        XCTAssertFalse(AVAudioEngine.created.contains{$0.inputNode.hasTap});XCTAssertFalse(native.active)
    }
    func testInputIdentityMismatchIsNotAcceptedAsBuiltInMicrophone() async {
        let (audio,native)=setup();native.ignorePreferredInput=true;native.currentRoute.inputs=[.init(uid:"other-phone",portType:.builtInMic)]
        let work=Task{try await start(audio)};await wait{native.active};work.cancel();_ = try? await work.value
        XCTAssertFalse(AVAudioEngine.created.contains{$0.inputNode.hasTap});XCTAssertFalse(native.active)
    }
    func testRealMailboxSplitsPCMAndDropsSuppressedAndRetiredFrames() async throws {
        let (audio,_)=setup();var frames:[Data]=[];try await start(audio,pcm:{frames.append($0)})
        capture(Data(repeating:1,count:5000));await wait{frames.count==2};XCTAssertEqual(frames.map(\.count),[3200,1800])
        audio.suppressMicrophone(true);capture(Data([2,0]));await ticks();XCTAssertEqual(frames.count,2)
        audio.suppressMicrophone(false);capture(Data([3,0]));await wait{frames.count==3}
        let old=engine.inputNode.callback;XCTAssertTrue(audio.stop())
        let buffer=AVAudioPCMBuffer(pcmFormat:AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!,frameCapacity:1)!
        buffer.frameLength=1;buffer.fixturePCM=Data([4,0]);old?(buffer,AVAudioTime());await ticks();XCTAssertEqual(frames.count,3)
    }
    func testRealMailboxOverflowStopsCaptureAndCallsFailureOnce() async throws {
        let (audio,_)=setup();var failures:[VoiceFailure]=[];try await start(audio,fail:{failures.append($0)})
        for _ in 0..<12{capture(Data(repeating:0,count:3200))}
        await wait{!failures.isEmpty};XCTAssertEqual(failures,[.overloaded]);XCTAssertFalse(engine.isRunning);XCTAssertFalse(engine.inputNode.hasTap);XCTAssertTrue(audio.stop())
    }
    func testPlaybackBudgetConversionAndPhysicalCompletionEchoTail() async throws {
        let (audio,_)=setup();try await start(audio);try audio.play(Data([0,128,255,127]))
        XCTAssertEqual(player.buffers[0].floatChannelData![0][0],-1);XCTAssertEqual(player.buffers[0].floatChannelData![0][1],Float(32767)/32768)
        XCTAssertEqual(audio.inputResumeAfter,.infinity);XCTAssertEqual(audio.availablePlaybackBytes,191996)
        let when=ProcessInfo.processInfo.systemUptime;player.complete(0);await wait{!audio.isPlaying}
        XCTAssertGreaterThanOrEqual(audio.inputResumeAfter,when+0.2)
        for _ in 0..<4{try audio.play(Data(repeating:0,count:48000))};XCTAssertThrowsError(try audio.play(Data([0,0])));XCTAssertTrue(audio.stop())
    }
    func testInterruptedPlaybackCompletionCannotRetireNewQueue() async throws {
        let (audio,_)=setup();try await start(audio);try audio.play(Data([1,0]));let p=player
        audio.interruptOutput();try audio.play(Data([2,0,3,0]));p.complete(0);await ticks();XCTAssertEqual(audio.availablePlaybackBytes,191996)
        p.complete(1);await wait{!audio.isPlaying};XCTAssertTrue(audio.stop())
    }
    func testRouteLossBeforePlayStopsCaptureAndNeverQueuesOnSpeaker() async throws {
        let (audio,native)=setup();var errors:[VoiceFailure]=[];try await start(audio,fail:{errors.append($0)})
        native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        XCTAssertThrowsError(try audio.play(Data([1,0])));XCTAssertEqual(errors,[.interrupted]);XCTAssertTrue(player.buffers.isEmpty);XCTAssertFalse(engine.inputNode.hasTap);XCTAssertTrue(audio.stop())
    }
    func testRouteLossNotificationStopsAlreadyQueuedOutputAndMicrophone() async throws {
        let (audio,native)=setup();var errors:[VoiceFailure]=[];try await start(audio,fail:{errors.append($0)});try audio.play(Data([1,0]))
        native.currentRoute.outputs=[.init(uid:"different",portType:.bluetoothA2DP)]
        NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil)
        await wait{errors.count==1};XCTAssertFalse(player.isPlaying);XCTAssertFalse(engine.inputNode.hasTap);XCTAssertTrue(native.active);XCTAssertTrue(audio.stop())
    }
    func testUnchangedSetupRouteNotificationIsIgnoredButChangedFormatFails() async throws {
        let (audio,_)=setup();var errors:[VoiceFailure]=[];try await start(audio,fail:{errors.append($0)})
        NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil);await ticks();XCTAssertTrue(errors.isEmpty)
        engine.inputNode.sampleRate=44100;NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil)
        await wait{errors.count==1};XCTAssertTrue(audio.stop())
    }
    func testDeactivationFailureRetainsOwnershipAndPreventsRestart() async throws {
        let (audio,native)=setup();try await start(audio);native.refuseDeactivation=true;XCTAssertFalse(audio.stop())
        do{try await start(audio);XCTFail("still owned")}catch{}
        XCTAssertEqual(native.activationAttempts,1);XCTAssertTrue(native.active);native.refuseDeactivation=false;XCTAssertTrue(audio.stop())
    }
    func testEngineFailureRetiresAndFailedActivationDoesNotDeactivateUnownedSession() async {
        let (audio,native)=setup();AVAudioEngine.failStart=true
        do{try await start(audio);XCTFail("engine failure")}catch{}
        XCTAssertFalse(native.active);XCTAssertFalse(engine.inputNode.hasTap);XCTAssertEqual(native.deactivationAttempts,1)
        native.reset();native.failActivate=true
        do{try await start(audio);XCTFail("activation failure")}catch{}
        XCTAssertEqual(native.deactivationAttempts,0);XCTAssertTrue(audio.stop())
    }
    func testBorrowedCueRetainsSessionWhileCaptureAndPlaybackStop() async throws {
        let (audio,native)=setup();try await start(audio);try audio.play(Data([1,0]))
        audio.stopDevicesKeepingSession();XCTAssertTrue(native.active);XCTAssertFalse(engine.inputNode.hasTap);XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(audio.stop());XCTAssertFalse(native.active)
    }
    func testCancelledOldPreparationCannotDeactivateNewSession() async throws {
        let (audio,native)=setup();native.currentRoute.outputs=[.init(uid:"old-wrong",portType:.bluetoothA2DP)]
        let old=Task{try await start(audio)};await wait{native.active};old.cancel();XCTAssertTrue(audio.stop())
        native.currentRoute.outputs=[.init(uid:"glasses",portType:.bluetoothA2DP)];try await start(audio)
        do{try await old.value;XCTFail("retired start")}catch{}
        XCTAssertTrue(native.active);XCTAssertTrue(engine.isRunning);XCTAssertTrue(audio.stop())
    }
}

extension PhoneAudioTests {
    private func confirmed(_ router: ConversationAudioRouter) async throws {
        let work = Task { try await router.prepare() }; await wait { router.candidate != nil }
        router.confirmOutput(try XCTUnwrap(router.candidate).id); try await work.value
    }
    func testActualRouterAndPhoneAdapterTogetherCapturePhoneAndPlayOnAttributedA2DP() async throws {
        let (_,native)=setup();let router=ConversationAudioRouter();var packets:[Data]=[]
        try await confirmed(router);try await router.start(onPCM:{packets.append($0)},onFailure:{_ in XCTFail("unexpected failure")})
        XCTAssertEqual(router.routeLabel,"폰 마이크 · 안경 출력");XCTAssertEqual(native.currentRoute.inputs[0].uid,"phone")
        capture(Data([1,0]));await wait{packets==[Data([1,0])]};try router.play(Data([2,0]))
        XCTAssertEqual(native.currentRoute.outputs[0].uid,"glasses");XCTAssertEqual(player.buffers.count,1);XCTAssertTrue(router.stop())
    }
    func testActualRouterExplicitPhoneOutputOverridesBluetoothOnlyAfterChoice() async throws {
        let (_,native)=setup();let router=ConversationAudioRouter();let work=Task{try await router.prepare()}
        await wait{router.canChoosePhoneOutput};XCTAssertTrue(native.overrides.isEmpty);router.choosePhoneOutput();try await work.value
        try await router.start(onPCM:{_ in},onFailure:{_ in});XCTAssertEqual(native.currentRoute.outputs[0].portType,.builtInSpeaker)
        XCTAssertEqual(native.modes.last,.default);XCTAssertFalse(router.requiresEchoSuppression);XCTAssertTrue(router.stop())
    }
    func testActualRouterRouteLossSealsPhoneCaptureBeforeNotifyingOwner() async throws {
        let (_,native)=setup();let router=ConversationAudioRouter();var failures:[VoiceFailure]=[]
        try await confirmed(router);try await router.start(onPCM:{_ in},onFailure:{error in
            failures.append(error);XCTAssertFalse(self.engine.isRunning);XCTAssertFalse(self.engine.inputNode.hasTap)
        });try router.play(Data([1,0]))
        native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil)
        await wait{failures.count==1};XCTAssertFalse(router.isPlaying);XCTAssertTrue(router.stop())
    }
    func testActualRouterCancelledPhoneStartKeepsRetirementWhileDeactivationFails() async throws {
        let (_,native)=setup();let router=ConversationAudioRouter();try await confirmed(router)
        native.currentRoute.outputs=[.init(uid:"wrong",portType:.bluetoothA2DP)]
        let work=Task{try await router.start(onPCM:{_ in},onFailure:{_ in})};await wait{native.active}
        native.refuseDeactivation=true;work.cancel();XCTAssertFalse(router.stop())
        do{try await work.value;XCTFail("cancelled start")}catch{}
        XCTAssertTrue(native.active);XCTAssertFalse(router.stop());native.refuseDeactivation=false;XCTAssertTrue(router.stop())
    }
}

extension PhoneAudioTests {
    func testPhoneSpeakerNewA2DPBetweenAnswersKeepsMicButBlocksUnattributedPlayback() async throws {
        let (audio,native)=setup();var frames:[Data]=[],notices=0,errors:[VoiceFailure]=[]
        audio.onOutputAvailable={notices+=1};try await start(audio,nil,pcm:{frames.append($0)},fail:{errors.append($0)})
        native.currentRoute.outputs=[.init(uid:"new-glasses",portType:.bluetoothA2DP)]
        capture(Data([1,0]));await wait{frames==[Data([1,0])]};XCTAssertTrue(audio.outputNeedsResolution);XCTAssertEqual(notices,1)
        XCTAssertTrue(engine.inputNode.hasTap);XCTAssertTrue(errors.isEmpty)
        XCTAssertThrowsError(try audio.play(Data([2,0])));XCTAssertEqual(errors,[.interrupted]);XCTAssertTrue(player.buffers.isEmpty);XCTAssertTrue(audio.stop())
    }
    func testNativeNewOutputNotificationDefersUntilResponseAndDisappearanceBeforeBoundaryClearsCandidate() async throws {
        let (audio,native)=setup();var errors:[VoiceFailure]=[];try await start(audio,nil,fail:{errors.append($0)})
        native.currentRoute.outputs=[.init(uid:"new-glasses",portType:.bluetoothA2DP)]
        NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil);await wait{audio.outputNeedsResolution}
        XCTAssertTrue(engine.isRunning);XCTAssertTrue(errors.isEmpty)
        native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil);await wait{!audio.outputNeedsResolution}
        try audio.play(Data([1,0]));XCTAssertEqual(player.buffers.count,1);XCTAssertTrue(audio.stop())
    }
    func testNewA2DPWhilePhoneReplyIsPlayingStopsInsteadOfMovingAnswerMidstream() async throws {
        let (audio,native)=setup();var errors:[VoiceFailure]=[];try await start(audio,nil,fail:{errors.append($0)});try audio.play(Data([1,0]))
        native.currentRoute.outputs=[.init(uid:"new-glasses",portType:.bluetoothA2DP)]
        NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil);await wait{errors.count==1}
        XCTAssertFalse(audio.outputNeedsResolution);XCTAssertFalse(player.isPlaying);XCTAssertFalse(engine.isRunning);XCTAssertTrue(audio.stop())
    }
    func testActualRouterPromotesAtResponseBoundaryAndRebuildsSamePhoneInput() async throws {
        let (_,native)=setup();native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        var link=MainConversationInputLink.phone,frames:[Data]=[]
        let router=ConversationAudioRouter(link:{link});try await router.prepare();try await router.start(onPCM:{frames.append($0)},onFailure:{_ in XCTFail("failure")})
        let originalInput=native.currentRoute.inputs[0].uid,oldTap=engine.inputNode.callback
        link = .connecting;let work=Task{try await router.beginResponse()};await wait{router.choosingOutput}
        XCTAssertTrue(router.isPlaying);XCTAssertFalse(router.inputReady);XCTAssertFalse(router.canChoosePhoneOutput)
        router.choosePhoneOutput();XCTAssertTrue(router.choosingOutput)
        native.currentRoute.outputs=[.init(uid:"new-glasses",portType:.bluetoothA2DP)];router.refreshOutput();router.confirmOutput(try XCTUnwrap(router.candidate).id);try await work.value
        XCTAssertFalse(router.fromGlasses);XCTAssertEqual(native.currentRoute.inputs[0].uid,originalInput);XCTAssertTrue(router.inputReady)
        XCTAssertEqual(native.currentRoute.outputs[0].uid,"new-glasses");XCTAssertEqual(native.overrides,[.speaker,.none])
        let buffer=AVAudioPCMBuffer(pcmFormat:engine.inputNode.outputFormat(forBus:0),frameCapacity:1)!;buffer.frameLength=1;buffer.fixturePCM=Data([9,0])
        oldTap?(buffer,AVAudioTime());await ticks();XCTAssertTrue(frames.isEmpty)
        capture(Data([1,0]));await wait{frames==[Data([1,0])]};try router.play(Data([2,0]));XCTAssertTrue(router.stop())
    }
    func testActualRouterPreviouslyConfirmedGlassesOutputNeverReturnsToPhoneWhenBLEDisappears() async throws {
        let (_,native)=setup();let router=ConversationAudioRouter();try await confirmed(router);try await router.start(onPCM:{_ in},onFailure:{_ in})
        let activations=native.activationAttempts;try await router.beginResponse();XCTAssertEqual(native.activationAttempts,activations)
        native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)];try await router.beginResponse()
        XCTAssertThrowsError(try router.play(Data([1,0])));XCTAssertEqual(native.overrides,[.none]);XCTAssertTrue(router.stop())
    }
    func testActualRouterOutputPromotionWaitsForNativeRetirementAndStopDoesNotReleaseItEarly() async throws {
        let (_,native)=setup();native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        var link=MainConversationInputLink.phone;let router=ConversationAudioRouter(link:{link})
        try await router.prepare();try await router.start(onPCM:{_ in},onFailure:{_ in});link = .connecting
        native.refuseDeactivation=true;let work=Task{try await router.beginResponse()};await wait{native.deactivationAttempts>0}
        XCTAssertFalse(router.choosingOutput);XCTAssertTrue(native.active);work.cancel();XCTAssertFalse(router.stop())
        do{try await work.value;XCTFail("cancelled")}catch{}
        XCTAssertTrue(native.active);native.refuseDeactivation=false;XCTAssertTrue(router.stop())
    }
    func testActualRouterPromotionRebuildFailureCannotSelectPhoneSpeaker() async throws {
        let (_,native)=setup();native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        var link=MainConversationInputLink.phone;let router=ConversationAudioRouter(link:{link})
        try await router.prepare();try await router.start(onPCM:{_ in},onFailure:{_ in});link = .connecting
        let work=Task{try await router.beginResponse()};await wait{router.choosingOutput}
        native.currentRoute.outputs=[.init(uid:"new-glasses",portType:.bluetoothA2DP)];router.refreshOutput()
        AVAudioEngine.failStart=true;router.confirmOutput(try XCTUnwrap(router.candidate).id)
        do{try await work.value;XCTFail("engine failed")}catch{}
        XCTAssertEqual(native.overrides,[.speaker,.none]);XCTAssertFalse(native.active);XCTAssertFalse(router.inputReady);XCTAssertTrue(router.stop())
    }
}


extension PhoneAudioTests {
    func testActualRouterPendingOutputKeepsMicContinuityButForbidsBorrowedNavigationAudio() async throws {
        let (_,native)=setup();native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        let router=ConversationAudioRouter();var frames:[Data]=[]
        try await router.prepare();try await router.start(onPCM:{frames.append($0)},onFailure:{_ in XCTFail("unexpected")})
        native.currentRoute.outputs=[.init(uid:"new-glasses",portType:.bluetoothA2DP)]
        capture(Data([1,0]));await wait{frames.count==1}
        XCTAssertTrue(router.inputReady);XCTAssertFalse(router.allowsBorrowedOutput);XCTAssertFalse(router.isPlaying)
        XCTAssertEqual(router.routeLabel,"폰 마이크 · 출력 확인 대기");XCTAssertTrue(router.stop())
    }
}


extension PhoneAudioTests {
    func testActualRouterEachResponseRetiresPreviousQueueWithoutReactivatingSession() async throws {
        let (_,native)=setup();let router=ConversationAudioRouter();try await confirmed(router)
        try await router.start(onPCM:{_ in},onFailure:{_ in});try router.play(Data([1,0]));let p=player,activations=native.activationAttempts
        try await router.beginResponse();XCTAssertFalse(router.isPlaying);XCTAssertEqual(native.activationAttempts,activations)
        try router.play(Data([2,0,3,0]));p.complete(0);await ticks();XCTAssertEqual(router.availablePlaybackBytes,191996)
        p.complete(1);await wait{!router.isPlaying};XCTAssertTrue(router.stop())
    }
}

extension PhoneAudioTests {
    func testActualPhoneTapCannotStartUntilNoticeNativeReleaseAndTailComplete() async throws {
        let (_,native)=setup();let router=ConversationAudioRouter();try await confirmed(router)
        let notice=Task{await router.playStartupNotice{Data([0,0])}}
        await wait{AVAudioPlayerNode.created.last?.buffers.count==1}
        XCTAssertTrue(AVAudioEngine.created.allSatisfy{!$0.inputNode.hasTap});XCTAssertFalse(router.inputReady)
        do{try await router.start(onPCM:{_ in},onFailure:{_ in});XCTFail("Notice still owns output")}catch{}
        let noticePlayer=player;native.refuseDeactivation=true;noticePlayer.complete(0)
        let prior=native.deactivationAttempts;await wait{native.deactivationAttempts>prior}
        XCTAssertTrue(AVAudioEngine.created.allSatisfy{!$0.inputNode.hasTap});XCTAssertTrue(native.active)
        native.refuseDeactivation=false;let start=ProcessInfo.processInfo.systemUptime
        let played=await notice.value;XCTAssertTrue(played);XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime-start,0.24)
        XCTAssertFalse(native.active);var frames:[Data]=[]
        try await router.start(onPCM:{frames.append($0)},onFailure:{_ in XCTFail("capture failure")})
        XCTAssertTrue(engine.inputNode.hasTap);XCTAssertTrue(router.inputReady)
        XCTAssertEqual(native.currentRoute.inputs[0].uid,"phone");XCTAssertEqual(native.currentRoute.outputs[0].uid,"glasses")
        capture(Data([1,0]));await wait{frames==[Data([1,0])]};XCTAssertTrue(router.stop())
    }
}
