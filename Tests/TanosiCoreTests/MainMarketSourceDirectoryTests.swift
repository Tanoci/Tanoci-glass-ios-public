import Foundation
import XCTest
@testable import TanosiCore

final class MainMarketSourceDirectoryTests:XCTestCase {
    func testDomesticNewsKeepsOnlyBoundedReviewedPublisherPriority() {
        let domains=MainMarketSourceDirectory.domains("국내 증시 뉴스",previous:["www.edaily.co.kr","example.com","edaily.co.kr"])
        XCTAssertEqual(domains,["edaily.co.kr","hankyung.com","mk.co.kr","sedaily.com","fnnews.com"])
    }
    func testPriceSearchIsNotNarrowedToNewspaperDirectory() {
        XCTAssertTrue(MainMarketSourceDirectory.domains("삼성전자 현재가",previous:["hankyung.com"]).isEmpty)
        XCTAssertEqual(MainMarketSourceDirectory.domains("같은 출처에서 삼성전자 현재가",previous:["example.com"]),["example.com"])
    }
    func testForeignAndMixedMarketsKeepPreviousDomainsWithoutDomesticNarrowing() {
        for query in ["미국 증시 뉴스","한국 미국 증시 비교 뉴스","일본 증시 뉴스","홍콩 증시 뉴스","해외 증시 뉴스","유럽 증시 뉴스"] {
            XCTAssertEqual(MainMarketSourceDirectory.domains(query,previous:["example.com"]),["example.com"],query)
        }
    }
    func testEnglishForeignIndexAliasesCannotBecomeDomesticNews() {
        for query in ["NIKKEI stock news","HANG SENG stock news","NASDAQ stock news","Japan stock news","China stock news"] {
            XCTAssertTrue(MainMarketSourceDirectory.domains(query).isEmpty,query)
        }
    }
    func testPrivateQueryAndInvalidPriorDomainsNeverReachProviderSelectors() {
        XCTAssertTrue(MainMarketSourceDirectory.domains("내가 보유한 삼성전자 주가 뉴스",previous:["example.com"]).isEmpty)
        XCTAssertEqual(MainMarketSourceDirectory.domains("송정낚시터 미끼",previous:["localhost","example.com","127.0.0.1","example.com"]),["example.com"])
    }
    func testDirectoryMetadataNeverBecomesSearchEvidenceOrPublisherPermission() {
        let m=MainMarketSourceDirectory.metadata
        XCTAssertEqual(m["metadata_not_evidence"] as? Bool,true);XCTAssertEqual(m["candidate_count"] as? Int,5)
        for key in ["direct_crawl_enabled","publisher_ai_permission_verified","realtime_quote_connected"] {XCTAssertEqual(m[key] as? Bool,false)}
        XCTAssertNil(m["sources"]);XCTAssertNil(m["evidence"])
    }
    func testExcerptOnlyPolicyIncludesSubdomainsButNotLookalikeHosts() {
        for url in ["https://www.hankyung.com/article/1","https://news.mk.co.kr/a","https://yna.co.kr/a","https://biz.chosun.com/stock/a"] {XCTAssertTrue(MainMarketSourceDirectory.providerExcerptOnly(url))}
        for url in ["https://hankyung.com.example.org/a","https://notmk.co.kr/a","https://example.org/mk.co.kr","https://example.org/a"] {XCTAssertFalse(MainMarketSourceDirectory.providerExcerptOnly(url))}
        XCTAssertEqual(MainMarketSourceDirectory.priority("https://www.edaily.co.kr/a"),2)
    }
    func testMarketCapabilityPreservesFailedReceiptAndRequiresAsOfAttribution() {
        let original:[String:Any]=["ok":false,"error":"provider_failed","search_count":NSNull(),"search_executed":NSNull()]
        let r=MainSearchMarketCapability.annotate(query:"삼성전자 현재가",result:original)
        XCTAssertEqual(r["ok"] as? Bool,false);XCTAssertTrue(r["search_count"] is NSNull);XCTAssertEqual(r["quote_capability"] as? String,"not_connected")
        XCTAssertEqual(r["realtime_quote_available"] as? Bool,false);XCTAssertEqual(r["reported_price_as_of_required"] as? Bool,true)
        XCTAssertEqual(r["reported_price_scope"] as? String,"source_attributed_as_of_only");XCTAssertEqual(r["coverage"] as? String,"search_reference_only")
        XCTAssertEqual(r["guidance"] as? String,MainSearchMarketCapability.annotate(query:"삼성전자 현재가",result:r)["guidance"] as? String)
    }
    func testNonMarketResultsAreUnchanged() {
        let original:[String:Any]=["ok":true,"evidence":"일반 설명"]
        XCTAssertEqual(SearchJSON.encode(original),SearchJSON.encode(MainSearchMarketCapability.annotate(query:"대한민국 수도",result:original)))
    }
    func testLegacyAndParallelCoordinatorBothAnnotateMarketReceipt() async throws {
        let failed:MainSearchCoordinator.Provider={_ in "{\"ok\":false,\"error\":\"provider_failed\"}"}
        for parallel in [false,true] {
            let c=try MainSearchCoordinator(localSearch:failed,research:failed,budgetMS:1000,marketSearch:failed,parallelSearch:parallel ? failed : nil)
            let r=SearchJSON.parse(try await c.search("국내 증시 뉴스"))!
            XCTAssertEqual(r["realtime_quote_available"] as? Bool,false);XCTAssertEqual(r["quote_capability"] as? String,"not_connected")
            XCTAssertEqual(r["ok"] as? Bool,false);XCTAssertNil(r["sources"] as? String)
        }
    }
}
