import Foundation
import XCTest
@testable import TanosiCore

final class MainSearchObservationTests:XCTestCase {
    private func source(provider:String="kakao",date:String="2026-10-09",time:Int64=1000,extra:[String:Any]=[:])->MainSearchSource {
        var item:[String:Any]=["url":"https://example.com/a","title":"공개 자료","published_at":date,"retrieved_at_ms":time];item.merge(extra){_,new in new}
        return MainSearchEvidence.sources(["provider":provider,"sources":[item]])[0]
    }
    func testSameURLKeepsDistinctProviderObservationsWithoutCorroborationClaim() {
        let merged=MainSearchEvidence.mergeSources([source(),source(provider:"perplexity_fast")])
        XCTAssertEqual(merged.count,1);XCTAssertEqual(merged[0].observations.count,2)
        XCTAssertEqual(Set(merged[0].observations.compactMap(\.provider)),["kakao","perplexity_fast"])
        XCTAssertEqual(merged[0].json["truth_verification"] as? Bool,false)
        XCTAssertTrue(merged[0].observations.allSatisfy {($0.json["truth_verification"] as? Bool)==false})
    }
    func testObservationIdentityChangesWithFactDateOrRetrievalTime() {
        let a=source(),b=source(date:"2026-10-08"),c=source(time:2000)
        XCTAssertEqual(MainSearchEvidence.mergeSources([a,b,c,a]).first?.observations.count,3)
        XCTAssertTrue(a.observations[0].id.hasPrefix("obs-"));XCTAssertEqual(a.observations[0].id.count,24)
    }
    func testRoundTripIsStableAndIgnoresProviderSuppliedIdentity() {
        let a=source(),b=MainSearchEvidence.sources(["sources":[a.json]])[0]
        XCTAssertEqual(a.observations,b.observations)
        let c=source(extra:["observations":[["observation_id":"forged","provider":"kakao","published_at":"2026-10-09","retrieved_at_ms":1000,"claim_ids":["unvalidated"]]]])
        XCTAssertEqual(a.observations,c.observations);XCTAssertEqual(c.observations[0].json["claim_ids"] as? [String],[])
    }
    func testInvalidDatesAndTypedMetadataDoNotBecomeObservationsOfFacts() {
        let s=source(provider:"bad provider",date:"2026-02-30",extra:["as_of":"yesterday","retrieved_at_ms":true])
        XCTAssertNil(s.observations[0].provider);XCTAssertNil(s.observations[0].publishedAt);XCTAssertNil(s.observations[0].asOf);XCTAssertNil(s.observations[0].retrievedAtMS)
    }
    func testObservationCapIsBoundedAndOmissionsSurviveRoundTrip() {
        let rows=(0..<50).map {["provider":"p\($0)","retrieved_at_ms":1000] as [String:Any]}
        let s=source(extra:["observations":rows]),again=MainSearchEvidence.sources(["sources":[s.json]])[0]
        XCTAssertEqual(s.observations.count,12);XCTAssertEqual(s.omittedObservationCount,38)
        XCTAssertEqual(again.observations,s.observations);XCTAssertEqual(again.omittedObservationCount,38)
    }
    func testMergeBoundsObservationsAndPreservesCompleteLicense() {
        var licensed=source(provider:"tanoci_corpus");licensed.license="MIT";licensed.licenseNotice=CorpusSearchContract.nodeMITNotice
        let merged=MainSearchEvidence.mergeSources((0..<14).map {source(provider:"p\($0)")}+[licensed])[0]
        XCTAssertEqual(merged.observations.count,12);XCTAssertEqual(merged.omittedObservationCount,3)
        XCTAssertEqual(merged.licenseNotice,CorpusSearchContract.nodeMITNotice)
    }
    func testNormalizationUsesEnclosingAdapterProvider() throws {
        let raw=SearchJSON.encode(["ok":true,"provider":"untrusted","evidence":"자료","sources":[["url":"https://example.com/a"]]])!
        let result=try MainSearchEvidence.normalize(raw,provider:"kakao")
        XCTAssertEqual(MainSearchEvidence.sources(result)[0].observations.first?.provider,"kakao")
    }
    func testOmissionCounterCannotOverflow() {
        let a=source(extra:["omitted_observation_count":Int64.max]),b=source(provider:"p",extra:["omitted_observation_count":Int64.max])
        XCTAssertEqual(MainSearchEvidence.mergeSources([a,b])[0].omittedObservationCount,Int.max)
    }
}
