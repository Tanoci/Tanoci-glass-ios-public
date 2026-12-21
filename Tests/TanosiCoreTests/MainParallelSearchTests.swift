import Foundation
import XCTest
@testable import TanosiCore

final class MainParallelSearchTests:XCTestCase {
    private static let q="대한민국 수도"
    private static func good(_ provider:String="kakao",text:String="대한민국 수도 서울",url:String="https://example.com/a",extra:[String:Any]=[:])->String {
        var r:[String:Any]=["ok":true,"provider":provider,"evidence":text,"sources":[["url":url,"title":"공개 자료"]],"search_executed":true,"search_count":1,"cache_hit":false];r.merge(extra){_,new in new};return SearchJSON.encode(r)!
    }
    private static func fail(_ provider:String="kakao",error:String="provider_failed",executed:Bool?=nil)->String {SearchJSON.encode(["ok":false,"provider":provider,"error":error,"search_executed":executed as Any? ?? NSNull(),"search_count":executed.map {$0 ? 1 : 0} as Any? ?? NSNull()])!}
    private actor Probe {
        var calls:[String]=[],stopped=0
        func mark(_ value:String){calls.append(value)}
        func stop(){stopped+=1}
        func both() async throws {for _ in 0..<500 {if calls.count>=2{return};try await Task.sleep(nanoseconds:1_000_000)};throw PublicSearchFailure.timeout}
    }
    private final class ProgressLog:@unchecked Sendable {let lock=NSLock();var items:[MainSearchCoordinator.Progress]=[];func add(_ p:MainSearchCoordinator.Progress){lock.lock();items.append(p);lock.unlock()};func read()->[MainSearchCoordinator.Progress]{lock.lock();defer{lock.unlock()};return items}}
    private func value(_ c:MainSearchCoordinator,_ q:String=MainParallelSearchTests.q) async throws->[String:Any] {SearchJSON.parse(try await c.search(q))!}
    func testBothProvidersStartBeforeEitherFinishes() async throws {
        let p=Probe(),c=try MainSearchCoordinator(localSearch:{_ in await p.mark("primary");try await p.both();return Self.good()},research:{_ in XCTFail("unneeded fallback");return Self.fail()},budgetMS:2000,parallelSearch:{_ in await p.mark("parallel");try await p.both();return Self.good("perplexity_fast",url:"https://example.com/b")})
        let r=try await value(c);XCTAssertEqual(r["provider"] as? String,"kakao_and_perplexity");XCTAssertEqual(SearchJSON.integer(r["search_count"]),2);XCTAssertEqual((r["sources"] as? [Any])?.count,2);XCTAssertEqual(SearchJSON.boolean(r["native_search_requested"]),false)
    }
    func testOverLimitPrimaryCannotPoisonCompleteOptionalEvidence() async throws {
        let primary=Self.good(text:"OMITTED_PRIMARY_FACT",extra:["sources":(0..<13).map {["url":"https://example.com/\($0)"]}])
        let c=try MainSearchCoordinator(localSearch:{_ in primary},research:{_ in XCTFail("complete optional evidence must suffice");return Self.fail()},budgetMS:2000,
            parallelSearch:{_ in Self.good("perplexity_fast",url:"https://example.com/retained")})
        let r=try await value(c)
        XCTAssertEqual(SearchJSON.boolean(r["ok"]),true)
        XCTAssertTrue((r["evidence"] as? String ?? "").contains("대한민국 수도 서울"))
        XCTAssertFalse((r["evidence"] as? String ?? "").contains("OMITTED_PRIMARY_FACT"))
        XCTAssertNil(r["evidence_omitted"]);XCTAssertNil(r["original_source_count"])
        XCTAssertEqual(MainSearchEvidence.sources(r).map(\.url),["https://example.com/retained"])
        XCTAssertEqual(SearchJSON.integer(r["search_count"]),2)
        let receipts=try XCTUnwrap(r["retrieval_receipts"] as? [[String:Any]])
        XCTAssertEqual(receipts.count,2);XCTAssertEqual(SearchJSON.boolean(receipts[0]["ok"]),false)
        XCTAssertEqual(SearchJSON.integer(receipts[0]["source_count"]),12)
    }
    func testExplicitMetadataOnlyPrimaryDoesNotBecomeMergedEvidenceOrClaims() async throws {
        let primary=Self.good(text:"METADATA_ONLY_FACT",url:"https://example.com/retained",extra:["source_metadata_only":true,
            "structured_claims":[["source_url":"https://example.com/retained","value_type":"string","value":"discarded assertion"]]])
        let c=try MainSearchCoordinator(localSearch:{_ in primary},research:{_ in XCTFail("complete optional evidence must suffice");return Self.fail()},budgetMS:2000,
            parallelSearch:{_ in Self.good("perplexity_fast",url:"https://example.com/retained")})
        let r=try await value(c)
        XCTAssertEqual(SearchJSON.boolean(r["ok"]),true)
        XCTAssertFalse((r["evidence"] as? String ?? "").contains("METADATA_ONLY_FACT"))
        XCTAssertTrue((r["structured_claims"] as? [Any])?.isEmpty==true)
        XCTAssertNil(r["source_metadata_only"]);XCTAssertEqual(SearchJSON.integer(r["search_count"]),2)
    }
    func testHealthyPrimaryMergeGraceCancelsAndRetiresSlowOptionalProvider() async throws {
        let p=Probe(),c=try MainSearchCoordinator(localSearch:{_ in Self.good()},research:{_ in XCTFail("unneeded fallback");return Self.fail()},budgetMS:1000,parallelSearch:{_ in
            await p.mark("parallel");do{try await Task.sleep(nanoseconds:2_000_000_000)}catch{await p.stop();throw error};return Self.good("perplexity_fast")
        },mergeGraceMS:25)
        let r=try await value(c),stops=await p.stopped;XCTAssertEqual(stops,1);XCTAssertEqual(SearchJSON.boolean(r["parallel_merge_limited"]),true);XCTAssertEqual(r["parallel_completion_status"] as? String,"merge_deadline");XCTAssertEqual(SearchJSON.boolean(r["ok"]),true);XCTAssertTrue(r["search_count"] is NSNull);XCTAssertEqual(SearchJSON.boolean(r["search_executed"]),true)
    }
    func testDeniedOptionalSearchKeepsPrimaryAndKnownZeroReceipt() async throws {
        let c=try MainSearchCoordinator(localSearch:{_ in Self.good()},research:{_ in XCTFail("unneeded fallback");return Self.fail()},budgetMS:1000,parallelSearch:{_ in Self.fail("perplexity_fast",error:"perplexity_consent_required",executed:false)})
        let r=try await value(c);XCTAssertEqual(SearchJSON.integer(r["search_count"]),1);XCTAssertEqual(SearchJSON.boolean(r["ok"]),true);XCTAssertEqual(r["parallel_failure"] as? String,"perplexity_consent_required")
    }
    func testAuthFailureCannotCausePaidRepair() async throws {
        let p=Probe(),c=try MainSearchCoordinator(localSearch:{_ in Self.fail()},research:{_ in await p.mark("native");return Self.good("qwen_native_search")},budgetMS:1000,parallelSearch:{_ in Self.fail("perplexity_fast",error:"perplexity_authorization_required")},parallelRepairSearch:{_ in XCTFail("paid retry forbidden");return Self.good("perplexity_web")})
        let r=try await value(c),calls=await p.calls;XCTAssertEqual(calls,["native"]);XCTAssertEqual(SearchJSON.boolean(r["parallel_repair_requested"]),false);XCTAssertEqual(SearchJSON.boolean(r["ok"]),true);XCTAssertTrue(r["search_count"] is NSNull)
    }
    func testCoverageRepairIsSingleNarrowedQueryAndRetainsBothReceipts() async throws {
        let p=Probe(),c=try MainSearchCoordinator(localSearch:{_ in Self.fail(executed:false)},research:{_ in XCTFail("repaired coverage should suffice");return Self.fail()},budgetMS:2000,parallelSearch:{_ in Self.good("perplexity_fast",text:"대상 누락 자료")},parallelRepairSearch:{q in await p.mark(q);return Self.good("perplexity_web",url:"https://example.com/b")})
        let r=try await value(c),calls=await p.calls;XCTAssertEqual(calls.count,1);XCTAssertTrue(calls.first?.hasPrefix(Self.q)==true);XCTAssertTrue(calls.first?.contains("동일 대상 근거")==true);XCTAssertEqual(SearchJSON.boolean(r["parallel_repair_requested"]),true);XCTAssertEqual(SearchJSON.integer(r["search_count"]),2);XCTAssertEqual((r["retrieval_receipts"] as? [Any])?.count,3)
    }
    func testUnknownOrUnexecutedReceiptNeverAuthorizesPaidCoverageRepair() async throws {
        for executed:Bool? in [nil,false] {
            let initial=Self.good("perplexity_fast",text:"대상 누락 자료",extra:["search_executed":executed as Any? ?? NSNull()])
            let c=try MainSearchCoordinator(localSearch:{_ in Self.fail()},research:{_ in Self.good("qwen_native_search")},budgetMS:1000,parallelSearch:{_ in initial},parallelRepairSearch:{_ in XCTFail("cannot retry uncertain execution");return Self.good("perplexity_web")})
            let r=try await value(c);XCTAssertEqual(SearchJSON.boolean(r["parallel_repair_requested"]),false)
        }
    }
    func testNativePartialEvidenceSurvivesItsPageReadTimeout() async throws {
        let c=try MainSearchCoordinator(localSearch:{_ in Self.fail()},research:{_ in Self.good("qwen_native_search")},budgetMS:1000,readPages:{_,_ in try await Task.sleep(nanoseconds:2_000_000_000);return Self.fail()},parallelSearch:{_ in Self.fail("perplexity_fast",error:"perplexity_consent_required",executed:false)},nativeRepairBudgetMS:70)
        let r=try await value(c);XCTAssertEqual(SearchJSON.boolean(r["ok"]),true);XCTAssertTrue((r["evidence"] as? String ?? "").contains("대한민국 수도 서울"));XCTAssertEqual(SearchJSON.boolean(r["native_search_requested"]),true)
    }
    func testSharedDeadlineCancelsAllPhysicalProviderTasks() async throws {
        let p=Probe(),slow:MainSearchCoordinator.Provider={name in await p.mark(name);do{try await Task.sleep(nanoseconds:2_000_000_000)}catch{await p.stop();throw error};return Self.fail()}
        let c=try MainSearchCoordinator(localSearch:slow,research:slow,budgetMS:160,parallelSearch:slow)
        let r=try await value(c),calls=await p.calls.count,stops=await p.stopped;XCTAssertEqual(stops,calls);XCTAssertEqual(SearchJSON.boolean(r["ok"]),false);XCTAssertTrue(r["search_count"] is NSNull)
    }
    func testCallerCancellationThrowsInsteadOfDeliveringLateAnswer() async throws {
        let p=Probe(),slow:MainSearchCoordinator.Provider={name in await p.mark(name);do{try await Task.sleep(nanoseconds:2_000_000_000)}catch{await p.stop();throw error};return Self.good()}
        let c=try MainSearchCoordinator(localSearch:slow,research:slow,budgetMS:1000,parallelSearch:slow),task=Task {try await c.search(Self.q)}
        for _ in 0..<500 {
            let calls=await p.calls.count
            if calls>=2 {break}
            try await Task.sleep(nanoseconds:1_000_000)
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled search delivered") }
        catch is CancellationError {}
        catch { XCTFail("wrong cancellation") }
        let stops=await p.stopped;XCTAssertEqual(stops,2)
    }
    func testPrimaryPlaceIDsSurviveWebSupplementWithoutAdoptingWebIDs() async throws {
        let primary=Self.good(text:"서울 맛집 후보",extra:["places":[["id":"kakao:1","name":"서울 식당"]],"navigation_ready":true]),parallel=Self.good("perplexity_fast",text:"서울 맛집 공개 자료",extra:["places":[["id":"web:evil","name":"다른 식당"]]])
        let c=try MainSearchCoordinator(localSearch:{_ in primary},research:{_ in Self.fail()},budgetMS:1000,parallelSearch:{_ in parallel})
        let r=try await value(c,"서울 맛집");XCTAssertEqual((r["places"] as? [[String:Any]])?.first?["id"] as? String,"kakao:1");XCTAssertEqual(SearchJSON.boolean(r["navigation_ready"]),true)
    }
    func testClarificationDoesNotBecomeAnswerFromOptionalWebData() async throws {
        let c=try MainSearchCoordinator(localSearch:{_ in Self.fail(error:"location_required",executed:false)},research:{_ in XCTFail("clarification must stop fallback");return Self.fail()},budgetMS:1000,parallelSearch:{_ in Self.good("perplexity_fast")})
        let r=try await value(c,"근처 맛집");XCTAssertEqual(SearchJSON.boolean(r["ok"]),false);XCTAssertEqual(r["error"] as? String,"location_required");XCTAssertNil(r["evidence"])
    }
    func testPrivateDirectAndInvalidNewsDateNeverStartProviders() async throws {
        let forbidden:MainSearchCoordinator.Provider={_ in XCTFail("not public search");return Self.fail()},c=try MainSearchCoordinator(localSearch:forbidden,research:forbidden,parallelSearch:forbidden)
        for q in ["내 계좌 잔고","내 딸이 일본에 있는데 일본 증시 뉴스","안녕하세요","2026-02-30 뉴스 5개"] {let r=try await value(c,q);XCTAssertEqual(SearchJSON.boolean(r["ok"]),false,q)}
    }
    func testProgressUsesPerRequestIdentityAndNoQueryPayload() async throws {
        let log=ProgressLog(),c=try MainSearchCoordinator(localSearch:{_ in Self.good()},research:{_ in Self.fail()},budgetMS:1000,parallelSearch:{_ in Self.good("perplexity_fast")},onProgress:{log.add($0)})
        _ = try await value(c);_ = try await value(c)
        let items=log.read();XCTAssertEqual(items.filter {$0.stage == .searching}.count,2);XCTAssertEqual(items.filter {$0.stage == .completed}.count,2);XCTAssertEqual(Set(items.map(\.requestID)).count,2);XCTAssertTrue(items.allSatisfy {$0.goal=="public_fact_lookup"})
    }
    func testPublicPlaceRepairSendsOnlyTypedNamesNotCoordinatesOrIDs() async throws {
        let p=Probe(),primary=Self.good(text:"근처 맛집 후보",extra:["places":[["id":"private-provider-id","name":"서울 중앙식당","x":"127.00001","y":"37.00001","address":"private address"]],"navigation_ready":true])
        let c=try MainSearchCoordinator(localSearch:{_ in primary},research:{_ in Self.fail()},budgetMS:2000,parallelSearch:{q in
            await p.mark(q);if q=="근처 맛집" {return Self.fail("perplexity_fast",error:"public_region_required",executed:false)};return Self.good("perplexity_fast",text:"서울 중앙식당 맛집 공개 자료")
        })
        let r=try await value(c,"근처 맛집"),calls=await p.calls;XCTAssertEqual(calls.count,2);XCTAssertTrue(calls[1].contains("서울 중앙식당"));for privateText in ["private","127.00001","37.00001","provider-id"] {XCTAssertFalse(calls[1].contains(privateText))};XCTAssertEqual(SearchJSON.boolean(r["public_place_scope_repair"]),true)
    }
}
