import Foundation
import XCTest
@testable import TanosiCore

final class MainSearchSourceContextTests:XCTestCase {
    private final class Clock:@unchecked Sendable {let lock=NSLock();private var value:Int64=1000;func read()->Int64 {lock.lock();defer{lock.unlock()};return value};func set(_ time:Int64){lock.lock();value=time;lock.unlock()}}
    private func result(_ fields:[String:Any]=[:])->[String:Any] {
        var r:[String:Any]=["ok":true,"provider":"kakao","evidence":"송정 낚시터 공개 자료","sources":[["url":"https://example.com/fishing","title":"송정낚시터"]],"search_executed":true,"search_count":1];r.merge(fields){_,new in new};return r
    }
    func testSameNamedSubjectCanReuseDomainsAcrossStaticFacets() {
        var context=MainSearchSourceContext();context.remember(query:"송정낚시터 어종",result:result())
        XCTAssertEqual(context.domains("송정낚시터 미끼"),["example.com"]);XCTAssertTrue(context.staticFollowupAllowed("송정낚시터 미끼"))
        XCTAssertTrue(context.domains("청평낚시터 미끼").isEmpty);XCTAssertTrue(context.domains("송정 카페").isEmpty)
    }
    func testFreshnessSensitiveFollowupsNeverUseOldPagesAsStaticAnswer() {
        var context=MainSearchSourceContext();context.remember(query:"송정낚시터 어종",result:result())
        for facet in ["가격","요금","날씨","규정","영업시간"] {XCTAssertFalse(context.staticFollowupAllowed("송정낚시터 "+facet))}
        XCTAssertEqual(context.domains("송정낚시터 가격"),["example.com"])
    }
    func testDateScopeMustMatchEvenWhenSubjectMatches() {
        var context=MainSearchSourceContext();context.remember(query:"2026년 송정낚시터 어종",result:result())
        XCTAssertEqual(context.domains("2026년 송정낚시터 미끼"),["example.com"])
        XCTAssertTrue(context.domains("2025년 송정낚시터 미끼").isEmpty);XCTAssertTrue(context.domains("송정낚시터 미끼").isEmpty)
    }
    func testTTLBoundaryAndClockRollbackClearContext() {
        let clock=Clock();var context=MainSearchSourceContext(now:{clock.read()});context.remember(query:"송정낚시터 어종",result:result())
        clock.set(601_000);XCTAssertEqual(context.ageMS("송정낚시터 미끼"),600_000)
        clock.set(601_001);XCTAssertTrue(context.sources("송정낚시터 미끼").isEmpty)
        clock.set(1000);context.remember(query:"송정낚시터 어종",result:result());clock.set(999)
        XCTAssertTrue(context.sources("송정낚시터 미끼").isEmpty);clock.set(1000);XCTAssertNil(context.ageMS("송정낚시터 미끼"))
    }
    func testHistoricalRereadCannotRefreshOriginalTTL() {
        let clock=Clock();var context=MainSearchSourceContext(now:{clock.read()});context.remember(query:"송정낚시터 어종",result:result())
        clock.set(500_000);context.remember(query:"송정낚시터 미끼",result:result(["source_context_used":true]))
        XCTAssertEqual(context.ageMS("송정낚시터 미끼"),499_000);clock.set(601_001);XCTAssertTrue(context.domains("송정낚시터 미끼").isEmpty)
    }
    func testPrivateFailedGenericAndExplicitClearCannotKeepSources() {
        var context=MainSearchSourceContext()
        for query in ["서울 카페","내 메일 내용 검색"] {context.remember(query:query,result:result());XCTAssertTrue(context.sources(query).isEmpty)}
        context.remember(query:"송정낚시터 어종",result:result());context.remember(query:"송정낚시터 미끼",result:result(["ok":false]));XCTAssertTrue(context.sources("송정낚시터 어종").isEmpty)
        context.remember(query:"송정낚시터 어종",result:result());context.clear();XCTAssertTrue(context.sources("송정낚시터 어종").isEmpty)
    }
    func testSourceReferencesArePublicBoundedAndNotArbitraryPageAuthority() {
        var context=MainSearchSourceContext();let sources=(0..<8).map {["url":"https://source\($0).example.com/a"]}
        context.remember(query:"송정낚시터 어종",result:result(["sources":sources]));XCTAssertEqual(context.sources("송정낚시터 미끼").count,5);XCTAssertEqual(context.domains("송정낚시터 미끼").count,5)
        for url in ["http://example.com","https://example.com:80/a","https://example.com/a?token=x","https://127.0.0.1"] {XCTAssertFalse(MainSearchSourceContext.readableReference(url))}
    }
    func testHistoricalAttachmentPreservesFailedCurrentSearchAndCounts() {
        let current:[String:Any]=["ok":false,"provider":"kakao","error":"provider_failed","evidence":"","sources":[],"search_executed":NSNull(),"search_count":NSNull()]
        let r=MainSearchFollowupMerge.attach(query:"송정낚시터 어종",current:current,previous:result(["page_read_count":1]),contextAgeMS:100)
        XCTAssertEqual(r["ok"] as? Bool,false);XCTAssertEqual(r["error"] as? String,"provider_failed");XCTAssertTrue(r["search_count"] is NSNull);XCTAssertEqual(r["historical_context_only"] as? Bool,true)
        XCTAssertEqual((r["sources"] as? [Any])?.count,0);XCTAssertEqual(r["historical_source_count"] as? Int,1)
    }
    func testHistoricalAttachmentRequiresActualReadAndValidCurrentScope() {
        for previous in [result(),result(["page_read_count":0]),result(["page_read_count":1,"ok":false]),result(["page_read_count":1,"evidence":""])] {
            XCTAssertNil(MainSearchFollowupMerge.attach(query:"송정낚시터 어종",current:result(),previous:previous,contextAgeMS:10)["source_context_used"])
        }
        for error in ["public_query_required","football_table_unverified","search_region_unavailable"] {
            XCTAssertNil(MainSearchFollowupMerge.attach(query:"송정낚시터 어종",current:result(["error":error]),previous:result(["page_read_count":1]),contextAgeMS:10)["source_context_used"])
        }
        XCTAssertNil(MainSearchFollowupMerge.attach(query:"송정낚시터 어종",current:result(),previous:result(["page_read_count":1]),contextAgeMS:600_001)["source_context_used"])
    }
    func testHistoricalAttachmentNeverMergesOldClaimsIntoCurrentClaims() {
        let previous=result(["page_read_count":1,"structured_claims":[["value":"old"]]])
        let r=MainSearchFollowupMerge.attach(query:"송정낚시터 어종",current:result(),previous:previous,contextAgeMS:20)
        XCTAssertEqual(r["historical_context_only"] as? Bool,false);XCTAssertEqual(r["search_count"] as? Int,1)
        XCTAssertTrue((r["structured_claims"] as? [Any] ?? []).isEmpty);XCTAssertEqual(r["source_context_used"] as? Bool,true)
    }
}
