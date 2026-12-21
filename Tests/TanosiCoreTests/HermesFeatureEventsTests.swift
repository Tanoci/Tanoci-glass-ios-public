import Foundation
import XCTest
@testable import TanosiCore

@MainActor private final class HermesEventToolFixture: ConversationToolExecuting {
    let configuration: OmniToolConfiguration
    var result = "{\"ok\":true}", calls = 0, resets = 0, wrongID = false
    var hold: (@MainActor () async -> Void)?
    init() throws {
        let declarations = ["public_search","control_glasses","set_clock","open_feature","phone_action"].map {
            ["type":"function","function":["name":$0,"parameters":["type":"object","properties":[:] as [String:String]]]] as [String:Any]
        }
        configuration = try .init(declarations:JSONSerialization.data(withJSONObject:declarations),instructions:"unchanged",receiptToolNames:["set_clock"],verifyFailedReceipts:true)
    }
    func reset() { resets += 1 }
    func execute(calls values: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        calls += 1; await hold?()
        return values.map { .init(callID:wrongID ? "wrong" : $0.callID,json:result) }
    }
}
@MainActor final class HermesFeatureEventsTests: XCTestCase {
    private func active(legacy: Bool = false) async throws -> (HermesPersonalization,HermesFixtureTransport,HermesFeatureEvents) {
        let remote = HermesFixtureTransport(), service = HermesPersonalization(store:HermesMemoryCredentials(),transport:remote,now:{remote.now})
        if legacy { let paired = try await service.pair(); XCTAssertTrue(paired); let enabled = try await service.setEnabled(true); XCTAssertTrue(enabled) }
        else { let enabled = try await service.consentAndEnable(); XCTAssertTrue(enabled) }
        return (service,remote,HermesFeatureEvents(service:service))
    }
    private func call(_ name: String = "public_search", id: String = "c", args: String = "{}") -> OmniToolCall { .init(responseID:"r",callID:id,name:name,arguments:args) }
    private func input(_ text: String = "오늘 KBO 순위 찾아줘", id: String = "u") -> OmniToolInput { .init(itemID:id,transcript:text) }
    private func wrap(_ base: HermesEventToolFixture, _ service: HermesPersonalization, _ events: HermesFeatureEvents,
                      available: @escaping @MainActor () -> Bool = {true}) -> HermesTrackingTools {
        .init(base:base,service:service,events:events,lease:service.snapshot()!,available:available)
    }
    private func wait(_ ready: () -> Bool) async {
        for _ in 0..<5_000 { if ready() { return }; await Task.yield() }; XCTFail("Fixture checkpoint missing")
    }
    func testDomainClassificationMatchesAndroidAndPrioritizesMusicRepository() async {
        for (query,domain) in [("오늘 KBO 순위 찾아줘","sports_search"),("갯바위 낚시 채비 추천해줘","fishing_search"),("AI 작곡 서비스 찾아줘","music_search"),("GitHub text-to-music 공개 프로젝트 찾아줘","github_search")] {
            XCTAssertEqual(MainSearchInterestSignal.domain(query),domain,query)
        }
    }
    func testDomainClassificationRejectsPrivateQuotedThirdPartyAndAmbiguousSignals() async {
        for query in ["친구가 좋아하는 야구 뉴스 찾아줘","내 저장소 github 검색","private 음악 프로젝트 찾아줘","\"낚시\" 검색","음악과 스포츠 소식 찾아줘","Github 야구 프로젝트 찾아줘","내 계좌로 산 음악 주식 알려줘","내 전화 01012345678 야구 검색","음악 번역해줘","안녕하세요",String(repeating:"야구",count:200)] {
            XCTAssertNil(MainSearchInterestSignal.domain(query),query)
        }
    }
    func testFeatureMappingUsesOnlyAndroidAcceptedActions() async {
        for name in ["public_search","inspect_view","current_weather","current_location","navigate_place"] { XCTAssertEqual(HermesTrackingTools.feature(call(name),receipt:"{\"ok\":true}"),name) }
        for (name,args,feature) in [("control_glasses","{\"action\":\"photo\"}","camera"),("control_glasses","{\"action\":\"stop_recording\"}","camera"),("set_clock","{\"kind\":\"timer\"}","timer"),("set_clock","{\"kind\":\"alarm\"}","alarm"),("open_feature","{\"feature\":\"translation\"}","translation"),("phone_action","{}","phone")] {
            XCTAssertEqual(HermesTrackingTools.feature(call(name,args:args),receipt:"{\"ok\":true}"),feature)
        }
        for (name,args) in [("control_glasses","{\"action\":\"status\"}"),("open_feature","{\"feature\":\"navigation\"}"),("set_clock","{\"kind\":\"clock\"}"),("read_personalization","{}"),("save_note","{}")] {
            XCTAssertNil(HermesTrackingTools.feature(call(name,args:args),receipt:"{\"ok\":true}"))
        }
    }
    func testAcceptedSearchFailuresCountButRejectedIntentAndFailedNativeActionsDoNot() async {
        for error in ["public_query_required","search_subject_required","search_not_needed","search_not_required","invalid_arguments","explicit_intent_unconfirmed","communication_requires_phone_action"] {
            XCTAssertNil(HermesTrackingTools.feature(call(),receipt:"{\"ok\":false,\"error\":\"\(error)\"}"))
        }
        XCTAssertEqual(HermesTrackingTools.feature(call(),receipt:"{\"ok\":false,\"error\":\"research_timeout\"}"),"public_search")
        XCTAssertNil(HermesTrackingTools.feature(call("phone_action"),receipt:"{\"ok\":false}"))
        XCTAssertNil(HermesTrackingTools.feature(call(),receipt:"invalid"))
    }
    func testVoiceResultDoesNotWaitForMetadataAndUploadsOnlyFixedFields() async throws {
        let (service,remote,events) = try await active(), base = try HermesEventToolFixture(), tracking = wrap(base,service,events)
        var held: CheckedContinuation<Void,Never>?
        remote.override = { request in if request.endpoint == .events { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        let outputs = try await tracking.execute(calls:[call(args:"{\"query\":\"KBO PRIVATE_ARGUMENT\"}")],input:input())
        XCTAssertEqual(outputs[0].json,base.result); await wait { held != nil }
        XCTAssertEqual(tracking.configuration.declarations,base.configuration.declarations); XCTAssertEqual(tracking.configuration.receiptToolNames,base.configuration.receiptToolNames)
        let request = remote.requests.last!, body = try remote.fields(request), raw = String(decoding:request.body,as:UTF8.self)
        XCTAssertEqual(Set(body.keys),["feature","search_domain","context","request_id"])
        XCTAssertEqual(body["feature"] as? String,"public_search"); XCTAssertEqual(body["search_domain"] as? String,"sports_search")
        XCTAssertNotNil(UUID(uuidString:body["request_id"] as! String)); XCTAssertFalse(raw.contains("KBO")); XCTAssertFalse(raw.contains("PRIVATE_ARGUMENT")); XCTAssertFalse(raw.contains("오늘"))
        held?.resume(); held = nil; await wait { events.pendingCount == 0 }
    }
    func testSameTurnFeatureCountedOnceWhileDifferentFeaturesAndNextTurnRemainDistinct() async throws {
        let (service,remote,events) = try await active(), base = try HermesEventToolFixture(), tracking = wrap(base,service,events)
        _ = try await tracking.execute(calls:[call(id:"1")],input:input())
        _ = try await tracking.execute(calls:[call(id:"2")],input:input())
        _ = try await tracking.execute(calls:[call("control_glasses",id:"3",args:"{\"action\":\"photo\"}")],input:input())
        _ = try await tracking.execute(calls:[call("control_glasses",id:"4",args:"{\"action\":\"start_recording\"}")],input:input())
        _ = try await tracking.execute(calls:[call(id:"5")],input:input(id:"next"))
        await wait { events.pendingCount == 0 }
        XCTAssertEqual(service.state.featureCounts,["public_search":2,"sports_search":2,"camera":1])
        let requests = remote.requests.filter { $0.endpoint == .events }; XCTAssertEqual(requests.count,3)
        let epochs = try requests.map { (try remote.fields($0)["context"] as! [String:Any])["data_epoch"] as! Int }
        XCTAssertEqual(epochs,[0,1,2])
    }
    func testMetadataWaitsForPhysicalSettingsOwnerInsteadOfDroppingOrOverlapping() async throws {
        let (service,remote,events) = try await active(), lease = service.snapshot()!; var held: CheckedContinuation<Void,Never>?
        remote.override = { request in if request.endpoint == .interests { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        let save = Task { try await service.setConfirmedInterests(["tech"]) }; await wait { held != nil }
        XCTAssertTrue(events.submit(feature:"camera",domain:nil,lease:lease)); XCTAssertEqual(events.pendingCount,1)
        XCTAssertFalse(remote.requests.contains { $0.endpoint == .events })
        held?.resume(); held = nil; let saved = try await save.value; XCTAssertTrue(saved)
        await wait { events.pendingCount == 0 }; XCTAssertEqual(service.state.featureCounts,["camera":1]); XCTAssertEqual(service.state.confirmedInterests,["tech"])
    }
    func testRevocationCancelsActiveEventAndDropsQueuedMetadataBeforeItCanSend() async throws {
        let (service,remote,events) = try await active(), lease = service.snapshot()!; var held: CheckedContinuation<Void,Never>?
        remote.override = { request in if request.endpoint == .events { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        XCTAssertTrue(events.submit(feature:"camera",domain:nil,lease:lease)); await wait { held != nil }
        XCTAssertTrue(events.submit(feature:"timer",domain:nil,lease:lease))
        let off = Task { try await service.setEnabled(false) }; await wait { service.state.pendingServerOff }
        XCTAssertEqual(events.pendingCount,1); held?.resume(); held = nil
        let disabled = try await off.value; XCTAssertTrue(disabled); await wait { events.pendingCount == 0 }
        XCTAssertEqual(remote.requests.filter { $0.endpoint == .events }.count,1); XCTAssertTrue(service.state.featureCounts.isEmpty)
        XCTAssertFalse(events.submit(feature:"camera",domain:nil,lease:lease))
    }
    func testAcceptedMetadataSurvivesAudioHandoffResetButStillUsesOriginalConsent() async throws {
        let (service,remote,events) = try await active(), base = try HermesEventToolFixture(), tracking = wrap(base,service,events)
        _ = try await tracking.execute(calls:[call("phone_action")],input:input("전화해줘")); tracking.reset()
        await wait { events.pendingCount == 0 }; XCTAssertEqual(service.state.featureCounts,["phone":1]); XCTAssertEqual(base.resets,1)
        XCTAssertEqual(remote.requests.filter { $0.endpoint == .events }.count,1)
    }
    func testResetOrForegroundLossDuringNativeResultPreventsLateMetadata() async throws {
        for reset in [false,true] {
            let (service,remote,events) = try await active(), base = try HermesEventToolFixture(); var foreground = true, held: CheckedContinuation<Void,Never>?
            let tracking = wrap(base,service,events,available:{foreground}); base.hold = { await withCheckedContinuation { held = $0 } }
            let task = Task { try await tracking.execute(calls:[call()],input:input()) }; await wait { held != nil }
            if reset { tracking.reset() } else { foreground = false }; held?.resume(); held = nil
            do { _ = try await task.value; XCTFail("stale output accepted") } catch is CancellationError {} catch { XCTFail() }
            XCTAssertEqual(events.pendingCount,0); XCTAssertFalse(remote.requests.contains { $0.endpoint == .events })
        }
    }
    func testLegacyConsentCanCountFeatureButCannotCollectSearchDomain() async throws {
        let (service,remote,events) = try await active(legacy:true), base = try HermesEventToolFixture(), tracking = wrap(base,service,events)
        XCTAssertFalse(service.state.searchDomainLearning)
        _ = try await tracking.execute(calls:[call()],input:input()); await wait { events.pendingCount == 0 }
        XCTAssertEqual(service.state.featureCounts,["public_search":1]); XCTAssertNil(try remote.fields(remote.requests.last!)["search_domain"])
    }
    func testUncorrelatedOutputsAndPhoneFlowRejectionsNeverSubmitEvents() async throws {
        let (service,remote,events) = try await active(), base = try HermesEventToolFixture(), tracking = wrap(base,service,events)
        base.wrongID = true; _ = try await tracking.execute(calls:[call()],input:input())
        base.wrongID = false; base.result = "{\"ok\":false,\"error\":\"communication_requires_phone_action\"}"
        _ = try await tracking.execute(calls:[call(id:"next")],input:input())
        XCTAssertEqual(events.pendingCount,0); XCTAssertFalse(remote.requests.contains { $0.endpoint == .events })
    }
    func testQueueIsBoundedAndRejectsInvalidFeatureAndDomainCombinations() async throws {
        let (service,remote,events) = try await active(), lease = service.snapshot()!; var held: CheckedContinuation<Void,Never>?
        remote.override = { request in if request.endpoint == .events { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        XCTAssertFalse(events.submit(feature:"sports_search",domain:nil,lease:lease)); XCTAssertFalse(events.submit(feature:"camera",domain:"sports_search",lease:lease))
        XCTAssertFalse(events.submit(feature:"public_search",domain:"private query",lease:lease))
        for _ in 0..<64 { XCTAssertTrue(events.submit(feature:"camera",domain:nil,lease:lease)) }
        XCTAssertFalse(events.submit(feature:"camera",domain:nil,lease:lease)); await wait { held != nil }
        let off = Task { try await service.setEnabled(false) }; await wait { service.state.pendingServerOff }
        held?.resume(); held = nil; _ = try await off.value; await wait { events.pendingCount == 0 }
        XCTAssertEqual(remote.requests.filter { $0.endpoint == .events }.count,1)
    }
    func testFailedMetadataWriteIsNotRetriedOrReportedAsSuccessfulAndClearsQueue() async throws {
        let (service,remote,events) = try await active(), lease = service.snapshot()!
        remote.override = { _ in .init(status:503) }
        events.submit(feature:"camera",domain:nil,lease:lease); events.submit(feature:"timer",domain:nil,lease:lease)
        await wait { events.pendingCount == 0 }
        XCTAssertEqual(remote.requests.filter { $0.endpoint == .events }.count,1); XCTAssertNil(service.snapshot()); XCTAssertTrue(service.state.featureCounts.isEmpty)
    }
    func testExplicitInterestWaitsForPhysicalEventThenUsesFreshEpochAheadOfQueuedMetadata() async throws {
        let (service,remote,events) = try await active(), lease = service.snapshot()!; var held: CheckedContinuation<Void,Never>?
        let session = HermesConversationSession(service:service,events:events,available:{true})
        let optional = try await session.prepare(), tools = try XCTUnwrap(optional)
        remote.override = { request in if request.endpoint == .events, held == nil { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        events.submit(feature:"camera",domain:nil,lease:lease); await wait { held != nil }
        events.submit(feature:"timer",domain:nil,lease:lease)
        let work = Task { try await tools.execute(calls:[call("remember_interest",args:"{\"interest\":\"tech\"}")],input:input("나는 기술에 관심 있어 기억해 줘")) }
        // Task admission sets foreground priority before releasing physical IO.
        for _ in 0..<30 { await Task.yield() }; XCTAssertTrue(service.state.busy)
        remote.override = nil; held?.resume(); held = nil
        let result = try await work.value; XCTAssertTrue(result[0].json.contains("completed"))
        await wait { events.pendingCount == 0 }
        XCTAssertEqual(Array(remote.requests.suffix(3)).map(\.endpoint),[.events,.interests,.events])
        XCTAssertEqual(service.state.confirmedInterests,["tech"]); XCTAssertEqual(service.state.featureCounts,["camera":1,"timer":1])
    }
    func testCancelledForegroundWaitNeverWritesAndDoesNotCancelActiveMetadata() async throws {
        let (service,remote,events) = try await active(), lease = service.snapshot()!; var held: CheckedContinuation<Void,Never>?
        let session = HermesConversationSession(service:service,events:events,available:{true}), optional = try await session.prepare(), tools = try XCTUnwrap(optional)
        remote.override = { request in if request.endpoint == .events { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        events.submit(feature:"camera",domain:nil,lease:lease); await wait { held != nil }
        let work = Task { try await tools.execute(calls:[call("remember_interest",args:"{\"interest\":\"tech\"}")],input:input("나는 기술에 관심 있어 기억해 줘")) }
        for _ in 0..<30 { await Task.yield() }; tools.reset()
        XCTAssertTrue(service.state.busy); held?.resume(); held = nil
        do { _ = try await work.value; XCTFail("cancelled foreground wrote") } catch is CancellationError {} catch { XCTFail() }
        await wait { events.pendingCount == 0 }
        XCTAssertEqual(service.state.featureCounts,["camera":1]); XCTAssertFalse(remote.requests.contains { $0.endpoint == .interests })
    }
    func testNewSessionReadWaitsForEventAndUsesFreshProfileWithoutLosingConsent() async throws {
        let (service,remote,events) = try await active(), lease = service.snapshot()!; var held: CheckedContinuation<Void,Never>?
        remote.override = { request in if request.endpoint == .events { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        events.submit(feature:"camera",domain:nil,lease:lease); await wait { held != nil }
        let session = HermesConversationSession(service:service,events:events,available:{true}), work = Task { try await session.prepare() }
        for _ in 0..<30 { await Task.yield() }; XCTAssertFalse(remote.requests.contains { $0.endpoint == .tools })
        held?.resume(); held = nil
        let tools = try await work.value; XCTAssertNotNil(tools); XCTAssertTrue(session.personalized)
        XCTAssertEqual(Array(remote.requests.suffix(2)).map(\.endpoint),[.events,.tools])
        XCTAssertTrue(tools?.configuration.instructions.contains("실제 Hermes 작업 참고") == true)
    }
    func testTrackingCanOnlyBeCreatedAfterVerifiedSessionPreparation() async throws {
        let (service,_,events) = try await active(), session = HermesConversationSession(service:service,events:events,available:{true}), base = try HermesEventToolFixture()
        XCTAssertThrowsError(try session.tracking(base))
        _ = try await session.prepare(); let tracking = try session.tracking(base)
        _ = try await tracking.execute(calls:[call()],input:input()); await wait { events.pendingCount == 0 }
        XCTAssertEqual(service.state.featureCounts["public_search"],1)
        session.cancel(); XCTAssertThrowsError(try session.tracking(base))
        let calls = base.calls
        do { _ = try await tracking.execute(calls:[call(id:"late")],input:input(id:"late")); XCTFail("ended session executed a late tool") }
        catch is CancellationError {} catch { XCTFail() }
        XCTAssertEqual(base.calls,calls); XCTAssertEqual(events.pendingCount,0)
    }
}
