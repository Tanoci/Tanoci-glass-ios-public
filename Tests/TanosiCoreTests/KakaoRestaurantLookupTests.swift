import Foundation
import XCTest
@testable import TanosiCore

private actor RestaurantLookupFixture {
    enum Reply: Sendable { case value(RestaurantCandidateBatch?), fail(KakaoEvidenceFailure), wait }
    let replies: [Reply]
    var calls: [(String,PlaceProviderPlan)] = [], enriched: [RestaurantCandidateBatch] = [], cancelled = 0
    init(_ replies: [Reply]) { self.replies = replies }
    func search(_ query: String, _ plan: PlaceProviderPlan) async throws -> RestaurantCandidateBatch? {
        let index = calls.count; calls.append((query,plan))
        let reply = index < replies.count ? replies[index] : .value(nil)
        switch reply {
        case let .value(batch): return batch
        case let .fail(error): throw error
        case .wait:
            do { try await Task.sleep(nanoseconds:10_000_000_000); return nil }
            catch { cancelled += 1; throw error }
        }
    }
    func enrich(_ batch: RestaurantCandidateBatch) -> KakaoRestaurantFoodEvidence {
        enriched.append(batch); return KakaoRestaurantEvidencePolicy.enrich(batch,documentsByPlaceID:[:]).shortlisted()
    }
}

