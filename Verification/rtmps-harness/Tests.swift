import XCTest
import Foundation
import CoreGraphics
import CoreMedia
import RTMPHaishinKit
@testable import TanosiCore
@testable import RTMPSPublisherHarness

@MainActor final class RTMPSPublisherTests:XCTestCase {
    final class Events {
        var accepted=0,failures:[LivePublishFailure]=[],rates:[Int]=[]
        func receive(_ event:LiveRTMPSPublisher.Event){switch event {
        case .accepted:accepted+=1
        case .failed(let value):failures.append(value)
        case .bitrate(let value):rates.append(value)
        }}
    }
    private func setup(timeout:Double=2)->(LiveRTMPSPublisher,Events){
        RTMPMock.reset();LiveCPUBitmap.fail=false
        return (LiveRTMPSPublisher(openingTimeout:timeout,openingPollNanoseconds:1_000_000),Events())
    }
    private func until(_ predicate:() async -> Bool) async {
        for _ in 0..<400 {if await predicate(){return};try? await Task.sleep(nanoseconds:5_000_000)}
        XCTFail("Expected asynchronous state did not arrive")
    }
    private func begin(_ publisher:LiveRTMPSPublisher,_ events:Events)->Task<Bool,Never>{
        Task {do {
            try await publisher.start(target:LivePublishTarget(ingest:LiveStreamTargetPolicy.defaultIngest,streamKey:"synthetic-test-key"),receive:events.receive)
            return true
        } catch {return false}}
    }
    private func packet(age:Double=0.02,size:Int=640,time:Double?=nil)->LiveHFPPacket {
        LiveHFPPacket(pcm16k:Data(repeating:43,count:size),sampleIndex:320,capturedAt:time ?? ProcessInfo.processInfo.systemUptime-age)
    }
    private func startFailure(_ publisher:LiveRTMPSPublisher) async -> LivePublishFailure? {
        do {
            try await publisher.start(target:LivePublishTarget(ingest:LiveStreamTargetPolicy.defaultIngest,streamKey:"synthetic-test-key")) {_ in}
            return nil
        } catch {return error as? LivePublishFailure}
    }
    private func frame(_ id:Int=7,age:Double=0.02,blocked:Bool=false)->ProtectedLiveFrame {
        ProtectedLiveFrame(image:CGImage(id),plan:LivePrivacyPlan(blockFrame:blocked,blurred:[],phase:.allFaces,presenterID:nil),
            presentationTime:CMTime(seconds:0,preferredTimescale:90000),sourceReceivedAt:ProcessInfo.processInfo.systemUptime-age)
    }
    func testPublisherWaitsForPublishAcknowledgement() async {
        let (p,e)=setup();RTMPMock.holdPublish=true
        let opening=begin(p,e)
        await until {await RTMPMock.stream?.publishWaiting == true}
        XCTAssertEqual(e.accepted,0)
        await RTMPMock.stream?.releasePublish();let result=await opening.value
        XCTAssertTrue(result);XCTAssertEqual(e.accepted,1)
        let ingest=await RTMPMock.connection?.ingest,key=await RTMPMock.stream?.key
        XCTAssertEqual(ingest,LiveStreamTargetPolicy.defaultIngest);XCTAssertEqual(key,"synthetic-test-key")
        await p.close()
    }
    func testPublisherStalledHandshakeHasExternalDeadline() async {
        let (p,e)=setup(timeout:0.03);RTMPMock.holdHandshake=true
        let opening=begin(p,e);let result=await opening.value
        XCTAssertFalse(result);XCTAssertEqual(e.accepted,0)
        let closes=await RTMPMock.connection?.successfulCloses ?? 0
        XCTAssertGreaterThan(closes,0);await p.close()
    }
    func testPublisherCancelBeforeTCPRetriesCloseAfterTCPArrives() async {
        let (p,e)=setup();RTMPMock.holdTCP=true;RTMPMock.holdHandshake=true
        let opening=begin(p,e)
        await until {await RTMPMock.connection?.tcpWaiting == true}
        var stopped=false;let closing=Task {await p.close();stopped=true}
        await until {await RTMPMock.connection?.closeCalls ?? 0 > 0}
        XCTAssertFalse(stopped)
        await RTMPMock.connection?.releaseTCP();await closing.value
        let result=await opening.value
        XCTAssertFalse(result);XCTAssertTrue(stopped);XCTAssertEqual(e.accepted,0)
        let publishes=await RTMPMock.stream?.publishCalls
        XCTAssertEqual(publishes,0)
    }
    func testPublisherCallerTaskCancellationRetiresHandshake() async {
        let (p,e)=setup();RTMPMock.holdHandshake=true
        let opening=begin(p,e);await until {await RTMPMock.connection?.handshakeWaiting == true}
        opening.cancel();let result=await opening.value
        XCTAssertFalse(result);XCTAssertEqual(e.accepted,0)
        let closes=await RTMPMock.connection?.successfulCloses ?? 0
        XCTAssertGreaterThan(closes,0);await p.close()
    }
    func testPublisherLatePublishCannotAcceptAfterClose() async {
        let (p,e)=setup();RTMPMock.holdPublish=true
        let opening=begin(p,e);await until {await RTMPMock.stream?.publishWaiting == true}
        let closing=Task {await p.close()}
        await Task.yield();await RTMPMock.stream?.releasePublish()
        await closing.value;_ = await opening.value
        XCTAssertEqual(e.accepted,0)
    }
    func testPublisherFirstVideoAndAudioShareOriginAndBytes() async {
        let (p,e)=setup();let result=await begin(p,e).value;XCTAssertTrue(result)
        p.video(frame());let input=packet();p.pcm(input)
        await until {await RTMPMock.stream?.audio.count == 1}
        let video=await RTMPMock.stream!.video,audio=await RTMPMock.stream!.audio
        XCTAssertEqual(video.first?.imageID,7);XCTAssertEqual(video.first!.time,input.capturedAt,accuracy:0.000001)
        XCTAssertEqual(audio[0].1.seconds,input.capturedAt,accuracy:0.000001);XCTAssertEqual(audio[0].0,input.pcm16k)
        await p.close()
    }
    func testPublisherExplicitBlockReplacesNextFrameWithBlack() async {
        let (p,e)=setup();_ = await begin(p,e).value
        p.video(frame());p.pcm(packet());await until {await RTMPMock.stream?.video.count ?? 0 > 0}
        p.blockVideo();let count=await RTMPMock.stream!.video.count
        await until {await RTMPMock.stream!.video.count > count}
        let last=await RTMPMock.stream!.video.last
        XCTAssertNil(last?.imageID);await p.close()
    }
    func testPublisherStaleOrFutureProtectedFrameIsBlack() async {
        for age in [2.0,-2.0] {
            let (p,e)=setup();_ = await begin(p,e).value
            p.video(frame(age:age));p.pcm(packet());await until {await RTMPMock.stream?.video.count ?? 0 > 0}
            let first=await RTMPMock.stream!.video.first
            XCTAssertNil(first?.imageID);await p.close()
        }
    }
    func testPublisherMalformedPCMStopsOnce() async {
        let (p,e)=setup();_ = await begin(p,e).value
        p.pcm(packet(size:639));p.pcm(packet(size:639))
        await p.close();XCTAssertEqual(e.failures.count,1)
        let count=await RTMPMock.stream?.audio.count
        XCTAssertEqual(count,0)
    }
    func testPublisherAudioQueueOverflowFailsWithoutDroppingOwnership() async {
        let (p,e)=setup();_ = await begin(p,e).value
        await RTMPMock.stream?.setHoldAudio(true)
        let now=ProcessInfo.processInfo.systemUptime
        p.pcm(packet(time:now-0.1));await until {await RTMPMock.stream?.audioWaiting == true}
        for index in 1...26 {p.pcm(packet(time:now-0.1+Double(index)*0.0001))}
        XCTAssertEqual(e.failures.count,1)
        let closes=await RTMPMock.connection?.successfulCloses
        XCTAssertEqual(closes,0)
        await RTMPMock.stream?.releaseAudio();await p.close()
    }
    func testPublisherCloseWaitsForInflightAudioAndIsIdempotent() async {
        let (p,e)=setup();_ = await begin(p,e).value
        await RTMPMock.stream?.setHoldAudio(true);p.pcm(packet())
        await until {await RTMPMock.stream?.audioWaiting == true}
        var done=false;let closing=Task {await p.close();done=true}
        for _ in 0..<5 {await Task.yield()};XCTAssertFalse(done)
        await RTMPMock.stream?.releaseAudio();await closing.value;await p.close()
        let closes=await RTMPMock.connection?.successfulCloses
        XCTAssertEqual(closes,1);XCTAssertTrue(done)
        let again=await begin(p,e).value;XCTAssertFalse(again);XCTAssertEqual(e.accepted,1)
    }
    func testPublisherPixelFailureCannotSendRawImage() async {
        let (p,e)=setup();_ = await begin(p,e).value
        LiveCPUBitmap.fail=true;p.video(frame());p.pcm(packet())
        await until {!e.failures.isEmpty};await p.close()
        let count=await RTMPMock.stream?.video.count
        XCTAssertEqual(count,0);XCTAssertEqual(e.failures.count,1)
    }
    func testPublisherNetworkPressureAndRateReport() async {
        let (p,e)=setup();_ = await begin(p,e).value
        await RTMPMock.stream?.report(rate:500000,queue:0);await until {!e.rates.isEmpty}
        XCTAssertEqual(e.rates,[4000])
        await RTMPMock.stream?.report(rate:1,queue:2*1024*1024+1);await until {!e.failures.isEmpty}
        await p.close();XCTAssertEqual(e.failures.count,1)
    }
    func testPublisherTransportStatusErrorStopsPublishing() async {
        let (p,e)=setup();_ = await begin(p,e).value
        for _ in 0..<5 {await Task.yield()}
        await RTMPMock.stream?.emitFailure();await until {!e.failures.isEmpty}
        await p.close();XCTAssertEqual(e.failures.count,1)
    }
    func testPublisherSettingsFailureNeverConnectsOrAccepts() async {
        let (p,e)=setup();RTMPMock.failSettings=true
        let failure=await startFailure(p)
        XCTAssertEqual(failure,.media);XCTAssertEqual(e.accepted,0)
        let count=await RTMPMock.connection?.connectCalls
        XCTAssertEqual(count,0);await p.close()
    }
    func testPublisherDeadlineWaitsForClosingWatchToRetire() async {
        let (p,e)=setup(timeout:0.03);RTMPMock.holdHandshake=true;RTMPMock.holdClose=true
        let opening=begin(p,e)
        var completed=false
        let observed=Task {let result=await opening.value;completed=true;return result}
        await until {await RTMPMock.connection?.closeWaiting == true}
        try? await Task.sleep(nanoseconds:30_000_000)
        XCTAssertFalse(completed);XCTAssertEqual(e.accepted,0)
        await RTMPMock.connection?.releaseClose()
        let result=await observed.value;XCTAssertFalse(result);await p.close()
    }
    func testPublisherStaleFutureAndRepeatedPCMDoNotReachEncoder() async {
        for kind in 0..<3 {
            let (p,e)=setup();_ = await begin(p,e).value
            if kind==0 {p.pcm(packet(age:2))}
            else if kind==1 {p.pcm(packet(age:-2))}
            else {let input=packet();p.pcm(input);p.pcm(input)}
            await p.close()
            let count=await RTMPMock.stream?.audio.count
            XCTAssertEqual(count,0);XCTAssertEqual(e.failures.count,1)
        }
    }
    func testPublisherRecoveryCannotManufactureStartupAudio() async {
        let (p,e)=setup();p.setAudioRecovery(true);_ = await begin(p,e).value
        try? await Task.sleep(nanoseconds:50_000_000)
        let audio=await RTMPMock.stream!.audio,video=await RTMPMock.stream!.video
        XCTAssertTrue(audio.isEmpty);XCTAssertTrue(video.isEmpty);await p.close()
    }
    func testPublisherRecoverySendsZeroPCMAndIgnoresRetiredInput() async {
        let (p,e)=setup();_ = await begin(p,e).value
        p.video(frame());p.pcm(packet());await until {await RTMPMock.stream!.audio.count==1}
        p.setAudioRecovery(true);await until {await RTMPMock.stream!.audio.count>=3}
        p.pcm(packet());await until {await RTMPMock.stream!.audio.count>=4}
        let audio=await RTMPMock.stream!.audio
        XCTAssertTrue(audio.dropFirst().allSatisfy {$0.0 == Data(repeating:0,count:640)})
        let connects=await RTMPMock.connection!.connectCalls
        XCTAssertEqual(connects,1);XCTAssertEqual(e.accepted,1);XCTAssertTrue(e.failures.isEmpty)
        await p.close()
    }
    func testPublisherRecoveryResumeDropsOverlapAndKeepsOutputSampleClock() async {
        let (p,e)=setup();_ = await begin(p,e).value
        p.setAudioRecovery(true);await until {await RTMPMock.stream!.audio.count>=2}
        p.setAudioRecovery(false);try? await Task.sleep(nanoseconds:50_000_000)
        let before=await RTMPMock.stream!.audio
        p.pcm(packet(time:before.last!.1.seconds-0.001));await Task.yield()
        let afterOverlap=await RTMPMock.stream!.audio.count
        XCTAssertEqual(afterOverlap,before.count)
        p.pcm(packet(age:0.001));await until {await RTMPMock.stream!.audio.count>before.count}
        let after=await RTMPMock.stream!.audio
        XCTAssertEqual(after.last!.0,Data(repeating:43,count:640))
        XCTAssertEqual(after.last!.1.sampleTime,before.last!.1.sampleTime+320)
        XCTAssertGreaterThan(after.last!.1.seconds,before.last!.1.seconds)
        XCTAssertTrue(e.failures.isEmpty);await p.close()
    }
    func testPublisherRecoveryDoesNotWeakenLiveDuplicateGuard() async {
        let (p,e)=setup();_ = await begin(p,e).value
        p.setAudioRecovery(true);await until {await RTMPMock.stream!.audio.count>0}
        p.setAudioRecovery(false);try? await Task.sleep(nanoseconds:50_000_000)
        let input=packet(age:0.001);p.pcm(input);await until {await RTMPMock.stream!.audio.last?.0 == input.pcm16k}
        p.pcm(input);XCTAssertEqual(e.failures.count,1);await p.close()
    }
    func testPublisherCloseRetiresSilencePacer() async {
        let (p,e)=setup();_ = await begin(p,e).value
        p.setAudioRecovery(true);await until {await RTMPMock.stream!.audio.count>=2}
        await p.close();let count=await RTMPMock.stream!.audio.count
        try? await Task.sleep(nanoseconds:50_000_000)
        let final=await RTMPMock.stream!.audio.count
        XCTAssertEqual(count,final);XCTAssertTrue(e.failures.isEmpty)
    }
    func testPublisherConnectionRejectionIsSanitizedAndNotRetryable() async {
        let (p,_)=setup();RTMPMock.rejectConnection(RTMPConnection.Code.connectRejected.rawValue)
        let failure=await startFailure(p)
        XCTAssertEqual(failure,.rejected);XCTAssertFalse(failure!.retryable)
        XCTAssertFalse(failure!.message.contains("SYNTHETIC-PRIVATE-KEY"))
        let publishes=await RTMPMock.stream?.publishCalls;XCTAssertEqual(publishes,0)
    }
    func testPublisherBadPublishNameIsNotRetryable() async {
        let (p,_)=setup();RTMPMock.rejectPublish(RTMPStream.Code.publishBadName.rawValue)
        let failure=await startFailure(p)
        XCTAssertEqual(failure,.rejected);XCTAssertFalse(failure!.retryable)
        XCTAssertFalse(failure!.message.contains("synthetic-test-key"))
    }
    func testPublisherInvalidApplicationMapsToSettingsFailure() async {
        let (p,_)=setup();RTMPMock.rejectConnection(RTMPConnection.Code.connectInvalidApp.rawValue)
        let failure=await startFailure(p)
        XCTAssertEqual(failure,.invalidTarget);XCTAssertFalse(failure!.retryable)
    }
    func testPublisherUnsupportedCodecIsMediaFailure() async {
        let (p,_)=setup();RTMPMock.publishFailure = .unsupportedCodec
        let failure=await startFailure(p)
        XCTAssertEqual(failure,.media);XCTAssertFalse(failure!.retryable)
    }
    func testPublisherConnectionTimeoutRemainsRetryable() async {
        let (p,_)=setup();RTMPMock.connectFailure = .connectionTimedOut
        let failure=await startFailure(p)
        XCTAssertEqual(failure,.connection);XCTAssertTrue(failure!.retryable)
    }
    func testPublisherRuntimeAccessRejectionRemainsTerminal() async {
        let (p,e)=setup();_ = await begin(p,e).value
        for _ in 0..<5 {await Task.yield()}
        await RTMPMock.stream?.emitStatus(RTMPStream.Code.recordNoAccess.rawValue)
        await until {!e.failures.isEmpty};XCTAssertEqual(e.failures,[.rejected]);await p.close()
    }
}
