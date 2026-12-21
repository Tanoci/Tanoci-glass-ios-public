import Foundation
import XCTest
@testable import TanosiCore

private actor GenericPlaceFixture {
    enum Reply: Sendable { case value(KakaoLocalEvidence), fail(KakaoEvidenceFailure), wait }
    let replies: [Reply]
    var calls: [(query:String,origin:KakaoSearchOrigin?,anchor:String?)] = [], cancelled = 0
    init(_ replies: [Reply]) { self.replies = replies }
    func lookup(_ query: String, origin: KakaoSearchOrigin?, anchor: String? = nil) async throws -> KakaoLocalEvidence {
        let index = calls.count; calls.append((query,origin,anchor))
        switch index < replies.count ? replies[index] : .value(.init(text:"",sources:[],places:[])) {
        case let .value(evidence): return evidence
        case let .fail(error): throw error
        case .wait:
            do { try await Task.sleep(nanoseconds:10_000_000_000); throw KakaoEvidenceFailure.network }
            catch { cancelled += 1; throw error }
        }
    }
}

final class KakaoGenericPlaceLookupTests: XCTestCase {
    private let now: Int64 = 10_000
    private func evidence(_ names: [(String,String)] = [("한빛약국","의료 > 약국")]) throws -> KakaoLocalEvidence {
        let rows: [[String:Any]] = names.enumerated().map { index,pair in
            ["id":"\(index+1)","place_name":pair.0,"category_name":pair.1,"address_name":"서울 강남구 역삼동 \(index+1)",
             "place_url":"https://place.map.kakao.com/\(index+1)","y":"37.5","x":"127.0"]
        }
        return try .parse(JSONSerialization.data(withJSONObject:["documents":rows]),retrievedAtMS:now)
    }
    private func preference(_ food: String = "치킨", _ type: ConstraintType = .prefer) -> SilentConstraint {
        .init(type:type,target:"food",value:food,weight:0.8,strength:.medium,scope:.longTerm,disclosure:.neverDisclose)
    }
    private func service(_ fixture: GenericPlaceFixture, configured: Bool = true) -> KakaoGenericPlaceLookup {
        .init(configured:{ configured },local:{ try await fixture.lookup($0,origin:$1) },named:{ try await fixture.lookup($0.target,origin:nil,anchor:$0.anchor) })
    }
    private func search(_ client: KakaoGenericPlaceLookup, _ question: String, origin: KakaoSearchOrigin? = nil, conditions: [SilentConstraint] = [], history: [PlaceConversationTurn] = []) async throws -> KakaoGenericPlaceLookupResult {
        let plan = ConversationPlaceContext.plan(question,history:history)
        let execution = PlaceProviderPlanning.locationAware(baseQuery:PersonalizedPlaceQuery.providerQuery(plan.query),kind:ConversationPlaceContext.searchKind(question),currentLocationRequested:plan.currentLocation,namedNearby:plan.namedNearby,origin:origin)
        return try await client.search(originalQuestion:question,execution:execution,placePlan:plan,conditions:conditions,nowMS:now)
    }
    private func found(_ result: KakaoGenericPlaceLookupResult, file: StaticString = #filePath, line: UInt = #line) throws -> KakaoLocalEvidence {
        guard case let .found(evidence) = result.outcome else { XCTFail("expected registered evidence",file:file,line:line); throw KakaoEvidenceFailure.invalidResponse }; return evidence
    }
    private func failure(_ result: KakaoGenericPlaceLookupResult, _ code: ConversationPlaceSearchFailure, file: StaticString = #filePath, line: UInt = #line) {
        guard case let .failed(actual) = result.outcome else { XCTFail("expected failure",file:file,line:line); return }; XCTAssertEqual(actual,code,file:file,line:line)
    }
    func testNearbyCuisineUsesCategoryAndExcludesOtherPlaces() async throws {
        let value = try evidence([("중국어학원", "교육 > 학원"), ("청화루", "음식점 > 중식")])
        let fixture = GenericPlaceFixture([.value(value)])
        let origin = try KakaoSearchOrigin(latitude: 37.5, longitude: 127)
        let result = try await search(service(fixture), "내 주변 중식점 찾아줘", origin: origin)
        XCTAssertEqual(try found(result).places.map(\.name), ["청화루"])
        let calls = await fixture.calls
        XCTAssertEqual(calls.map(\.query), ["중식"])
        XCTAssertEqual(calls.first?.origin, origin)
    }
    func testCurrentPlacePreservesAuthorizedOriginAndActualRegistration() async throws {
        let value = try evidence(), fixture = GenericPlaceFixture([.value(value)]), origin = try KakaoSearchOrigin(latitude:37.5,longitude:127,radiusMetres:900)
        let result = try await search(service(fixture),"근처 약국 찾아줘",origin:origin)
        XCTAssertEqual(try found(result),value); XCTAssertEqual(result.scope,.currentLocation); XCTAssertEqual(result.lookupAttempts,1); XCTAssertTrue(result.providerResponded)
        let calls = await fixture.calls; XCTAssertEqual(calls.count,1); XCTAssertEqual(calls[0].query,"약국"); XCTAssertEqual(calls[0].origin,origin); XCTAssertNil(calls[0].anchor)
    }
    func testNamedAnchorIgnoresPhoneOriginAndResolvesOriginalAnchor() async throws {
        let value = try evidence(), fixture = GenericPlaceFixture([.value(value)])
        let result = try await search(service(fixture),"강남역 근처 약국 찾아줘",origin:.init(latitude:35.68,longitude:139.69))
        XCTAssertEqual(try found(result),value); XCTAssertEqual(result.scope,.around(anchor:"강남역"))
        let calls = await fixture.calls; XCTAssertEqual(calls[0].anchor,"강남역"); XCTAssertEqual(calls[0].query,"약국"); XCTAssertNil(calls[0].origin)
    }
    func testNamedRegionNeverUsesPhoneCoordinatesOrRetriesBroaderText() async throws {
        let fixture = GenericPlaceFixture([.value(try evidence([]))])
        let result = try await search(service(fixture),"다산동 약국 찾아줘",origin:.init(latitude:37.5,longitude:127))
        failure(result,.noMatchingResults); let calls = await fixture.calls
        XCTAssertEqual(calls.count,1); XCTAssertEqual(calls[0].query,"다산동 약국"); XCTAssertNil(calls[0].origin); XCTAssertNil(calls[0].anchor)
    }
    func testPreferredNamedAnchorRetriesSameAnchorWithOriginalFoodQueryOnce() async throws {
        let value = try evidence([("은빛밥상","음식점 > 한식")]), fixture = GenericPlaceFixture([.value(try evidence([])),.value(value)])
        let result = try await search(service(fixture),"강남역 근처 맛집 찾아줘",conditions:[preference()])
        XCTAssertEqual(try found(result),value); XCTAssertEqual(result.query,"치킨 맛집"); XCTAssertEqual(result.lookupAttempts,2)
        let calls = await fixture.calls; XCTAssertEqual(calls.map(\.query),["치킨 맛집","맛집"]); XCTAssertEqual(calls.compactMap(\.anchor),["강남역","강남역"])
    }
    func testPreferredCurrentFallbackPreservesExactOriginAndRadius() async throws {
        let fixture = GenericPlaceFixture([.fail(.network),.value(try evidence())]), origin = try KakaoSearchOrigin(latitude:37.5,longitude:127,radiusMetres:750)
        let result = try await search(service(fixture),"근처 맛집 찾아줘",origin:origin,conditions:[preference()])
        _ = try found(result); XCTAssertTrue(result.providerResponded)
        let calls = await fixture.calls; XCTAssertEqual(calls.map(\.query),["치킨 맛집","맛집"]); XCTAssertTrue(calls.allSatisfy { $0.origin == origin && $0.anchor == nil })
    }
    func testExplicitFoodDoesNotApplyPositivePreferenceOrExtraRetry() async throws {
        let fixture = GenericPlaceFixture([.value(try evidence([]))])
        let result = try await search(service(fixture),"강남역 근처 한식 찾아줘",conditions:[preference()])
        failure(result,.noMatchingResults); let calls = await fixture.calls
        XCTAssertEqual(calls.count,1); XCTAssertEqual(calls[0].query,"한식")
    }
    func testSuccessfulPreferredLookupDoesNotRetry() async throws {
        let fixture = GenericPlaceFixture([.value(try evidence())])
        _ = try found(await search(service(fixture),"강남역 근처 맛집 찾아줘",conditions:[preference()]))
        let count = await fixture.calls.count; XCTAssertEqual(count,1)
    }
    func testUnscopedFormattedQueryRetriesOriginalWordingOnce() async throws {
        let fixture = GenericPlaceFixture([.value(try evidence([])),.value(try evidence())])
        let result = try await search(service(fixture),"한빛약국 찾아줘")
        _ = try found(result); XCTAssertEqual(result.lookupAttempts,2)
        let calls = await fixture.calls; XCTAssertEqual(calls.map(\.query),["한빛약국","한빛약국 찾아줘"])
    }
    func testUnscopedFactQuestionDoesNotFallbackToOriginalWording() async throws {
        let fixture = GenericPlaceFixture([.value(try evidence([]))])
        let result = try await search(service(fixture),"한빛약국 주소 알려줘")
        failure(result,.noMatchingResults); let count = await fixture.calls.count; XCTAssertEqual(count,1)
    }
    func testLastNetworkFailureIsNotReportedAsSuccessfulEmptySearch() async throws {
        let fixture = GenericPlaceFixture([.value(try evidence([])),.fail(.network)])
        let result = try await search(service(fixture),"강남역 근처 맛집 찾아줘",conditions:[preference()])
        failure(result,.providerFailed); XCTAssertTrue(result.providerResponded); XCTAssertEqual(result.lookupAttempts,2)
    }
    func testFallbackEmptyAfterNetworkFailureIsKnownEmpty() async throws {
        let fixture = GenericPlaceFixture([.fail(.network),.value(try evidence([]))])
        let result = try await search(service(fixture),"강남역 근처 맛집 찾아줘",conditions:[preference()])
        failure(result,.noMatchingResults); XCTAssertTrue(result.providerResponded); XCTAssertEqual(result.lookupAttempts,2)
    }
    func testMissingConnectionStopsBeforePreferredFallback() async throws {
        let fixture = GenericPlaceFixture([.fail(.missingConnection)])
        let result = try await search(service(fixture),"강남역 근처 맛집 찾아줘",conditions:[preference()])
        failure(result,.connectionMissing); XCTAssertFalse(result.providerResponded); XCTAssertEqual(result.lookupAttempts,1)
        let count = await fixture.calls.count; XCTAssertEqual(count,1)
    }
    func testMissingConfigurationMakesNoRequest() async throws {
        let fixture = GenericPlaceFixture([])
        let result = try await search(service(fixture,configured:false),"강남역 근처 약국 찾아줘")
        failure(result,.connectionMissing); XCTAssertEqual(result.lookupAttempts,0); let count = await fixture.calls.count; XCTAssertEqual(count,0)
    }
    func testMissingCurrentOriginAndShortAnchorAreRejectedBeforeIO() async throws {
        let fixture = GenericPlaceFixture([]), client = service(fixture)
        failure(try await search(client,"근처 약국 찾아줘"),.locationRequired)
        failure(try await search(client,"역 근처 약국 찾아줘"),.regionRequired)
        let count = await fixture.calls.count; XCTAssertEqual(count,0)
    }
    func testPrivateOriginalQueryAndPrivateAnchorAreRejectedBeforeIO() async throws {
        let fixture = GenericPlaceFixture([]), client = service(fixture)
        failure(try await search(client,"내 연락처 검색해줘"),.publicQueryRequired)
        let execution = LocationAwarePlacePlan(query:"약국",kind:.local,origin:nil,route:"kakao_local")
        let result = try await client.search(originalQuestion:"약국 검색해줘",execution:execution,placePlan:.init(query:"약국",scope:.around(anchor:"우리 집")),nowMS:now)
        failure(result,.publicQueryRequired); let count = await fixture.calls.count; XCTAssertEqual(count,0)
    }
    func testReviewAndJapanQueriesHandoffWithoutLocalIOOrCoordinates() async throws {
        let fixture = GenericPlaceFixture([]), client = service(fixture)
        for question in ["강남역 식당 메뉴 후기 알려줘","신주쿠역 근처 약국 찾아줘"] {
            let result = try await search(client,question,origin:.init(latitude:37.5,longitude:127))
            guard case let .document(plan) = result.outcome else { XCTFail("expected document handoff"); continue }
            XCTAssertEqual(plan.kind,.general); XCTAssertNil(plan.origin); XCTAssertEqual(result.lookupAttempts,0)
        }
        let count = await fixture.calls.count; XCTAssertEqual(count,0)
    }
    func testLocationStatementDoesNotStartAnUnrequestedSearch() async throws {
        let fixture = GenericPlaceFixture([]), result = try await search(service(fixture),"나는 지금 강남역이야")
        guard case .locationStatement = result.outcome else { return XCTFail("expected location statement") }
        let count = await fixture.calls.count; XCTAssertEqual(count,0)
    }
    func testCancellationStopsRetryAndPublication() async throws {
        let fixture = GenericPlaceFixture([.wait]), client = service(fixture)
        let task = Task { try await self.search(client,"강남역 근처 맛집 찾아줘",conditions:[self.preference()]) }
        for _ in 0..<1000 { if !(await fixture.calls).isEmpty { break }; try await Task.sleep(nanoseconds:1_000_000) }
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled lookup returned") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        let count = await fixture.calls.count, cancelled = await fixture.cancelled; XCTAssertEqual(count,1); XCTAssertEqual(cancelled,1)
    }
    func testRankingKeepsTextSourcesCoordinatesAndUnrelatedRowsAligned() throws {
        let value = try evidence([("밥상","음식점 > 한식"),("약국","의료 > 약국"),("통닭집","음식점 > 치킨")])
        let ranked = value.ranked(constraints:[preference()],nowMS:now)
        XCTAssertEqual(ranked.places.map(\.name),["통닭집","약국","밥상"])
        XCTAssertEqual(ranked.sources,[value.sources[2],value.sources[1],value.sources[0]])
        XCTAssertEqual(ranked.places,[value.places[2],value.places[1],value.places[0]])
        XCTAssertEqual(ranked.text,ranked.sources.map(\.snippet).joined(separator:"\n")); XCTAssertEqual(value.places[0].name,"밥상")
    }
    func testExplicitFoodOnlyAllowsNegativeRankingFromSavedConditions() async throws {
        let value = try evidence([("밥상","음식점 > 한식"),("통닭집","음식점 > 치킨")])
        let positive = GenericPlaceFixture([.value(value)]), negative = GenericPlaceFixture([.value(value)])
        let unchanged = try found(await search(service(positive),"강남역 근처 한식 찾아줘",conditions:[preference()]))
        XCTAssertEqual(unchanged,value)
        let moved = try found(await search(service(negative),"강남역 근처 한식 찾아줘",conditions:[preference("한식",.downrank)]))
        XCTAssertEqual(moved.places.map(\.name),["통닭집","밥상"])
    }
    func testCurrentTicketPublishesExactSessionTurnAndLateFailureCannotClear() async throws {
        let value = try evidence(), fixture = GenericPlaceFixture([.value(value),.value(try evidence([]))]), client = service(fixture), store = PlaceSearchEvidenceStore()
        let old = await store.begin(), ticket = await store.begin(), result = try await search(client,"강남역 근처 약국 찾아줘")
        let published = try await client.publish(result,to:store,ticket:ticket,sessionID:"s",turnToken:"t")
        XCTAssertTrue(published); let saved = await store.evidence(sessionID:"s",turnToken:"t"); XCTAssertEqual(saved,value)
        let wrong = await store.evidence(sessionID:"other",turnToken:"t"); XCTAssertNil(wrong)
        let late = try await search(client,"강남역 근처 약국 찾아줘")
        let ignored = try await client.publish(late,to:store,ticket:old,sessionID:"s",turnToken:"t")
        XCTAssertFalse(ignored); let retained = await store.evidence(sessionID:"s",turnToken:"t"); XCTAssertEqual(retained,value)
        let cleared = try await client.publish(late,to:store,ticket:ticket,sessionID:"s",turnToken:"t"); XCTAssertFalse(cleared)
        let absent = await store.snapshot; XCTAssertNil(absent)
    }
    func testRecentEvidenceRetainsScopeAndFiveMinuteSessionLifetime() async throws {
        let fixture = GenericPlaceFixture([.value(try evidence())]), result = try await search(service(fixture),"강남역 근처 약국 찾아줘")
        let recent = try XCTUnwrap(result.recent(sessionID:"s",storedAtMS:now))
        XCTAssertEqual(recent.scope,.around(anchor:"강남역")); XCTAssertTrue(recent.active(sessionID:"s",nowMS:now+300_000))
        XCTAssertFalse(recent.active(sessionID:"s",nowMS:now+300_001)); XCTAssertFalse(recent.active(sessionID:"other",nowMS:now)); XCTAssertFalse(recent.active(sessionID:"s",nowMS:now-1))
    }
}
