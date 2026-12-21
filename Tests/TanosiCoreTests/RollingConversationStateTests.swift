import Foundation
import XCTest
@testable import TanosiCore

private actor RollingGeneratorFixture {
    var output:String?="사용자는 다음 주 부산 여행을 준비한다.",count=0,prompts:[String]=[],held=false,fail=false
    var waiter:CheckedContinuation<Void,Never>?
    func configure(output:String?="사용자는 다음 주 부산 여행을 준비한다.",held:Bool=false,fail:Bool=false){self.output=output;self.held=held;self.fail=fail}
    func generate(_ prompt:String)async throws->String?{count += 1;prompts.append(prompt);if held{await withCheckedContinuation{waiter=$0}};if fail{throw WeatherFailure.failed};return output}
    func release(){held=false;waiter?.resume();waiter=nil}
}
private actor RollingDelayFixture {
    var durations:[UInt64]=[],waiters:[CheckedContinuation<Void,Never>]=[]
    func sleep(_ duration:UInt64)async{durations.append(duration);await withCheckedContinuation{waiters.append($0)}}
    func release(){let old=waiters;waiters=[];for waiter in old{waiter.resume()}}
}
@MainActor final class RollingConversationStateTests:XCTestCase {
    private let now=Date(timeIntervalSince1970:1_791_345_600)
    private let summary="사용자는 다음 주 부산 여행을 준비한다."
    private func wait(_ predicate:@MainActor ()async->Bool)async throws {
        for _ in 0..<2000{if await predicate(){return};try await Task.sleep(nanoseconds:1_000_000)}
        XCTFail("operation did not start");throw CancellationError()
    }
    private func event(_ type:String,_ fields:[String:Any]=[:])throws->Data{var value=fields;value["type"]=type;return try JSONSerialization.data(withJSONObject:value)}
    private func turn(_ memory:ConversationMemory,_ machine:inout OmniProtocol,busy:Bool=false)throws {
        for (type,fields):(String,[String:Any]) in [("session.created",[:]),("session.updated",[:]),("input_audio_buffer.speech_started",["item_id":"u"]),("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":"다음 주 부산 여행 계획"]),("response.created",["response":["id":"r"]]),("response.text.done",["response_id":"r","text":"부산 일정을 함께 정리해요."]),("response.done",["response":["id":"r","status":"completed","output":[]]])]{let actions=try machine.receive(event(type,fields));memory.receive(actions,from:machine,playbackBusy:busy,communicationPending:false)}
    }
    func testPromptMatchesAndroidUserFactsInstruction()async {
        let text=RollingConversationSummary.prompt(previous:"이전 계획",user:"부산 가요",answer:"언제 가세요?")
        XCTAssertEqual(text,"아래 대화 상태를 갱신해 한 문단으로 다시 쓰세요.\n120자 이내. 설명 없이 갱신된 상태만 출력하세요.\n남길 것: 사용자가 말한 사실과 정한 것, 지금 화제.\n버릴 것: 인사, 비서가 되물은 내용, 비서가 제안한 것, 이미 끝난 일.\n\n이전 상태: 이전 계획\n사용자: 부산 가요\n비서: 언제 가세요?")
    }
    func testPromptBoundsEachTurnInUTF16WithoutBreakingEmoji()async {
        let text=RollingConversationSummary.prompt(previous:nil,user:String(repeating:"😀",count:101),answer:String(repeating:"가",count:201))
        XCTAssertTrue(text.hasSuffix("사용자: "+String(repeating:"😀",count:100)+"\n비서: "+String(repeating:"가",count:200)));XCTAssertFalse(text.contains("이전 상태:"))
    }
    func testCleanPrefixesAndWhitespaceMatchAndroid()async {
        XCTAssertEqual(RollingConversationSummary.clean("  갱신된 상태:상태: 사용자는\n\t부산 여행을 준비한다.  "),"사용자는 부산 여행을 준비한다.")
    }
    func testCleanRequiresEightUnitsAndRejectsBlank()async {
        XCTAssertNil(RollingConversationSummary.clean("   "));XCTAssertNil(RollingConversationSummary.clean("1234567"));XCTAssertEqual(RollingConversationSummary.clean("12345678"),"12345678")
    }
    func testCleanPrefersLastSentenceBoundaryWithinCap()async {
        let text=String(repeating:"가",count:95)+"다."+String(repeating:"나",count:50)
        XCTAssertEqual(RollingConversationSummary.clean(text),String(repeating:"가",count:95)+"다.")
    }
    func testCleanFallsBackToScalarSafe120UnitCut()async {
        let text=String(repeating:"😀",count:100);let result=RollingConversationSummary.clean(text)
        XCTAssertEqual(result,String(repeating:"😀",count:60));XCTAssertEqual(result?.utf16.count,120)
    }
    func testControlOutputRejectedBeforeTruncation()async {
        XCTAssertNil(RollingConversationSummary.clean(String(repeating:"가",count:140)+"<|analysis|>"))
        XCTAssertFalse(RollingConversationSummary.prompt(previous:"<think>bad",user:"질문",answer:"답변").contains("이전 상태:"))
    }
    func testStoreUsesConversationOriginAnd24HourInclusiveTTL()async {
        var data:Data?,clock=now;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{clock})
        XCTAssertTrue(store.save(summary));XCTAssertEqual(store.load(),summary)
        clock=now.addingTimeInterval(86400);XCTAssertEqual(store.load(),summary)
        clock=now.addingTimeInterval(86400.001);XCTAssertNil(store.load());XCTAssertNotNil(data)
    }
    func testEvaluationStateCannotEnterLiveStore()async {
        var data:Data?;let eval=RollingConversationStateStore(read:{data},write:{data=$0},evaluation:true,now:{self.now})
        let live=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now})
        XCTAssertTrue(eval.save(summary));XCTAssertNil(live.load());XCTAssertEqual(eval.load(),summary)
    }
    func testInvalidLegacyControlOrFutureBytesAreRetainedButNotRead()async throws {
        for raw in ["{\"summary\":\"legacy\"}","not-json",String(repeating:"x",count:8193)] {
            var data:Data?=Data(raw.utf8);let original=data
            let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now});XCTAssertNil(store.load());XCTAssertEqual(data,original)
        }
        var data:Data?,clock=now;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{clock});store.save(summary);clock=now.addingTimeInterval(-1);XCTAssertNil(store.load())
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(data)) as? [String:Any]);json["summary"]="<think>private";data=try JSONSerialization.data(withJSONObject:json);clock=now;XCTAssertNil(store.load())
    }
    func testInvalidSaveDoesNotOverwritePriorState()async {
        var data:Data?,clock=now;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{clock});store.save(summary);let original=data
        for text in [" ","<think>bad",String(repeating:"가",count:121)]{XCTAssertFalse(store.save(text));XCTAssertEqual(data,original)}
        clock=Date(timeIntervalSince1970:0);XCTAssertFalse(store.save(summary));XCTAssertEqual(data,original)
    }
    func testLocalMergePrefersStateAndPreservesRecentPairs()async {
        var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now})
        let memory=ConversationMemorySnapshot(recent:[.init(user:true,text:"최근 질문")],olderTopics:"이전 주제")
        XCTAssertEqual(store.applying(to:memory),memory);store.save(summary)
        XCTAssertEqual(store.applying(to:memory).olderTopics,summary);XCTAssertEqual(store.applying(to:memory).recent,memory.recent)
        store.clear();XCTAssertEqual(store.applying(to:memory).olderTopics,"이전 주제")
    }
    func testUpdaterRollsPreviousStateThroughLocalGeneration()async throws {
        var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now});store.save(summary)
        let generator=RollingGeneratorFixture();await generator.configure(output:"사용자는 부산 여행 날짜를 정했다.")
        let updater=RollingConversationStateUpdater(store:store,generate:{try await generator.generate($0)})
        let result=await updater.updateNow(user:"금요일에 가요",answer:"확인했어요")
        XCTAssertEqual(result,"사용자는 부산 여행 날짜를 정했다.");XCTAssertEqual(store.load(),result)
        let prompts=await generator.prompts;XCTAssertTrue(prompts[0].contains("이전 상태: "+summary))
    }
    func testFailedUnavailableAndInvalidGenerationsPreserveState()async {
        var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now});store.save(summary);let original=data
        let generator=RollingGeneratorFixture(),updater=RollingConversationStateUpdater(store:store,generate:{try await generator.generate($0)})
        for output:String? in [nil,"짧음","<analysis>malformed"]{await generator.configure(output:output);let result=await updater.updateNow(user:"확정 사실",answer:"답변");XCTAssertNil(result);XCTAssertEqual(data,original)}
        await generator.configure(fail:true);let result=await updater.updateNow(user:"확정 사실",answer:"답변");XCTAssertNil(result);XCTAssertEqual(data,original)
    }
    func testQuietDelayDebouncesToNewestCompletedTurn()async throws {
        var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now}),generator=RollingGeneratorFixture(),delay=RollingDelayFixture()
        let updater=RollingConversationStateUpdater(store:store,generate:{try await generator.generate($0)},sleep:{await delay.sleep($0)})
        updater.onTurnCompleted(user:"첫 번째",answer:"응답");try await wait{await delay.durations.count==1}
        updater.onTurnCompleted(user:"두 번째",answer:"응답");try await wait{await delay.durations.count==2};await delay.release()
        try await wait{store.load() != nil};let prompts=await generator.prompts,durations=await delay.durations
        XCTAssertEqual(prompts.count,1);XCTAssertTrue(prompts[0].contains("사용자: 두 번째"));XCTAssertEqual(durations,[4_000_000_000,4_000_000_000])
    }
    func testSpeechCancellationBeforeQuietDelayStartsNoInference()async throws {
        var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now}),generator=RollingGeneratorFixture(),delay=RollingDelayFixture()
        let updater=RollingConversationStateUpdater(store:store,generate:{try await generator.generate($0)},sleep:{await delay.sleep($0)})
        updater.onTurnCompleted(user:"사용자",answer:"응답");try await wait{await delay.durations.count==1};updater.cancelPending();await delay.release()
        try await Task.sleep(nanoseconds:10_000_000);let count=await generator.count;XCTAssertEqual(count,0);XCTAssertNil(data)
    }
    func testCancellationKeepsPhysicalOwnerAndDiscardsLateResult()async throws {
        var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now}),generator=RollingGeneratorFixture();await generator.configure(held:true)
        let updater=RollingConversationStateUpdater(store:store,generate:{try await generator.generate($0)})
        let task=Task{await updater.updateNow(user:"사용자",answer:"응답")};try await wait{await generator.waiter != nil};updater.cancelPending()
        XCTAssertTrue(updater.isGenerating);let concurrent=await updater.updateNow(user:"새 질문",answer:"답변");XCTAssertNil(concurrent)
        await generator.release();let result=await task.value;XCTAssertNil(result);XCTAssertNil(data);XCTAssertFalse(updater.isGenerating)
        let fresh=await updater.updateNow(user:"새 질문",answer:"답변");XCTAssertEqual(fresh,summary)
    }
    func testResetWhileGeneratingCannotResurrectDeletedState()async throws {
        var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now});store.save(summary)
        let generator=RollingGeneratorFixture();await generator.configure(held:true)
        let updater=RollingConversationStateUpdater(store:store,generate:{try await generator.generate($0)})
        let task=Task{await updater.updateNow(user:"사용자",answer:"응답")};try await wait{await generator.waiter != nil};updater.reset();await generator.release()
        _=await task.value;XCTAssertNil(data)
    }
    func testMemorySchedulesOnlyCompletedAndDrainedTurn()async throws {
        var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now}),generator=RollingGeneratorFixture(),delay=RollingDelayFixture()
        let updater=RollingConversationStateUpdater(store:store,generate:{try await generator.generate($0)},sleep:{await delay.sleep($0)})
        let memory=ConversationMemory(repository:ConversationMemoryRepositoryFixture(),stateUpdater:updater);_=try await memory.begin(preview:false);var machine=OmniProtocol();try turn(memory,&machine,busy:true)
        memory.poll(playbackBusy:true);let before=await delay.durations;XCTAssertTrue(before.isEmpty)
        memory.poll(playbackBusy:false);memory.poll(playbackBusy:false);try await wait{await delay.durations.count==1};await delay.release();try await wait{store.load() != nil}
        let count=await generator.count;XCTAssertEqual(count,1)
    }
    func testMemoryNewSpeechCancelsPendingSummary()async throws {
        var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now}),generator=RollingGeneratorFixture(),delay=RollingDelayFixture()
        let updater=RollingConversationStateUpdater(store:store,generate:{try await generator.generate($0)},sleep:{await delay.sleep($0)})
        let memory=ConversationMemory(repository:ConversationMemoryRepositoryFixture(),stateUpdater:updater);_=try await memory.begin(preview:false);var machine=OmniProtocol();try turn(memory,&machine);memory.poll(playbackBusy:false)
        try await wait{await delay.durations.count==1};let actions=try machine.receive(event("input_audio_buffer.speech_started",["item_id":"new"]))
        memory.receive(actions,from:machine,playbackBusy:false,communicationPending:false);await delay.release();try await Task.sleep(nanoseconds:10_000_000)
        let count=await generator.count;XCTAssertEqual(count,0)
    }
    func testPreviewAndExcludedPhoneTurnCannotScheduleSummary()async throws {
        for preview in [true,false] {
            var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now}),generator=RollingGeneratorFixture(),delay=RollingDelayFixture()
            let updater=RollingConversationStateUpdater(store:store,generate:{try await generator.generate($0)},sleep:{await delay.sleep($0)})
            let memory=ConversationMemory(repository:ConversationMemoryRepositoryFixture(),stateUpdater:updater);_=try await memory.begin(preview:preview);var machine=OmniProtocol();try turn(memory,&machine)
            if !preview{memory.observeTools(calls:[.init(responseID:"r",callID:"c",name:"phone_action",arguments:"{}")],outputs:[])}
            memory.poll(playbackBusy:false);let durations=await delay.durations;XCTAssertTrue(durations.isEmpty)
        }
    }
    func testAcceptedSummarySurvivesVoiceStopButNewSessionCancelsPending()async throws {
        var data:Data?;let store=RollingConversationStateStore(read:{data},write:{data=$0},now:{self.now}),generator=RollingGeneratorFixture(),delay=RollingDelayFixture()
        let updater=RollingConversationStateUpdater(store:store,generate:{try await generator.generate($0)},sleep:{await delay.sleep($0)})
        let memory=ConversationMemory(repository:ConversationMemoryRepositoryFixture(),stateUpdater:updater);_=try await memory.begin(preview:false);var machine=OmniProtocol();try turn(memory,&machine);memory.poll(playbackBusy:false)
        try await wait{await delay.durations.count==1};memory.stop();await delay.release();try await wait{store.load() != nil}
        updater.onTurnCompleted(user:"이어서",answer:"응답");try await wait{await delay.durations.count==2};_=try await memory.begin(preview:false);await delay.release()
        try await Task.sleep(nanoseconds:10_000_000);let count=await generator.count;XCTAssertEqual(count,1);XCTAssertEqual(store.load(),summary)
    }
}
