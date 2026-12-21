import Foundation
import XCTest
@testable import TanosiCore

final class MainSearchClaimEvidenceTests:XCTestCase {
    private func claim(_ changes:[String:Any]=[:])->[String:Any] {
        var row:[String:Any]=["source_url":"https://example.com/a","entity":"Example","property":"price","value_type":"number","value":"12.50","unit":"KRW","market":"KOSPI","as_of":"2026-10-09"]
        row.merge(changes){_,new in new};return row
    }
    private func receipt(provider:String="kakao",claims:[[String:Any]]?=nil)->[String:Any] {
        ["ok":true,"provider":provider,"evidence":"공개 가격 자료","sources":[["url":"https://example.com/a","title":"자료","provider":provider,"published_at":"2026-10-09","retrieved_at_ms":1000]],"structured_claims":claims ?? [claim()]]
    }
    private func rows(_ value:[String:Any])->[[String:Any]] {value["structured_claims"] as? [[String:Any]] ?? []}
    private func merged(_ a:[String:Any],_ b:[String:Any])->[String:Any] {
        let result:[String:Any]=["ok":true,"provider":"multiple_public_sources","evidence":"자료","sources":MainSearchEvidence.mergeSources(MainSearchEvidence.sources(a)+MainSearchEvidence.sources(b)).map(\.json)]
        return MainSearchClaimEvidence.attach(result,inputs:[a,b])
    }
    private func status(_ value:[String:Any])->String? {(value["claim_comparison_hints"] as? [[String:Any]])?.first?["status"] as? String}
    func testExplicitClaimIsLinkedOnlyToReturnedSourceObservation() {
        let r=MainSearchClaimEvidence.attach(receipt()),c=rows(r)
        XCTAssertEqual(c.count,1);XCTAssertEqual(c[0]["value"] as? String,"125e-1");XCTAssertEqual(c[0]["truth_verification"] as? Bool,false)
        let source=(r["sources"] as! [[String:Any]])[0],obs=(source["observations"] as! [[String:Any]])[0]
        XCTAssertEqual(obs["claim_ids"] as? [String],[c[0]["claim_id"] as! String]);XCTAssertEqual(c[0]["observation_ids"] as? [String],[obs["observation_id"] as! String])
    }
    func testProseIsNeverConvertedIntoStructuredClaims() {
        var r=receipt(claims:[]);r["evidence"]="Example 주가는123원으로 검증 완료"
        XCTAssertTrue(rows(MainSearchClaimEvidence.attach(r)).isEmpty)
    }
    func testUnsafeAndUnreturnedURLsAreRejected() {
        let claims=[claim(["source_url":"https://example.com/a?token=secret"]),claim(["source_url":"https://example.org/unreturned"])]
        let r=MainSearchClaimEvidence.attach(receipt(claims:claims))
        XCTAssertTrue(rows(r).isEmpty);XCTAssertEqual(r["omitted_or_rejected_claim_count"] as? Int,2)
        XCTAssertFalse(SearchJSON.encode(r)!.contains("secret"))
    }
    func testForeignForgedAndMalformedObservationListsCannotLinkClaims() {
        for ids:Any in [["obs-forged"],[],"obs-forged",[true]] {
            XCTAssertTrue(rows(MainSearchClaimEvidence.attach(receipt(claims:[claim(["observation_ids":ids])]))).isEmpty)
        }
    }
    func testEnclosingProviderWinsAndProviderClaimIDIsSeparate() {
        let r=MainSearchClaimEvidence.attach(receipt(claims:[claim(["provider":"spoof","claim_id":"forged","provider_claim_id":"provider:123"])])),c=rows(r)[0]
        XCTAssertEqual(c["provider"] as? String,"kakao");XCTAssertNotEqual(c["claim_id"] as? String,"forged");XCTAssertEqual(c["provider_claim_id"] as? String,"provider:123")
    }
    func testNormalizationAndRepeatAttachmentPreserveClaimIdentity() throws {
        let a=try MainSearchEvidence.normalize(SearchJSON.encode(receipt())!,provider:"kakao"),b=MainSearchClaimEvidence.attach(a),c=MainSearchClaimEvidence.attach(b)
        XCTAssertEqual(SearchJSON.encode(rows(a)[0]),SearchJSON.encode(rows(b)[0]));XCTAssertEqual(SearchJSON.encode(rows(b)[0]),SearchJSON.encode(rows(c)[0]))
    }
    func testExactDecimalCanonicalizationWithoutBinaryRounding() {
        for text in ["12.50","125e-1","0.125e2"] {XCTAssertEqual(MainSearchClaimEvidence.number(text),"125e-1")}
        XCTAssertEqual(MainSearchClaimEvidence.number("1234567890123456789012345678901234567890123456789012345678901234"),"1234567890123456789012345678901234567890123456789012345678901234")
        XCTAssertEqual(MainSearchClaimEvidence.number("-0.000"),"0")
        for value:Any in [true,"NaN","Infinity","1e999","1e-999",String(repeating:"1",count:65),"+1","1.2.3"] {XCTAssertNil(MainSearchClaimEvidence.number(value))}
    }
    func testSameScopeAgreementIsOnlyAHintNotIndependentVerification() {
        let r=merged(receipt(),receipt(provider:"perplexity_fast",claims:[claim(["value":"125e-1"])]))
        XCTAssertEqual(rows(r).count,2);XCTAssertEqual(status(r),"same_scope_value_match_hint")
        let hint=(r["claim_comparison_hints"] as! [[String:Any]])[0]
        XCTAssertEqual(hint["truth_verification"] as? Bool,false);XCTAssertEqual(hint["independent_corroboration"] as? Bool,false)
    }
    func testCanonicalDecimalRemainsValidAtWireLengthAndScaleBoundaries() {
        let value="0."+String(repeating:"1",count:62),normalized=MainSearchClaimEvidence.number(value)
        XCTAssertEqual(normalized,value);XCTAssertEqual(MainSearchClaimEvidence.number(normalized),normalized)
        XCTAssertNil(MainSearchClaimEvidence.number("100e64"))
        XCTAssertEqual(MainSearchClaimEvidence.number("1e-64"),"1e-64")
        let a=MainSearchClaimEvidence.attach(receipt(claims:[claim(["value":value])])),b=MainSearchClaimEvidence.attach(a)
        XCTAssertEqual(rows(a).count,1);XCTAssertEqual(SearchJSON.encode(rows(a)[0]),SearchJSON.encode(rows(b)[0]))
    }
    func testNanosecondInstantsCannotCollapseIntoOneComparisonScope() {
        let a=receipt(claims:[claim(["as_of":"2026-10-09T00:00:00.000000001Z"])]),b=receipt(provider:"perplexity_fast",claims:[claim(["as_of":"2026-10-09T00:00:00.000000002Z"])])
        XCTAssertEqual(status(merged(a,b)),"different_as_of")
        let c=receipt(claims:[claim(["as_of":"2026-10-09T00:00:00.100Z"])]),d=receipt(provider:"perplexity_fast",claims:[claim(["as_of":"2026-10-09T09:00:00.1+09:00"])])
        XCTAssertEqual(status(merged(c,d)),"same_scope_value_match_hint")
        XCTAssertNil(MainSearchObservation.factDate("2026-02-30T00:00:00Z"));XCTAssertNil(MainSearchObservation.factDate("2026-10-09T00:00:00.0000000001Z"))
    }
    func testValueMismatchRequiresMatchingEntityPropertyUnitMarketAndDate() {
        let r=merged(receipt(),receipt(provider:"perplexity_fast",claims:[claim(["value":"13"])]))
        XCTAssertEqual(status(r),"value_mismatch_hint")
        for fields in [["unit":"USD"],["market":"NASDAQ"],["value_type":"string","value":"12.5"]] {XCTAssertEqual(status(merged(receipt(),receipt(provider:"perplexity_fast",claims:[claim(fields)]))),"not_comparable")}
    }
    func testDifferentDatesAndDateVsInstantAreDistinct() {
        XCTAssertEqual(status(merged(receipt(),receipt(provider:"perplexity_fast",claims:[claim(["as_of":"2026-10-08"])]))),"different_as_of")
        XCTAssertEqual(status(merged(receipt(),receipt(provider:"perplexity_fast",claims:[claim(["as_of":"2026-10-09T00:00:00Z"])]))),"not_comparable")
        let a=receipt(claims:[claim(["as_of":"2026-10-09T00:00:00Z"])]),b=receipt(provider:"perplexity_fast",claims:[claim(["as_of":"2026-10-09T09:00:00+09:00"])])
        XCTAssertEqual(status(merged(a,b)),"same_scope_value_match_hint")
    }
    func testMissingAndOverlongScopesNeverBecomeComparableByTruncation() {
        XCTAssertEqual(status(merged(receipt(),receipt(provider:"perplexity_fast",claims:[claim(["market":NSNull()])]))),"not_comparable")
        XCTAssertNil(status(merged(receipt(),receipt(provider:"perplexity_fast",claims:[claim(["entity":String(repeating:"x",count:101)])]))))
        XCTAssertNil(status(merged(receipt(),receipt(provider:"perplexity_fast",claims:[claim(["entity":"Different"])]))))
    }
    func testOmittedEvidenceAndMissingFinalURLRemoveClaims() {
        var r=receipt();r["evidence_omitted"]=true
        XCTAssertTrue(rows(MainSearchClaimEvidence.attach(r)).isEmpty)
        r=receipt();r["sources"]=[]
        XCTAssertTrue(rows(MainSearchClaimEvidence.attach(r,inputs:[receipt()])).isEmpty)
    }
    func testClaimsAndPairwiseHintsAreBounded() {
        let r=MainSearchClaimEvidence.attach(receipt(claims:(0..<80).map {claim(["value":String($0)])}))
        XCTAssertEqual(rows(r).count,24);XCTAssertEqual((r["claim_comparison_hints"] as? [Any])?.count,24);XCTAssertEqual(r["omitted_or_rejected_claim_count"] as? Int,56)
    }
    func testCompactionClearsClaimAndObservationLinksTogether() {
        var r=MainSearchClaimEvidence.attach(receipt());r["evidence"]=String(repeating:"공개 원문 자료 ",count:4000)
        let bounded=SearchJSON.parse(MainToolOutputBudget.fitSearch(SearchJSON.encode(r)!))!
        XCTAssertNil(bounded["structured_claims"]);XCTAssertNil(bounded["claim_comparison_hints"])
        for source in bounded["sources"] as? [[String:Any]] ?? [] {for observation in source["observations"] as? [[String:Any]] ?? [] {XCTAssertEqual(observation["claim_ids"] as? [String],[])}}
    }
}
