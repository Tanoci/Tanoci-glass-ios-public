import XCTest
import Foundation
@testable import ButtonUploadHarness

@MainActor final class ButtonUploadTests: XCTestCase {
    @MainActor final class Rig {
        var ready=true, current=true, clock:Double=0, notices=0
        var packets:[Data]=[], waits:[UInt64]=[], sentAt:[Double]=[]
        var noticeBody:(@MainActor () async -> Void)?
        var sendBody:(@MainActor (Data) async throws -> Void)?
        var sleepBody:(@MainActor (UInt64) async throws -> Void)?
        lazy var upload=ConversationButtonUpload(ready:{self.ready},current:{self.current},preparingNotice:{
            self.notices+=1;await self.noticeBody?()
        },send:{data in
            self.packets.append(data);self.sentAt.append(self.clock);try await self.sendBody?(data)
        },now:{self.clock},sleep:{ns in
            try Task.checkCancellation();self.waits.append(ns);self.clock+=Double(ns)/1_000_000_000
            try await self.sleepBody?(ns)
        })
    }
    private func wait(_ predicate:()->Bool) async {
        for _ in 0..<1000 {if predicate(){return};try? await Task.sleep(nanoseconds:1_000_000)}
        XCTFail("Missing transition")
    }
    private func clean(_ rig:Rig) {XCTAssertTrue(rig.upload.retired);XCTAssertEqual(rig.upload.retainedBytes,0)}
    func testFloatConversionUsesClipped32767TruncationAndLittleEndian() async throws {
        let data=try ConversationButtonUpload.pcm16(samples:[-2,-1,-0.5,0,0.5,1,2])
        XCTAssertEqual(Array(data),[1,128,1,128,1,192,0,0,255,63,255,127,255,127])
    }
    func testInvalidFloatInputAndOverlongUtteranceAreRejected() async {
        for samples:[Float] in [[],[.nan],[.infinity],[-.infinity],Array(repeating:0,count:720001)] {
            XCTAssertThrowsError(try ConversationButtonUpload.pcm16(samples:samples))
        }
    }
    func testInvalidPCMNeverRetainsNoticesOrSends() async {
        let rig=Rig()
        for pcm in [Data(),Data([1]),Data(repeating:0,count:1440002)] {
            do {try await rig.upload.submit(pcm16:pcm);XCTFail("Invalid audio")}catch{XCTAssertEqual(error as? ConversationButtonUploadFailure,.invalidAudio)}
        }
        clean(rig);XCTAssertEqual(rig.notices,0);XCTAssertTrue(rig.packets.isEmpty)
    }
    func testExactChunksThenTenSilencePacketsAtHundredMilliseconds() async throws {
        let rig=Rig(),pcm=Data(repeating:7,count:3234);try await rig.upload.submit(pcm16:pcm)
        XCTAssertEqual(rig.packets.map(\.count),[3200,34]+Array(repeating:3200,count:10))
        XCTAssertEqual(rig.packets.prefix(2).reduce(Data(),+),pcm)
        XCTAssertTrue(rig.packets.dropFirst(2).allSatisfy{$0==Data(repeating:0,count:3200)})
        XCTAssertEqual(rig.waits,Array(repeating:100_000_000,count:12));XCTAssertEqual(rig.sentAt.count,12)
        for i in 0..<12 {XCTAssertEqual(rig.sentAt[i],Double(i)/10,accuracy:0.00001)}
        XCTAssertEqual(rig.notices,1);clean(rig)
    }
    func testMaximumFortyFiveSecondsIsAcceptedWithoutExtraVoicePackets() async throws {
        let rig=Rig();try await rig.upload.submit(pcm16:Data(repeating:1,count:1440000))
        XCTAssertEqual(rig.packets.count,460);XCTAssertEqual(rig.packets.prefix(450).reduce(0){$0+$1.count},1440000)
        XCTAssertEqual(rig.clock,46,accuracy:0.00001);clean(rig)
    }
    func testPreparationFinishesBeforeReadinessWaitAndUpload() async throws {
        let rig=Rig();rig.ready=false
        rig.noticeBody={XCTAssertTrue(rig.packets.isEmpty);XCTAssertTrue(rig.waits.isEmpty);rig.clock=10}
        rig.sleepBody={ns in if ns==20_000_000 && rig.clock>=10.06 {rig.ready=true}}
        try await rig.upload.submit(pcm16:Data([1,0]));XCTAssertGreaterThanOrEqual(rig.sentAt[0],10.06)
        XCTAssertTrue(rig.waits.prefix(3).allSatisfy{$0==20_000_000});clean(rig)
    }
    func testMissingReadinessFailsAtTwentyEightSecondsAndClearsBuffer() async {
        let rig=Rig();rig.ready=false
        do {try await rig.upload.submit(pcm16:Data([1,0]));XCTFail("timeout")}catch{XCTAssertEqual(error as? ConversationButtonUploadFailure,.connectionTimeout)}
        XCTAssertGreaterThanOrEqual(rig.clock,28);XCTAssertLessThan(rig.clock,28.03);XCTAssertTrue(rig.packets.isEmpty);clean(rig)
    }
    func testReadinessAfterDeadlineCannotAuthorizeLateUpload() async {
        let rig=Rig();rig.ready=false;rig.sleepBody={_ in rig.clock=29;rig.ready=true}
        do {try await rig.upload.submit(pcm16:Data([1,0]));XCTFail("late readiness")}catch{XCTAssertEqual(error as? ConversationButtonUploadFailure,.connectionTimeout)}
        XCTAssertTrue(rig.packets.isEmpty);clean(rig)
    }
    func testRetiredOwnerBeforeSubmitOrAfterNoticeNeverSends() async {
        let rig=Rig();rig.current=false
        do {try await rig.upload.submit(pcm16:Data([1,0]));XCTFail("retired")}catch{}
        XCTAssertEqual(rig.notices,0);rig.current=true;rig.noticeBody={rig.current=false}
        do {try await rig.upload.submit(pcm16:Data([1,0]));XCTFail("retired notice")}catch{XCTAssertEqual(error as? ConversationButtonUploadFailure,.retired)}
        XCTAssertTrue(rig.packets.isEmpty);clean(rig)
    }
    func testDuplicateSubmissionCannotReplaceHeldUtteranceOrResetOwner() async throws {
        let rig=Rig();var held:CheckedContinuation<Void,Never>?
        rig.noticeBody={await withCheckedContinuation{held=$0}}
        let first=Task{try await rig.upload.submit(pcm16:Data([7,0]))};await wait{held != nil}
        do {try await rig.upload.submit(pcm16:Data([9,0]));XCTFail("duplicate")}catch{XCTAssertEqual(error as? ConversationButtonUploadFailure,.busy)}
        XCTAssertThrowsError(try rig.upload.reset());XCTAssertEqual(rig.upload.retainedBytes,2)
        held?.resume();held=nil;try await first.value;XCTAssertEqual(rig.packets[0],Data([7,0]));clean(rig)
        do {try await rig.upload.submit(pcm16:Data([9,0]));XCTFail("consumed")}catch{XCTAssertEqual(error as? ConversationButtonUploadFailure,.busy)}
    }
    func testCancelDuringNativeSendRetainsOwnershipUntilLateSendReturns() async throws {
        let rig=Rig();var held:CheckedContinuation<Void,Never>?
        rig.sendBody={_ in await withCheckedContinuation{held=$0}}
        let work=Task{try await rig.upload.submit(pcm16:Data(repeating:1,count:6400))};await wait{held != nil}
        rig.upload.cancel();XCTAssertFalse(rig.upload.retired);XCTAssertThrowsError(try rig.upload.reset())
        held?.resume();held=nil
        do {try await work.value;XCTFail("cancelled")}catch{XCTAssertTrue(error is CancellationError)}
        XCTAssertEqual(rig.packets.count,1);XCTAssertTrue(rig.waits.isEmpty);clean(rig)
    }
    func testSendFailureIsNotRetriedAndFreshTurnRequiresExplicitReset() async throws {
        let rig=Rig();rig.sendBody={_ in throw URLError(.networkConnectionLost)}
        do {try await rig.upload.submit(pcm16:Data(repeating:1,count:6400));XCTFail("failed send")}catch{}
        XCTAssertEqual(rig.packets.count,1);clean(rig);rig.sendBody=nil;try rig.upload.reset()
        try await rig.upload.submit(pcm16:Data([9,0]));XCTAssertEqual(rig.packets[1],Data([9,0]));clean(rig)
    }
    func testOwnerLossDuringSilenceStopsRemainingPadding() async {
        let rig=Rig();rig.sendBody={_ in if rig.packets.count==2 {rig.current=false}}
        do {try await rig.upload.submit(pcm16:Data([1,0]));XCTFail("owner loss")}catch{XCTAssertEqual(error as? ConversationButtonUploadFailure,.retired)}
        XCTAssertEqual(rig.packets.count,2);XCTAssertEqual(rig.waits.count,1);clean(rig)
    }
    func testCallerCancellationDuringNoticeAndCallerBufferMutationDoNotLeakPackets() async {
        let rig=Rig();var held:CheckedContinuation<Void,Never>?,pcm=Data([7,0])
        rig.noticeBody={await withCheckedContinuation{held=$0}}
        let work=Task{try await rig.upload.submit(pcm16:pcm)};await wait{held != nil}
        pcm[0]=99;work.cancel();await Task.yield();held?.resume();held=nil
        do {try await work.value;XCTFail("cancelled")}catch{}
        XCTAssertTrue(rig.packets.isEmpty);clean(rig)
    }
}
