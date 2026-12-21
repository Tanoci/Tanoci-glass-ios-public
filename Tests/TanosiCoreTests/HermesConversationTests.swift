import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class HermesConversationTests: XCTestCase {
    private func active() async throws -> (HermesPersonalization,HermesMemoryCredentials,HermesFixtureTransport) {
        let store = HermesMemoryCredentials(), remote = HermesFixtureTransport()
        let service = HermesPersonalization(store:store,transport:remote,now:{ remote.now })
        let enabled = try await service.consentAndEnable(); XCTAssertTrue(enabled); return (service,store,remote)
    }
    private func call(_ name: String = "read_personalization", id: String = "call-1", raw: String = "{}") -> OmniToolCall {
        .init(responseID:"r",callID:id,name:name,arguments:raw)
    }
    private func input(_ text: String = "내 개인화 정보를 알려줘", id: String = "u") -> OmniToolInput { .init(itemID:id,transcript:text) }
    private func prepared(_ session: HermesConversationSession) async throws -> MainPersonalizationTools {
        let result = try await session.prepare(); return try XCTUnwrap(result)
    }
    private func wait(_ ready: () -> Bool) async {
        for _ in 0..<2_000 { if ready() { return }; await Task.yield() }; XCTFail("Fixture checkpoint missing")
    }
    func testUnpairedOffAndPreviewSessionsMakeNoPersonalizationRequests() async throws {
        let remote = HermesFixtureTransport(), service = HermesPersonalization(store:HermesMemoryCredentials(),transport:remote,now:{remote.now})
        let session = HermesConversationSession(service:service,available:{true})
        let empty = try await session.prepare(); XCTAssertNil(empty); XCTAssertTrue(remote.requests.isEmpty)
        let enabled = try await service.consentAndEnable(); XCTAssertTrue(enabled); let count = remote.requests.count
        let preview = try await session.prepare(preview:true); XCTAssertNil(preview); XCTAssertEqual(remote.requests.count,count)
        XCTAssertFalse(session.personalized)
        let disabled = try await service.setEnabled(false); XCTAssertTrue(disabled); let offCount = remote.requests.count
        let off = try await session.prepare(); XCTAssertNil(off); XCTAssertEqual(remote.requests.count,offCount)
    }
    func testRestartVerifiesStatusProfileAndOriginalWorkerBeforeDeclaringThreeTools() async throws {
        let (_,store,remote) = try await active()
        let fresh = HermesPersonalization(store:store,transport:remote,now:{remote.now}), session = HermesConversationSession(service:fresh,available:{true})
        let optional = try await session.prepare(), tools = try XCTUnwrap(optional)
        XCTAssertEqual(tools.configuration.names,MainPersonalizationTools.names); XCTAssertEqual(tools.configuration.receiptToolNames,["remember_interest"])
        XCTAssertEqual(Array(remote.requests.suffix(3)).map(\.endpoint),[.status,.profile,.tools]); XCTAssertTrue(session.personalized)
        XCTAssertTrue(tools.configuration.instructions.contains("result_verified")); XCTAssertFalse(tools.configuration.instructions.contains(remote.token))
        XCTAssertFalse(tools.configuration.instructions.contains(remote.installation)); XCTAssertTrue(session.consentIsCurrent)
    }
    func testTransientInitialWorkerFailureKeepsConsentButAddsNoFalseRuntimeEvidence() async throws {
        let (service,_,remote) = try await active(); var invalidations = 0
        remote.override = { _ in throw HermesTransportFailure.timeout }
        let session = HermesConversationSession(service:service,available:{true}); session.onInvalidated = { invalidations += 1 }
        let tools = try await prepared(session)
        XCTAssertTrue(session.personalized); XCTAssertTrue(session.consentIsCurrent); XCTAssertEqual(invalidations,0)
        XCTAssertFalse(tools.configuration.instructions.contains("실제 Hermes 작업 참고"))
        let failed = try await tools.execute(calls:[call()],input:input())
        XCTAssertTrue(failed[0].json.contains("personalization_unavailable")); XCTAssertEqual(invalidations,0)
        remote.override = nil
        let recovered = try await tools.execute(calls:[call(id:"call-2")],input:input(id:"u-2"))
        XCTAssertTrue(recovered[0].json.contains("result_verified")); XCTAssertTrue(session.personalized)
    }
    func testReadinessTimeoutReturnsWithoutReleasingPhysicalControllerOwner() async throws {
        let (_,store,remote) = try await active(); var held: CheckedContinuation<Void,Never>?
        let fresh = HermesPersonalization(store:store,transport:remote,now:{remote.now})
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        let session = HermesConversationSession(service:fresh,readinessNanoseconds:5_000_000,available:{true})
        let task = Task { try await session.prepare() }; await wait { held != nil }
        let result = try await task.value; XCTAssertNil(result); XCTAssertTrue(fresh.state.busy); XCTAssertNil(fresh.snapshot())
        let count = remote.requests.count, second = try await session.prepare(); XCTAssertNil(second); XCTAssertEqual(remote.requests.count,count)
        held?.resume(); held = nil; await wait { !fresh.state.busy }
        XCTAssertNil(fresh.snapshot()); XCTAssertFalse(session.personalized)
    }
    func testCancellingReadinessPreventsLatePersonalizedSession() async throws {
        let (_,store,remote) = try await active(); var held: CheckedContinuation<Void,Never>?
        let fresh = HermesPersonalization(store:store,transport:remote,now:{remote.now}), session = HermesConversationSession(service:fresh,available:{true})
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        let task = Task { try await session.prepare() }; await wait { held != nil }; session.cancel()
        do { _ = try await task.value; XCTFail("Cancelled preparation completed") } catch is CancellationError {} catch { XCTFail() }
        XCTAssertTrue(fresh.state.busy); held?.resume(); held = nil; await wait { !fresh.state.busy }
        XCTAssertFalse(session.personalized); XCTAssertNil(fresh.snapshot())
    }
    func testOffDuringInitialWorkerReadDiscardsReceiptAndSignalsInvalidation() async throws {
        let (service,_,remote) = try await active(); var held: CheckedContinuation<Void,Never>?, invalidations = 0
        let session = HermesConversationSession(service:service,available:{true}); session.onInvalidated = { invalidations += 1 }
        remote.override = { request in if request.endpoint == .tools { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        let task = Task { try await session.prepare() }; await wait { held != nil }
        let stop = Task { try await service.setEnabled(false) }; await wait { service.state.pendingServerOff }
        XCTAssertEqual(invalidations,1); XCTAssertFalse(session.personalized)
        held?.resume(); held = nil
        do { _ = try await task.value; XCTFail("Revoked initial worker result accepted") } catch is CancellationError {} catch { XCTFail() }
        let done = try await stop.value; XCTAssertTrue(done)
    }
    func testDataUpdatesRetainLeaseButConsentChangeInvalidatesOnce() async throws {
        let (service,_,_) = try await active(); var invalidations = 0
        let session = HermesConversationSession(service:service,available:{true}); session.onInvalidated = { invalidations += 1 }
        _ = try await session.prepare()
        let changed = try await service.setConfirmedInterests(["tech"]); XCTAssertTrue(changed)
        XCTAssertTrue(session.personalized); XCTAssertTrue(session.consentIsCurrent); XCTAssertEqual(invalidations,0)
        let renewed = try await service.setEnabled(true); XCTAssertTrue(renewed); XCTAssertEqual(invalidations,1); XCTAssertFalse(session.personalized)
        session.checkConsent(); XCTAssertEqual(invalidations,1)
    }
    func testExpiryPollInvalidatesWithoutNeedingStatePublication() async throws {
        let store = HermesMemoryCredentials(), remote = HermesFixtureTransport(); var clock = remote.now, invalidations = 0
        let service = HermesPersonalization(store:store,transport:remote,now:{clock}), session = HermesConversationSession(service:service,available:{true})
        let active = try await service.consentAndEnable(); XCTAssertTrue(active); _ = try await session.prepare()
        session.onInvalidated = { invalidations += 1 }; clock += 60_000
        XCTAssertFalse(session.consentIsCurrent); session.checkConsent(); XCTAssertEqual(invalidations,1)
    }
    func testSessionCancelRemovesObserverAndDoesNotCancelUnrelatedSettingsWork() async throws {
        let (service,_,remote) = try await active(); var invalidations = 0, held: CheckedContinuation<Void,Never>?
        let session = HermesConversationSession(service:service,available:{true}); session.onInvalidated = { invalidations += 1 }; _ = try await session.prepare()
        session.cancel()
        remote.override = { request in if request.endpoint == .interests { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        let settings = Task { try await service.setConfirmedInterests(["tech"]) }; await wait { held != nil }; session.cancel()
        held?.resume(); held = nil; let saved = try await settings.value; XCTAssertTrue(saved)
        let off = try await service.setEnabled(false); XCTAssertTrue(off); XCTAssertEqual(invalidations,0)
    }
    func testRememberRejectsQuestionsQuotesWrongDomainAndDuplicateArgumentsWithoutIO() async throws {
        let (service,_,remote) = try await active(), session = HermesConversationSession(service:service,available:{true})
        let tools = try await prepared(session), count = remote.requests.count
        for (index,text) in ["음악 가격 알려줘", "친구는 음악에 관심이 있어 기억해 줘", "\"저는 음악에 관심이 있어 기억해 줘\""].enumerated() {
            let result = try await tools.execute(calls:[call("remember_interest",id:"bad-\(index)",raw:#"{"interest":"music"}"#)],input:input(text))
            XCTAssertTrue(result[0].json.contains("invalid_personalization_arguments"))
        }
        let duplicated = try await tools.execute(calls:[call("remember_interest",raw:#"{"interest":"music","interest":"music"}"#)],input:input("저는 음악에 관심이 있어 기억해 줘"))
        XCTAssertTrue(duplicated[0].json.contains("invalid_personalization_arguments")); XCTAssertEqual(remote.requests.count,count)
    }
    func testRememberStoresOncePerUtteranceAndUsesFreshDataSnapshotForNextTurn() async throws {
        let (service,_,remote) = try await active(), session = HermesConversationSession(service:service,available:{true})
        let tools = try await prepared(session), command = call("remember_interest",raw:#"{"interest":"music"}"#)
        let text = input("저는 음악에 관심이 있어 기억해 줘")
        let saved = try await tools.execute(calls:[command],input:text); XCTAssertTrue(saved[0].json.contains("확인한 관심 분야를 저장했어요"))
        let count = remote.requests.count
        let repeated = try await tools.execute(calls:[call("remember_interest",id:"repeat",raw:command.arguments)],input:text)
        XCTAssertTrue(repeated[0].json.contains("duplicate")); XCTAssertEqual(remote.requests.count,count)
        let next = try await tools.execute(calls:[call("remember_interest",id:"next",raw:#"{"interest":"tech"}"#)],input:input("저는 기술에 관심이 있어 기억해 줘",id:"next"))
        XCTAssertTrue(next[0].json.contains("completed")); XCTAssertEqual(Set(service.state.confirmedInterests),["music","tech"])
    }
    func testToolResetDiscardsLateResultAndKeepsItsBusyOwner() async throws {
        let (service,_,remote) = try await active(), session = HermesConversationSession(service:service,available:{true})
        let tools = try await prepared(session); var held: CheckedContinuation<Void,Never>?
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        let task = Task { try await tools.execute(calls:[call()],input:input()) }; await wait { held != nil }; tools.reset()
        let count = remote.requests.count, busy = try await tools.execute(calls:[call(id:"new")],input:input(id:"next"))
        XCTAssertTrue(busy[0].json.contains("personalization_busy")); XCTAssertEqual(remote.requests.count,count)
        held?.resume(); held = nil
        do { _ = try await task.value; XCTFail("Late result survived reset") } catch is CancellationError {} catch { XCTFail() }
    }
    func testPrepareRequestedRemainsRequestedAndCannotAutoRepeatSameInput() async throws {
        let (service,_,remote) = try await active(), session = HermesConversationSession(service:service,available:{true})
        let tools = try await prepared(session)
        remote.override = { request in
            var row = try JSONSerialization.jsonObject(with:remote.normal(request).body) as! [String:Any]
            row["status"] = "requested"; row["executed"] = false; return .init(status:200,body:try remote.json(row))
        }
        let result = try await tools.execute(calls:[call("prepare_personalized_sources")],input:input("내 관심 자료를 준비해 줘"))
        let value = try JSONSerialization.jsonObject(with:Data(result[0].json.utf8)) as! [String:Any]
        XCTAssertEqual(value["status"] as? String,"requested"); XCTAssertEqual(value["executed"] as? Bool,false)
        let count = remote.requests.count, again = try await tools.execute(calls:[call("prepare_personalized_sources",id:"again")],input:input())
        XCTAssertTrue(again[0].json.contains("duplicate")); XCTAssertEqual(remote.requests.count,count)
    }
    func testPreparedOutputBudgetDropsWholeSourcesWithoutTruncatingLicenses() async throws {
        let notice = CorpusSearchContract.nodeMITNotice
        let sources = (0..<8).map { ["url":"https://example.test/\($0)","text":String(repeating:"가",count:1_200),"license_notice":notice,"license":"MIT"] }
        let raw = try OmniProtocol.json(["ok":true,"status":"completed","executed":true,"prepared_sources":sources,"live_search":false])
        XCTAssertGreaterThan(raw.utf16.count,16_000)
        let limited = try MainPersonalizationTools.bounded(raw), value = try JSONSerialization.jsonObject(with:Data(limited.utf8)) as! [String:Any]
        let retained = value["prepared_sources"] as! [[String:Any]]
        XCTAssertLessThanOrEqual(limited.utf16.count,16_000); XCTAssertTrue((1..<8).contains(retained.count))
        XCTAssertEqual(value["omitted_source_count"] as? Int,8-retained.count)
        XCTAssertTrue(retained.allSatisfy { $0["license_notice"] as? String == notice && ($0["text"] as? String)?.count == 1_200 })
        XCTAssertEqual(value["status"] as? String,"completed"); XCTAssertEqual(value["live_search"] as? Bool,false)
    }
    func testCombinedRouterPreservesPhonePriorityAndAllSingleCallGuards() async throws {
        let (service,_,remote) = try await active(), session = HermesConversationSession(service:service,available:{true})
        let personal = try await prepared(session)
        let phone = try MainCommunicationTools(lookup:{ _,_ in [] },perform:{ _,_,_,_ in .init("failed","실행하지 않았어요.") })
        let base = try ConversationToolRouter(executors:[phone],instructions:"base",singleCallToolNames:["phone_action"])
        let combined = try ConversationToolRouter(base:base,personalization:personal,singleCallToolNames:["phone_action"])
        let router = MainCommunicationRouter(base:combined,communication:phone), count = remote.requests.count
        XCTAssertEqual(router.configuration.names,MainPersonalizationTools.names.union(["phone_action"]))
        XCTAssertEqual(router.configuration.receiptToolNames,["phone_action","remember_interest"])
        let blocked = try await router.execute(calls:[call()],input:input("엄마에게 전화 걸어줘"))
        XCTAssertTrue(blocked[0].json.contains("communication_requires_phone_action")); XCTAssertEqual(remote.requests.count,count)
        let mixed = try await combined.execute(calls:[call(),call("prepare_personalized_sources",id:"other")],input:input())
        XCTAssertTrue(mixed.allSatisfy { $0.json.contains("single_device_call_required") }); XCTAssertEqual(remote.requests.count,count)
    }
    func testForegroundLossPreventsPersonalizedToolRequest() async throws {
        let (service,_,remote) = try await active(); var foreground = true
        let session = HermesConversationSession(service:service,available:{foreground}), tools = try await prepared(session)
        foreground = false; let count = remote.requests.count, result = try await tools.execute(calls:[call()],input:input())
        XCTAssertTrue(result[0].json.contains("personalization_not_enabled")); XCTAssertEqual(remote.requests.count,count)
    }
}
