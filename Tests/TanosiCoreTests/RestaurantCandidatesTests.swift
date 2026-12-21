import XCTest
@testable import TanosiCore

private actor RestaurantTransportFixture: KakaoEvidenceTransport {
    var requests: [KakaoSearchRequest] = []
    let body: Data
    init(_ body: Data) { self.body = body }
    func send(_ request: KakaoSearchRequest, timeoutMS: Int, totalTimeoutMS: Int) async throws -> KakaoSearchResponse {
        requests.append(request); return .init(status:200,body:body)
    }
}

final class RestaurantCandidatesTests: XCTestCase {
    private let at: Int64 = 1_788_800_000_000
    private func item(_ name: String = "동네밥상", index: Int = 1, category: String = "음식점 > 한식", address: String? = nil,
                      latitude: String = "37.5001") -> [String: Any] {
        ["place_name":name,"category_name":category,"address_name":address ?? "경기도 남양주시 다산동 \(index)","road_address_name":"",
         "x":"127.0001","y":latitude,"phone":"031-555-0100","place_url":"https://place.map.kakao.com/\(index)"]
    }
    private func data(_ rows: [Any]) throws -> Data { try JSONSerialization.data(withJSONObject:["documents":rows]) }
    private func parsed(_ rows: [[String: Any]], query: String = "다산동 맛집", origin: KakaoSearchOrigin? = nil, region: String = "다산동", limit: Int = 5) throws -> RestaurantCandidateBatch? {
        try RestaurantCandidatePoolPolicy.parseKakao(data(rows),query:query,origin:origin,requiredRegion:region,retrievedAtMS:at,candidateLimit:limit)
    }
    private func document(title: String = "다산동 통닭마을 후기", snippet: String = "다산동 방문 기록입니다. 통닭마을의 대표 메뉴는 후라이드치킨입니다.", url: String = "https://blog.naver.com/public/123") -> KakaoWebDocument {
        .init(id:PublicSourceIdentifier.web(url),title:title,snippet:snippet,url:url,documentDatetime:"2026-09-09",retrievedAtMS:at)
    }
    private func primary(distance: Int? = nil) throws -> RestaurantCandidateBatch {
        let name = "통닭마을", address = "경기도 남양주시 다산동 1", review = document()
        let place = RegisteredPlaceEvidence(id:RegisteredPlaceEvidencePolicy.id(name:name,address:address),name:name,category:"음식점 > 치킨",
            address:address,distanceMetres:distance,retrievedAtMS:at,menuHighlights:[.init(name:"후라이드치킨",label:"대표",sourceURL:review.url)])
        return .init(candidates:[try XCTUnwrap(RestaurantCandidate.admit(place:place,provider:.naver,reviews:[review]))])
    }
    private func distances(_ batch: RestaurantCandidateBatch, _ metres: Int) throws -> RestaurantCandidateBatch {
        .init(candidates:try batch.candidates.map { row in
            var place = row.place; place.distanceMetres = metres
            return try XCTUnwrap(RestaurantCandidate.admit(place:place,provider:row.provider,reviews:row.reviews,phone:row.phone))
        })
    }
    func testLiteralCityVocabularyDoesNotRewriteUnknownBusinessWords() {
        for city in ["아산","구리","남양주","수원","춘천","전주","김해","부산"] {
            XCTAssertEqual(KoreanPublicRegionPolicy.cityOrProvincePrefix(city+" 맛집"),city)
        }
        for text in ["파산 맛집", "아산온천식당 주소", "다산식당 주소", "남양주다산동 맛집"] { XCTAssertNil(KoreanPublicRegionPolicy.regionPrefix(text),text) }
        XCTAssertEqual(KoreanPublicRegionPolicy.regionPrefix("아산맛집"),"아산")
        XCTAssertEqual(KoreanPublicRegionPolicy.regionPrefix("아산치킨집"),"아산")
    }
    func testOnlyConsecutiveExplicitAdministrativeComponentsArePreserved() {
        XCTAssertEqual(KoreanPublicRegionPolicy.regionPrefix("남양주 다산동맛집"),"남양주 다산동")
        XCTAssertEqual(KoreanPublicRegionPolicy.regionPrefix("경기도 남양주시 다산동 맛집"),"경기도 남양주시 다산동")
        XCTAssertEqual(KoreanPublicRegionPolicy.completeRegionParts(" 경기\t남양주시  다산동 "),["경기","남양주시","다산동"])
        XCTAssertNil(KoreanPublicRegionPolicy.completeRegionParts("남양주 다산동 맛집"))
        XCTAssertNil(KoreanPublicRegionPolicy.regionPrefix("다산동 맛집")) // parent city is never inferred here
        XCTAssertEqual(KoreanPublicRegionPolicy.regionPrefix("다산 맛집"),"다산")
    }
    func testNeighbourhoodShorthandMatchesAdministrativeAddressNotRoadOrOtherCity() {
        XCTAssertTrue(PlaceRegionEvidence.matches("경기도 남양주시 다산동 123",region:"다산"))
        XCTAssertTrue(PlaceRegionEvidence.matches("공개시 다산면 123",region:"다산"))
        for address in ["충남 아산시 123","서울 중구 다산로 123","서울 다산식당 123"] {
            XCTAssertFalse(PlaceRegionEvidence.matches(address,region:"다산"),address)
        }
    }
    func testQualifiedRegionCannotBeAssembledAcrossDifferentAddressFields() {
        let region = "남양주 다산동"
        XCTAssertTrue(PlaceRegionEvidence.matchesAddress(address:"경기도 남양주시 다산동 100",roadAddress:"경기도 남양주시 공개로 100",region:region))
        XCTAssertFalse(PlaceRegionEvidence.matchesAddress(address:"경기도 남양주시 평내동 100",roadAddress:"서울특별시 중구 다산동 100",region:region))
        XCTAssertFalse(PlaceRegionEvidence.matches("서울특별시 중구 다산동 100",region:region))
        XCTAssertTrue(PlaceRegionEvidence.matches("경기도 남양주시 다산동 100",region:"경기 남양주시 다산동"))
    }
    func testRegionPhraseHandlesSpacingParticlesAndRejectsSubstringMatches() {
        XCTAssertTrue(PlaceRegionEvidence.matches("남 양 주 시 다 산 동 에서",region:"남양주 다산동"))
        XCTAssertTrue(PlaceRegionEvidence.matches("강남구에서 식사",region:"강남구"))
        XCTAssertFalse(PlaceRegionEvidence.matches("강남구청 식당",region:"강남구"))
        XCTAssertFalse(PlaceRegionEvidence.matches("서울시청",region:"서울"))
        XCTAssertFalse(PlaceRegionEvidence.matches("서울",region:"서"))
    }
    func testReviewMustNameCompleteBusinessInTitleAndMatchRegisteredArea() {
        let address = "서울특별시 강남구 역삼동 1"
        XCTAssertTrue(PlaceRegionEvidence.related(name:"공개식당 역삼점",address:address,document:document(title:"공개식당 역삼점 후기",snippet:"강남구에서 먹은 식사")))
        XCTAssertFalse(PlaceRegionEvidence.related(name:"공개식당 역삼점",address:address,document:document(title:"이웃식당 후기",snippet:"강남구 공개식당 역삼점 옆에 있어요")))
        XCTAssertFalse(PlaceRegionEvidence.related(name:"공개식당 역삼점",address:address,document:document(title:"공개식당 삼성점 후기",snippet:"강남구 공개식당 역삼점도 언급")))
        XCTAssertFalse(PlaceRegionEvidence.related(name:"공개식당 역삼점",address:address,document:document(title:"공개식당 역삼점 후기",snippet:"송파구의 식사")))
    }
    func testReviewAreaUsesDistrictBeforeLowerComponentAndFallbackCity() {
        XCTAssertFalse(PlaceRegionEvidence.related(name:"시험식당",address:"서울 강남구 역삼동",document:document(title:"역삼동 시험식당 후기",snippet:"음식이 좋았어요")))
        XCTAssertTrue(PlaceRegionEvidence.related(name:"시험식당",address:"경기도 남양주시 다산동 1",document:document(title:"다산동 시험식당 후기",snippet:"음식이 좋았어요")))
        XCTAssertTrue(PlaceRegionEvidence.related(name:"시험식당",address:"경기도 남양주시 1",document:document(title:"남양주시 시험식당 후기",snippet:"음식이 좋았어요")))
        XCTAssertFalse(PlaceRegionEvidence.related(name:"시험식당",address:"",document:document(title:"시험식당 후기")))
    }
    func testMealCandidatesDoNotFillWithCafesButCafeQueriesKeepThem() throws {
        let cafe = item("우디가",category:"음식점 > 카페 > 테마카페 > 디저트카페"), meal = item()
        XCTAssertEqual(try parsed([cafe,meal])?.names,["동네밥상"])
        XCTAssertEqual(try parsed([cafe],query:"다산동 카페")?.names,["우디가"])
        XCTAssertNil(try parsed([item(category:"의료,건강 > 약국")]))
        XCTAssertNil(try parsed([["title":"맛집 블로그","contents":"식당 세 곳"]]))
    }
    func testNearbyCoordinatesAreValidatedAndProviderDistanceIsIgnored() throws {
        let origin = try KakaoSearchOrigin(latitude:37.5,longitude:127)
        for lat in ["35.1","","NaN","91"] { XCTAssertNil(try parsed([item(latitude:lat)],origin:origin)) }
        var row = item(); row["distance"] = "9999"
        let candidate = try XCTUnwrap(parsed([row],origin:origin)?.places.first)
        XCTAssertTrue((1...100).contains(try XCTUnwrap(candidate.distanceMetres)))
        XCTAssertEqual(candidate.latitude,37.5001)
    }
    func testRegionalCandidateMatchesAddressNotBusinessNameAndHasUnknownDistance() throws {
        XCTAssertNil(try parsed([item("다산동 식당",address:"서울특별시 노원구 중계동")]))
        XCTAssertNil(try parsed([item()],region:""))
        XCTAssertNil(try parsed([item()])?.places.first?.distanceMetres)
        XCTAssertNotNil(try parsed([item(latitude:"")]))
        var split = item(address:"경기도 남양주시 평내동 100"); split["road_address_name"] = "서울특별시 중구 다산동 100"
        XCTAssertNil(try parsed([split],region:"남양주 다산동"))
    }
    func testDuplicateRegistrationKeepsActualPhoneButDoesNotInventReview() throws {
        let batch = try XCTUnwrap(parsed([item(),item()]))
        XCTAssertEqual(batch.names,["동네밥상"]); XCTAssertTrue(batch.placeRows.contains("031-555-0100"))
        XCTAssertEqual(batch.places[0].informationURL,"https://place.map.kakao.com/1")
        XCTAssertTrue(batch.sources.isEmpty); XCTAssertTrue(batch.places[0].menuHighlights.isEmpty)
        var row = item(); row["phone"] = "010-secret"; row["place_url"] = "javascript:alert(1)"
        let invalid = try XCTUnwrap(parsed([row])); XCTAssertNil(invalid.candidates[0].phone); XCTAssertNil(invalid.places[0].informationURL)
    }
    func testMalformedOversizedAndTooManyRowsAreRejected() throws {
        for body in [Data("{}".utf8),Data([0xff]),try data(Array(repeating:item(),count:6))] {
            XCTAssertThrowsError(try RestaurantCandidatePoolPolicy.parseKakao(body,query:"맛집",requiredRegion:"다산동",retrievedAtMS:at))
        }
        for body in [Data(repeating:65,count:262_145),Data(String(repeating:"가",count:262_145).utf8)] {
            XCTAssertThrowsError(try RestaurantCandidatePoolPolicy.parseKakao(body,query:"맛집",requiredRegion:"다산동",retrievedAtMS:at)) { XCTAssertEqual($0 as? KakaoEvidenceFailure,.responseTooLarge) }
        }
        for limit in [0,16] { XCTAssertThrowsError(try parsed([item()],limit:limit)) }
        for time: Int64 in [0,-1,253_402_300_800_000] { XCTAssertThrowsError(try RestaurantCandidatePoolPolicy.parseKakao(data([item()]),query:"맛집",requiredRegion:"다산동",retrievedAtMS:time)) }
        XCTAssertEqual(try parsed((1...15).map { item("식당\($0)",index:$0) },limit:15)?.names.count,15)
    }
    func testNearestOptionsAreChosenBeforeFarMenuAndPreferencePromotions() throws {
        let far = try primary(distance:2000), close = try distances(XCTUnwrap(parsed([item("첫식당",index:2),item("둘식당",index:3),item("행복피자",index:4)])),100)
        let batch = try XCTUnwrap(RestaurantCandidatePoolPolicy.combine(naver:far,kakao:close,rank: { $0.reversed().map { $0.place.id } }))
        XCTAssertEqual(batch.names,["행복피자","둘식당","첫식당"]); XCTAssertFalse(batch.names.contains("통닭마을")); XCTAssertTrue(batch.sources.isEmpty)
    }
    func testRegionalPreferencesRankBeforeCapAndEveryRepresentationAgrees() throws {
        let extra = try parsed((1...5).map { item("식당\($0)",index:$0) })
        let batch = try XCTUnwrap(RestaurantCandidatePoolPolicy.combine(naver:nil,kakao:extra,rank: { Array($0.reversed()).map { $0.place.id } }))
        XCTAssertEqual(batch.names,["식당5","식당4","식당3"])
        XCTAssertEqual(batch.placeRows.components(separatedBy:"\n").map { $0.components(separatedBy:" — ")[0] },batch.names)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(batch.text.components(separatedBy:"\n").dropFirst().joined(separator:"\n").utf8)) as? [[String:Any]])
        XCTAssertEqual(rows.compactMap { $0["업체명"] as? String },batch.names)
    }
    func testNaverBundleWinsSameIDWithoutBorrowingFromSameNamedOtherBranch() throws {
        let naver = try primary(), extra = try parsed([item("통닭마을"),item("동네밥상",index:2),item("행복피자",index:3)])
        let result = try XCTUnwrap(RestaurantCandidatePoolPolicy.combine(naver:naver,kakao:extra))
        XCTAssertEqual(result.names,["통닭마을","동네밥상","행복피자"]); XCTAssertEqual(result.places[0],naver.places[0]); XCTAssertEqual(result.sources,naver.sources)
        let other = try parsed([item("통닭마을",index:88),item("다른식당",index:2)])
        XCTAssertEqual(try RestaurantCandidatePoolPolicy.combine(naver:naver,kakao:other)?.names,["통닭마을","다른식당"])
    }
    func testNearerSameNamedBranchWinsWithoutFarMenuOrReview() throws {
        let naver = try primary(distance:2800), close = try distances(XCTUnwrap(parsed([item("통닭마을",index:99),item("가까운밥상",index:2)])),150)
        let result = try XCTUnwrap(RestaurantCandidatePoolPolicy.combine(naver:naver,kakao:close))
        XCTAssertEqual(result.places[0].address,"경기도 남양주시 다산동 99")
        XCTAssertTrue(result.places[0].menuHighlights.isEmpty); XCTAssertTrue(result.sources.isEmpty); XCTAssertTrue(result.candidates[0].reviews.isEmpty)
    }
    func testSparseResultsAndProviderAbsenceNeverFabricateOrTightenRadius() throws {
        let one = try primary(distance:2700)
        XCTAssertEqual(try RestaurantCandidatePoolPolicy.combine(naver:one,kakao:nil)?.places.first?.distanceMetres,2700)
        XCTAssertEqual(try RestaurantCandidatePoolPolicy.combine(naver:nil,kakao:parsed([item()]))?.names,["동네밥상"])
        XCTAssertNil(try RestaurantCandidatePoolPolicy.combine(naver:nil,kakao:nil))
    }
    func testInvalidRankerCannotInventRemoveOrDuplicateAdmittedCandidates() throws {
        let batch = try parsed([item("첫식당"),item("둘식당",index:2)])
        for order in [[],["invented"],[batch!.places[0].id,batch!.places[0].id]] {
            XCTAssertEqual(try RestaurantCandidatePoolPolicy.combine(naver:nil,kakao:batch,rank:{_ in order})?.names,["첫식당","둘식당"])
        }
        XCTAssertEqual(try RestaurantCandidatePoolPolicy.combine(naver:nil,kakao:batch,excludedNames:["첫식당"])?.names,["둘식당"])
        XCTAssertThrowsError(try RestaurantCandidatePoolPolicy.combine(naver:nil,kakao:batch,shortlistSize:0))
    }
    func testUnmatchedOrUnsafeReviewCannotAttachMenuOrSource() throws {
        let original = try primary().places[0]
        let wrong = document(title:"다산동 다른식당 후기",snippet:"통닭마을 옆집"), unsafe = document(url:"https://127.0.0.1/private")
        let row = try XCTUnwrap(RestaurantCandidate.admit(place:original,provider:.naver,reviews:[wrong,unsafe]))
        XCTAssertTrue(row.reviews.isEmpty); XCTAssertTrue(row.place.menuHighlights.isEmpty)
        XCTAssertNil(RestaurantCandidate.admit(place:original,provider:.naver,reviews:[document(),document(),document()]))
    }
    func testRestaurantClientRequestsFifteenRowsAndMissingScopeMakesZeroIO() async throws {
        let transport = RestaurantTransportFixture(try data([item()])), client = KakaoLocalEvidenceClient(transport:transport,now:{42})
        do { _ = try await client.searchRestaurants(query:"맛집"); XCTFail("missing scope") } catch { XCTAssertEqual(error as? KakaoEvidenceFailure,.invalidQuery) }
        let before = await transport.requests; XCTAssertTrue(before.isEmpty)
        let batch = try await client.searchRestaurants(query:"다산동 맛집",requiredRegion:"다산동")
        let requests = await transport.requests; XCTAssertEqual(requests.count,1); XCTAssertEqual(requests[0].encodedQuery,try KakaoSearchRequest.local(query:"다산동 맛집",resultSize:15).encodedQuery)
        XCTAssertFalse(requests[0].containsCoordinates); XCTAssertEqual(batch?.places.first?.retrievedAtMS,42)
    }
}
