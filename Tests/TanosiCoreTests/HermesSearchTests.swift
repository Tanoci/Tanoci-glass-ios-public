import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class HermesSearchTests: XCTestCase {
    private let now: Int64 = 1_790_000_000_000
    private func source(_ id: String = "node22-buffer", expiry: Int64? = nil, notice: String? = CorpusSearchContract.nodeMITNotice) -> HermesPreparedSource {
        let entry = ReviewedPublicSources.sources.first { $0.value.id == id }!, metadata = entry.value
        return .init(sector:metadata.sector,title:id.hasPrefix("met-") ? "Quail and Millet" : id,url:entry.key,text:"공개 수집 자료",
            checkedAt:ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(now)/1000)),expiresAtMS:expiry ?? now+30_000,
            license:metadata.license,termsURL:metadata.termsURL,attribution:"공개 자료 제공자",licenseNotice:metadata.license == "MIT" ? notice : nil)
    }
    private func evidence(_ query: String, _ sources: [HermesPreparedSource]? = nil) -> String? {
        HermesPreparedEvidence.evidence(query,sources:sources ?? [source()],nowMS:now)
    }
    private func object(_ text: String) throws -> [String:Any] { try XCTUnwrap(SearchJSON.parse(text)) }
    private func active(timeout:UInt64 = 1_000_000_000) async throws -> (HermesPersonalization,HermesFixtureTransport,HermesConversationSession) {
        let remote = HermesFixtureTransport(), service = HermesPersonalization(store:HermesMemoryCredentials(),transport:remote,now:{remote.now})
        let enabled = try await service.consentAndEnable(); XCTAssertTrue(enabled)
        let session = HermesConversationSession(service:service,searchContextNanoseconds:timeout,available:{true})
        _ = try await session.prepare(); return (service,remote,session)
    }
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<2_000 { if condition() { return }; try await Task.sleep(nanoseconds:1_000_000) }
        XCTFail("Fixture checkpoint not reached"); throw CancellationError()
    }
    func testNodeExactVersionAndKoreanAliasesMatch() async throws {
        for q in ["Node.js 22.20.0 buffer 설명", "노드 버퍼 설명", "Node 버전 22.20.0 buffer"] { XCTAssertNotNil(evidence(q),q) }
        for (page,term) in [("fs","파일 시스템"),("worker_threads","워커 스레드"),("stream","스트림"),("test","테스트 러너")] {
            XCTAssertNotNil(evidence("노드 \(term) 설명",[source("node22-"+page)]))
        }
    }
    func testNodeWrongOrPartialVersionAndWrongPageAreExcluded() async {
        for q in ["Node.js 24 buffer", "Node 22 buffer", "Node v22.20.1 buffer", "Node buffer 20 버전", "Node fs 설명", "Node bufferish 설명", "버퍼 설명"] { XCTAssertNil(evidence(q),q) }
    }
    func testCurrentPricesAndPrivateQueriesNeverUsePreparedCache() async {
        for q in ["오늘 Node buffer", "Node buffer 최신", "Node buffer price", "현재 노드 버퍼", "Node buffer auction", "내 비밀번호 검색해 줘"] { XCTAssertNil(evidence(q),q) }
        XCTAssertNil(evidence(String(repeating:"Node buffer ",count:40)))
    }
    func testExpiredAndIncompleteLicenseSourceIsExcluded() async {
        XCTAssertNil(evidence("Node buffer",[source(expiry:now)]))
        XCTAssertNil(evidence("Node buffer",[source(notice:"MIT")]))
        XCTAssertNil(evidence("Node buffer",[source(notice:nil)]))
    }
    func testCitationKeepsCompleteLicenseAndHonestCacheReceipt() async throws {
        let result = try object(XCTUnwrap(evidence("Node buffer"))), sources = try XCTUnwrap(result["sources"] as? [[String:Any]])
        XCTAssertEqual(result["cache_hit"] as? Bool,true); XCTAssertEqual(result["search_executed"] as? Bool,false)
        XCTAssertEqual(result["semantic_verification"] as? Bool,false); XCTAssertEqual(result["fallback_recommended"] as? Bool,true)
        XCTAssertEqual(sources[0]["license_notice"] as? String,CorpusSearchContract.nodeMITNotice)
        XCTAssertTrue((result["evidence"] as? String)?.contains("정확성 검증 아님") == true)
    }
    func testDuplicatesAndThreeSourceLimitPreserveInputOrder() async throws {
        let list = [source(),source(),source("node22-fs"),source("node22-stream"),source("node22-test")]
        let result = try object(XCTUnwrap(evidence("Node buffer fs stream test",list)))
        let rows = try XCTUnwrap(result["sources"] as? [[String:Any]])
        XCTAssertEqual(rows.compactMap { $0["url"] as? String },[list[0].url,list[2].url,list[3].url])
    }
    func testAnnouncementsRequireTopicPublisherAndMatchingDate() async throws {
        let news = [source("kr-mois-129413")]
        let result = try object(XCTUnwrap(evidence("행안부 2026-09-10 물가 안정 보도자료 요약",news)))
        XCTAssertTrue((result["evidence"] as? String)?.contains("오늘 뉴스 아님") == true)
        XCTAssertEqual((result["sources"] as? [[String:Any]])?[0]["published_at"] as? String,"2026-09-10")
        for q in ["행안부 2026-09-11 물가 안정", "행안부 2025년 물가 안정", "물가 안정", "행안부 물가", "행안부 물가 안정 금리 전망", "오늘 행안부 물가 안정"] { XCTAssertNil(evidence(q,news),q) }
    }
    func testAllReviewedAnnouncementsUseTheirOwnTopicTerms() async {
        XCTAssertNotNil(evidence("행정안전부 인공지능 직접개발 보도자료",[source("kr-mois-129351")]))
        XCTAssertNotNil(evidence("행안부 2026-09-01 클라우드 총조사 내용",[source("kr-mois-129169")]))
        XCTAssertNil(evidence("행안부 물가 안정",[source("kr-mois-129169")]))
    }
    func testMetExactArtworkAndArtistScopeOnly() async {
        let art = [source("met-object-45734")]
        XCTAssertNotNil(evidence("Quail and Millet 설명",art))
        XCTAssertNotNil(evidence("키요하라 유키노부 메추라기 기장 설명",art))
        for q in ["호쿠사이 Quail and Millet", "Quail and Millet price", "키요하라 유키노부 그림", "메추라기 기장"] { XCTAssertNil(evidence(q,art),q) }
        XCTAssertNil(evidence("Quail and Millet",[source("met-object-437133")]))
    }
    func testPublicSearchAndActualWorkerRunConcurrentlyWithSafeProjection() async throws {
        let (_,remote,session) = try await active(); var held: CheckedContinuation<Void,Never>?, publicRan = false
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        let task = Task { try await session.withSearchContext { publicRan = true; try await self.wait { held != nil }; held?.resume(); held = nil; return #"{"ok":true,"evidence":"public"}"# } }
        let result = try object(await task.value); XCTAssertTrue(publicRan)
        let personal = try XCTUnwrap(result["personalization_context"] as? [String:Any])
        XCTAssertEqual((personal["runtime"] as? [String:Any])?["result_verified"] as? Bool,true)
        let encoded = try OmniProtocol.json(result)
        for secret in [remote.token,remote.installation,"auth_epoch","consent_revision","data_epoch"] { XCTAssertFalse(encoded.contains(secret)) }
        XCTAssertEqual(result["evidence"] as? String,"public")
    }
    func testTimeoutReturnsPublicResultWhileRetainingPhysicalOwner() async throws {
        let (service,remote,session) = try await active(timeout:20_000_000); var held: CheckedContinuation<Void,Never>?
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        let result = try await session.withSearchContext { try await self.wait { held != nil }; return #"{"ok":true}"# }
        XCTAssertNil(try object(result)["personalization_context"]); XCTAssertTrue(service.state.busy)
        let count = remote.requests.count
        let again = try await session.withSearchContext { #"{"ok":true}"# }
        XCTAssertNil(try object(again)["personalization_context"]); XCTAssertEqual(remote.requests.count,count)
        held?.resume(); held = nil; try await wait { !service.state.busy }; XCTAssertTrue(session.consentIsCurrent)
    }
    func testTransientWorkerFailureLeavesOrdinarySearchAndConsentIntact() async throws {
        let (_,remote,session) = try await active(); remote.override = { _ in .init(status:503) }
        let raw = #"{"ok":true,"evidence":"public"}"#, result = try await session.withSearchContext { raw }
        XCTAssertEqual(result,raw); XCTAssertTrue(session.personalized); XCTAssertTrue(session.consentIsCurrent)
    }
    func testWorkerAuthRevocationDiscardsPublicResultForOldSession() async throws {
        let (_,remote,session) = try await active(); remote.override = { _ in .init(status:401) }
        do { _ = try await session.withSearchContext { #"{"ok":true}"# }; XCTFail("Revoked session published") }
        catch is CancellationError {} catch { XCTFail("Unexpected error") }
        XCTAssertFalse(session.personalized)
    }
    func testPreviewAndUnpairedSearchNeverEnrollOrReadWorker() async throws {
        let remote = HermesFixtureTransport(), service = HermesPersonalization(store:HermesMemoryCredentials(),transport:remote,now:{remote.now})
        let session = HermesConversationSession(service:service,available:{true}); _ = try await session.prepare(preview:true)
        let result = try await session.withSearchContext { "public" }; XCTAssertEqual(result,"public"); XCTAssertTrue(remote.requests.isEmpty)
        XCTAssertNil(session.preparedEvidence("Node buffer"))
    }
    func testSessionCancellationDiscardsLateContextAndRetainsOwner() async throws {
        let (service,remote,session) = try await active(); var held: CheckedContinuation<Void,Never>?
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        let task = Task { try await session.withSearchContext { try await self.wait { held != nil }; return #"{"ok":true}"# } }
        try await wait { held != nil }; session.cancel()
        do { _ = try await task.value; XCTFail("Cancelled session published") } catch is CancellationError {} catch { XCTFail() }
        XCTAssertTrue(service.state.busy); held?.resume(); held = nil; try await wait { !service.state.busy }
        XCTAssertFalse(session.personalized)
    }
    func testCallerCancellationDoesNotPublishEvenIfPublicProviderIgnoresIt() async throws {
        let (service,remote,session) = try await active(); var held: CheckedContinuation<Void,Never>?
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        let task = Task { try await session.withSearchContext { try await self.wait { held != nil }; return #"{"ok":true}"# } }
        try await wait { held != nil }; task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled caller published") } catch is CancellationError {} catch { XCTFail() }
        held?.resume(); held = nil; try await wait { !service.state.busy }
    }
    func testPreparedStateIsScopedToCurrentConsentAndSession() async throws {
        let (service,remote,session) = try await active(), prepared = source()
        remote.override = { request in
            var result = try JSONSerialization.jsonObject(with:remote.normal(request).body) as! [String:Any]
            if request.endpoint == .tools { result["profile"] = remote.profile(changes:["prepared_sources":[prepared.json]]) }
            return .init(status:200,body:try remote.json(result))
        }
        _ = try await session.withSearchContext { #"{"ok":true}"# }
        let count = remote.requests.count
        XCTAssertNotNil(session.preparedEvidence("Node buffer")); XCTAssertNil(session.preparedEvidence("Node 24 buffer"))
        XCTAssertEqual(remote.requests.count,count)
        session.cancel(); XCTAssertNil(session.preparedEvidence("Node buffer"))
        _ = try await service.setEnabled(false); XCTAssertNil(service.preparedEvidence("Node buffer"))
    }
    func testPublicSearchFailureCancelsOnlyItsOwnWaitingContext() async throws {
        let (service,remote,session) = try await active(); var held: CheckedContinuation<Void,Never>?
        remote.override = { request in if request.endpoint == .interests { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        let settings = Task { try await service.setConfirmedInterests(["tech"]) }; try await wait { held != nil }
        do { _ = try await session.withSearchContext { throw VoiceFailure.network }; XCTFail() } catch {}
        held?.resume(); held = nil; let saved = try await settings.value; XCTAssertTrue(saved)
        XCTAssertEqual(remote.requests.last?.endpoint,.interests)
    }
}
