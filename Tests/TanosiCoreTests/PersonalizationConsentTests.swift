import Foundation
import XCTest
@testable import TanosiCore

@MainActor private final class ConsentDecisionFixture: PersonalizationDecisionStoring {
    var value: PersonalizationConsentDecision = .undecided, writes: [PersonalizationConsentDecision] = [], failures: [PersonalizationConsentDecision] = []
    var hold: (@MainActor (PersonalizationConsentDecision) async -> Void)?
    func read() async -> PersonalizationConsentDecision { value }
    func write(_ decision: PersonalizationConsentDecision) async -> Bool {
        writes.append(decision); await hold?(decision)
        guard !failures.contains(decision) else { return false }; value = decision; return true
    }
}
@MainActor final class PersonalizationConsentTests: XCTestCase {
    private func fixture(_ decision: PersonalizationConsentDecision = .undecided) -> (PersonalizationConsentFlow,HermesPersonalization,HermesMemoryCredentials,HermesFixtureTransport,ConsentDecisionFixture) {
        let credentials = HermesMemoryCredentials(), remote = HermesFixtureTransport(), store = ConsentDecisionFixture(); store.value = decision
        let service = HermesPersonalization(store:credentials,transport:remote,now:{remote.now})
        return (PersonalizationConsentFlow(service:service,store:store),service,credentials,remote,store)
    }
    private func wait(_ ready: () -> Bool) async {
        for _ in 0..<5_000 { if ready() { return }; await Task.yield() }; XCTFail("Fixture checkpoint missing")
    }
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("personal-consent-"+UUID().uuidString) }
    func testPolicyPendingAlwaysOffersRetryAndOnlyNewUndecidedInstallationAsks() async {
        XCTAssertEqual(PersonalizationConsentPolicy.screen(nil,paired:false,footprint:false,storageUnavailable:false),.loading)
        for paired in [false,true] { for footprint in [false,true] { for unavailable in [false,true] {
            XCTAssertEqual(PersonalizationConsentPolicy.screen(.acceptedPending,paired:paired,footprint:footprint,storageUnavailable:unavailable),.retry)
            XCTAssertEqual(PersonalizationConsentPolicy.screen(.undecided,paired:paired,footprint:footprint,storageUnavailable:unavailable),paired || footprint || unavailable ? .ready : .ask)
            for value in [PersonalizationConsentDecision.accepted,.declined,.priorInstallation] {
                XCTAssertEqual(PersonalizationConsentPolicy.screen(value,paired:paired,footprint:footprint,storageUnavailable:unavailable),.ready)
            }
        } } }
    }
    func testDecisionStoreReadCreatesNothingAndDurableChoicesSurviveReopening() async {
        let root = directory(); defer { try? FileManager.default.removeItem(at:root) }
        let store = PersonalizationDecisionStore(directory:root), empty = await store.read()
        XCTAssertEqual(empty,.undecided); XCTAssertFalse(FileManager.default.fileExists(atPath:root.path))
        for decision in [PersonalizationConsentDecision.acceptedPending,.accepted,.declined,.priorInstallation] {
            let saved = await store.write(decision), reopened = await PersonalizationDecisionStore(directory:root).read()
            XCTAssertTrue(saved); XCTAssertEqual(reopened,decision)
        }
    }
    func testDecisionStoreMalformedOversizeUnknownAndUnreadableExistingMarkersDecline() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let marker = root.appendingPathComponent("hermes-personalization-decision-v1"), store = PersonalizationDecisionStore(directory:root)
        for bytes in [Data(),Data("accepted\n".utf8),Data("future-state".utf8),Data(repeating:65,count:100_000),Data([255,254,253])] {
            try bytes.write(to:marker); let decision = await store.read(); XCTAssertEqual(decision,.declined)
        }
        try FileManager.default.removeItem(at:marker); try FileManager.default.createDirectory(at:marker,withIntermediateDirectories:false)
        let unreadable = await store.read(); XCTAssertEqual(unreadable,.declined)
    }
    func testDecisionStoreWriteFailureAndUndecidedCannotReportSaved() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at:root) }
        let store = PersonalizationDecisionStore(directory:root), unset = await store.write(.undecided)
        XCTAssertFalse(unset); XCTAssertFalse(FileManager.default.fileExists(atPath:root.path))
        try Data([1]).write(to:root)
        let failed = await store.write(.acceptedPending); XCTAssertFalse(failed)
    }
    func testRenderingNewAndExistingChoicesNeverEnrollOrEnable() async throws {
        for decision in PersonalizationConsentDecision.allCases {
            let (flow,_,_,remote,store) = fixture(decision)
            await flow.load(); await flow.load()
            XCTAssertTrue(remote.requests.isEmpty); XCTAssertTrue(store.writes.isEmpty)
            XCTAssertEqual(flow.screen,decision == .undecided ? .ask : decision == .acceptedPending ? .retry : .ready)
        }
    }
    func testPriorInstallationFootprintAndUnavailableCredentialsDoNotShowFreshEnrollment() async {
        for unreadable in [false,true] {
            let credentials = HermesMemoryCredentials(); credentials.footprint = true; credentials.failRead = unreadable
            let remote = HermesFixtureTransport(), service = HermesPersonalization(store:credentials,transport:remote,now:{remote.now}), store = ConsentDecisionFixture()
            let flow = PersonalizationConsentFlow(service:service,store:store); await flow.load(); await flow.accept()
            XCTAssertEqual(flow.screen,.ready); XCTAssertEqual(store.value,.priorInstallation); XCTAssertTrue(remote.requests.isEmpty)
        }
    }
    func testAcceptPersistsPendingBeforeEnrollmentAndAcceptedOnlyAfterVerifiedEnable() async throws {
        let (flow,service,_,remote,store) = fixture()
        remote.override = { request in XCTAssertEqual(store.value,.acceptedPending); return try remote.normal(request) }
        await flow.load(); await flow.accept()
        XCTAssertEqual(store.writes,[.acceptedPending,.accepted]); XCTAssertEqual(remote.requests.map(\.endpoint),[.enroll,.consent])
        XCTAssertEqual(flow.screen,.ready); XCTAssertEqual(flow.decision,.accepted); XCTAssertNotNil(service.snapshot()); XCTAssertTrue(service.state.searchDomainLearning)
        XCTAssertFalse(flow.busy); XCTAssertNil(flow.failure)
    }
    func testDeclineNewInstallationDoesNotEnrollAndSurvivesFlowRestart() async {
        let (flow,service,_,remote,store) = fixture(); await flow.load(); await flow.skip()
        XCTAssertEqual(flow.screen,.ready); XCTAssertEqual(store.value,.declined); XCTAssertTrue(remote.requests.isEmpty)
        let next = PersonalizationConsentFlow(service:service,store:store); await next.load(); XCTAssertEqual(next.screen,.ready)
    }
    func testPendingChoiceWriteFailurePreventsAllNetworkAndLeavesChoiceAvailable() async {
        let (flow,_,_,remote,store) = fixture(); store.failures = [.acceptedPending]
        await flow.load(); await flow.accept()
        XCTAssertEqual(flow.screen,.ask); XCTAssertNotNil(flow.failure); XCTAssertFalse(flow.busy); XCTAssertTrue(remote.requests.isEmpty)
    }
    func testEnableFailureRemainsRetryWithoutAcceptedDecisionOrUsableConsent() async {
        let (flow,service,_,remote,store) = fixture()
        remote.override = { request in request.endpoint == .consent ? .init(status:503) : try remote.normal(request) }
        await flow.load(); await flow.accept()
        XCTAssertEqual(flow.screen,.retry); XCTAssertEqual(store.value,.acceptedPending); XCTAssertNil(service.snapshot()); XCTAssertNotNil(flow.failure)
    }
    func testRetryReconcilesOffBeforeEnablingWithoutReenrolling() async throws {
        let (flow,service,_,remote,store) = fixture(.acceptedPending)
        let enabled = try await service.consentAndEnable(); XCTAssertTrue(enabled); let count = remote.requests.count
        await flow.load(); XCTAssertEqual(flow.screen,.retry); XCTAssertEqual(remote.requests.count,count)
        await flow.accept()
        XCTAssertEqual(flow.screen,.ready); XCTAssertEqual(store.value,.accepted)
        let requests = Array(remote.requests.dropFirst(count)); XCTAssertEqual(requests.map(\.endpoint),[.consent,.consent])
        XCTAssertEqual(try remote.fields(requests[0])["enabled"] as? Bool,false); XCTAssertEqual(try remote.fields(requests[1])["enabled"] as? Bool,true)
    }
    func testRetryCannotAdoptOldServerConsentWhenOffIsUnconfirmed() async throws {
        let (flow,service,_,remote,store) = fixture(.acceptedPending)
        _ = try await service.consentAndEnable(); let count = remote.requests.count; remote.override = { _ in .init(status:503) }
        await flow.load(); await flow.accept()
        XCTAssertEqual(flow.screen,.retry); XCTAssertEqual(store.value,.acceptedPending); XCTAssertNil(service.snapshot())
        XCTAssertEqual(remote.requests.count,count+1); XCTAssertTrue(service.state.pendingServerOff); XCTAssertTrue(flow.failure?.contains("이전 시도") == true)
    }
    func testSkipWithServerFailureCanContinueOnlyWithDurableLocalOff() async throws {
        let (flow,service,credentials,remote,store) = fixture(.acceptedPending)
        _ = try await service.consentAndEnable(); remote.override = { _ in .init(status:503) }
        await flow.load(); await flow.skip()
        XCTAssertEqual(flow.screen,.ready); XCTAssertEqual(store.value,.declined); XCTAssertTrue(service.state.pendingServerOff); XCTAssertTrue(service.localStopIsPersisted())
        let fresh = HermesPersonalization(store:credentials,transport:remote,now:{remote.now})
        XCTAssertNil(fresh.snapshot()); XCTAssertTrue(fresh.state.pendingServerOff); XCTAssertFalse(fresh.state.verificationRequired)
    }
    func testSkipCannotContinueWhenOldEnabledCredentialCouldReturnAfterRestart() async throws {
        let (flow,service,credentials,remote,store) = fixture(.acceptedPending)
        _ = try await service.consentAndEnable(); credentials.failWrite = true; remote.override = { _ in .init(status:503) }
        await flow.load(); await flow.skip()
        XCTAssertEqual(flow.screen,.retry); XCTAssertEqual(store.value,.acceptedPending); XCTAssertFalse(service.localStopIsPersisted())
        XCTAssertNil(service.snapshot()); XCTAssertTrue(flow.failure?.contains("중지를 저장하지 못") == true)
    }
    func testAcceptedDecisionWriteFailureStopsPersonalizationAndStaysAtRetry() async {
        let (flow,service,_,remote,store) = fixture(); store.failures = [.accepted]
        await flow.load(); await flow.accept()
        XCTAssertEqual(flow.screen,.retry); XCTAssertEqual(store.value,.acceptedPending); XCTAssertNil(service.snapshot()); XCTAssertTrue(service.localStopIsPersisted())
        XCTAssertEqual(remote.requests.map(\.endpoint),[.enroll,.consent,.consent]); XCTAssertNotNil(flow.failure)
    }
    func testDeclineWriteFailureRemainsAtChoiceWithoutEnablingAnything() async {
        let (flow,service,_,remote,store) = fixture(); store.failures = [.declined]
        await flow.load(); await flow.skip()
        XCTAssertEqual(flow.screen,.ask); XCTAssertNil(service.snapshot()); XCTAssertTrue(remote.requests.isEmpty); XCTAssertNotNil(flow.failure)
    }
    func testRepeatedAcceptAndSkipCannotRacePendingDecisionOrEnrollment() async {
        let (flow,_,_,remote,store) = fixture(); var held: CheckedContinuation<Void,Never>?
        store.hold = { value in if value == .acceptedPending { await withCheckedContinuation { held = $0 } } }
        await flow.load(); let first = Task { await flow.accept() }; await wait { held != nil }
        await flow.accept(); await flow.skip(); XCTAssertEqual(store.writes,[.acceptedPending]); XCTAssertTrue(remote.requests.isEmpty)
        held?.resume(); held = nil; await first.value
        XCTAssertEqual(flow.screen,.ready); XCTAssertEqual(remote.requests.map(\.endpoint),[.enroll,.consent])
    }
    func testCancellationDuringEnrollmentRetainsRetryAndCannotWriteAcceptedChoice() async {
        let (flow,service,_,remote,store) = fixture(); var held: CheckedContinuation<Void,Never>?
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        await flow.load(); let task = Task { await flow.accept() }; await wait { held != nil }; task.cancel()
        held?.resume(); held = nil; await task.value
        XCTAssertEqual(flow.screen,.retry); XCTAssertEqual(store.value,.acceptedPending); XCTAssertNil(service.snapshot()); XCTAssertFalse(flow.busy)
        XCTAssertEqual(remote.requests.map(\.endpoint),[.enroll])
    }
}
