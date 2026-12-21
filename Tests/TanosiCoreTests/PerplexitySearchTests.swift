import Foundation
import XCTest
@testable import TanosiCore

final class PerplexitySearchTests:XCTestCase {
    private let start:Int64=1_000_000
    private var token:String {"ps-"+String(repeating:"a",count:48)}
    private func lease(_ now:Int64=1_000_000)->Data {try! JSONSerialization.data(withJSONObject:["token":token,"expires_at_ms":now+300_000])}
    private func evidence(_ changes:[String:Any]=[:])->Data {
        var value:[String:Any]=["ok":true,"provider":"perplexity_fast","search_executed":true,"search_call_count":1,"evidence":"공개 검색 결과","sources":[["title":"공개 출처","url":"https://example.com/article"]]]
        value.merge(changes){_,new in new};return try! JSONSerialization.data(withJSONObject:value)
    }
    private actor Transport:PerplexitySearchTransport {
        var requests:[PerplexityHTTPRequest]=[]
        let handler:@Sendable(PerplexityHTTPRequest) async throws -> PerplexityHTTPResponse
        init(_ handler:@escaping @Sendable(PerplexityHTTPRequest) async throws -> PerplexityHTTPResponse){self.handler=handler}
        func post(_ request:PerplexityHTTPRequest) async throws -> PerplexityHTTPResponse {requests.append(request);return try await handler(request)}
    }
    private actor Latch {
        var continuation:CheckedContinuation<Void,Never>?,entered=false
        func hold() async {entered=true;await withCheckedContinuation {continuation=$0}}
        func release(){continuation?.resume();continuation=nil}
    }
    private func client(_ transport:Transport,_ gate:PerplexitySearchConsent = .init(choice:.allowed))->PerplexitySearchClient {
        .init(consent:gate,transport:transport,now:{1_000_000})
    }
    private func result(_ c:PerplexitySearchClient,_ q:String="서울 낚시터") async throws ->[String:Any] {try SearchJSON.parse(await c.search(q))!}
    func testDefaultConsentTransmitsNothing() async throws {
        let t=Transport {_ in XCTFail("no IO");throw PublicSearchFailure.connection},c=client(t,.init())
        let r=try await result(c);XCTAssertEqual(r["error"] as? String,"perplexity_consent_required");XCTAssertEqual(SearchJSON.boolean(r["attempted"]),false)
        let n=await t.requests.count;XCTAssertEqual(n,0)
    }
    func testCallerAdmissionCannotBeReplacedAcrossActorHop() async throws {
        let gate=PerplexitySearchConsent(choice:.allowed),old=gate.snapshot()
        gate.choose(.denied);gate.choose(.allowed)
        let t=Transport {_ in XCTFail("retired admission transmitted");throw PublicSearchFailure.connection}
        let raw=try await client(t,gate).search("대한민국 수도",admission:old),r=SearchJSON.parse(raw)!
        XCTAssertEqual(r["error"] as? String,"perplexity_consent_required");XCTAssertEqual(SearchJSON.integer(r["search_count"]),0)
    }
    func testPreviouslyUndecidedAdmissionStaysDeniedAfterAllow() async throws {
        let gate=PerplexitySearchConsent(),old=gate.snapshot();gate.choose(.allowed)
        let t=Transport {_ in XCTFail("pending question replayed");throw PublicSearchFailure.connection}
        let raw=try await client(t,gate).search("대한민국 수도",admission:old)
        XCTAssertEqual(SearchJSON.parse(raw)?["error"] as? String,"perplexity_consent_required")
    }
    func testCurrentCallerAdmissionAllowsOneSearch() async throws {
        let gate=PerplexitySearchConsent(choice:.allowed),l=lease(),e=evidence(),t=Transport {r in .init(status:200,body:r.endpoint == .access ? l : e)}
        let raw=try await client(t,gate).search("대한민국 수도",admission:gate.snapshot()),requests=await t.requests
        XCTAssertEqual(requests.count,2);XCTAssertEqual(SearchJSON.boolean(SearchJSON.parse(raw)?["ok"]),true)
    }
    func testPrivateCoordinatesAndHoldingsNeverTransmit() async throws {
        let t=Transport {_ in XCTFail("private IO");throw PublicSearchFailure.connection},c=client(t)
        for q in ["내가 산 삼성전자 주가","내 계좌 잔고","위도 37.56650 경도 126.97800 낚시터","내 메일 내용 찾아줘","삼성전자 100주 갖고 있어 최신 시황 알려줘","I own Tesla shares, latest Tesla news","내 딸이 일본에 있는데 일본 증시 뉴스"] {
            let r=try await result(c,q);XCTAssertEqual(r["error"] as? String,"perplexity_public_query_required",q)
        }
    }
    func testUnscopedNearbyNeedsPublicRegion() async throws {
        let t=Transport {_ in XCTFail("unscoped IO");throw PublicSearchFailure.connection}
        let r=try await result(client(t),"이 근처 낚시터 찾아줘");XCTAssertEqual(r["error"] as? String,"public_region_required")
    }
    func testLeaseReuseFiltersDomainsAndKeepsUnknownStages() async throws {
        let l=lease(),e=evidence(),t=Transport {r in .init(status:200,body:r.endpoint == .access ? l : e)},c=client(t)
        let raw=try await c.search("서울 낚시터",sourceDomains:["example.com","localhost","127.0.0.1","example.com"])
        let r=SearchJSON.parse(raw)!;_ = try await c.search("서울 낚시터 어종")
        let requests=await t.requests;XCTAssertEqual(requests.count,3);XCTAssertNil(requests[0].bearer);XCTAssertEqual(requests[0].body,Data("{}".utf8));XCTAssertEqual(requests[1].bearer,token)
        let body=try JSONSerialization.jsonObject(with:requests[1].body) as! [String:Any]
        XCTAssertEqual(Set(body.keys),["query","source_domains"]);XCTAssertEqual(body["source_domains"] as? [String],["example.com"])
        XCTAssertEqual(SearchJSON.integer(r["search_count"]),1);XCTAssertTrue(r["attempted"] is NSNull);XCTAssertEqual(SearchJSON.boolean(r["fact_verified"]),false)
    }
    func testAuthorizationNeverRetriesPaidRequestOrCopiesError() async throws {
        let l=lease(),t=Transport {r in .init(status:r.endpoint == .access ? 200 : 403,body:r.endpoint == .access ? l : Data("synthetic-secret-provider-error".utf8))}
        let raw=try await client(t).search("서울 낚시터"),r=SearchJSON.parse(raw)!,n=await t.requests.count
        XCTAssertEqual(n,2);XCTAssertFalse(raw.contains("synthetic-secret"));XCTAssertTrue(r["search_executed"] is NSNull);XCTAssertTrue(r["search_count"] is NSNull)
        XCTAssertEqual(r["error"] as? String,"perplexity_authorization_required")
    }
    func testTypedFailureRetainsOnlyTrustedReceipt() async throws {
        let l=lease(),e=evidence(["ok":false,"attempted":true,"upstream_response":true,"retrieved":false,"fact_verified":true,"evidence":"synthetic-secret","provider_http_status":502]),t=Transport {r in .init(status:r.endpoint == .access ? 200 : 403,body:r.endpoint == .access ? l : e)}
        let raw=try await client(t).search("서울 낚시터"),r=SearchJSON.parse(raw)!
        XCTAssertFalse(raw.contains("synthetic-secret"));XCTAssertNil(r["evidence"]);XCTAssertEqual((r["sources"] as? [Any])?.count,0)
        XCTAssertEqual(SearchJSON.integer(r["search_count"]),1);XCTAssertEqual(SearchJSON.boolean(r["attempted"]),true);XCTAssertEqual(SearchJSON.boolean(r["fact_verified"]),false);XCTAssertEqual(SearchJSON.integer(r["provider_http_status"]),502)
    }
    func testInvalidStageTypesStayUnknown() async throws {
        let l=lease(),e=evidence(["ok":false,"attempted":"true","upstream_response":1,"retrieved":NSNull()]),t=Transport {r in .init(status:r.endpoint == .access ? 200 : 503,body:r.endpoint == .access ? l : e)}
        let r=try await result(client(t));for key in ["attempted","upstream_response","retrieved"] {XCTAssertTrue(r[key] is NSNull,key)}
    }
    func testAccessFailureKnownNoSearchButPostFailureUnknown() async throws {
        let l=lease()
        for accessFailure in [true,false] {
            let t=Transport {r in if accessFailure || r.endpoint == .search {throw PublicSearchFailure.connection};return .init(status:200,body:l)}
            let r=try await result(client(t))
            if accessFailure {XCTAssertEqual(SearchJSON.boolean(r["search_executed"]),false);XCTAssertEqual(SearchJSON.integer(r["search_count"]),0)}
            else {XCTAssertTrue(r["search_executed"] is NSNull);XCTAssertTrue(r["search_count"] is NSNull)}
        }
    }
    func testRevocationAndReapprovalDiscardSearchButKeepReceiptCount() async throws {
        let l=lease(),e=evidence(),gate=PerplexitySearchConsent(choice:.allowed)
        let t=Transport {r in if r.endpoint == .search {gate.choose(.denied);gate.choose(.allowed)};return .init(status:200,body:r.endpoint == .access ? l : e)}
        let r=try await result(client(t,gate));XCTAssertEqual(r["error"] as? String,"perplexity_consent_required");XCTAssertEqual((r["sources"] as? [Any])?.count,0);XCTAssertEqual(SearchJSON.integer(r["search_count"]),1)
    }
    func testRevocationDuringAccessPreventsSearchTransmission() async throws {
        let l=lease(),gate=PerplexitySearchConsent(choice:.allowed),t=Transport {_ in gate.choose(.denied);gate.choose(.allowed);return .init(status:200,body:l)}
        let r=try await result(client(t,gate)),n=await t.requests.count;XCTAssertEqual(n,1);XCTAssertEqual(r["error"] as? String,"perplexity_consent_required");XCTAssertEqual(SearchJSON.integer(r["search_count"]),0)
    }
    func testOldClearCannotRepopulateLeaseAfterHeldAccess() async throws {
        let l=lease(),latch=Latch(),t=Transport {_ in await latch.hold();return .init(status:200,body:l)},c=client(t)
        let pending=Task {try await c.search("서울 낚시터")}
        while !(await latch.entered) {await Task.yield()};await c.clear();await latch.release()
        let r=SearchJSON.parse(try await pending.value)!;XCTAssertEqual(r["error"] as? String,"perplexity_consent_required");let n=await t.requests.count;XCTAssertEqual(n,1)
    }
    func testConcurrentRequestsSerializeOneLeaseAcquisition() async throws {
        let l=lease(),e=evidence(),latch=Latch(),t=Transport {r in if r.endpoint == .access {await latch.hold()};return .init(status:200,body:r.endpoint == .access ? l : e)},c=client(t)
        let first=Task {try await c.search("서울 낚시터")};while !(await latch.entered) {await Task.yield()}
        let second=Task {try await c.search("부산 낚시터")};await latch.release();_ = try await first.value;_ = try await second.value
        let requests=await t.requests;XCTAssertEqual(requests.filter {$0.endpoint == .access}.count,1);XCTAssertEqual(requests.filter {$0.endpoint == .search}.count,2)
    }
    func testCancellationIsNotProviderFailure() async throws {
        let t=Transport {_ in throw CancellationError()}
        do {_ = try await client(t).search("서울 낚시터");XCTFail("expected cancellation")}catch is CancellationError {}catch {XCTFail("wrong error")}
    }
    func testMalformedLeaseAndExpiryBoundariesRejected() throws {
        for value:Any in [true,"1300000",1_015_000,1_300_001,-1] {
            let data=try JSONSerialization.data(withJSONObject:["token":token,"expires_at_ms":value]);XCTAssertThrowsError(try PerplexitySearchClient.parseLease(data,nowMS:start))
        }
        XCTAssertNoThrow(try PerplexitySearchClient.parseLease(lease(),nowMS:start))
        XCTAssertThrowsError(try PerplexitySearchClient.parseLease(lease(),nowMS:Int64.max))
        XCTAssertThrowsError(try PerplexitySearchClient.parseLease(Data("{}".utf8),nowMS:start))
    }
    func testInvalidCountOrExecutionTypeNeverCreatesReceipt() async throws {
        let l=lease()
        for count:Any in ["1",1.9,-0.1,2,true] {
            let e=evidence(["search_call_count":count]),t=Transport {r in .init(status:200,body:r.endpoint == .access ? l : e)}
            let r=try await result(client(t));XCTAssertEqual(SearchJSON.boolean(r["ok"]),false);XCTAssertTrue(r["search_count"] is NSNull)
        }
        for executed:Any in ["true",1,false] {
            let e=evidence(["search_executed":executed]),t=Transport {r in .init(status:200,body:r.endpoint == .access ? l : e)}
            let r=try await result(client(t));XCTAssertTrue(r["search_count"] is NSNull)
        }
    }
    func testForeignProviderRejectedAndDiagnosticBodyNeverForwarded() async throws {
        let l=lease(),e=evidence(["provider":"untrusted","evidence":"synthetic-secret"]),t=Transport {r in .init(status:200,body:r.endpoint == .access ? l : e)}
        let raw=try await client(t).search("서울 낚시터"),r=SearchJSON.parse(raw)!;XCTAssertFalse(raw.contains("synthetic-secret"));XCTAssertEqual(SearchJSON.integer(r["stage_code"]),3);XCTAssertEqual(SearchJSON.integer(r["diagnostic_code"]),9)
    }
    func testNewsUsesWebProfileThreeQueriesAndRequestedDate() async throws {
        let l=lease(),e=evidence(["provider":"perplexity_web"]),t=Transport {r in .init(status:200,body:r.endpoint == .access ? l : e)},c=client(t)
        let r=try await result(c,"오늘 10대 뉴스"),requests=await t.requests,body=try JSONSerialization.jsonObject(with:requests[1].body) as! [String:Any]
        XCTAssertEqual(body["search_profile"] as? String,"news_digest");XCTAssertEqual((body["query"] as? [String])?.count,3);XCTAssertEqual(body["target_date"] as? String,"1970-01-01");XCTAssertEqual(r["provider"] as? String,"perplexity_web")
    }
    func testInvalidNewsDateAndProfileNeverAcquireLease() async throws {
        let t=Transport {_ in XCTFail("no IO");throw PublicSearchFailure.connection},c=client(t)
        let r=try await result(c,"2026-02-30 뉴스 10개");XCTAssertEqual(r["error"] as? String,"public_date_required")
        let invalid=SearchJSON.parse(try await c.search("서울 낚시터",profileOverride:"unbounded"))!;XCTAssertEqual(invalid["error"] as? String,"perplexity_invalid_profile")
    }
    func testRepairProfileDoesNotExpandQueries() async throws {
        let l=lease(),e=evidence(),t=Transport {r in .init(status:200,body:r.endpoint == .access ? l : e)},c=client(t)
        _ = try await c.search("오늘 주요 뉴스 5개",profileOverride:"standard",expandQueries:false)
        let requests=await t.requests,body=try JSONSerialization.jsonObject(with:requests[1].body) as! [String:Any]
        XCTAssertEqual(body["query"] as? String,"오늘 주요 뉴스 5개");XCTAssertEqual(body["search_profile"] as? String,"standard")
    }
    func testRequestBoundaryAndRedactedDescriptions() throws {
        let r=try PerplexityHTTPRequest(endpoint:.search,body:Data("{\"query\":\"서울 낚시터\"}".utf8),bearer:token)
        XCTAssertTrue(r.url.absoluteString.hasSuffix("/api/search/perplexity"));XCTAssertFalse(String(describing:r).contains(token));XCTAssertFalse(String(reflecting:r).contains("서울"))
        for body in ["{\"query\":\"내 계좌 잔고\"}","{\"query\":\"서울 낚시터\",\"history\":[]}","{\"query\":[]}","{\"query\":\"서울 낚시터\",\"source_domains\":[\"localhost\"]}"] {XCTAssertThrowsError(try PerplexityHTTPRequest(endpoint:.search,body:Data(body.utf8),bearer:token))}
        XCTAssertThrowsError(try PerplexityHTTPRequest(endpoint:.access,body:Data("{}".utf8),bearer:token))
    }
    func testConsentSnapshotEpochChangesForEveryChoice() {
        let gate=PerplexitySearchConsent();XCTAssertFalse(gate.snapshot().allowed);gate.choose(.allowed);let first=gate.snapshot();gate.choose(.allowed);XCTAssertNotEqual(first,gate.snapshot());gate.choose(.denied);XCTAssertFalse(gate.snapshot().allowed)
    }
    func testCredentialURLsInStructuredSourcesAndProseAreOmitted() async throws {
        let unsafe=["https://example.com/a?client_secret=x","https://example.com/a?q=ok;session_id=x","https://example.com/a?%2574oken=x","https://example.com/a;jsessionid=x","https://example.com/a%253Bphpsessid%253Dx","https://example.com/auth_token/x"]
        for url in unsafe {XCTAssertNil(PublicSearchText.publicURL(url),url)}
        XCTAssertNotNil(PublicSearchText.publicURL("https://example.com/tokenization?q=normal"))
        let l=lease(),e=evidence(["evidence":"관련 링크 https://example.com/a?session_token=synthetic-secret"]),t=Transport {r in .init(status:200,body:r.endpoint == .access ? l : e)}
        let raw=try await client(t).search("서울 낚시터"),r=SearchJSON.parse(raw)!;XCTAssertFalse(raw.contains("synthetic-secret"));XCTAssertEqual(SearchJSON.boolean(r["ok"]),false);XCTAssertEqual(SearchJSON.integer(r["search_count"]),1);XCTAssertEqual((r["sources"] as? [Any])?.count,0)
    }
}
