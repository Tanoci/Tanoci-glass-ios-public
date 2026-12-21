import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class HermesMemoryCredentials: HermesCredentialStoring {
    enum Failure: Error { case storage }
    var data: Data?, footprint = false, failRead = false, failWrite = false, failRemove = false
    var writes = 0
    func readRecord() throws -> Data? { if failRead { throw Failure.storage }; return data }
    func writeRecord(_ value: Data) throws { writes += 1; if failWrite { throw Failure.storage }; data = value }
    func removeRecord() throws { if failRemove { throw Failure.storage }; data = nil }
    func hasFootprint() throws -> Bool { footprint }
    func markFootprint() throws { if failWrite { throw Failure.storage }; footprint = true }
}
@MainActor final class HermesFixtureTransport: HermesTransport {
    let now: Int64 = 1_790_000_000_000
    let installation = "4f616d6b-4592-40d7-a8f9-d49f29ac816d"
    let token = "hp2_"+String(repeating:"T",count:43)
    var requests: [HermesHTTPRequest] = [], enabled = false, consent = 0, epoch = 0
    var interests: [String] = [], counts: [String:Int] = [:]
    var override: (@MainActor (HermesHTTPRequest) async throws -> HermesHTTPResponse)?
    func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject:value,options:.sortedKeys) }
    func fields(_ request: HermesHTTPRequest) throws -> [String: Any] { try JSONSerialization.jsonObject(with:request.body) as! [String: Any] }
    func profile(enrollment: Bool = false, changes: [String: Any] = [:]) -> [String: Any] {
        var value: [String: Any] = ["ok":true,"installation_id":installation,"expires_at_ms":now+60_000,"enabled":enabled,
            "auth_epoch":1,"consent_revision":consent,"data_epoch":epoch,"feature_counts":counts,
            "confirmed_interests":interests,"prepared_sources":[[String:Any]]()]
        if enrollment { value["token"] = token }; value.merge(changes) { _,new in new }; return value
    }
    func normal(_ request: HermesHTTPRequest) throws -> HermesHTTPResponse {
        let body = try fields(request)
        switch request.endpoint {
        case .enroll: return .init(status:200,body:try json(profile(enrollment:true)))
        case .status: return .init(status:200,body:try json(profile(changes:["feature_counts":[String:Int](),"confirmed_interests":[String]() ])))
        case .consent: enabled = body["enabled"] as! Bool; consent += 1; if !enabled { counts = [:]; interests = [] }
        case .interests: interests = body["interests"] as! [String]; epoch += 1
        case .events:
            let feature = body["feature"] as! String; counts[feature,default:0] += 1
            if let domain = body["search_domain"] as? String { counts[domain,default:0] += 1 }; epoch += 1
        case .delete: enabled = false; counts = [:]; interests = []; return .init(status:200,body:try json(["ok":true,"status":"deleted","deleted":true]))
        case .tools:
            let action = body["action"] as! String
            var value: [String: Any] = ["ok":true,"status":"completed","executed":true,"action":action,"profile":profile(),
                "runtime":["mode":"original_agent_external_driver","version":"0.21.5","commit":HermesRuntimeReceipt.commit,
                    "decision_provider":"tanosi_external_typed","planner_model_calls":0,"native_tools":["memory"],
                    "memory_store":"hermes.MemoryStore","session_store":"hermes.SessionDB","work_id":body["request_id"]!,"result_verified":true]]
            if action == "prepare_sources" { value.merge(["coverage":"limited","semantic_verification":false,"live_search":false,
                "available_interests":["tech","arts","news"],"unavailable_interests":["sports"]]) { _,new in new } }
            return .init(status:200,body:try json(value))
        case .profile: break
        }
        return .init(status:200,body:try json(profile()))
    }
    func post(_ request: HermesHTTPRequest) async throws -> HermesHTTPResponse {
        requests.append(request); if let override { return try await override(request) }; return try normal(request)
    }
}

