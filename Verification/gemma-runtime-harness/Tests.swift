import Foundation
import XCTest
import LiteRTLM
import TanosiCore
@testable import GemmaRuntimeHarness

final class GemmaRuntimeTests:XCTestCase {
    func testMemoWithoutLoadedModelUsesAndroidExcerpt() async throws {
        let runtime=fixture();let answer=try await runtime.summarizeVoiceMemo(transcript:"  현장 메모  ")
        XCTAssertEqual(answer,VoiceMemoPolicy.fallbackSummary("현장 메모"));XCTAssertTrue(GemmaMock.access {$0.messages.isEmpty})
    }
    func testMemoUsesE4BAndFreshTextOnlyConversationWithAndroidPrompt() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));try await runtime.load(.e4b,file:file(.e4b))
        GemmaMock.access {$0.output="점검 결과를 정리했어요."}
        let answer=try await runtime.summarizeVoiceMemo(transcript:"점검 완료")
        XCTAssertEqual(answer,"점검 결과를 정리했어요.")
        _ = try await runtime.summarizeVoiceMemo(transcript:"다음 기록")
        GemmaMock.access {s in
            XCTAssertEqual(s.conversations.count,2);XCTAssertTrue(s.paths.allSatisfy {$0.contains("E4B")})
            XCTAssertTrue(s.conversations.allSatisfy {!$0.automaticToolCalling})
            XCTAssertEqual(s.messages[0].contents.count,1)
            XCTAssertTrue(s.messages[0].toString.hasPrefix("사용자 요청: 이 기록을 요약하고 할 일 후보를 찾아줘\n음성 기록: 점검 완료\n"))
            XCTAssertFalse(s.messages[1].toString.contains("점검 완료"))
        }
    }
    func testMemoUsesE2BWhenOnlyItIsReady() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b))
        _ = try await runtime.summarizeVoiceMemo(transcript:"메모")
        XCTAssertTrue(GemmaMock.access {$0.paths[0].contains("E2B")})
    }
    func testMemoNativeErrorFallsBackInsteadOfBlockingAudioSave() async throws {
        let runtime=fixture();try await runtime.load(.e4b,file:file(.e4b));GemmaMock.access {$0.failGeneration=true}
        let answer=try await runtime.summarizeVoiceMemo(transcript:"보존할 내용")
        XCTAssertEqual(answer,VoiceMemoPolicy.fallbackSummary("보존할 내용"))
    }
    func testMemoDuringActivePhotoUsesFallbackWithoutCancellingPhoto() async throws {
        let runtime=fixture();try await runtime.load(.e4b,file:file(.e4b));GemmaMock.access {$0.holdGeneration=true}
        let photo=Task{try await self.image(runtime)};await until {GemmaMock.access {$0.generating}}
        let answer=try await runtime.summarizeVoiceMemo(transcript:"메모")
        XCTAssertEqual(answer,VoiceMemoPolicy.fallbackSummary("메모"));XCTAssertEqual(GemmaMock.access {$0.cancels},0)
        GemmaMock.finishGeneration();_ = try await photo.value
    }
    func testMemoInvalidOutputsCannotReplaceOriginalExcerpt() async throws {
        let runtime=fixture();try await runtime.load(.e4b,file:file(.e4b))
        for output in [" ",String(repeating:"a",count:32769),"unexpected tool"] {
            GemmaMock.access {$0.output=output;$0.toolCall=(output=="unexpected tool")}
            let answer=try await runtime.summarizeVoiceMemo(transcript:"원문")
            XCTAssertEqual(answer,VoiceMemoPolicy.fallbackSummary("원문"))
        }
    }
    func testMemoDisclosureGuardMatchesAndroidForNativeAndExcerptAnswers() async throws {
        let runtime=fixture();try await runtime.load(.e4b,file:file(.e4b))
        for output in ["기억해요", "전에 말씀하셨어요", "알고 있어요", "선호하신다고 하셨어요", "정보에 따르면"] {
            GemmaMock.access {$0.output=output}
            let answer=try await runtime.summarizeVoiceMemo(transcript:"메모")
            XCTAssertEqual(answer,"요청하신 결과를 준비했습니다.")
        }
        try await runtime.unload(.e4b)
        let fallback=try await runtime.summarizeVoiceMemo(transcript:"전에 알려준 내용")
        XCTAssertEqual(fallback,"요청하신 결과를 준비했습니다.")
    }
    func testCancelledMemoRetainsEngineUntilRealReturnAndThrowsCancellation() async throws {
        let runtime=fixture();try await runtime.load(.e4b,file:file(.e4b));GemmaMock.access {$0.holdGeneration=true}
        let memo=Task{try await runtime.summarizeVoiceMemo(transcript:"메모")};await until {GemmaMock.access {$0.generating}}
        memo.cancel();await until {GemmaMock.access {$0.cancels==1}}
        do{try await runtime.unload(.e4b);XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.busy)}
        GemmaMock.finishGeneration();do{_ = try await memo.value;XCTFail()}catch{XCTAssertTrue(error is CancellationError)}
        try await runtime.unload(.e4b)
    }
    func testBlankAndOversizedMemoInputsDoNotEnterNativeEngine() async throws {
        let runtime=fixture();try await runtime.load(.e4b,file:file(.e4b))
        for input in [" \n",String(repeating:"가",count:100001)] {
            let answer=try await runtime.summarizeVoiceMemo(transcript:input)
            XCTAssertEqual(answer,VoiceMemoPolicy.fallbackSummary(input))
        }
        XCTAssertTrue(GemmaMock.access {$0.messages.isEmpty})
    }
    func testWarmUpUsesSelectedModelAndDisposableTextConversation() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));try await runtime.load(.e4b,file:file(.e4b))
        let elapsed=try await runtime.warmUp(.e2b);XCTAssertGreaterThanOrEqual(elapsed,0)
        GemmaMock.access {s in XCTAssertEqual(s.messages[0].contents,[.text("준비 확인입니다. OK만 답하세요.")]);XCTAssertEqual(s.conversations.count,1);XCTAssertTrue(s.paths[0].contains("E2B"))}
        _ = try await image(runtime);XCTAssertEqual(GemmaMock.access {$0.conversations.count},2)
    }
    func testBenchmarkUsesTwoTurnsInOneNewConversation() async throws {
        let runtime=fixture();try await runtime.load(.e4b,file:file(.e4b))
        let times=try await runtime.benchmark(.e4b);XCTAssertEqual(times.count,2);XCTAssertTrue(times.allSatisfy {$0>=0})
        GemmaMock.access {s in XCTAssertEqual(s.messages.count,2);XCTAssertEqual(s.conversations.count,1);XCTAssertEqual(s.messages[0].contents,s.messages[1].contents)}
    }
    func testWarmUpWithoutSelectedLoadedEngineCannotReturnSuccess() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b))
        do{_ = try await runtime.warmUp(.e4b);XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.load)}
        XCTAssertTrue(GemmaMock.access {$0.messages.isEmpty})
    }
    func testWarmUpFailureCannotBeReportedAsTimingSuccess() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));GemmaMock.access {$0.output=""}
        do{_ = try await runtime.warmUp(.e2b);XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.invalidOutput)}
    }
    func testCancelledBenchmarkRetainsEngineUntilReturnAndSkipsSecondTurn() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));GemmaMock.access {$0.holdGeneration=true}
        let task=Task{try await runtime.benchmark(.e2b)};await until {GemmaMock.access {$0.generating}};task.cancel()
        await until {GemmaMock.access {$0.cancels==1}}
        do{try await runtime.unload(.e2b);XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.busy)}
        GemmaMock.finishGeneration();do{_ = try await task.value;XCTFail()}catch{XCTAssertTrue(error is CancellationError)}
        XCTAssertEqual(GemmaMock.access {$0.messages.count},1);try await runtime.unload(.e2b)
    }
    func fixture()->GemmaPhotoRuntime{GemmaMock.reset();return GemmaPhotoRuntime(cacheRoot:FileManager.default.temporaryDirectory.appendingPathComponent("tanoci-gemma-mock"),verifyFile:{_,_ in})}
    func file(_ kind:GemmaModelKind)->URL{FileManager.default.temporaryDirectory.appendingPathComponent(GemmaModelArtifact.model(kind).filename)}
    func image(_ runtime:GemmaPhotoRuntime) async throws ->PhotoAnswer{try await runtime.analyze(jpeg:Data([1,2,3]),question:"무슨 꽃인가요?",recognizedText:"OCR text")}
    func until(_ condition:()->Bool)async{for _ in 0..<200{if condition(){return};try? await Task.sleep(nanoseconds:5_000_000)};XCTFail("Expected mock engine state")}
    func testAbsentModelUsesExplicitRecognizedTextWithoutStartingEngine() async throws{
        let runtime=fixture();let answer=try await image(runtime)
        XCTAssertEqual(answer.method,.recognizedText);XCTAssertTrue(answer.text.contains("OCR text"));XCTAssertTrue(GemmaMock.access {$0.configs.isEmpty})
    }
    func testFirstModelStillLoadingDoesNotRemoveOCRFallback() async throws{
        let runtime=fixture();GemmaMock.access {$0.holdInit=true}
        let task=Task{try await runtime.load(.e2b,file:self.file(.e2b))};await until {GemmaMock.access {$0.initializing}}
        let answer=try await image(runtime);XCTAssertEqual(answer.method,.recognizedText)
        GemmaMock.finishInit();_ = try await task.value
    }
    func testImageUsesE4BBeforeAlreadyLoadedE2B() async throws{
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));try await runtime.load(.e4b,file:file(.e4b))
        let answer=try await image(runtime);XCTAssertEqual(answer.method,.onDeviceImage)
        XCTAssertTrue(GemmaMock.access {$0.paths[0].contains("E4B")})
    }
    func testLoadedE2BCanAnswerWhenE4BIsAbsent() async throws{
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));let answer=try await image(runtime)
        XCTAssertEqual(answer.method,.onDeviceImage);XCTAssertTrue(GemmaMock.access {$0.paths[0].contains("E2B")})
    }
    func testGPUFailureRetriesCPUWithSeparateCPUImageAndAudioBackends() async throws{
        let runtime=fixture();GemmaMock.access {$0.failGPU=true}
        let backend=try await runtime.load(.e2b,file:file(.e2b));XCTAssertEqual(backend,"CPU")
        GemmaMock.access {s in XCTAssertEqual(s.configs.map(\.backend),[.gpu,.cpu()]);XCTAssertTrue(s.configs.allSatisfy {$0.visionBackend == .cpu() && $0.audioBackend == .cpu()})}
    }
    func testBothLoadFailuresNeverMarkModelReady() async throws{
        let runtime=fixture();GemmaMock.access {$0.failGPU=true;$0.failCPU=true}
        do{try await runtime.load(.e2b,file:file(.e2b));XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.load)}
        let ready=await runtime.readyModels();XCTAssertTrue(ready.isEmpty)
    }
    func testVerifierFailureNeverCreatesEngine() async throws{
        _ = fixture();let runtime=GemmaPhotoRuntime(verifyFile:{_,_ in throw GemmaModelFailure.integrity})
        do{try await runtime.load(.e4b,file:file(.e4b));XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.integrity)}
        XCTAssertTrue(GemmaMock.access {$0.configs.isEmpty})
    }
    func testEachImageUsesFreshConversationAndOriginalQuestionWithoutOCRPrompt() async throws{
        let runtime=fixture();try await runtime.load(.e4b,file:file(.e4b));_ = try await image(runtime);_ = try await image(runtime)
        GemmaMock.access {s in
            XCTAssertEqual(s.conversations.count,2);XCTAssertTrue(s.conversations.allSatisfy {!$0.automaticToolCalling})
            XCTAssertEqual(s.messages[0].contents,[.imageData(Data([1,2,3])),.text("무슨 꽃인가요?")])
            XCTAssertTrue(s.conversations[0].systemMessage!.toString.contains("당신은 TANOCI의 개인 AI"))
        }
    }
    func testLoadedGenerationFailureCannotFallBackToOCRSuccess() async throws{
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));GemmaMock.access {$0.failGeneration=true}
        do{_ = try await image(runtime);XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.generation)}
    }
    func testBlankModelOutputCannotBeSavedAsAnalysis() async throws{
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));GemmaMock.access {$0.output=" \n"}
        do{_ = try await image(runtime);XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.invalidOutput)}
    }
    func testOversizeOutputCannotEscapePhotoRecordLimit() async throws{
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));GemmaMock.access {$0.output=String(repeating:"a",count:32769)}
        do{_ = try await image(runtime);XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.invalidOutput)}
    }
    func testUnexpectedToolCallCannotBeTreatedAsPhotoAnswer() async throws{
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));GemmaMock.access {$0.toolCall=true}
        do{_ = try await image(runtime);XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.invalidOutput)}
    }
    func testCancelRetainsBusyUntilNativeGenerationActuallyReturns() async throws{
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));GemmaMock.access {$0.holdGeneration=true}
        let task=Task{try await self.image(runtime)};await until {GemmaMock.access {$0.generating}};task.cancel()
        await until {GemmaMock.access {$0.cancels==1}}
        do{try await runtime.unload(.e2b);XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.busy)}
        do{try await runtime.load(.e4b,file:file(.e4b));XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.busy)}
        do{_ = try await image(runtime);XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.busy)}
        GemmaMock.finishGeneration();do{_ = try await task.value;XCTFail()}catch{XCTAssertTrue(error is CancellationError)}
        let busy=await runtime.isBusy();XCTAssertFalse(busy);try await runtime.unload(.e2b)
    }
    func testCancellationDuringEngineInitCannotPublishReadyOrRetryCPU() async throws{
        let runtime=fixture();GemmaMock.access {$0.holdInit=true}
        let task=Task{try await runtime.load(.e2b,file:self.file(.e2b))};await until {GemmaMock.access {$0.initializing}}
        task.cancel();GemmaMock.finishInit();do{_ = try await task.value;XCTFail()}catch{XCTAssertTrue(error is CancellationError)}
        let ready=await runtime.readyModels();XCTAssertTrue(ready.isEmpty);XCTAssertEqual(GemmaMock.access {$0.configs.count},1)
    }
    func testInvalidImageAndQuestionNeverEnterNativeGeneration() async throws{
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b))
        do{_ = try await runtime.analyze(jpeg:Data(),question:"",recognizedText:"");XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.invalidInput)}
        do{_ = try await runtime.analyze(jpeg:Data([1]),question:String(repeating:"a",count:2001),recognizedText:"");XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.invalidInput)}
        XCTAssertTrue(GemmaMock.access {$0.messages.isEmpty})
    }
    func testUnloadReturnsSubsequentAnalysisToExplicitOCRBranch() async throws{
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));try await runtime.unload(.e2b)
        let answer=try await image(runtime);XCTAssertEqual(answer.method,.recognizedText)
    }
    func testInitReturnWithoutInitializedEngineCannotClaimReady() async throws{
        let runtime=fixture();GemmaMock.access {$0.initialized=false}
        do{try await runtime.load(.e2b,file:file(.e2b));XCTFail()}catch{XCTAssertEqual(error as? GemmaModelFailure,.load)}
        let ready=await runtime.readyModels();XCTAssertTrue(ready.isEmpty)
    }

    func testRollingStateRequiresReadyE2BWithoutE4BFallback() async throws {
        let runtime=fixture();let empty=try await runtime.summarizeConversationState(prompt:"상태 요약");XCTAssertNil(empty)
        try await runtime.load(.e4b,file:file(.e4b));let e4bOnly=try await runtime.summarizeConversationState(prompt:"상태 요약");XCTAssertNil(e4bOnly)
        XCTAssertTrue(GemmaMock.access{$0.messages.isEmpty})
    }
    func testRollingStateUsesE2BAndDisposableTextOnlyConversation() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));try await runtime.load(.e4b,file:file(.e4b))
        GemmaMock.access{$0.output="사용자는 부산 여행을 준비한다."}
        let result=try await runtime.summarizeConversationState(prompt:"첫 상태 갱신");XCTAssertEqual(result,"사용자는 부산 여행을 준비한다.")
        _=try await runtime.summarizeConversationState(prompt:"두 번째 상태 갱신")
        GemmaMock.access{s in XCTAssertEqual(s.conversations.count,2);XCTAssertTrue(s.paths.allSatisfy{$0.contains("E2B")})
            XCTAssertTrue(s.conversations.allSatisfy{!$0.automaticToolCalling});XCTAssertEqual(s.messages[0].contents,[.text("첫 상태 갱신")]);XCTAssertEqual(s.messages[1].contents,[.text("두 번째 상태 갱신")])}
    }
    func testRollingStateBusyPhotoSkipsWithoutCancellingForeground() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));GemmaMock.access{$0.holdGeneration=true}
        let photo=Task{try await self.image(runtime)};await until{GemmaMock.access{$0.generating}}
        let summary=try await runtime.summarizeConversationState(prompt:"상태 요약");XCTAssertNil(summary);XCTAssertEqual(GemmaMock.access{$0.cancels},0)
        GemmaMock.finishGeneration();_=try await photo.value
    }
    func testRollingStateCancellationRetainsNativeOwnerUntilRetirement() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b));GemmaMock.access{$0.holdGeneration=true}
        let summary=Task{try await runtime.summarizeConversationState(prompt:"상태 요약")};await until{GemmaMock.access{$0.generating}}
        summary.cancel();await until{GemmaMock.access{$0.cancels==1}}
        let second=try await runtime.summarizeConversationState(prompt:"새 상태");XCTAssertNil(second)
        do{try await runtime.unload(.e2b);XCTFail("early release")}catch{XCTAssertEqual(error as? GemmaModelFailure,.busy)}
        GemmaMock.finishGeneration();do{_=try await summary.value;XCTFail("cancel swallowed")}catch{XCTAssertTrue(error is CancellationError)}
        GemmaMock.access{$0.holdGeneration=false};_=try await runtime.summarizeConversationState(prompt:"새 상태")
        XCTAssertEqual(GemmaMock.access{$0.cancels},1)
    }
    func testRollingStateFailureOrInvalidNativeOutputReturnsNoSummary() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b))
        for output in [" ",String(repeating:"가",count:32769),"unexpected tool"] {
            GemmaMock.access{$0.output=output;$0.toolCall=output=="unexpected tool"}
            let result=try await runtime.summarizeConversationState(prompt:"상태 요약");XCTAssertNil(result)
        }
        GemmaMock.access{$0.toolCall=false;$0.failGeneration=true};let result=try await runtime.summarizeConversationState(prompt:"상태 요약");XCTAssertNil(result)
    }
    func testRollingStateEmptyOrOversizedPromptCannotStartNativeInference() async throws {
        let runtime=fixture();try await runtime.load(.e2b,file:file(.e2b))
        for prompt in [" ",String(repeating:"가",count:10001)]{let result=try await runtime.summarizeConversationState(prompt:prompt);XCTAssertNil(result)}
        XCTAssertTrue(GemmaMock.access{$0.messages.isEmpty})
    }
    @MainActor func testRollingStateUpdaterUsesActualRuntimeAndPreservesStoreWhenUnavailable() async throws {
        let runtime=fixture();var bytes:Data?
        let store=RollingConversationStateStore(read:{bytes},write:{bytes=$0})
        let updater=RollingConversationStateUpdater(store:store,generate:{try await runtime.summarizeConversationState(prompt:$0)})
        let unavailable=await updater.updateNow(user:"부산으로 여행 가요",answer:"여행 일정을 정리해요.");XCTAssertNil(unavailable);XCTAssertNil(bytes)
        try await runtime.load(.e2b,file:file(.e2b));GemmaMock.access{$0.output="갱신된 상태: 사용자는 부산 여행을 준비한다."}
        let result=await updater.updateNow(user:"부산으로 여행 가요",answer:"여행 일정을 정리해요.")
        XCTAssertEqual(result,"사용자는 부산 여행을 준비한다.");XCTAssertEqual(store.load(),result)
        XCTAssertTrue(GemmaMock.access{$0.messages[0].toString.contains("버릴 것: 인사, 비서가 되물은 내용")})
    }
}