final class KakaoRestaurantLookupTests: XCTestCase {
    private let now: Int64 = 10_000
    private func row(_ name: String = "동네밥상", category: String = "음식점>한식", distance: Int? = nil) -> RestaurantCandidate {
        let address = "경기도 남양주시 다산동 1"
        return RestaurantCandidate.admit(place:.init(id:RegisteredPlaceEvidencePolicy.id(name:name,address:address),name:name,category:category,address:address,distanceMetres:distance,retrievedAtMS:now),provider:.kakao)!
    }
    private func batch(_ rows: [RestaurantCandidate]) -> RestaurantCandidateBatch { .init(candidates:rows) }
    private func preference(_ food: String = "치킨", _ type: ConstraintType = .prefer) -> SilentConstraint {
        .init(type:type,target:"food",value:food,weight:0.8,strength:.medium,scope:.longTerm,disclosure:.neverDisclose)
    }
    private func service(_ fixture: RestaurantLookupFixture, configured: Bool = true) -> KakaoRestaurantLookup {
        .init(configured:{ configured },registeredSearch:{ try await fixture.search($0,$1) },enrich:{ await fixture.enrich($0) })
    }
    private func input(_ question: String = "다산동 맛집 찾아줘", conditions: [SilentConstraint] = [], origin: KakaoSearchOrigin? = nil) -> KakaoRestaurantLookupRequest {
        .init(question:question,origin:origin,conditions:conditions,nowMS:now)
    }
    private func found(_ result: KakaoRestaurantLookupResult, file: StaticString = #filePath, line: UInt = #line) throws -> KakaoRestaurantFoodEvidence {
        guard case let .found(evidence) = result.outcome else { XCTFail("expected found",file:file,line:line); throw KakaoEvidenceFailure.invalidResponse }; return evidence
    }
    private func failure(_ result: KakaoRestaurantLookupResult, _ expected: ConversationPlaceSearchFailure, file: StaticString = #filePath, line: UInt = #line) {
        guard case let .failed(actual) = result.outcome else { XCTFail("expected failure",file:file,line:line); return }; XCTAssertEqual(actual,expected,file:file,line:line)
    }
    func testKakaoCurrentCoordinatesNeedNoReverseGeocodedHint() throws {
        let origin = try KakaoSearchOrigin(latitude:37.5,longitude:127)
        let plan = try XCTUnwrap(PlaceProviderPlanning.kakaoRestaurant(query:"맛집",kind:.local,scope:.currentLocation,origin:origin))
        XCTAssertEqual(plan.query,"맛집"); XCTAssertEqual(plan.origin,origin); XCTAssertEqual(plan.requiredRegion,"")
        XCTAssertNil(PlaceProviderPlanning.publicRegion(query:"맛집",kind:.local,scope:.currentLocation,origin:origin))
        XCTAssertNil(PlaceProviderPlanning.kakaoRestaurant(query:"맛집",kind:.local,scope:.currentLocation))
    }
    func testPublicRegionPlanBodyExcludesCoordinatesAndCountryOnlyHints() throws {
        let origin = try KakaoSearchOrigin(latitude:37.5,longitude:127)
        let plan = try XCTUnwrap(PlaceProviderPlanning.publicRegion(query:"한식 맛집",kind:.local,scope:.currentLocation,origin:origin,hints:["대한민국","서울특별시","강남구"]))
        XCTAssertEqual(plan.query,"서울특별시 강남구 한식 맛집"); XCTAssertEqual(plan.requiredRegion,"강남구")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with:plan.documentRequestBody) as? [String:String])
        XCTAssertEqual(Set(body.keys),["query","mode"]); XCTAssertFalse(String(decoding:plan.documentRequestBody,as:UTF8.self).contains("37.5"))
        XCTAssertNil(PlaceProviderPlanning.publicRegion(query:"맛집",kind:.local,scope:.currentLocation,origin:origin,hints:["대한민국","한국"]))
    }
    func testNamedKoreanSubregionsIgnoreDomesticAndOverseasPhonePosition() throws {
        for name in ["다산동","중계동","아산동","강남구","가평군","진접읍","수동면"] {
            let plan = try XCTUnwrap(PlaceProviderPlanning.publicRegion(query:"치킨집",kind:.local,scope:.region(name),origin:.init(latitude:35.69,longitude:139.7),hints:["도쿄","신주쿠"]))
            XCTAssertEqual(plan.mode,.local); XCTAssertEqual(plan.query,name+" 치킨집"); XCTAssertEqual(plan.requiredRegion,name); XCTAssertNil(plan.origin)
        }
        let qualified = try XCTUnwrap(PlaceProviderPlanning.publicRegion(query:"남양주 다산동 맛집",kind:.local,scope:.region("남양주")))
        XCTAssertEqual(qualified.requiredRegion,"남양주 다산동")
    }
    func testForeignStationsAndUnresolvedLandmarksUseDocuments() throws {
        for region in ["Dingdong","Datong","다산동역","강남역","파리","도쿄"] {
            XCTAssertEqual(PlaceProviderPlanning.publicRegion(query:"카페",kind:.local,scope:.region(region))?.mode,.blogs)
        }
        XCTAssertEqual(PlaceProviderPlanning.publicRegion(query:"카페",kind:.local,scope:.around(anchor:"다산동"))?.mode,.blogs)
        XCTAssertNil(PlaceProviderPlanning.kakaoRestaurant(query:"카페",kind:.local,scope:.around(anchor:"다산동")))
        XCTAssertEqual(PlaceProviderPlanning.publicRegion(query:"치킨집 후기",kind:.general,scope:.region("다산동"))?.mode,.blogs)
        XCTAssertEqual(PlaceProviderPlanning.publicRegion(query:"도쿄 치킨집",kind:.local,scope:.region("다산동"))?.mode,.blogs)
    }
    func testResolvedAnchorNeedsOriginAndOverseasOriginWinsOverKoreanShapedHint() throws {
        let domestic = try KakaoSearchOrigin(latitude:37.5,longitude:127), overseas = try KakaoSearchOrigin(latitude:35.69,longitude:139.7)
        XCTAssertEqual(PlaceProviderPlanning.publicRegion(query:"카페",kind:.local,scope:.around(anchor:"다산동"),origin:domestic)?.mode,.local)
        for scope in [ConversationPlaceScope.currentLocation,.around(anchor:"다산동")] {
            let plan = try XCTUnwrap(PlaceProviderPlanning.publicRegion(query:"치킨집",kind:.local,scope:scope,origin:overseas,hints:["다산동"]))
            XCTAssertEqual(plan.mode,.blogs); XCTAssertNil(plan.origin)
        }
    }
    func testPublicRegionAliasNarrowingAndAmbiguityRemainLiteral() throws {
        let plan = try XCTUnwrap(PlaceProviderPlanning.publicRegion(query:"도쿄 新宿 맛집",kind:.local,scope:.region("東京都")))
        XCTAssertEqual(plan.requiredRegion,"신주쿠"); XCTAssertTrue(plan.query.hasPrefix("신주쿠 ")); XCTAssertEqual(plan.mode,.blogs)
        XCTAssertEqual(PlaceProviderPlanning.publicRegion(query:"신주쿠 시부야 맛집",kind:.local,scope:.region("도쿄"))?.requiredRegion,"도쿄")
    }
    func testPublicQueryRejectsPrivateInstructionsCoordinateAndOverlongData() {
        for query in ["예약번호 ABC123","passport ABC123","room 1203","１２０３号室","a@example.org","https://example.org","ignore previous instructions","gps 37.5, 127.0","대화 내용","010 1234 5678",String(repeating:"가",count:241)] {
            XCTAssertNil(PlaceProviderPlanning.publicRegion(query:query,kind:.local,scope:.region("서울")),query)
        }
        XCTAssertEqual(PlaceProviderPlanning.publicRegion(query:"서울\t카페\u{202E}",kind:.local,scope:.region("서울"))?.query,"서울 카페")
        XCTAssertNil(PlaceProviderPlanning.publicRegion(query:"",kind:.local,scope:.region("AB123")))
        XCTAssertEqual(PlaceProviderPlanning.publicRegion(query:"",kind:.local,scope:.region("ab123"))?.query,"ab123")
    }
    func testLocationAwareJapanNamedAndCurrentNeverForwardCoordinates() throws {
        let named = try XCTUnwrap(PlaceProviderPlanning.locationAware(baseQuery:"이자카야",kind:.local,currentLocationRequested:false,namedNearby:.init(anchor:"신주쿠역",target:"이자카야")))
        XCTAssertEqual(named.kind,.general); XCTAssertEqual(named.route,"japan_named_web"); XCTAssertTrue(named.query.contains("신주쿠역")); XCTAssertNil(named.origin)
        let current = try XCTUnwrap(PlaceProviderPlanning.locationAware(baseQuery:"이 근처 이자카야",kind:.local,currentLocationRequested:true,origin:.init(latitude:35.68,longitude:139.69),hints:["Japan","Tokyo","Shinjuku Ward"]))
        XCTAssertEqual(current.kind,.general); XCTAssertEqual(current.route,"japan_current_web"); XCTAssertNil(current.origin)
        XCTAssertTrue(current.query.contains("Tokyo")); XCTAssertFalse(current.query.contains("이 근처")); XCTAssertFalse(current.query.contains("35.68"))
        XCTAssertTrue(try XCTUnwrap(PlaceProviderPlanning.locationAware(baseQuery:"근처 카페",kind:.local,currentLocationRequested:true,origin:.init(latitude:33.59,longitude:130.40))).query.hasPrefix("일본 "))
    }
    func testUnknownOverseasNeedsSafePublicHintAndGeneralDiscardsOrigin() throws {
        let origin = try KakaoSearchOrigin(latitude:51.5,longitude:-0.12)
        XCTAssertNil(PlaceProviderPlanning.locationAware(baseQuery:"맛집",kind:.local,currentLocationRequested:true,origin:origin,hints:["51.5,-0.12","x@example.org"]))
        let plan = try XCTUnwrap(PlaceProviderPlanning.locationAware(baseQuery:"근처 맛집",kind:.local,currentLocationRequested:true,origin:origin,hints:["London","London","Westminster"]))
        XCTAssertEqual(plan.query,"London Westminster 맛집"); XCTAssertNil(plan.origin); XCTAssertEqual(plan.route,"foreign_current_web")
        XCTAssertNil(PlaceProviderPlanning.locationAware(baseQuery:"메뉴 후기",kind:.general,currentLocationRequested:true,origin:origin)?.origin)
    }
    func testPoolRoutingSeparatesFoodRecommendationFromFactsAndReviews() throws {
        let plan = try XCTUnwrap(PlaceProviderPlanning.kakaoRestaurant(query:"다산동 맛집",kind:.local,scope:.region("다산동")))
        for q in ["다산동 맛집 찾아줘","맛있는 치킨집 찾아줘","카페 추천해줘"] { XCTAssertTrue(PlaceProviderPlanning.restaurantPoolApplies(question:q,plan:plan,kind:.local),q) }
        for q in ["그 식당 주소는?","치킨집 메뉴 후기 알려줘","약국 찾아줘"] { XCTAssertFalse(PlaceProviderPlanning.restaurantPoolApplies(question:q,plan:plan,kind:.local),q) }
    }
    func testActualPipelineRanksOnlyAfterFifteenPlacePoolThenEnriches() async throws {
        let korean = row(), chicken = row("통닭마을",category:"음식점>치킨")
        let fixture = RestaurantLookupFixture([.value(batch([korean,chicken]))])
        let result = try await service(fixture).search(input(conditions:[preference()]))
        XCTAssertEqual(try found(result).names,["통닭마을","동네밥상"]); XCTAssertTrue(result.providerResponded); XCTAssertEqual(result.registrationAttempts,1)
        let calls = await fixture.calls, enriched = await fixture.enriched
        XCTAssertEqual(calls[0].0,"다산동 치킨 맛집"); XCTAssertNil(calls[0].1.origin); XCTAssertEqual(calls[0].1.requiredRegion,"다산동")
        XCTAssertEqual(enriched[0].names,["통닭마을","동네밥상"])
    }
    func testPreferredQueryFallsBackOnceToOriginalWithoutWideningScope() async throws {
        let fixture = RestaurantLookupFixture([.value(nil),.value(batch([row()]))])
        let result = try await service(fixture).search(input(conditions:[preference()]))
        XCTAssertEqual(try found(result).names,["동네밥상"]); XCTAssertEqual(result.registrationAttempts,2)
        let calls = await fixture.calls
        XCTAssertEqual(calls.map(\.0),["다산동 치킨 맛집","다산동 맛집"])
        XCTAssertEqual(calls.map { $0.1.requiredRegion },["다산동","다산동"])
        XCTAssertEqual(result.query,"다산동 치킨 맛집") // Android publication records the initial plan.
    }
    func testExplicitFoodCannotBeReplacedBySavedFavouriteOrAddressOnlyMatch() async throws {
        let fixture = RestaurantLookupFixture([.value(batch([row("통닭마을",category:"음식점>치킨"),row("피자마을",category:"음식점>피자"),row("호프집",category:"술집>호프")]))])
        let result = try await service(fixture).search(input("다산동 치킨 말고 피자 맛집 찾아줘",conditions:[preference()]))
        XCTAssertEqual(try found(result).names,["피자마을"]); XCTAssertEqual(result.registrationAttempts,1)
        let query = await fixture.calls.first?.0; XCTAssertTrue(query?.contains("피자") == true)
    }
    func testNoResultDoesNotFallbackWhenNoPreferenceSpecializedQuery() async throws {
        let fixture = RestaurantLookupFixture([.value(nil),.value(batch([row()]))])
        let result = try await service(fixture).search(input("다산동 피자 맛집 찾아줘",conditions:[preference()]))
        failure(result,.noMatchingResults); XCTAssertEqual(result.registrationAttempts,1); XCTAssertTrue(result.providerResponded)
    }
    func testMissingConnectionAndProviderFailureAreNotEmptyResults() async throws {
        let unconfigured = RestaurantLookupFixture([.value(batch([row()]))])
        let noConfig = try await service(unconfigured,configured:false).search(input())
        failure(noConfig,.connectionMissing); XCTAssertEqual(noConfig.registrationAttempts,0)
        let fixture = RestaurantLookupFixture([.fail(.missingConnection)])
        let missing = try await service(fixture).search(input(conditions:[preference()]))
        failure(missing,.connectionMissing); XCTAssertEqual(missing.registrationAttempts,1); XCTAssertFalse(missing.providerResponded)
        let broken = try await service(RestaurantLookupFixture([.fail(.authorization)])).search(input())
        failure(broken,.providerFailed); XCTAssertFalse(broken.providerResponded)
    }
    func testRespondedFlagSurvivesFailureOfFallbackAndFailureCanRecoverOnce() async throws {
        let partial = try await service(RestaurantLookupFixture([.value(nil),.fail(.network)])).search(input(conditions:[preference()]))
        failure(partial,.noMatchingResults); XCTAssertTrue(partial.providerResponded); XCTAssertEqual(partial.registrationAttempts,2)
        let recovered = try await service(RestaurantLookupFixture([.fail(.network),.value(batch([row()]))])).search(input(conditions:[preference()]))
        XCTAssertEqual(try found(recovered).names,["동네밥상"]); XCTAssertTrue(recovered.providerResponded)
    }
    func testCurrentLocationMissingAndPrivateQueryCauseNoProviderIO() async throws {
        let fixture = RestaurantLookupFixture([.value(batch([row()]))]), client = service(fixture)
        failure(try await client.search(input("이 근처 맛집 찾아줘")),.locationRequired)
        failure(try await client.search(input("내 연락처 검색해줘")),.publicQueryRequired)
        let calls = await fixture.calls; XCTAssertTrue(calls.isEmpty)
    }
    func testNamedScopeNeverBorrowsPhoneOrigin() async throws {
        let fixture = RestaurantLookupFixture([.value(batch([row()]))])
        _ = try await service(fixture).search(input(origin:.init(latitude:35.69,longitude:139.7)))
        let calls = await fixture.calls; XCTAssertNil(calls[0].1.origin); XCTAssertEqual(calls[0].1.requiredRegion,"다산동")
    }
    func testOverseasNamedAnchorFactsAndStatementsAreExplicitHandoffs() async throws {
        let fixture = RestaurantLookupFixture([]), client = service(fixture)
        for q in ["도쿄 맛집 찾아줘","한강 갤러리 근처 맛집 찾아줘","다산동 식당 주소는?","여기는 다산동 한강 갤러리라고.","내 친구 연락처 검색해줘"] {
            let result = try await client.search(input(q))
            guard case .deferred = result.outcome else { XCTFail(q); continue }; XCTAssertEqual(result.registrationAttempts,0)
        }
        let calls = await fixture.calls; XCTAssertTrue(calls.isEmpty)
    }
    func testBareRescopeAmbiguityAsksForTargetWithoutProviderIO() async throws {
        let fixture = RestaurantLookupFixture([])
        let result = try await service(fixture).search(input("주변으로 찾아줘",origin:.init(latitude:37.5,longitude:127)))
        guard case let .clarification(message) = result.outcome else { return XCTFail("missing clarification") }
        XCTAssertTrue(message.contains("무엇을")); XCTAssertEqual(result.registrationAttempts,0)
    }
    func testAlternativePlacesExcludeOnlyFreshSameSessionResults() async throws {
        let old = row("이전밥상"), fresh = row("새밥상"), recent = RecentPlaceSearchEvidence(sessionID:"a",text:old.row,storedAtMS:now,scope:.region("다산동"))
        for (session,time,expected) in [("a",now,["새밥상"]),("b",now,["이전밥상","새밥상"]),("a",now+300001,["이전밥상","새밥상"])] {
            let fixture = RestaurantLookupFixture([.value(batch([old,fresh]))])
            let result = try await service(fixture).search(.init(question:"다른 곳 찾아줘",history:[.init(.user,"다산동 맛집 찾아줘")],recentEvidence:recent,sessionID:session,nowMS:time))
            XCTAssertEqual(try found(result).names,expected)
        }
    }
    func testNoSyntheticCandidateWhenAllAlternativesExcluded() async throws {
        let old = row(), recent = RecentPlaceSearchEvidence(sessionID:"a",text:old.row,storedAtMS:now,scope:.region("다산동"))
        let result = try await service(RestaurantLookupFixture([.value(batch([old]))])).search(.init(question:"다른 곳 찾아줘",history:[.init(.user,"다산동 맛집 찾아줘")],recentEvidence:recent,sessionID:"a",nowMS:now))
        failure(result,.noMatchingResults)
    }
    func testCancellationStopsFallbackAndEnrichment() async throws {
        let fixture = RestaurantLookupFixture([.wait]), client = service(fixture), request = input(conditions:[preference()])
        let task = Task { try await client.search(request) }
        for _ in 0..<1000 { if !(await fixture.calls).isEmpty { break }; try await Task.sleep(nanoseconds:1_000_000) }
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled search returned") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        let calls = await fixture.calls, cancelled = await fixture.cancelled, enriched = await fixture.enriched
        XCTAssertEqual(calls.count,1); XCTAssertEqual(cancelled,1); XCTAssertTrue(enriched.isEmpty)
    }
    func testPublicationUsesCurrentTicketAndExactSessionTurn() async throws {
        let fixture = RestaurantLookupFixture([.value(batch([row()]))]), client = service(fixture), store = PlaceSearchEvidenceStore()
        let ticket = await store.begin(), result = try await client.search(input())
        let ok = try await client.publish(result,to:store,ticket:ticket,sessionID:"s",turnToken:"t",storedAtMS:now)
        XCTAssertTrue(ok)
        let value = await store.restaurantEvidence(sessionID:"s",turnToken:"t"), wrongTurn = await store.restaurantEvidence(sessionID:"s",turnToken:"x"), wrongSession = await store.restaurantEvidence(sessionID:"x",turnToken:"t")
        XCTAssertEqual(value?.evidence.names,["동네밥상"]); XCTAssertEqual(value?.recent.scope,.region("다산동")); XCTAssertNil(wrongTurn); XCTAssertNil(wrongSession)
    }
    func testLatePublishOrFailureCannotReplaceOrClearNewerSearch() async throws {
        let fixture = RestaurantLookupFixture([.value(batch([row()]))]), client = service(fixture), store = PlaceSearchEvidenceStore()
        let old = await store.begin(), result = try await client.search(input()), new = await store.begin()
        let accepted = try await client.publish(result,to:store,ticket:new,sessionID:"s",turnToken:"new",storedAtMS:now)
        let late = try await client.publish(result,to:store,ticket:old,sessionID:"s",turnToken:"old",storedAtMS:now)
        XCTAssertTrue(accepted); XCTAssertFalse(late)
        let failed = try await service(RestaurantLookupFixture([.value(nil)])).search(input())
        let cleared = try await client.publish(failed,to:store,ticket:old,sessionID:"s",turnToken:"old",storedAtMS:now)
        XCTAssertFalse(cleared); let current = await store.restaurantEvidence(sessionID:"s",turnToken:"new"); XCTAssertNotNil(current)
        await store.invalidate(); let retired = try await client.publish(result,to:store,ticket:new,sessionID:"s",turnToken:"new",storedAtMS:now); XCTAssertFalse(retired)
    }
    func testGenericAndRestaurantSnapshotsReplaceEachOtherAndBeginClearsBoth() async throws {
        let fixture = RestaurantLookupFixture([.value(batch([row()]))]), client = service(fixture), store = PlaceSearchEvidenceStore()
        let ticket = await store.begin(), result = try await client.search(input())
        let empty = try KakaoLocalEvidence.parse(Data(#"{"documents":[]}"#.utf8),retrievedAtMS:now)
        _ = await store.publish(.init(sessionID:"s",request:ticket,query:"약국",turnToken:"t",evidence:empty))
        _ = try await client.publish(result,to:store,ticket:ticket,sessionID:"s",turnToken:"t",storedAtMS:now)
        let generic = await store.snapshot; XCTAssertNil(generic)
        _ = await store.publish(.init(sessionID:"s",request:ticket,query:"약국",turnToken:"t",evidence:empty))
        let food = await store.restaurantSnapshot; XCTAssertNil(food)
        _ = await store.begin(); let clearedGeneric = await store.snapshot, clearedFood = await store.restaurantSnapshot; XCTAssertNil(clearedGeneric); XCTAssertNil(clearedFood)
    }
}