@MainActor final class HermesPersonalizationTests: XCTestCase {
    private func client(_ store: HermesMemoryCredentials, _ transport: HermesFixtureTransport, now: Int64? = nil) -> HermesPersonalization {
        HermesPersonalization(store:store,transport:transport,now:{ now ?? transport.now })
    }
    private func active() async throws -> (HermesPersonalization,HermesMemoryCredentials,HermesFixtureTransport) {
        let store = HermesMemoryCredentials(), transport = HermesFixtureTransport(), service = client(store,transport)
        let enabled = try await service.consentAndEnable(); XCTAssertTrue(enabled); return (service,store,transport)
    }
    private func wait(_ ready: () -> Bool) async {
        for _ in 0..<2_000 { if ready() { return }; await Task.yield() }; XCTFail("Expected operation did not reach fixture checkpoint")
    }
    func testConstructionAndSnapshotNeverEnrollOrSend() async {
        let store = HermesMemoryCredentials(), remote = HermesFixtureTransport(), service = client(store,remote)
        XCTAssertFalse(service.state.paired); XCTAssertNil(service.snapshot()); XCTAssertEqual(service.localContext(),"")
        XCTAssertFalse(service.hasPriorEnrollmentFootprint); XCTAssertTrue(remote.requests.isEmpty); XCTAssertEqual(store.writes,0)
    }
    func testExplicitConsentPairsThenEnablesWithOnlyTypedMetadata() async throws {
        let (service,store,remote) = try await active()
        XCTAssertEqual(remote.requests.map(\.endpoint),[.enroll,.consent]); XCTAssertTrue(store.footprint)
        XCTAssertTrue(service.state.enabled); XCTAssertTrue(service.state.searchDomainLearning); XCTAssertNotNil(service.snapshot())
        XCTAssertEqual(try remote.fields(remote.requests[0]).count,0); XCTAssertNil(remote.requests[0].bearer)
        let body = try remote.fields(remote.requests[1]); XCTAssertEqual(Set(body.keys),["enabled","learn_search_domains","request_id","context"])
        XCTAssertEqual(remote.requests[1].bearer,remote.token); XCTAssertFalse(String(reflecting:remote.requests[1]).contains(remote.token))
    }
    func testRestartPreservesConsentButRequiresStatusAndMatchingProfile() async throws {
        let (_,store,remote) = try await active(); remote.counts = ["camera":2]
        let fresh = client(store,remote); XCTAssertNil(fresh.snapshot()); XCTAssertTrue(fresh.state.verificationRequired)
        let restored = try await fresh.refresh(); XCTAssertTrue(restored); XCTAssertTrue(fresh.state.enabled)
        XCTAssertEqual(Array(remote.requests.suffix(2)).map(\.endpoint),[.status,.profile]); XCTAssertEqual(fresh.state.featureCounts,["camera":2])
    }
    func testLocalOffCannotBeRevivedByServerStatus() async throws {
        let (service,store,remote) = try await active(); let disabled = try await service.setEnabled(false); XCTAssertTrue(disabled)
        remote.enabled = true; let fresh = client(store,remote); let refreshed = try await fresh.refresh()
        XCTAssertFalse(refreshed); XCTAssertFalse(fresh.state.enabled); XCTAssertEqual(remote.requests.last?.endpoint,.status)
    }
    func testStatusAndProfileFenceMustMatchExactly() async throws {
        let (_,store,remote) = try await active(); let fresh = client(store,remote)
        remote.override = { request in
            if request.endpoint == .profile { return .init(status:200,body:try remote.json(remote.profile(changes:["data_epoch":remote.epoch+1]))) }
            return try remote.normal(request)
        }
        let result = try await fresh.refresh(); XCTAssertFalse(result); XCTAssertNil(fresh.snapshot())
    }
    func testProfileRejectsOtherInstallationOrRegressedAuthority() async throws {
        let (service,_,remote) = try await active()
        for change: [String: Any] in [["installation_id":UUID().uuidString],["auth_epoch":0],["consent_revision":0]] {
            remote.override = { _ in .init(status:200,body:try remote.json(remote.profile(changes:change))) }
            let result = try await service.refresh(); XCTAssertFalse(result); XCTAssertNil(service.snapshot())
        }
    }
    func testOffWaitsForServerAcknowledgementAndPersistsPendingOnFailure() async throws {
        let (service,store,remote) = try await active()
        remote.override = { _ in .init(status:503) }
        let result = try await service.setEnabled(false)
        XCTAssertFalse(result); XCTAssertFalse(service.state.enabled); XCTAssertTrue(service.state.pendingServerOff); XCTAssertNil(service.snapshot())
        let fresh = client(store,remote); XCTAssertTrue(fresh.state.pendingServerOff); XCTAssertFalse(fresh.state.enabled)
        let firstID = try remote.fields(remote.requests.last!)["request_id"] as! String
        remote.override = nil; let retried = try await fresh.refresh(); XCTAssertTrue(retried); XCTAssertFalse(fresh.state.pendingServerOff)
        XCTAssertEqual(try remote.fields(remote.requests.last!)["request_id"] as? String,firstID)
    }
    func testRevocationDiskFailureStillStopsAndAttemptsServer() async throws {
        let (service,store,remote) = try await active(); store.failWrite = true
        let result = try await service.setEnabled(false)
        XCTAssertFalse(result); XCTAssertFalse(service.state.enabled); XCTAssertNil(service.snapshot()); XCTAssertTrue(service.state.pendingServerOff)
        XCTAssertEqual(remote.requests.last?.endpoint,.consent); XCTAssertFalse(remote.enabled)
        store.failWrite = false; let refreshed = try await service.refresh(); XCTAssertTrue(refreshed); XCTAssertFalse(service.state.pendingServerOff)
    }
    func testDeleteClearsOnlyAfterAcknowledgementAndRetainsFootprint() async throws {
        let (service,store,remote) = try await active(); remote.override = { _ in .init(status:503) }
        let failed = try await service.delete(); XCTAssertFalse(failed); XCTAssertNotNil(store.data); XCTAssertTrue(service.state.pendingServerDelete)
        remote.override = nil; let done = try await service.refresh(); XCTAssertTrue(done); XCTAssertNil(store.data)
        XCTAssertFalse(service.state.paired); XCTAssertTrue(service.hasPriorEnrollmentFootprint)
        let fresh = client(store,remote); XCTAssertTrue(fresh.hasPriorEnrollmentFootprint); XCTAssertFalse(fresh.state.paired)
    }
    func testDeleteMalformedReceiptAndLocalClearFailureRemainPending() async throws {
        let (service,store,remote) = try await active()
        remote.override = { _ in .init(status:200,body:try remote.json(["ok":true,"status":"requested","deleted":false])) }
        let bad = try await service.delete(); XCTAssertFalse(bad); XCTAssertTrue(service.state.pendingServerDelete)
        remote.override = nil; store.failRemove = true
        let notCleared = try await service.refresh(); XCTAssertFalse(notCleared); XCTAssertTrue(service.state.pendingServerDelete); XCTAssertNotNil(store.data)
        store.failRemove = false; let cleared = try await service.refresh(); XCTAssertTrue(cleared)
    }
    func testPendingOffConflictResyncIsBoundedAndCannotRenewConsent() async throws {
        let (service,_,remote) = try await active(); var conflicts = 0
        remote.override = { request in
            if request.endpoint == .consent { conflicts += 1; if conflicts == 1 { remote.epoch += 2; return .init(status:409) } }
            return try remote.normal(request)
        }
        let done = try await service.setEnabled(false); XCTAssertTrue(done); XCTAssertFalse(service.state.enabled)
        XCTAssertEqual(Array(remote.requests.suffix(3)).map(\.endpoint),[.consent,.status,.consent])
        let a = try remote.fields(remote.requests[2])["request_id"] as? String, b = try remote.fields(remote.requests[4])["request_id"] as? String
        XCTAssertNotEqual(a,b); XCTAssertFalse(service.state.pendingServerOff)
    }
    func testRepeatedConflictStopsAfterSingleResync() async throws {
        let (service,_,remote) = try await active()
        remote.override = { request in if request.endpoint == .consent { return .init(status:409) }; return try remote.normal(request) }
        let done = try await service.setEnabled(false); XCTAssertFalse(done); XCTAssertTrue(service.state.pendingServerOff)
        XCTAssertEqual(Array(remote.requests.suffix(3)).map(\.endpoint),[.consent,.status,.consent]); XCTAssertEqual(remote.requests.count,5)
    }
    func testCorruptOrUnavailableStorageNeverAutomaticallyReenrolls() async throws {
        for unreadable in [false,true] {
            let store = HermesMemoryCredentials(); store.data = Data("corrupt".utf8); store.failRead = unreadable
            let remote = HermesFixtureTransport(), service = client(store,remote)
            XCTAssertTrue(service.state.storageUnavailable); XCTAssertTrue(service.hasPriorEnrollmentFootprint)
            let enabled = try await service.consentAndEnable(); XCTAssertFalse(enabled); XCTAssertTrue(remote.requests.isEmpty)
        }
    }
    func testExpiredCredentialBlocksActivationAndNeverPairsAgain() async throws {
        let (_,store,remote) = try await active(); let expired = client(store,remote,now:remote.now+60_000)
        XCTAssertTrue(expired.state.credentialExpired); XCTAssertNil(expired.snapshot())
        let count = remote.requests.count, enabled = try await expired.setEnabled(true)
        XCTAssertFalse(enabled); XCTAssertEqual(remote.requests.count,count)
    }
    func testLegacyConsentCannotStoreExpandedHobbiesUntilSeparateConsent() async throws {
        let store = HermesMemoryCredentials(), remote = HermesFixtureTransport(), service = client(store,remote)
        let paired = try await service.pair(), enabled = try await service.setEnabled(true); XCTAssertTrue(paired && enabled)
        XCTAssertFalse(service.state.searchDomainLearning)
        let count = remote.requests.count, denied = try await service.setConfirmedInterests(["music"])
        XCTAssertFalse(denied); XCTAssertEqual(remote.requests.count,count)
        let expanded = try await service.setEnabled(true,learnSearchDomains:true); XCTAssertTrue(expanded)
        let accepted = try await service.setConfirmedInterests(["music"]); XCTAssertTrue(accepted); XCTAssertEqual(service.state.confirmedInterests,["music"])
    }
    func testRememberRequiresCurrentDataSnapshotAndPreservesPriorInterests() async throws {
        let (service,_,remote) = try await active(); let lease = service.snapshot()!
        let saved = try await service.rememberConfirmedInterest("tech",snapshot:lease,requestID:"remember-1"); XCTAssertTrue(saved)
        let count = remote.requests.count, stale = try await service.rememberConfirmedInterest("music",snapshot:lease)
        XCTAssertFalse(stale); XCTAssertEqual(remote.requests.count,count)
        let current = try await service.rememberConfirmedInterest("music",snapshot:service.snapshot()!); XCTAssertTrue(current)
        XCTAssertEqual(Set(service.state.confirmedInterests),["tech","music"])
    }
    func testFeatureLeaseSurvivesDataUpdateButNeverAuthorityRevocation() async throws {
        let (service,_,remote) = try await active(); let lease = service.snapshot()!
        let remembered = try await service.rememberConfirmedInterest("tech",snapshot:lease); XCTAssertTrue(remembered)
        let event = try await service.recordFeature("public_search",snapshot:lease,requestID:"event-1",searchDomain:"github_search"); XCTAssertTrue(event)
        XCTAssertEqual(service.state.featureCounts,["public_search":1,"github_search":1])
        let body = try remote.fields(remote.requests.last!); XCTAssertEqual(Set(body.keys),["feature","search_domain","context","request_id"])
        let off = try await service.setEnabled(false); XCTAssertTrue(off)
        let count = remote.requests.count, denied = try await service.recordFeature("camera",snapshot:lease)
        XCTAssertFalse(denied); XCTAssertEqual(remote.requests.count,count)
    }
    func testInvalidFeatureInterestOrRequestIDCannotReachTransport() async throws {
        let (service,_,remote) = try await active(); let lease = service.snapshot()!, count = remote.requests.count
        let a = try await service.recordFeature("raw_audio",snapshot:lease)
        let b = try await service.recordFeature("camera",snapshot:lease,searchDomain:"music_search")
        let c = try await service.setConfirmedInterests(["private raw phrase"])
        let d = try await service.recordFeature("camera",snapshot:lease,requestID:"private user text")
        XCTAssertFalse(a || b || c || d); XCTAssertEqual(remote.requests.count,count)
    }
    func testToolsRequireVerifiedOriginalWorkerReceiptAndHideCredentials() async throws {
        let (service,_,remote) = try await active()
        let result = try await service.execute("read_profile",snapshot:service.snapshot()!,requestID:"worker-1")
        XCTAssertTrue(result.contains("result_verified")); XCTAssertEqual(service.state.runtimeMode,"original_agent_external_driver")
        for secret in [remote.token,remote.installation,"auth_epoch","consent_revision"] { XCTAssertFalse(result.contains(secret)) }
        remote.override = { request in
            var value = try JSONSerialization.jsonObject(with:remote.normal(request).body) as! [String:Any]
            var runtime = value["runtime"] as! [String:Any]; runtime["work_id"] = "wrong-worker"; value["runtime"] = runtime
            return .init(status:200,body:try remote.json(value))
        }
        let rejected = try await service.execute("read_profile",snapshot:service.snapshot()!,requestID:"worker-2")
        XCTAssertTrue(rejected.contains("personalization_unavailable")); XCTAssertNil(service.snapshot()); XCTAssertNil(service.state.runtimeMode)
    }
    func testWorkerTransientFailuresPreserveConsentAndNeverReturnOldSuccess() async throws {
        let (service,_,remote) = try await active(), lease = service.snapshot()!
        _ = try await service.execute("read_profile",snapshot:lease)
        for failure in [HermesTransportFailure.transport,.timeout] {
            remote.override = { _ in throw failure }
            let result = try await service.execute("read_profile",snapshot:service.snapshot()!)
            XCTAssertTrue(result.contains("personalization_unavailable")); XCTAssertFalse(result.contains("result_verified"))
            XCTAssertTrue(service.isConsentSessionCurrent(lease)); XCTAssertFalse(service.state.verificationRequired)
        }
        for status in [302,400,404,408,429,500,503] {
            remote.override = { _ in .init(status:status) }
            let result = try await service.execute("prepare_sources",snapshot:service.snapshot()!)
            XCTAssertTrue(result.contains("personalization_unavailable")); XCTAssertTrue(service.isConsentSessionCurrent(lease))
        }
        remote.override = nil
        let recovered = try await service.execute("read_profile",snapshot:service.snapshot()!)
        XCTAssertTrue(recovered.contains("result_verified")); XCTAssertEqual(remote.requests.filter { $0.endpoint == .enroll }.count,1)
    }
    func testWorkerAuthorizationConflictAndInvalidResponseInvalidateConsent() async throws {
        for status in [401,403,409] {
            let (service,_,remote) = try await active(), lease = service.snapshot()!
            remote.override = { _ in .init(status:status) }
            let result = try await service.execute("read_profile",snapshot:lease)
            XCTAssertTrue(result.contains("personalization_unavailable")); XCTAssertNil(service.snapshot()); XCTAssertTrue(service.state.verificationRequired)
        }
        let (service,_,remote) = try await active(), lease = service.snapshot()!
        remote.override = { _ in throw HermesTransportFailure.invalidResponse }
        let result = try await service.execute("read_profile",snapshot:lease)
        XCTAssertTrue(result.contains("personalization_unavailable")); XCTAssertNil(service.snapshot())
    }
    func testTransientFailureExceptionIsRestrictedToWorkerReads() async throws {
        let (service,_,remote) = try await active()
        remote.override = { _ in throw HermesTransportFailure.transport }
        let saved = try await service.setConfirmedInterests(["tech"])
        XCTAssertFalse(saved); XCTAssertNil(service.snapshot()); XCTAssertTrue(service.state.verificationRequired)
        XCTAssertEqual(service.state.confirmedInterests,[])
    }
    func testOffDuringToolDiscardsLateReceiptAndWaitsForPhysicalRetirement() async throws {
        let (service,_,remote) = try await active(); var held: CheckedContinuation<Void,Never>?
        remote.override = { request in
            if request.endpoint == .tools { await withCheckedContinuation { held = $0 } }
            return try remote.normal(request)
        }
        let task = Task { try await service.execute("read_profile",snapshot:service.snapshot()!) }
        await wait { held != nil }
        let stop = Task { try await service.setEnabled(false) }; await wait { service.state.pendingServerOff }
        XCTAssertFalse(service.state.enabled); XCTAssertTrue(service.state.busy); XCTAssertEqual(remote.requests.last?.endpoint,.tools)
        held?.resume(); held = nil
        do { _ = try await task.value; XCTFail("Revoked late receipt escaped") } catch is CancellationError {} catch { XCTFail("Unexpected error") }
        let stopped = try await stop.value; XCTAssertTrue(stopped); XCTAssertFalse(service.state.busy); XCTAssertNil(service.snapshot())
        XCTAssertEqual(remote.requests.last?.endpoint,.consent)
    }
    func testCancelKeepsNetworkOwnerUntilLateRequestReturns() async throws {
        let (service,_,remote) = try await active(); var held: CheckedContinuation<Void,Never>?
        remote.override = { request in if request.endpoint == .tools { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        let lease = service.snapshot()!, task = Task { try await service.execute("read_profile",snapshot:lease) }
        await wait { held != nil }; task.cancel(); await Task.yield()
        let count = remote.requests.count, second = try await service.execute("read_profile",snapshot:lease)
        XCTAssertTrue(second.contains("personalization_unavailable")); XCTAssertEqual(remote.requests.count,count); XCTAssertTrue(service.state.busy)
        held?.resume(); held = nil
        do { _ = try await task.value; XCTFail("Cancelled operation returned") } catch is CancellationError {} catch { XCTFail("Unexpected error") }
        XCTAssertFalse(service.state.busy)
    }
    func testFailedCredentialSaveCannotReportPairedOrEnable() async throws {
        let store = HermesMemoryCredentials(), remote = HermesFixtureTransport(), service = client(store,remote)
        remote.override = { request in store.failWrite = true; return try remote.normal(request) }
        let enabled = try await service.consentAndEnable(); XCTAssertFalse(enabled); XCTAssertFalse(service.state.paired)
        XCTAssertTrue(store.footprint); XCTAssertNil(store.data); XCTAssertEqual(remote.requests.map(\.endpoint),[.enroll])
    }
    func testOffWhileEnrollmentWaitsPreventsSubsequentConsentWrite() async throws {
        let store = HermesMemoryCredentials(), remote = HermesFixtureTransport(), service = client(store,remote)
        var held: CheckedContinuation<Void,Never>?
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        let enabling = Task { try await service.consentAndEnable() }; await wait { held != nil }
        let off = try await service.setEnabled(false); XCTAssertTrue(off); XCTAssertTrue(service.state.busy)
        held?.resume(); held = nil
        do { _ = try await enabling.value; XCTFail("Late enrollment renewed consent") } catch is CancellationError {} catch { XCTFail("Unexpected error") }
        XCTAssertEqual(remote.requests.map(\.endpoint),[.enroll]); XCTAssertNil(store.data); XCTAssertFalse(service.state.enabled)
    }
    func testEnrollmentAndEnableRetainOneOwnerAndOffFencesLateConsent() async throws {
        let store = HermesMemoryCredentials(), remote = HermesFixtureTransport(), service = client(store,remote)
        var held: CheckedContinuation<Void,Never>?, becameIdleBeforeEnable = false
        service.onChange = { if service.state.paired && !service.state.enabled && !service.state.busy { becameIdleBeforeEnable = true } }
        remote.override = { request in
            if request.endpoint == .consent, (try remote.fields(request))["enabled"] as? Bool == true { await withCheckedContinuation { held = $0 } }
            return try remote.normal(request)
        }
        let enabling = Task { try await service.consentAndEnable() }; await wait { held != nil }
        XCTAssertFalse(becameIdleBeforeEnable); service.onChange = nil
        let off = Task { try await service.setEnabled(false) }; await wait { service.state.pendingServerOff }
        held?.resume(); held = nil
        do { _ = try await enabling.value; XCTFail("Late consent escaped revocation") } catch is CancellationError {} catch { XCTFail("Unexpected error") }
        let stopped = try await off.value; XCTAssertTrue(stopped); XCTAssertFalse(service.state.enabled); XCTAssertFalse(remote.enabled)
        XCTAssertEqual(remote.requests.map(\.endpoint),[.enroll,.consent,.consent])
    }
    func testDeleteDuringUnconfirmedEnrollmentCannotClaimServerDeletion() async throws {
        let store = HermesMemoryCredentials(), remote = HermesFixtureTransport(), service = client(store,remote)
        var held: CheckedContinuation<Void,Never>?
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        let enrolling = Task { try await service.pair() }; await wait { held != nil }
        let deleted = try await service.delete(); XCTAssertFalse(deleted); XCTAssertTrue(service.state.message?.contains("서버 삭제를 확인하지 못") == true)
        held?.resume(); held = nil
        do { _ = try await enrolling.value; XCTFail() } catch is CancellationError {} catch { XCTFail() }
        XCTAssertEqual(remote.requests.map(\.endpoint),[.enroll]); XCTAssertFalse(service.state.paired)
    }
}
