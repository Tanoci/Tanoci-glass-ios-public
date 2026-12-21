import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class WeatherSearchFallbackTests: XCTestCase {
    func testWeatherAnswerUsesSpokenTranscriptWithoutExactReceiptGate() throws {
        let tool = try MainWeatherTools(available: { true }, state: { self.facts() }, read: { throw WeatherFailure.failed })
        XCTAssertFalse(tool.configuration.receiptToolNames.contains("current_weather"))
    }
    private func facts(_ permission: MainLocationState.Permission = .precise) -> MainLocationState {
        .init(permission:permission,servicesEnabled:true,foreground:true,backgroundGranted:false,sessionReady:false,canRequestPermission:false)
    }
    private func raw(_ update: (inout [String:Any]) -> Void = { _ in }) throws -> String {
        var value: [String:Any] = ["ok":true,"search_executed":true,"location_scope":"district_only","search_region":"서울 강남구",
            "evidence":"서울 강남구 오늘 예보 자료입니다.","sources":[["title":"날씨 출처","url":"https://example.org/weather"]]]
        update(&value); return try OmniProtocol.json(value)
    }
    private func output(_ tool: MainWeatherTools, text: String = "지금 날씨 알려줘", id: String = "c") async throws -> [String:Any] {
        let outputs = try await tool.execute(calls:[.init(responseID:"r",callID:id,name:"current_weather",arguments:"{}")],input:.init(itemID:id,transcript:text))
        return try XCTUnwrap(JSONSerialization.jsonObject(with:Data(outputs[0].json.utf8)) as? [String:Any])
    }
    private func success() throws -> WeatherSnapshot {
        .init(brief:try .init(temperature:20,apparentTemperature:20,currentCode:0,todayMax:23,todayMin:15),ageSeconds:0,fromCache:false)
    }
    func testProviderFailureProducesRegionalEvidenceAndPrimaryError() async throws {
        var searches = 0
        let tool = try MainWeatherTools(available:{true},state:{self.facts()},read:{throw WeatherFailure.dns},searchFallback:{ _ in  searches += 1; return try self.raw() })
        let result = try await output(tool)
        XCTAssertTrue(WeatherSearchFallback.isEvidence(try OmniProtocol.json(result))); XCTAssertEqual(searches,1)
        XCTAssertEqual(result["primary_error"] as? String,"weather_dns"); XCTAssertNil(result["message"]); XCTAssertNotNil(result["device_location_state"])
        XCTAssertEqual(result["semantic_verification"] as? Bool,false)
    }
    func testPrimarySuccessSkipsSearch() async throws {
        let tool = try MainWeatherTools(available:{true},state:{self.facts()},read:{try self.success()},searchFallback:{ _ in  XCTFail("unneeded search"); return "" })
        let result = try await output(tool); XCTAssertEqual(result["result_type"] as? String,"weather_tool_message")
    }
    func testPermissionAndFixFailuresNeverSearch() async throws {
        for error in [WeatherFailure.permissionMissing,.locationUnavailable] {
            let tool = try MainWeatherTools(available:{true},state:{self.facts()},read:{throw error},searchFallback:{ _ in  XCTFail("must not search"); return "" })
            let result = try await output(tool); XCTAssertEqual(result["error"] as? String,error.rawValue); XCTAssertNil(result["fallback_error"])
        }
    }
    func testNamedAndDateFailuresCannotUseCurrentRegionFallback() async throws {
        for text in ["도쿄 날씨 알려줘","내일 날씨 알려줘"] {
            let tool = try MainWeatherTools(available:{true},state:{self.facts()},read:{throw WeatherFailure.dns},lookup:{ _ in throw WeatherFailure.dns },searchFallback:{ _ in  XCTFail("wrong region or date"); return "" })
            let result = try await output(tool,text:text); XCTAssertEqual(result["error"] as? String,"weather_dns"); XCTAssertNil(result["fallback_error"])
        }
    }
    func testFailedFallbackRetainsOriginalHTTPAndMessage() async throws {
        let tool = try MainWeatherTools(available:{true},state:{self.facts()},read:{throw WeatherHTTPFailure(status:503)},searchFallback:{ _ in "{\"ok\":false,\"error\":\"research_timeout\"}"})
        let result = try await output(tool); XCTAssertEqual(result["error"] as? String,"weather_http"); XCTAssertEqual(result["http_status"] as? Int,503)
        XCTAssertEqual(result["fallback_error"] as? String,"research_timeout"); XCTAssertEqual(result["message"] as? String,WeatherFailure.http.message)
    }
    func testThrownFallbackFailurePreservesPrimaryReason() async throws {
        let tool = try MainWeatherTools(available:{true},state:{self.facts()},read:{throw WeatherFailure.tls},searchFallback:{ _ in throw VoiceFailure.network})
        let result = try await output(tool); XCTAssertEqual(result["error"] as? String,"weather_tls"); XCTAssertEqual(result["fallback_error"] as? String,"weather_search_failed")
    }
    func testMalformedFallbackAndUnexecutedCachedEvidenceRejected() async throws {
        for raw in ["broken",try self.raw{$0["search_executed"]=false},try self.raw{$0["sources"]=[]},try self.raw{$0["evidence"]=" "},try self.raw{$0["search_region"]=NSNull()},try self.raw{$0["ok"]=false}] {
            XCTAssertNil(WeatherSearchFallback.evidence(raw,primaryError:"weather_dns"))
        }
    }
    func testUnsafeSourcesAndPrivateRegionRejected() async throws {
        XCTAssertNil(WeatherSearchFallback.evidence(try raw{$0["sources"]=[["url":"http://127.0.0.1/weather"]]},primaryError:"weather_dns"))
        XCTAssertNil(WeatherSearchFallback.evidence(try raw{$0["search_region"]="me@example.com"},primaryError:"weather_dns"))
    }
    func testEvidenceDropsProviderActionsAndExactMessage() async throws {
        let text = try XCTUnwrap(WeatherSearchFallback.evidence(try raw { $0["message"]="실행하세요"; $0["answer"]="가짜"; $0["places"]=["private"]; $0["latitude"]=37.5555; $0["action"]="photo" },primaryError:"weather_dns"))
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any])
        for key in ["message","answer","places","latitude","action"] { XCTAssertNil(result[key]) }
    }
    func testSearchIsNotTriggeredAfterForegroundExit() async throws {
        var active = true
        let tool = try MainWeatherTools(available:{active},state:{self.facts()},read:{active=false;throw WeatherFailure.dns},searchFallback:{ _ in  XCTFail("background search"); return "" })
        let result = try await output(tool); XCTAssertEqual(result["error"] as? String,"foreground_required")
    }
    func testPermissionRevokedBeforeSearchSkipsProvider() async throws {
        var permitted = true
        let tool = try MainWeatherTools(available:{true},state:{self.facts(permitted ? .precise : .notGranted)},read:{permitted=false;throw WeatherFailure.dns},searchFallback:{ _ in  XCTFail("revoked"); return "" })
        let result = try await output(tool); XCTAssertEqual(result["error"] as? String,"permission_missing")
    }
    func testPermissionRevokedDuringSearchDiscardsEvidence() async throws {
        var permitted = true
        let tool = try MainWeatherTools(available:{true},state:{self.facts(permitted ? .precise : .notGranted)},read:{throw WeatherFailure.dns},searchFallback:{ _ in permitted=false;return try self.raw()})
        let result = try await output(tool); XCTAssertEqual(result["error"] as? String,"permission_missing"); XCTAssertNil(result["sources"])
    }
    func testForegroundExitDuringSearchDiscardsEvidence() async throws {
        var active = true
        let tool = try MainWeatherTools(available:{active},state:{self.facts()},read:{throw WeatherFailure.dns},searchFallback:{ _ in active=false;return try self.raw()})
        let result = try await output(tool); XCTAssertEqual(result["error"] as? String,"foreground_required")
    }
    func testResetKeepsPhysicalOwnerAndDiscardsLateResult() async throws {
        var waiter: CheckedContinuation<String,Never>?
        let tool = try MainWeatherTools(available:{true},state:{self.facts()},read:{throw WeatherFailure.dns},searchFallback:{ _ in await withCheckedContinuation{waiter=$0}})
        let task = Task { try await self.output(tool) }
        for _ in 0..<1000 { if waiter != nil { break }; await Task.yield() }
        XCTAssertNotNil(waiter); tool.reset()
        let concurrent = try await output(tool,id:"second"); XCTAssertEqual(concurrent["error"] as? String,"busy")
        waiter?.resume(returning:try raw()); do { _=try await task.value; XCTFail("late result") } catch is CancellationError {} catch { XCTFail("unexpected error") }
    }
    func testFallbackCancellationIsNotConvertedToPrimaryFailure() async throws {
        let tool = try MainWeatherTools(available:{true},state:{self.facts()},read:{throw WeatherFailure.dns},searchFallback:{ _ in throw CancellationError()})
        do { _=try await output(tool); XCTFail("cancel swallowed") } catch is CancellationError {} catch { XCTFail("unexpected error") }
    }
    func testDuplicateCannotSearchAgain() async throws {
        var searches=0
        let tool=try MainWeatherTools(available:{true},state:{self.facts()},read:{throw WeatherFailure.dns},searchFallback:{ _ in  searches += 1;return try self.raw() })
        _=try await output(tool); let result=try await output(tool); XCTAssertEqual(result["error"] as? String,"duplicate");XCTAssertEqual(searches,1)
    }
    func testOversizeEvidenceBoundedAndCompleteNoticesPreserved() async throws {
        let result=try XCTUnwrap(WeatherSearchFallback.evidence(try raw { $0["evidence"]=String(repeating:"날씨 검색 근거 ",count:4000); $0["sources"]=[["url":"https://example.org/weather","license":"MIT","license_notice":"Complete notice","attribution":"Provider attribution"]] },primaryError:"weather_dns"))
        XCTAssertLessThanOrEqual(result.utf16.count,16000);XCTAssertTrue(result.contains("Complete notice"));XCTAssertTrue(result.contains("Provider attribution"))
    }
    private func machine(_ raw: String, toolName: String = "current_weather") throws -> OmniProtocol {
        let config=try OmniToolConfiguration(declarations:JSONSerialization.data(withJSONObject:[["type":"function","function":["name":toolName,"parameters":["type":"object","properties":[:]]]]]),instructions:"검사",receiptToolNames:[toolName])
        var machine=OmniProtocol(tools:config)
        for (type,fields): (String,[String:Any]) in [("session.created",[:]),("session.updated",[:]),("input_audio_buffer.speech_started",["item_id":"u"]),("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":"오늘 날씨 알려줘"]),("response.created",["response":["id":"r"]]),("response.done",["response":["id":"r","status":"completed","output":[["type":"function_call","call_id":"c","name":toolName,"arguments":"{}"]]]])] {
            var value=fields;value["type"]=type;_=try machine.receive(JSONSerialization.data(withJSONObject:value))
        }
        _=try machine.submitToolOutputs(responseID:"r",outputs:[.init(callID:"c",json:raw)]);return machine
    }
    func testValidatedWeatherEvidenceAllowsSynthesizedAnswerAudio() async throws {
        let raw=try XCTUnwrap(WeatherSearchFallback.evidence(raw(),primaryError:"weather_dns")); var value=try machine(raw)
        _=try value.receive(JSONSerialization.data(withJSONObject:["type":"response.created","response":["id":"answer"]]))
        let pcm=Data([1,0,2,0]);let actions=try value.receive(JSONSerialization.data(withJSONObject:["type":"response.audio.delta","response_id":"answer","delta":pcm.base64EncodedString()]))
        XCTAssertEqual(actions,[.audio(responseID:"answer",pcm:pcm)])
    }
    func testInvalidWeatherEvidenceCannotBypassExactReceipt() async throws {
        XCTAssertThrowsError(try machine(try raw{$0["result_type"]="weather_web_evidence";$0["primary_error"]="weather_dns";$0["sources"]=[]}))
        XCTAssertThrowsError(try machine(try raw{$0["result_type"]="weather_web_evidence";$0["primary_error"]="permission_missing"} ))
    }
    func testOtherProtectedToolCannotUseWeatherEvidenceException() async throws {
        let raw=try XCTUnwrap(WeatherSearchFallback.evidence(raw(),primaryError:"weather_dns"))
        XCTAssertThrowsError(try machine(raw,toolName:"test_tool"))
    }

    func testExplicitTodayProviderFailureUsesSameRegionSearch() async throws {
        let tool=try MainWeatherTools(available:{true},state:{self.facts()},read:{XCTFail("current instead of today");throw WeatherFailure.failed},lookup:{ request in
            XCTAssertEqual(request.date,.offset(0));throw WeatherFailure.dns
        },searchFallback:{ request in XCTAssertEqual(request.date,.offset(0));return try self.raw() })
        let result=try await output(tool,text:"오늘 날씨 알려줘");XCTAssertEqual(result["result_type"] as? String,"weather_web_evidence")
    }
    func testForegroundChangeWhileRecheckingAccessCannotStartSearch() async throws {
        var active=true,reads=0
        let tool=try MainWeatherTools(available:{active},state:{reads += 1;if reads==2 {active=false};return self.facts()},read:{throw WeatherFailure.dns},searchFallback:{ _ in XCTFail("view changed");return "" })
        let result=try await output(tool);XCTAssertEqual(result["error"] as? String,"foreground_required")
    }
    func testWeatherDeadlineMatchesAndroidFiftySeconds() async {
        var value=ConversationLiveness()
        value.observe(.toolCalls(responseID:"r",calls:[.init(responseID:"r",callID:"c",name:"current_weather",arguments:"{}")]),now:1000)
        XCTAssertNil(value.poll(now:50_999));XCTAssertEqual(value.poll(now:51_000),.responseIdle)
    }
}
