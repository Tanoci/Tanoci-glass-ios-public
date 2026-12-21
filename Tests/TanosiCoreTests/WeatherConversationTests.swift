import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class WeatherConversationTests: XCTestCase {
    private func input(_ text: String = "그럼 내일은?", _ id: String = "next") -> OmniToolInput { .init(itemID:id,transcript:text) }
    private func event(_ type: String, _ values: [String:Any] = [:]) throws -> Data { var result=values;result["type"]=type;return try JSONSerialization.data(withJSONObject:result) }
    @discardableResult private func receive(_ type: String, _ values: [String:Any] = [:], machine: inout OmniProtocol, context: WeatherConversationContext, busy: Bool = false) throws -> [OmniAction] {
machine.cityWeatherFollowup = context.cityFollowupAvailable
        let actions=try machine.receive(event(type,values));context.receive(actions,from:machine,playbackBusy:busy);return actions
    }
    private func ready(_ context: WeatherConversationContext, tools: OmniToolConfiguration? = nil) throws -> OmniProtocol {
        var machine=OmniProtocol(tools:tools)
        try receive("session.created",machine:&machine,context:context);try receive("session.updated",machine:&machine,context:context)
        return machine
    }
    private func start(_ id: String, _ text: String?, machine: inout OmniProtocol, context: WeatherConversationContext, busy: Bool = false) throws {
        try receive("input_audio_buffer.speech_started",["item_id":id],machine:&machine,context:context,busy:busy)
        if let text {try receive("conversation.item.input_audio_transcription.completed",["item_id":id,"transcript":text],machine:&machine,context:context)}
    }
    private func answer(_ id: String = "answer", status: String = "completed", text: String = "도쿄는 맑아요.", machine: inout OmniProtocol, context: WeatherConversationContext) throws {
        try receive("response.created",["response":["id":id]],machine:&machine,context:context)
        try receive("response.text.done",["response_id":id,"text":text],machine:&machine,context:context)
        try receive("response.done",["response":["id":id,"status":status,"output":[]]],machine:&machine,context:context)
    }
    private func previous(_ context: WeatherConversationContext, text: String = "도쿄 날씨", status: String = "completed", answerText: String = "도쿄는 맑아요.") throws -> OmniProtocol {
        var machine=try ready(context);try start("city",text,machine:&machine,context:context)
        try answer(status:status,text:answerText,machine:&machine,context:context);return machine
    }
    func testWeatherConversationCompletedCityPairResolvesNextDate() async throws {
        let context=WeatherConversationContext();var machine=try previous(context)
        try start("next","그럼 내일은?",machine:&machine,context:context)
        XCTAssertEqual(context.question(for:input()),"도쿄 날씨 그럼 내일은?")
    }
    func testCityAnswerAfterWeatherClarificationRetainsUserDate() async throws {
        let context = WeatherConversationContext()
        var machine = try previous(context, text: "모래 당신라떼", answerText: "모레 날씨를 알려면 어느 도시인지 먼저 말씀해 주시겠어요?")
        try start("next", "양주.", machine: &machine, context: context)
        XCTAssertEqual(context.question(for: input("양주.")), "양주 모레 날씨")
        var requested: WeatherRequest?
        let tools = try executor(context) { request in requested = request; return .init(message: "양주의 모레 예보예요.", fromCache: false, ageSeconds: 0) }
        let output = try result(await tools.execute(calls: [call], input: input("양주.")))
        XCTAssertEqual(output["ok"] as? Bool, true)
        XCTAssertEqual(requested, .init(target: .named("양주"), date: .offset(2)))
        XCTAssertNil(context.question(for: input("안녕하세요")))
    }
    func testCityAnswerCanInterruptCompletedClarificationPlayback() async throws {
        let context = WeatherConversationContext()
        var machine = try previous(context, text: "모래 당신라떼", answerText: "모레 날씨를 알려면 어느 도시인지 먼저 말씀해 주시겠어요?")
        try start("next", "양주", machine: &machine, context: context, busy: true)
        XCTAssertEqual(context.question(for: input("양주")), "양주 모레 날씨")
    }
    func testCityClarificationDoesNotBorrowUnrelatedOrInterveningTurn() async throws {
        let context = WeatherConversationContext()
        var machine = try previous(context, text: "안녕하세요", answerText: "모레 날씨를 알려면 어느 도시인지 말씀해 주세요.")
        try start("next", "양주", machine: &machine, context: context)
        XCTAssertNil(context.question(for: input("양주")))
        context.reset()
        machine = try previous(context, text: "모래 당신라떼", answerText: "모레 날씨를 알려면 어느 도시인지 말씀해 주세요.")
        try start("other", "고마워", machine: &machine, context: context)
        try answer("other-answer", text: "천만에요", machine: &machine, context: context)
        try start("next", "양주", machine: &machine, context: context)
        XCTAssertNil(context.question(for: input("양주")))
    }
    func testWeatherConversationWrongUtteranceIdentityCannotBorrowCity() async throws {
        let context=WeatherConversationContext();var machine=try previous(context)
        try start("next","내일은?",machine:&machine,context:context)
        XCTAssertNil(context.question(for:input("내일은?","city")));XCTAssertNil(context.question(for:input("내일은?","other")))
    }
    func testWeatherConversationBargeInDiscardsNetworkCompletedButPlayingAnswer() async throws {
        let context=WeatherConversationContext();var machine=try previous(context)
        try start("next","내일은?",machine:&machine,context:context,busy:true)
        XCTAssertNil(context.question(for:input("내일은?")))
    }
    func testWeatherConversationCancelledIncompleteAndEmptyAnswersDoNotEstablishPair() async throws {
        for (status,text) in [("cancelled","맑아요"),("incomplete","맑아요"),("completed"," \n")] {
            let context=WeatherConversationContext();var machine=try previous(context,status:status,answerText:text)
            try start("next","내일은?",machine:&machine,context:context);XCTAssertNil(context.question(for:input("내일은?")))
        }
    }
    func testWeatherConversationInterveningOrdinaryCompletedTurnBreaksAdjacency() async throws {
        let context=WeatherConversationContext();var machine=try previous(context)
        try start("ordinary","고마워",machine:&machine,context:context);try answer("other",text:"천만에요",machine:&machine,context:context)
        try start("next","내일은?",machine:&machine,context:context);XCTAssertNil(context.question(for:input("내일은?")))
    }
    func testWeatherConversationInterveningUnfinishedUtteranceAlsoBreaksAdjacency() async throws {
        let context=WeatherConversationContext();var machine=try previous(context)
        try start("unfinished",nil,machine:&machine,context:context)
        try start("next","내일은?",machine:&machine,context:context);XCTAssertNil(context.question(for:input("내일은?")))
    }
    func testWeatherConversationCurrentPositionDoesNotBecomeRememberedCity() async throws {
        let context=WeatherConversationContext();var machine=try previous(context,text:"여기 날씨")
        try start("next","내일은?",machine:&machine,context:context);XCTAssertNil(context.question(for:input("내일은?")))
    }
    func testWeatherConversationExplicitPlaceAndOtherIntentsOverrideShortFollowup() async throws {
        let context=WeatherConversationContext();var machine=try previous(context)
        try start("next","부산 내일 날씨",machine:&machine,context:context)
        for text in ["부산 내일 날씨","여기 내일 날씨","내일 회의 메모 읽어줘","내일은 영어로 번역","내일은 우리 집 날씨","어제는?"] {XCTAssertNil(context.question(for:input(text)),text)}
    }
    func testWeatherConversationResetDropsInheritedAndCompletedRequests() async throws {
        let context=WeatherConversationContext();var machine=try previous(context);context.reset()
        try start("next","내일은?",machine:&machine,context:context);XCTAssertNil(context.question(for:input("내일은?")))
        context.reset();machine=try previous(context);try start("next","내일은?",machine:&machine,context:context);context.reset()
        XCTAssertNil(context.question(for:input("내일은?")))
    }
    func testWeatherConversationLateFinalASRCanCompleteAcceptedPair() async throws {
        let context=WeatherConversationContext();var machine=try ready(context)
        try start("city",nil,machine:&machine,context:context);try answer(machine:&machine,context:context)
        try receive("conversation.item.input_audio_transcription.completed",["item_id":"city","transcript":"도쿄 날씨"],machine:&machine,context:context)
        try start("next","내일은?",machine:&machine,context:context);XCTAssertEqual(context.question(for:input("내일은?")),"도쿄 날씨 내일은?")
    }
    func testWeatherConversationFailedAndConflictingASRRevokeCandidate() async throws {
        for failed in [true,false] {
            let context=WeatherConversationContext();var machine=try previous(context)
            if failed {try receive("conversation.item.input_audio_transcription.failed",["item_id":"city"],machine:&machine,context:context)}
            else {try receive("conversation.item.input_audio_transcription.completed",["item_id":"city","transcript":"부산 날씨"],machine:&machine,context:context)}
            try start("next","내일은?",machine:&machine,context:context);XCTAssertNil(context.question(for:input("내일은?")))
        }
    }
    func testWeatherConversationIgnoredOldTranscriptCannotReplaceCurrentCity() async throws {
        let context=WeatherConversationContext();var machine=try previous(context)
        try receive("conversation.item.input_audio_transcription.completed",["item_id":"old","transcript":"부산 날씨"],machine:&machine,context:context)
        try receive("unrelated.provider.event",machine:&machine,context:context)
        try start("next","내일은?",machine:&machine,context:context);XCTAssertEqual(context.question(for:input("내일은?")),"도쿄 날씨 내일은?")
    }
    func testWeatherConversationUnsupportedOrOversizeCityQuestionIsNotRetained() async throws {
        for text in ["도쿄 어제 날씨",String(repeating:" ",count:201)+"도쿄 날씨","우리 집 날씨","서울하고 부산 날씨"] {
            let context=WeatherConversationContext();var machine=try previous(context,text:text)
            try start("next","내일은?",machine:&machine,context:context);XCTAssertNil(context.question(for:input("내일은?")))
        }
    }
    func testWeatherConversationTranslationNegationAndPhoneBodyDoNotSeedWeatherCity() async throws {
        for text in ["도쿄 날씨 영어로 번역해줘","도쿄 날씨 알려주지 마","도쿄 날씨라고 문자 보내줘"] {
            let context=WeatherConversationContext();var machine=try previous(context,text:text)
            try start("next","내일은?",machine:&machine,context:context);XCTAssertNil(context.question(for:input("내일은?")))
        }
    }
    func testWeatherConversationMissingOrMismatchedVADCannotInherit() async throws {
        let context=WeatherConversationContext();var machine=try previous(context)
        try receive("input_audio_buffer.speech_started",machine:&machine,context:context);XCTAssertNil(machine.currentTurnItemID)
        XCTAssertNil(context.question(for:input("내일은?","city")))
        context.reset();machine=try previous(context);try start("next","내일은?",machine:&machine,context:context)
        try receive("input_audio_buffer.speech_stopped",["item_id":"wrong"],machine:&machine,context:context)
        XCTAssertNil(context.question(for:input("내일은?")))
    }
    private func configuration() throws -> OmniToolConfiguration {
        try .init(declarations:JSONSerialization.data(withJSONObject:[["type":"function","function":["name":"current_weather","parameters":["type":"object","properties":[:]]]]]),instructions:"날씨",receiptToolNames:["current_weather"])
    }
    func testCityOnlyFollowupRequiresWeatherTool() async throws {
        let context = WeatherConversationContext()
        var machine = try ready(context, tools: configuration())
        try start("first", "모래 당신라떼", machine: &machine, context: context)
        try answer(text: "모레 날씨를 알려면 어느 도시인지 먼저 말씀해 주시겠어요?", machine: &machine, context: context)
        try start("city", "양주.", machine: &machine, context: context)
        XCTAssertEqual(context.question(for: input("양주.", "city")), "양주 모레 날씨")
        try receive("response.created", ["response":["id":"city-answer"]], machine:&machine, context:context)
        let audio = try receive("response.audio.delta", ["response_id":"city-answer","delta":Data([1,0]).base64EncodedString()], machine:&machine, context:context)
        XCTAssertFalse(audio.contains { if case .audio = $0 { return true }; return false })
    }
    private func toolStage(_ context: WeatherConversationContext) throws -> OmniProtocol {
        var machine=try ready(context,tools:configuration());try start("city","도쿄 날씨",machine:&machine,context:context)
        try receive("response.created",["response":["id":"tool"]],machine:&machine,context:context)
        try receive("response.done",["response":["id":"tool","status":"completed","output":[["type":"function_call","call_id":"c","name":"current_weather","arguments":"{}"]]]],machine:&machine,context:context)
        return machine
    }
    func testWeatherConversationToolExecutionAloneIsNotACompletedAnswer() async throws {
        let context=WeatherConversationContext();var machine=try toolStage(context)
        try start("next","내일은?",machine:&machine,context:context);XCTAssertNil(context.question(for:input("내일은?")))
    }
    func testWeatherConversationReceiptMustMatchAndFinishPlaybackBeforeInheritance() async throws {
        for (matching,busy) in [(true,false),(true,true),(false,false)] {
            let context=WeatherConversationContext();var machine=try toolStage(context)
            _=try machine.submitToolOutputs(responseID:"tool",outputs:[.init(callID:"c",json:#"{"ok":true,"message":"도쿄는 맑아요."}"#)])
            try receive("response.created",["response":["id":"spoken"]],machine:&machine,context:context)
            try receive("response.audio.delta",["response_id":"spoken","delta":Data([1,0]).base64EncodedString()],machine:&machine,context:context)
            try receive("response.audio_transcript.done",["response_id":"spoken","item_id":"spoken-item","transcript":matching ? "도쿄는 맑아요.":"부산은 비가 와요."],machine:&machine,context:context)
            try receive("response.done",["response":["id":"spoken","status":"completed","output":[]]],machine:&machine,context:context)
            try start("next","내일은?",machine:&machine,context:context,busy:busy)
            XCTAssertEqual(context.question(for:input("내일은?")),matching && !busy ? "도쿄 날씨 내일은?":nil)
        }
    }
    func testWeatherConversationSecondDateOnlyQuestionDoesNotReachPastImmediatePair() async throws {
        let context=WeatherConversationContext();var machine=try previous(context)
        try start("first","내일은?",machine:&machine,context:context);try answer("first-answer",machine:&machine,context:context)
        try start("next","모레는?",machine:&machine,context:context);XCTAssertNil(context.question(for:input("모레는?")))
    }
    private func executor(_ context: WeatherConversationContext, lookup: @escaping @MainActor (WeatherRequest) async throws -> WeatherAnswer) throws -> MainWeatherTools {
        try .init(available:{true},state:{XCTFail("named followup must not read GPS state");throw WeatherFailure.failed},read:{XCTFail("named followup must not use current cache");throw WeatherFailure.failed},lookup:lookup,conversation:context)
    }
    private func result(_ output: [OmniToolOutput]) throws -> [String:Any] { try JSONSerialization.jsonObject(with:Data(output[0].json.utf8)) as! [String:Any] }
    private var call: OmniToolCall { .init(responseID:"r",callID:"call",name:"current_weather",arguments:"{}") }
    func testWeatherConversationToolUsesCityContextButKeepsOriginalUtteranceForDeduplication() async throws {
        let context=WeatherConversationContext();var machine=try previous(context);try start("next","그럼 내일은?",machine:&machine,context:context)
        var seen:[WeatherRequest]=[]
        let tools=try executor(context){seen.append($0);return .init(message:"도쿄의 내일은 비 예보예요.",fromCache:false,ageSeconds:0)}
        let first=try result(await tools.execute(calls:[call],input:input()));XCTAssertEqual(first["ok"] as? Bool,true)
        let second=try result(await tools.execute(calls:[.init(responseID:"r2",callID:"other",name:"current_weather",arguments:"{}")],input:input()))
        XCTAssertEqual(second["error"] as? String,"duplicate");XCTAssertEqual(seen,[.init(target:.named("도쿄"),date:.offset(1))])
    }
    func testWeatherConversationToolRejectsContextlessShortQuestionWithoutIO() async throws {
        let context=WeatherConversationContext();let tools=try executor(context){_ in XCTFail("invented city");throw WeatherFailure.failed}
        let output=try result(await tools.execute(calls:[call],input:input()));XCTAssertEqual(output["error"] as? String,"weather_intent_required")
    }
    func testWeatherConversationToolResetRevokesFollowupEvenWithSameItemID() async throws {
        let context=WeatherConversationContext();var machine=try previous(context);try start("next","그럼 내일은?",machine:&machine,context:context)
        let tools=try executor(context){_ in XCTFail("reset city");throw WeatherFailure.failed};tools.reset()
        let output=try result(await tools.execute(calls:[call],input:input()));XCTAssertEqual(output["error"] as? String,"weather_intent_required")
    }
}
