import XCTest
import AVFoundation
import TanosiCore
@testable import TranslationPlayerHarness

@MainActor final class TranslationPlayerTests:XCTestCase {
    private let input=Data([0xe8,3])
    private var native:AVAudioPlayerNode {AVAudioPlayerNode.created.last!}
    private func wait(_ ready:()->Bool) async {for _ in 0..<500 {if ready(){return};try? await Task.sleep(nanoseconds:1_000_000)};XCTFail("Checkpoint missing")}
    private func engine() throws -> AVAudioEngine {AVAudioSession.sharedInstance().reset();let e=AVAudioEngine();try e.start();return e}
    func testEnhancementFrozenAtBeginEvenWhenPreparationSuspends() async throws {
        let e=try engine();var enabled=true,gate:CheckedContinuation<Void,Never>?
        let player=TranslationPCMPlayer(prepareRoute:{await withCheckedContinuation{gate=$0};return e},routeIsValid:{true},speechEnhancementEnabled:{enabled},onFailure:{XCTFail("playback failed")})
        let start=Task{try await player.begin(responseID:"r")};await wait{gate != nil};enabled=false;gate?.resume();try await start.value
        XCTAssertTrue(player.append(responseID:"r",pcm:input));XCTAssertEqual(native.buffers.last!.floatChannelData![0][0],Float(1687)/32768)
        XCTAssertTrue(player.append(responseID:"r",pcm:input));XCTAssertEqual(native.buffers.last!.floatChannelData![0][0],Float(1687)/32768)
        await player.release()
    }
    func testUnenhancedPCMAndPhysicalCompletionAccounting() async throws {
        let e=try engine();let p=TranslationPCMPlayer(prepareRoute:{e},routeIsValid:{true},onFailure:{XCTFail("playback failed")})
        try await p.begin(responseID:"r");XCTAssertTrue(p.append(responseID:"r",pcm:input))
        XCTAssertEqual(native.buffers.last!.floatChannelData![0][0],Float(1000)/32768);XCTAssertEqual(p.playedPCMBytes,0)
        native.complete(0);await wait{p.playedPCMBytes==2};try await p.finish(responseID:"r");await p.release()
    }
    func testStopDiscardsLateCompletionAndRejectsWrongResponseOrMalformedSamples() async throws {
        let e=try engine();let p=TranslationPCMPlayer(prepareRoute:{e},routeIsValid:{true},speechEnhancementEnabled:{true},onFailure:{})
        try await p.begin(responseID:"r");XCTAssertFalse(p.append(responseID:"old",pcm:input));XCTAssertFalse(p.append(responseID:"r",pcm:Data([1])))
        XCTAssertTrue(p.append(responseID:"r",pcm:input));let old=native;p.stop();old.complete(0)
        for _ in 0..<20 {await Task.yield()};XCTAssertEqual(p.playedPCMBytes,0);XCTAssertFalse(p.append(responseID:"r",pcm:input));await p.release()
    }
    func testActualAudioSessionFactoryEnhancesOnlyGlassesRoute() async throws {
        AVAudioSession.sharedInstance().reset();var reads=0
        let audio=TranslationAudioSession(speechEnhancementEnabled:{reads+=1;return true})
        try await audio.start(glassesOutputUID:"glasses",onPCM:{_ in},onFailure:{_ in XCTFail("audio failed")})
        let glasses=try audio.makeSpeaker(route:.glasses);try await glasses.begin(responseID:"glasses")
        XCTAssertTrue(glasses.append(responseID:"glasses",pcm:input));XCTAssertEqual(native.buffers.last!.floatChannelData![0][0],Float(1687)/32768)
        await glasses.release();let phone=try audio.makeSpeaker(route:.phone);try await phone.begin(responseID:"phone")
        XCTAssertTrue(phone.append(responseID:"phone",pcm:input));XCTAssertEqual(native.buffers.last!.floatChannelData![0][0],Float(1000)/32768)
        XCTAssertEqual(reads,1);await phone.release();await audio.stop()
    }
    func testReplacementTranslationTurnReadsNewPreference() async throws {
        AVAudioSession.sharedInstance().reset();var enabled=true
        let audio=TranslationAudioSession(speechEnhancementEnabled:{enabled})
        try await audio.start(glassesOutputUID:"glasses",onPCM:{_ in},onFailure:{_ in})
        let first=try audio.makeSpeaker(route:.glasses);try await first.begin(responseID:"first")
        XCTAssertTrue(first.append(responseID:"first",pcm:input));XCTAssertEqual(native.buffers.last!.floatChannelData![0][0],Float(1687)/32768)
        enabled=false;await first.release();let next=try audio.makeSpeaker(route:.glasses);try await next.begin(responseID:"next")
        XCTAssertTrue(next.append(responseID:"next",pcm:input));XCTAssertEqual(native.buffers.last!.floatChannelData![0][0],Float(1000)/32768)
        await next.release();await audio.stop()
    }
    func testRouteLossRejectsEnhancedBufferBeforeScheduling() async throws {
        let e=try engine();var valid=true
        let p=TranslationPCMPlayer(prepareRoute:{e},routeIsValid:{valid},speechEnhancementEnabled:{true},onFailure:{})
        try await p.begin(responseID:"r");valid=false;XCTAssertFalse(p.append(responseID:"r",pcm:input));XCTAssertTrue(native.buffers.isEmpty);await p.release()
    }
}
