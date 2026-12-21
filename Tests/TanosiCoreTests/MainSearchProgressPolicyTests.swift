import XCTest
@testable import TanosiCore

final class MainSearchProgressPolicyTests:XCTestCase {
    private let owner=MainSearchProgressPolicy.Owner(session:"session",turn:"turn"),other=MainSearchProgressPolicy.Owner(session:"other",turn:"turn")
    private func policy() throws->MainSearchProgressPolicy {try .init(owner:owner,startNotice:.generalStart,startedAtMS:100)}
    private var gate:MainSearchProgressPolicy.AudioGate {.init(owner:owner)}
    func testQuickSearchHasNoCueAndFirstDelayIsExactlySevenHundredMS() throws {
        var p=try policy();XCTAssertNil(p.next(nowMS:799,gate:gate));XCTAssertEqual(p.next(nowMS:800,gate:gate)?.notice,.generalStart)
    }
    func testFixedStartCategoriesMatchAndroidWithoutKeepingQuestion() {
        for (q,n):(String,MainSearchProgressPolicy.Notice) in [("GPT API 토큰 비용",.apiCostStart),("오늘 뉴스",.newsStart),("삼성전자 주가",.priceStart),("대한민국 수도",.generalStart),("Claude API 비용",.generalStart),("OpenAI 구독 가격",.priceStart),("API 뉴스 가격",.newsStart)] {XCTAssertEqual(MainSearchProgressPolicy.selectStart(question:q,publicQueryAllowed:true),n,q)}
    }
    func testPrivateAndLocalWeatherQuestionsUseOnlyGenericRecordings() {
        XCTAssertEqual(MainSearchProgressPolicy.selectStart(question:"내 계좌 GPT API 비용",publicQueryAllowed:false),.generalStart)
        XCTAssertEqual(MainSearchProgressPolicy.selectStart(question:"근처 가격",publicQueryAllowed:true,localOrWeather:true),.searchWait)
    }
    func testFollowupsWaitWholeIntervalWithoutClockCatchupBurst() throws {
        var p=try policy();_=p.next(nowMS:800,gate:gate);XCTAssertNil(p.next(nowMS:10_799,gate:gate));XCTAssertEqual(p.next(nowMS:40_800,gate:gate)?.sequence,2);XCTAssertNil(p.next(nowMS:40_800,gate:gate));XCTAssertNil(p.next(nowMS:40_801,gate:gate))
    }
    func testAtMostFourClipsPerTurn() throws {
        var p=try policy();for n in 0..<4 {XCTAssertEqual(p.next(nowMS:800+Int64(n)*10_000,gate:gate)?.sequence,n+1)}
        XCTAssertNil(p.next(nowMS:100_000,gate:gate))
    }
    func testMuteVoiceOffAudioBusyAndAnswerPlayingDoNotConsumeCue() throws {
        for blocked in [MainSearchProgressPolicy.AudioGate(owner:owner,voiceEnabled:false),.init(owner:owner,muted:true),.init(owner:owner,audioBusy:true),.init(owner:owner,answerPlaying:true)] {
            var p=try policy();XCTAssertNil(p.next(nowMS:20_000,gate:blocked));XCTAssertEqual(p.next(nowMS:20_001,gate:gate)?.sequence,1)
        }
    }
    func testInactiveOrNoPendingWorkPermanentlyEndsPolicy() throws {
        for blocked in [MainSearchProgressPolicy.AudioGate(owner:owner,active:false),.init(owner:owner,workPending:false)] {
            var p=try policy();XCTAssertNil(p.next(nowMS:800,gate:blocked));XCTAssertNil(p.next(nowMS:20_000,gate:gate))
        }
    }
    func testStaleOwnerCannotConsumeOrFinishCurrentPolicy() throws {
        var p=try policy();p.finish(owner:other);XCTAssertNil(p.next(nowMS:800,gate:.init(owner:other,active:false)));XCTAssertEqual(p.next(nowMS:801,gate:gate)?.sequence,1)
    }
    func testStagesComeFromObservedWorkNotElapsedTime() throws {
        var p=try policy();XCTAssertEqual(p.next(nowMS:100_000,gate:gate)?.notice,.generalStart);XCTAssertEqual(p.next(nowMS:110_000,gate:gate)?.notice,.searchContinues)
    }
    func testObservedReadingAndRepairAnnouncedOnceEachThenLiveness() throws {
        var p=try policy();p.observe(owner:owner,stage:.readingSources);XCTAssertEqual(p.next(nowMS:800,gate:gate)?.notice,.readingSources);XCTAssertEqual(p.next(nowMS:10_800,gate:gate)?.notice,.searchContinues)
        p.observe(owner:owner,stage:.checkingDetails);XCTAssertEqual(p.next(nowMS:20_800,gate:gate)?.notice,.checkingDetails);XCTAssertEqual(p.next(nowMS:30_800,gate:gate)?.notice,.searchContinues)
    }
    func testStaleStageCallbacksCannotChangeNotice() throws {
        var p=try policy();p.observe(owner:other,stage:.readingSources);XCTAssertEqual(p.next(nowMS:800,gate:gate)?.notice,.generalStart)
    }
    func testPreparingStageIsTerminalUntilAnActualNewToolRound() throws {
        var p=try policy();p.observe(owner:owner,stage:.preparingAnswer);p.observe(owner:owner,stage:.readingSources);XCTAssertEqual(p.next(nowMS:800,gate:gate)?.notice,.preparingAnswer)
        p.resumeSearch(owner:owner);XCTAssertEqual(p.next(nowMS:10_800,gate:gate)?.notice,.searchContinues)
    }
    func testAssetLoadCompletionRequiresSameStageAndExactCue() throws {
        var p=try policy();let first=try XCTUnwrap(p.next(nowMS:800,gate:gate));XCTAssertTrue(p.canPlay(first,gate:gate))
        p.observe(owner:owner,stage:.readingSources);XCTAssertFalse(p.canPlay(first,gate:gate));let second=try XCTUnwrap(p.next(nowMS:10_800,gate:gate));XCTAssertTrue(p.canPlay(second,gate:gate));XCTAssertFalse(p.canPlay(first,gate:gate))
    }
    func testCueFromAnotherPolicyCannotPlayEvenWithMatchingOwnerAndSequence() throws {
        var p=try policy(),otherPolicy=try policy();let cue=try XCTUnwrap(p.next(nowMS:800,gate:gate));_=otherPolicy.next(nowMS:800,gate:gate);XCTAssertFalse(otherPolicy.canPlay(cue,gate:gate))
    }
    func testPlaybackRecheckHonorsAllAudioGatesAfterAssetRead() throws {
        var p=try policy();let cue=try XCTUnwrap(p.next(nowMS:800,gate:gate))
        for denied in [MainSearchProgressPolicy.AudioGate(owner:other),.init(owner:owner,active:false),.init(owner:owner,workPending:false),.init(owner:owner,voiceEnabled:false),.init(owner:owner,muted:true),.init(owner:owner,audioBusy:true),.init(owner:owner,answerPlaying:true)] {XCTAssertFalse(p.canPlay(cue,gate:denied))}
        p.finish(owner:owner);XCTAssertFalse(p.canPlay(cue,gate:gate));p.resumeSearch(owner:owner);XCTAssertNil(p.next(nowMS:20_000,gate:gate))
    }
    func testClockRollbackAndOverflowDoNotEmit() throws {
        var p=try policy();XCTAssertNil(p.next(nowMS:99,gate:gate));_=p.next(nowMS:800,gate:gate);XCTAssertNil(p.next(nowMS:799,gate:gate))
        var huge=try MainSearchProgressPolicy(owner:owner,startNotice:.generalStart,startedAtMS:Int64.min);XCTAssertNil(huge.next(nowMS:Int64.max,gate:gate))
    }
    func testInvalidConfigurationAndNonStartCategoryRejected() {
        for notice in [MainSearchProgressPolicy.Notice.readingSources,.checkingDetails,.preparingAnswer,.searchContinues] {XCTAssertThrowsError(try MainSearchProgressPolicy(owner:owner,startNotice:notice,startedAtMS:0))}
        XCTAssertThrowsError(try MainSearchProgressPolicy(owner:owner,startNotice:.generalStart,startedAtMS:0,initialDelayMS:-1));XCTAssertThrowsError(try MainSearchProgressPolicy(owner:owner,startNotice:.generalStart,startedAtMS:0,intervalMS:0));XCTAssertThrowsError(try MainSearchProgressPolicy(owner:owner,startNotice:.generalStart,startedAtMS:0,maxFollowups:4))
    }
    func testResumingToolRoundKeepsTimingAndTotalCap() throws {
        var p=try policy();for n in 0..<4 {p.resumeSearch(owner:owner);_=p.next(nowMS:800+Int64(n)*10_000,gate:gate)}
        p.resumeSearch(owner:owner);XCTAssertNil(p.next(nowMS:80_000,gate:gate))
    }
    func testZeroDelayAndNoFollowupsAllowsOnlyOneClip() throws {
        var p=try MainSearchProgressPolicy(owner:owner,startNotice:.searchWait,startedAtMS:0,initialDelayMS:0,maxFollowups:0)
        XCTAssertEqual(p.next(nowMS:0,gate:gate)?.notice,.searchWait);XCTAssertNil(p.next(nowMS:10_000,gate:gate))
    }
}
