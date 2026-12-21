import Foundation
import XCTest
import TanosiCore
@testable import LiveBroadcastHarness

@MainActor private final class BroadcastFixture {
    final class Settings:LiveStreamEndpointPersisting,LiveStreamKeyPersisting {
        var key:String?="test-key"
        func loadEndpoint() throws -> LiveStreamEndpointSelection { .defaultServer }
        func saveEndpoint(_ value:LiveStreamEndpointSelection) throws {}
        func readKey() throws -> String? { key }
        func writeKey(_ value:String) throws { key=value }
        func deleteKey() throws { key=nil }
    }
    let activities=ActivityCoordinator(),settings=Settings()
    var time=10.0
    var device:UUID?=UUID()
    var videos:[GlassesProtectedLiveSource]=[]
    var microphones:[GlassesLiveAudio]=[]
    var publishers:[LiveRTMPSPublisher]=[]
    var autoAck=true,holdPublisher=false
    var publisherFailures:[LivePublishFailure]=[]
    var model:LiveBroadcastModel!
    init() {
        model=LiveBroadcastModel(activities:activities,makeAudio:{ [unowned self] in
            let value=GlassesLiveAudio(activities:self.activities);self.microphones.append(value);return value
        },makePublisher:{ [unowned self] in
            let value=LiveRTMPSPublisher();value.autoAck=self.autoAck;value.holdStart=self.holdPublisher
            if !self.publisherFailures.isEmpty {value.startError=self.publisherFailures.removeFirst()}
            self.publishers.append(value);return value
        },resolveTarget:{ [unowned self] in try LiveStreamTargetStore(endpoints:self.settings,keys:self.settings).resolve() },
        now:{ [unowned self] in self.time },pollNanoseconds:1_000_000,audioRetryNanoseconds:1_000_000,networkRetryNanoseconds:1_000_000,
        videoRetryNanoseconds:[1_000_000,1_000_000,1_000_000])
        model.configure(currentDevice:{ [unowned self] in self.device },makeVideo:{ [unowned self] _,callback in
            let value=GlassesProtectedLiveSource(receive:callback);self.videos.append(value);return value
        })
    }
    func settle() async { try? await Task.sleep(nanoseconds:15_000_000) }
    func until(_ predicate: () -> Bool) async {
        for _ in 0..<200 { if predicate() { return }; try? await Task.sleep(nanoseconds:5_000_000) }
        XCTFail("Expected asynchronous state was not reached")
    }
    func waitForEnd() async {
        for _ in 0..<100 { if !model.active { return }; await settle() }
    }
    func startToAudio() async {
        model.begin(mode:.allFaces);await until { videos.last?.waiter != nil }
        videos.last!.ready();await until { microphones.last?.waiter != nil }
    }
    func feed(_ time:Double,open:Bool=true) {
        self.time=time;videos.last!.receive(.frame(ProtectedLiveFrame(open:open,time:time)));microphones.last!.pcm(time)
    }
    func startToPublish() async {
        await startToAudio()
        for step in 0...8 { feed(10+Double(step));await settle() }
        await until { model.phase == .publishing || model.phase == .failed }
    }
}
final class LiveBroadcastModelTests:XCTestCase {
    @MainActor func testVideoRecoveryRetiresMicBeforeClosingVideoAndReopening() async {
        let f=BroadcastFixture();await f.startToPublish();let audio=f.microphones[0],video=f.videos[0]
        audio.holdClose=true;video.holdClose=true;video.fail()
        await f.until {audio.closeWaiter != nil}
        XCTAssertEqual(video.closes,0);XCTAssertEqual(f.videos.count,1)
        XCTAssertTrue(f.model.publishing);XCTAssertFalse(f.model.audioReady);XCTAssertTrue(f.model.privacyBlocked)
        XCTAssertEqual(f.publishers[0].recovery.last,true);XCTAssertEqual(f.publishers[0].closes,0)
        audio.releaseClose();await f.until {video.closeWaiter != nil}
        XCTAssertEqual(f.videos.count,1);video.releaseClose()
        await f.until {f.videos.count==2 && f.videos[1].waiter != nil}
        XCTAssertEqual(f.microphones.count,1);f.videos[1].ready()
        await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        f.microphones[1].pcm(18.1);await f.until {f.model.audioReady}
        XCTAssertEqual(f.publishers.count,1);XCTAssertEqual(f.publishers[0].recovery.last,false)
        await f.model.stop()
    }
    @MainActor func testVideoRecoveryRejectsAllRetiredVideoAndAudioCallbacks() async {
        let f=BroadcastFixture();await f.startToPublish();let old=f.videos[0],mic=f.microphones[0],transport=f.publishers[0]
        old.fail();await f.until {f.videos.count==2 && f.videos[1].waiter != nil}
        f.videos[1].ready();await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        f.microphones[1].pcm(18);await f.until {f.model.audioReady}
        let frames=transport.frames,packets=transport.packets
        old.receive(.frame(ProtectedLiveFrame(open:true,time:18)));old.fail();mic.pcm(18);mic.fail(.permissionDenied)
        await f.settle();XCTAssertEqual(transport.frames,frames);XCTAssertEqual(transport.packets,packets)
        XCTAssertEqual(f.videos.count,2);XCTAssertTrue(f.model.audioReady);XCTAssertTrue(f.model.publishing)
        await f.model.stop()
    }
    @MainActor func testVideoFailureBeforePreflightDoesNotCreateRecoveryBroadcast() async {
        let f=BroadcastFixture();await f.startToAudio();f.videos[0].fail();await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.videos.count,1);XCTAssertTrue(f.publishers.isEmpty)
    }
    @MainActor func testVideoRecoveryCapsThreeReplacementsWithoutDecodedFrame() async {
        let f=BroadcastFixture();await f.startToPublish();f.videos[0].fail()
        for count in 2...4 {
            await f.until {f.videos.count==count && f.videos[count-1].waiter != nil}
            f.videos[count-1].fail()
        }
        await f.waitForEnd();XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.videos.count,4)
        XCTAssertTrue(f.videos.allSatisfy {$0.closes==1});XCTAssertEqual(f.publishers.count,1)
    }
    @MainActor func testVideoDecodedReadinessStartsFreshIncidentBudget() async {
        let f=BroadcastFixture();await f.startToPublish();f.videos[0].fail()
        await f.until {f.videos.count==2 && f.videos[1].waiter != nil};f.videos[1].fail()
        await f.until {f.videos.count==3 && f.videos[2].waiter != nil};f.videos[2].ready()
        await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil};f.microphones[1].pcm(18)
        f.videos[2].fail()
        for count in 4...6 {
            await f.until {f.videos.count==count && f.videos[count-1].waiter != nil};f.videos[count-1].fail()
        }
        await f.waitForEnd();XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.videos.count,6)
    }
    @MainActor func testVideoRecoveryIncidentTimeoutCancelsPendingReadiness() async {
        let f=BroadcastFixture();await f.startToPublish();f.videos[0].fail()
        await f.until {f.videos.count==2 && f.videos[1].waiter != nil};f.time=138
        await f.waitForEnd();XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.videos.count,2)
        XCTAssertTrue(f.model.message.contains("복구 시간"));XCTAssertEqual(f.videos[1].closes,1)
    }
    @MainActor func testVideoRecoveryCannotBypassUnconfirmedOriginalClose() async {
        let f=BroadcastFixture();await f.startToPublish();f.videos[0].confirmed=false;f.videos[0].fail()
        await f.waitForEnd();XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.videos.count,1)
        XCTAssertTrue(f.model.message.contains("종료를 확인"));XCTAssertEqual(f.microphones[0].closes,1)
    }
    @MainActor func testVideoRecoveryCannotBypassUnconfirmedReplacementClose() async {
        let f=BroadcastFixture();await f.startToPublish();f.videos[0].fail()
        await f.until {f.videos.count==2 && f.videos[1].waiter != nil}
        f.videos[1].confirmed=false;f.videos[1].fail();await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.videos.count,2)
        XCTAssertTrue(f.model.message.contains("종료를 확인"))
    }
    @MainActor func testVideoStopDuringCloseBarrierNeverOpensReplacement() async {
        let f=BroadcastFixture();await f.startToPublish();let old=f.videos[0];old.holdClose=true;old.fail()
        await f.until {old.closeWaiter != nil};let stop=Task {await f.model.stop()}
        await f.until {f.model.phase == .stopping};old.releaseClose();await stop.value;await f.settle()
        XCTAssertEqual(f.model.phase,.idle);XCTAssertEqual(f.videos.count,1);XCTAssertEqual(old.closes,1)
    }
    @MainActor func testVideoStopDuringReplacementStartupCannotResumeMic() async {
        let f=BroadcastFixture();await f.startToPublish();f.videos[0].fail()
        await f.until {f.videos.count==2 && f.videos[1].waiter != nil};let replacement=f.videos[1]
        await f.model.stop();replacement.ready();replacement.receive(.frame(ProtectedLiveFrame(open:true,time:18)))
        await f.settle();XCTAssertEqual(f.model.phase,.idle);XCTAssertEqual(f.microphones.count,1)
        XCTAssertNil(f.model.preview)
    }
    @MainActor func testVideoNewTrackerNeedsExplicitPresenterSelection() async {
        let f=BroadcastFixture();f.model.setPreview(true);await f.startToPublish();f.model.selectPrivacy(.centerPresenter)
        f.videos[0].fail();await f.until {f.videos.count==2 && f.videos[1].waiter != nil}
        f.videos[1].ready();await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        f.microphones[1].pcm(18);await f.until {f.model.audioReady};let before=f.publishers[0].frames
        f.videos[1].receive(.frame(ProtectedLiveFrame(open:true,time:18)))
        XCTAssertEqual(f.publishers[0].frames,before);XCTAssertNil(f.model.preview);XCTAssertTrue(f.model.privacyBlocked)
        XCTAssertTrue(f.model.message.contains("다시 지정"))
        f.model.selectPrivacy(.centerPresenter);f.videos[1].receive(.frame(ProtectedLiveFrame(open:true,time:18)))
        XCTAssertFalse(f.model.privacyBlocked);XCTAssertNotNil(f.model.preview);await f.model.stop()
    }
    @MainActor func testVideoAllFacesCanResumeOnlyWithFreshProtectedFrame() async {
        let f=BroadcastFixture();f.model.setPreview(true);await f.startToPublish();f.videos[0].fail()
        await f.until {f.videos.count==2 && f.videos[1].waiter != nil};f.videos[1].ready()
        await f.until {f.microphones.count==2};XCTAssertNil(f.model.preview)
        f.videos[1].receive(.frame(ProtectedLiveFrame(open:true,time:16)))
        XCTAssertNil(f.model.preview);f.videos[1].receive(.frame(ProtectedLiveFrame(open:true,time:18)))
        XCTAssertNotNil(f.model.preview);XCTAssertFalse(f.model.privacyBlocked);await f.model.stop()
    }
    @MainActor func testVideoRecoverySupersedesPendingAudioRecoveryWithoutLateMutation() async {
        let f=BroadcastFixture();await f.startToPublish();f.microphones[0].fail(.stale)
        await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil};let retiring=f.microphones[1]
        retiring.holdClose=true;f.videos[0].fail();await f.until {retiring.closeWaiter != nil}
        XCTAssertEqual(f.videos.count,1);retiring.releaseClose()
        await f.until {f.videos.count==2 && f.videos[1].waiter != nil};f.videos[1].ready()
        await f.until {f.microphones.count==3 && f.microphones[2].waiter != nil};f.microphones[2].pcm(18)
        await f.until {f.model.audioReady};retiring.fail(.permissionDenied);await f.settle()
        XCTAssertTrue(f.model.audioReady);XCTAssertTrue(f.model.publishing);XCTAssertEqual(f.microphones.count,3)
        await f.model.stop()
    }
    @MainActor func testVideoAndNetworkRecoveryCanOverlapWithoutOldFrameLeak() async {
        let f=BroadcastFixture();await f.startToPublish();f.videos[0].fail()
        await f.until {f.videos.count==2 && f.videos[1].waiter != nil}
        f.publishers[0].receive?(.failed(.connection));await f.until {f.publishers.count==2 && f.model.publishing}
        XCTAssertEqual(f.publishers[1].recovery.last,true);XCTAssertTrue(f.model.privacyBlocked)
        f.videos[0].receive(.frame(ProtectedLiveFrame(open:true,time:18)));XCTAssertEqual(f.publishers[1].frames,0)
        f.videos[1].ready();await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        f.microphones[1].pcm(18);f.videos[1].receive(.frame(ProtectedLiveFrame(open:true,time:18)))
        XCTAssertEqual(f.publishers[1].recovery.last,false);XCTAssertEqual(f.publishers[1].frames,1)
        await f.model.stop()
    }
    @MainActor func testVideoRecoveryDuringFirstHandshakeDoesNotManufactureACK() async {
        let f=BroadcastFixture();f.holdPublisher=true;await f.startToAudio()
        for step in 0...8 {f.feed(10+Double(step));await f.settle()}
        await f.until {f.publishers.first?.waiter != nil};f.videos[0].fail()
        await f.until {f.videos.count==2 && f.videos[1].waiter != nil}
        XCTAssertEqual(f.model.phase,.connecting);XCTAssertFalse(f.model.publishing)
        f.videos[1].ready();await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil};f.microphones[1].pcm(18)
        await f.settle();XCTAssertFalse(f.model.publishing);await f.model.stop()
    }
    @MainActor func testBroadcastPreviewToggleDoesNotStartHardware() async {
        let f=BroadcastFixture();f.model.setPreview(true)
        XCTAssertTrue(f.videos.isEmpty);XCTAssertNil(f.model.preview);XCTAssertEqual(f.model.phase,.idle)
    }
    @MainActor func testPreviewUsesCameraWithoutPublishingAndRetiresBeforeBroadcast() async {
        let f=BroadcastFixture();f.model.startPreview(mode:.allFaces)
    XCTAssertEqual(f.model.statusLabel,"미리보기 연결 중")
        await f.until { f.videos.first?.waiter != nil }
        f.videos[0].ready()
        f.videos[0].receive(.frame(ProtectedLiveFrame(open:true,time:10)))
        XCTAssertNotNil(f.model.preview)
    XCTAssertEqual(f.model.statusLabel,"미리보기")
        XCTAssertTrue(f.microphones.isEmpty);XCTAssertTrue(f.publishers.isEmpty)
        f.model.begin(mode:.allFaces)
        await f.until { f.videos.count == 2 && f.videos[1].waiter != nil }
        XCTAssertEqual(f.videos[0].closes,1)
        XCTAssertNil(f.model.preview)
        f.videos[1].ready()
        await f.until { f.microphones.first?.waiter != nil }
        for step in 0...8 { f.feed(10+Double(step));await f.settle() }
        await f.until { f.model.publishing }
        await f.model.stop()
    }
    @MainActor func testGlobalStopClosesPreviewWithoutStartingBroadcast() async {
        let f=BroadcastFixture();f.model.startPreview(mode:.allFaces)
        await f.until { f.videos.first?.waiter != nil }
        await f.model.stop()
        XCTAssertEqual(f.videos[0].closes,1)
        XCTAssertFalse(f.model.previewEnabled)
        XCTAssertTrue(f.microphones.isEmpty);XCTAssertTrue(f.publishers.isEmpty)
    }
    @MainActor func testStopDuringPreviewTransitionDoesNotStartBroadcast() async {
        let f=BroadcastFixture();f.model.startPreview(mode:.allFaces)
        await f.until { f.videos.first?.waiter != nil }
        f.videos[0].holdClose=true
        f.model.begin(mode:.allFaces)
        await f.until { f.videos[0].closeWaiter != nil }
        let stopping=Task { await f.model.stop() }
        await f.settle()
        f.videos[0].releaseClose()
        await stopping.value;await f.settle()
        XCTAssertEqual(f.videos.count,1)
        XCTAssertTrue(f.microphones.isEmpty);XCTAssertTrue(f.publishers.isEmpty)
    }
    @MainActor func testBroadcastMissingKeyFailsBeforeOpeningGlasses() async {
        let f=BroadcastFixture();f.settings.key=nil;f.model.begin(mode:.allFaces);await f.settle()
        XCTAssertTrue(f.videos.isEmpty);XCTAssertEqual(f.model.phase,.failed)
    }
    @MainActor func testBroadcastNoDeviceCannotStart() async {
        let f=BroadcastFixture();f.device=nil;f.model.begin(mode:.allFaces)
        XCTAssertTrue(f.videos.isEmpty);XCTAssertEqual(f.model.phase,.failed)
    }
    @MainActor func testBroadcastEightSecondsOfVideoAndPCMRequiredBeforeNetwork() async {
        let f=BroadcastFixture();await f.startToAudio()
        for step in 0...7 { f.feed(10+Double(step));await f.settle();XCTAssertTrue(f.publishers.isEmpty) }
        f.feed(18);await f.until { f.model.phase == .publishing };XCTAssertEqual(f.publishers.count,1);XCTAssertEqual(f.model.phase,.publishing)
        await f.model.stop()
    }
    @MainActor func testBroadcastPrivacyBlockedNeverOpensNetwork() async {
        let f=BroadcastFixture();await f.startToAudio()
        for step in 0...8 { f.feed(10+Double(step),open:false);await f.settle() }
        XCTAssertTrue(f.publishers.isEmpty);XCTAssertTrue(f.model.privacyBlocked)
        await f.model.stop()
    }
    @MainActor func testBroadcastPCMWithoutFreshVideoFailsPreflight() async {
        let f=BroadcastFixture();await f.startToAudio()
        f.videos.last!.receive(.frame(ProtectedLiveFrame(open:true,time:10)))
        for step in 0...8 { f.time=10+Double(step);f.microphones.last!.pcm(f.time);await f.settle() }
        await f.waitForEnd()
        XCTAssertTrue(f.publishers.isEmpty);XCTAssertEqual(f.model.phase,.failed)
    }
    @MainActor func testBroadcastExplicitStopWorksAfterKeyDeletion() async {
        let f=BroadcastFixture();await f.startToPublish();f.settings.key=nil
        XCTAssertTrue(f.model.active);await f.model.stop()
        XCTAssertEqual(f.model.phase,.idle);XCTAssertEqual(f.publishers.last!.closes,1);XCTAssertEqual(f.microphones.last!.closes,1)
    }
    @MainActor func testBroadcastScreenPreviewDetachKeepsPublishing() async {
        let f=BroadcastFixture();f.model.setPreview(true);await f.startToPublish()
        XCTAssertNotNil(f.model.preview);f.model.setPreview(false)
        XCTAssertNil(f.model.preview);XCTAssertTrue(f.model.publishing);XCTAssertEqual(f.publishers.last!.closes,0)
        await f.model.stop()
    }
    @MainActor func testBroadcastReselectImmediatelyBlacksPreviewAndPublisher() async {
        let f=BroadcastFixture();f.model.setPreview(true);await f.startToPublish();let publisher=f.publishers.last!
        f.model.selectPrivacy(.centerPresenter)
        XCTAssertNil(f.model.preview);XCTAssertTrue(f.model.privacyBlocked);XCTAssertGreaterThan(publisher.blocks,0)
        XCTAssertEqual(f.videos.last!.selections,1);await f.model.stop()
    }
    @MainActor func testBroadcastStaleFrameCannotReopenPreview() async {
        let f=BroadcastFixture();f.model.setPreview(true);await f.startToPublish();f.time=20
        f.videos.last!.receive(.frame(ProtectedLiveFrame(open:true,time:18)))
        XCTAssertNil(f.model.preview);XCTAssertTrue(f.model.privacyBlocked);await f.model.stop()
    }
    @MainActor func testBroadcastCancelDuringVideoStartupRetiresWithoutMicOrNetwork() async {
        let f=BroadcastFixture();f.model.begin(mode:.allFaces);await f.settle();await f.model.stop()
        XCTAssertEqual(f.videos.last!.closes,1);XCTAssertTrue(f.microphones.isEmpty);XCTAssertTrue(f.publishers.isEmpty)
        XCTAssertEqual(f.model.phase,.idle)
    }
    @MainActor func testBroadcastLateEventsCannotChangeNewAttempt() async {
        let f=BroadcastFixture();await f.startToPublish();let oldVideo=f.videos.last!,oldPublisher=f.publishers.last!
        await f.model.stop();f.model.begin(mode:.allFaces);await f.settle()
        oldVideo.receive(.failed(.lostStream));oldPublisher.receive?(.accepted);oldPublisher.receive?(.bitrate(999))
        XCTAssertEqual(f.model.phase,.video);XCTAssertEqual(f.model.bitrate,0);await f.model.stop()
    }
    @MainActor func testBroadcastUnconfirmedVideoCloseRequiresReconnectMessage() async {
        let f=BroadcastFixture();f.model.begin(mode:.allFaces);await f.settle();f.videos.last!.confirmed=false
        await f.model.stop();XCTAssertEqual(f.model.phase,.failed);XCTAssertTrue(f.model.message.contains("다시 연결"))
    }
    @MainActor func testBroadcastNoRestartUntilVideoOwnerRetires() async {
        let f=BroadcastFixture();f.model.begin(mode:.allFaces);await f.settle();let video=f.videos.last!;video.holdClose=true
        let stop=Task { await f.model.stop() };await f.until { video.closeWaiter != nil };f.model.begin(mode:.allFaces)
        XCTAssertEqual(f.videos.count,1);XCTAssertEqual(f.model.phase,.stopping)
        video.releaseClose();await stop.value;XCTAssertEqual(f.model.phase,.idle)
    }
    @MainActor func testBroadcastTransportReturnWithoutAckCannotClaimLive() async {
        let f=BroadcastFixture();f.autoAck=false;await f.startToPublish();await f.settle()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertFalse(f.model.publishing)
    }
    @MainActor func testBroadcastDisconnectDuringPublishClosesEveryOwner() async {
        let f=BroadcastFixture();await f.startToPublish();f.device=nil;await f.settle()
        await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.videos.last!.closes,1)
        XCTAssertEqual(f.microphones.last!.closes,1);XCTAssertEqual(f.publishers.last!.closes,1)
    }
    @MainActor func testBroadcastMicLossKeepsSameVideoAndPublisher() async {
        let f=BroadcastFixture();await f.startToPublish();let old=f.microphones[0],transport=f.publishers[0]
        old.fail(.routeChanged);XCTAssertFalse(f.model.audioReady);XCTAssertTrue(f.model.publishing)
        await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        XCTAssertEqual(old.closes,1);XCTAssertEqual(f.videos.count,1);XCTAssertEqual(transport.closes,0)
        XCTAssertEqual(transport.recovery.last,true)
        f.microphones[1].pcm(18.1);await f.until {f.model.message.contains("돌아왔")}
        XCTAssertTrue(f.model.audioReady);XCTAssertEqual(transport.recovery.last,false)
        XCTAssertEqual(f.publishers.count,1);await f.model.stop()
    }
    @MainActor func testBroadcastOldMicEventsCannotStopOrFeedReplacement() async {
        let f=BroadcastFixture();await f.startToPublish();let old=f.microphones[0]
        old.fail(.stale);await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        f.microphones[1].pcm(18.1);await f.until {f.model.message.contains("돌아왔")}
        let count=f.publishers[0].packets
        old.pcm(18.2);old.fail(.permissionDenied);await f.settle()
        XCTAssertTrue(f.model.publishing);XCTAssertTrue(f.model.audioReady);XCTAssertEqual(f.publishers[0].packets,count)
        await f.model.stop()
    }
    @MainActor func testBroadcastMicReplacementWaitsForOldCloseBarrier() async {
        let f=BroadcastFixture();await f.startToPublish();let old=f.microphones[0];old.holdClose=true
        old.fail(.routeChanged);await f.until {old.closeWaiter != nil}
        await f.settle();XCTAssertEqual(f.microphones.count,1)
        old.releaseClose();await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        await f.model.stop()
    }
    @MainActor func testBroadcastMicRecoveryRetriesAfterFailedReplacement() async {
        let f=BroadcastFixture();await f.startToPublish();f.microphones[0].fail(.stale)
        await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        f.microphones[1].fail(.missing)
        await f.until {f.microphones.count==3 && f.microphones[2].waiter != nil}
        XCTAssertEqual(f.microphones[1].closes,1);XCTAssertFalse(f.model.audioReady)
        f.microphones[2].pcm(18.1);await f.until {f.model.message.contains("돌아왔")}
        XCTAssertEqual(f.publishers.count,1);await f.model.stop()
    }
    @MainActor func testBroadcastMicPermissionFailureEndsRecovery() async {
        let f=BroadcastFixture();await f.startToPublish();f.microphones[0].fail(.stale)
        await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        f.microphones[1].fail(.permissionDenied);await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.microphones.count,2)
        XCTAssertEqual(f.publishers[0].closes,1)
    }
    @MainActor func testBroadcastStopDuringMicRecoveryCannotReopenInput() async {
        let f=BroadcastFixture();await f.startToPublish();let old=f.microphones[0];old.holdClose=true
        old.fail(.routeChanged);await f.until {old.closeWaiter != nil}
        let stopped=Task {await f.model.stop()};await f.until {f.model.phase == .stopping}
        old.releaseClose();await stopped.value;old.pcm(18.1);await f.settle()
        XCTAssertEqual(f.microphones.count,1);XCTAssertEqual(f.model.phase,.idle)
    }
    @MainActor func testBroadcastInitialMicFailureDoesNotPublishSilence() async {
        let f=BroadcastFixture();await f.startToAudio();f.microphones[0].fail(.missing)
        await f.waitForEnd();XCTAssertEqual(f.model.phase,.failed)
        XCTAssertTrue(f.publishers.isEmpty);XCTAssertEqual(f.microphones.count,1)
    }
    @MainActor func testBroadcastNetworkRecoveryKeepsInputsAndRefreshesPrivacyAfterAck() async {
        let f=BroadcastFixture();f.model.setPreview(true);await f.startToPublish()
        let old=f.publishers[0];old.receive?(.failed(.connection))
        XCTAssertEqual(f.model.phase,.reconnecting);XCTAssertTrue(f.model.maintainsBroadcast)
        XCTAssertFalse(f.model.publishing);XCTAssertNil(f.model.preview)
        await f.until {f.publishers.count==2 && f.model.publishing}
        XCTAssertEqual(old.closes,1);XCTAssertEqual(f.videos[0].closes,0);XCTAssertEqual(f.microphones[0].closes,0)
        XCTAssertEqual(f.videos[0].refreshes,1);XCTAssertEqual(f.videos[0].selections,0)
        XCTAssertNil(f.model.preview);XCTAssertTrue(f.model.privacyBlocked)
        f.videos[0].receive(.frame(ProtectedLiveFrame(open:true,time:f.time)))
        XCTAssertNotNil(f.model.preview);XCTAssertEqual(f.publishers[1].frames,1)
        await f.model.stop()
    }
    @MainActor func testBroadcastNetworkRecoveryWaitsForPreviousTransportClose() async {
        let f=BroadcastFixture();await f.startToPublish();let old=f.publishers[0];old.holdClose=true
        old.receive?(.failed(.connection));await f.until {old.closeWaiter != nil}
        await f.settle();XCTAssertEqual(f.publishers.count,1)
        f.videos[0].receive(.frame(ProtectedLiveFrame(open:true,time:f.time)))
        XCTAssertNil(f.model.preview);XCTAssertTrue(f.model.privacyBlocked)
        old.releaseClose();await f.until {f.publishers.count==2 && f.model.publishing}
        await f.model.stop()
    }
    @MainActor func testBroadcastRetiredPublisherCallbacksCannotAffectReplacement() async {
        let f=BroadcastFixture();await f.startToPublish();let old=f.publishers[0]
        old.receive?(.failed(.connection));await f.until {f.publishers.count==2 && f.model.publishing}
        old.receive?(.accepted);old.receive?(.bitrate(999));old.receive?(.failed(.media));await f.settle()
        XCTAssertTrue(f.model.publishing);XCTAssertEqual(f.model.bitrate,0);XCTAssertEqual(f.publishers.count,2)
        await f.model.stop()
    }
    @MainActor func testBroadcastNetworkRecoveryKeepsOriginalSessionTargetAfterKeyDeletion() async {
        let f=BroadcastFixture();await f.startToPublish();f.settings.key=nil
        f.publishers[0].receive?(.failed(.connection));await f.until {f.publishers.count==2 && f.model.publishing}
        XCTAssertEqual(f.publishers[1].targetKey,"test-key");await f.model.stop()
    }
    @MainActor func testBroadcastNetworkRecoveryStopsAfterEightUnacknowledgedAttempts() async {
        let f=BroadcastFixture();await f.startToPublish();f.autoAck=false
        f.publishers[0].receive?(.failed(.connection));await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.publishers.count,9)
        XCTAssertTrue(f.publishers.allSatisfy {$0.closes==1})
        XCTAssertEqual(f.microphones[0].closes,1);XCTAssertEqual(f.videos[0].closes,1)
    }
    @MainActor func testBroadcastNetworkRecoveryResponseDeadlineEndsSession() async {
        let f=BroadcastFixture();await f.startToPublish();f.holdPublisher=true
        f.publishers[0].receive?(.failed(.connection))
        await f.until {f.publishers.count==2 && f.publishers[1].waiter != nil}
        f.time += 20;await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.publishers.count,2)
        XCTAssertTrue(f.model.message.contains("응답"));XCTAssertEqual(f.publishers[1].closes,1)
    }
    @MainActor func testBroadcastStopWhileTransportRetiresPreventsReplacement() async {
        let f=BroadcastFixture();await f.startToPublish();let old=f.publishers[0];old.holdClose=true
        old.receive?(.failed(.connection));await f.until {old.closeWaiter != nil}
        let stopped=Task {await f.model.stop()};await f.until {f.model.phase == .stopping}
        old.releaseClose();await stopped.value;await f.settle()
        XCTAssertEqual(f.model.phase,.idle);XCTAssertEqual(f.publishers.count,1)
    }
    @MainActor func testBroadcastEncoderFailureDoesNotRetryNetwork() async {
        let f=BroadcastFixture();await f.startToPublish()
        f.publishers[0].receive?(.failed(.media));await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.publishers.count,1)
    }
    @MainActor func testBroadcastMicCanRecoverWhileNetworkReconnects() async {
        let f=BroadcastFixture();await f.startToPublish();f.holdPublisher=true
        f.publishers[0].receive?(.failed(.connection));await f.until {f.publishers.count==2 && f.publishers[1].waiter != nil}
        f.microphones[0].fail(.stale);await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        f.microphones[1].pcm(f.time);await f.until {f.model.audioReady}
        XCTAssertEqual(f.model.phase,.reconnecting);XCTAssertTrue(f.model.maintainsBroadcast)
        let waiter=f.publishers[1].waiter;f.publishers[1].waiter=nil;waiter?.resume()
        await f.until {f.model.publishing};XCTAssertEqual(f.publishers.count,2)
        await f.model.stop()
    }
    @MainActor func testBroadcastInitialNetworkFailureRetriesWithInputsRetained() async {
        let f=BroadcastFixture();f.publisherFailures=[.connection];await f.startToPublish()
        XCTAssertTrue(f.model.publishing);XCTAssertEqual(f.publishers.count,2)
        XCTAssertEqual(f.videos.count,1);XCTAssertEqual(f.microphones.count,1)
        XCTAssertEqual(f.publishers[0].closes,1);await f.model.stop()
    }
    @MainActor func testBroadcastInitialServerRejectionDoesNotRetry() async {
        let f=BroadcastFixture();f.publisherFailures=[.rejected];await f.startToPublish();await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.publishers.count,1)
        XCTAssertTrue(f.model.message.contains("거절"))
    }
    @MainActor func testBroadcastInitialEncoderFailureDoesNotRetry() async {
        let f=BroadcastFixture();f.publisherFailures=[.media];await f.startToPublish();await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.publishers.count,1)
    }
    @MainActor func testBroadcastRejectionDuringRecoveryStopsRemainingAttempts() async {
        let f=BroadcastFixture();await f.startToPublish();f.publisherFailures=[.rejected]
        f.publishers[0].receive?(.failed(.connection));await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.publishers.count,2)
    }
    @MainActor func testBroadcastInitialFailureCallbackDoesNotRaceStartupCatch() async {
        let f=BroadcastFixture();f.holdPublisher=true;await f.startToAudio()
        for step in 0...8 {f.feed(10+Double(step));await f.settle()}
        await f.until {f.publishers.first?.waiter != nil}
        f.holdPublisher=false;f.publishers[0].receive?(.failed(.connection))
        await f.until {f.publishers.count==2 && f.model.publishing}
        XCTAssertTrue(f.model.publishing);XCTAssertEqual(f.videos[0].closes,0)
        await f.model.stop()
    }
    @MainActor func testBroadcastInitialNetworkFailuresUseEightRetriesThenStop() async {
        let f=BroadcastFixture();f.publisherFailures=Array(repeating:.connection,count:9)
        await f.startToPublish();await f.waitForEnd()
        XCTAssertEqual(f.model.phase,.failed);XCTAssertEqual(f.publishers.count,9)
        XCTAssertTrue(f.publishers.allSatisfy {$0.closes==1})
    }
    @MainActor func testBroadcastStopDuringInitialNetworkRecoveryKeepsStartCancelled() async {
        let f=BroadcastFixture();f.publisherFailures=[.connection];f.holdPublisher=true
        await f.startToAudio();for step in 0...8 {f.feed(10+Double(step));await f.settle()}
        await f.until {f.publishers.count==2 && f.publishers[1].waiter != nil}
        await f.model.stop();await f.settle()
        XCTAssertEqual(f.model.phase,.idle);XCTAssertEqual(f.publishers.count,2)
    }
    @MainActor func testBroadcastMicRecoveryDuringFirstHandshakeCannotFakeServerAck() async {
        let f=BroadcastFixture();f.holdPublisher=true;await f.startToAudio()
        for step in 0...8 {f.feed(10+Double(step));await f.settle()}
        await f.until {f.publishers.first?.waiter != nil}
        f.microphones[0].fail(.stale);await f.until {f.microphones.count==2 && f.microphones[1].waiter != nil}
        XCTAssertEqual(f.model.phase,.connecting);XCTAssertFalse(f.model.publishing);XCTAssertTrue(f.model.maintainsBroadcast)
        let waiter=f.publishers[0].waiter;f.publishers[0].waiter=nil;waiter?.resume()
        await f.until {f.model.publishing};XCTAssertFalse(f.model.audioReady)
        XCTAssertEqual(f.publishers[0].recovery.last,true)
        f.microphones[1].pcm(f.time);await f.until {f.model.audioReady}
        XCTAssertEqual(f.publishers.count,1);await f.model.stop()
    }
}
@MainActor func testPreviewShowsGlassesConnectionFailure() async {
    let f=BroadcastFixture();f.model.startPreview(mode:.allFaces)
    await f.until { f.videos.first?.waiter != nil }
    f.videos[0].failStartup(GlassesLiveLinkFailure.timeout)
    await f.until { f.model.phase == .failed }
    XCTAssertEqual(f.model.message,GlassesLiveLinkFailure.timeout.message)
    XCTAssertFalse(f.model.previewEnabled)
}
