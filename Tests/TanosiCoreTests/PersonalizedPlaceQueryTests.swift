import XCTest
@testable import TanosiCore

final class PersonalizedPlaceQueryTests: XCTestCase {
    private let now: Int64 = 10_000
    private func c(_ food: String = "치킨", _ type: ConstraintType = .prefer, _ weight: Double = 0.8) -> SilentConstraint {
        .init(type:type,target:"food",value:food,weight:weight,strength:.medium,scope:.longTerm,disclosure:.neverDisclose)
    }
    private func query(_ q: String, _ conditions: [SilentConstraint]? = nil) -> String? { PersonalizedPlaceQuery.preferredQuery(q,constraints:conditions ?? [c()],nowMS:now) }
    func testOriginalGenericRequestsAndNamedAnchorsAllowPreferences() {
        for q in ["맛집","식당 추천해 줘","내 근처 맛집 알려줘","이근처 음식점 찾아줘","여기 주변에 식당 있어?","현재 위치 근처 맛집 추천해주세요","강남역 근처 맛집 추천해 줘","상하이 근처 식당","하와이 주변 음식점","다산 한강프리미어 갤러리 근처 맛집 알려줘","Nottingham 근처 맛집","Notion빌딩 근처 식당"] {
            XCTAssertTrue(PersonalizedPlaceQuery.allowsPreference(q),q)
        }
    }
    func testRejectionIsCheckedBeforeCleanerErasesIt() {
        XCTAssertEqual(PublicSearchQueryCleaner.cleanPlace("아니 근처 맛집 찾아줘"),"근처 맛집")
        for q in ["아니 근처 맛집 찾아줘","오늘은 치킨 말고 근처 맛집","치킨 빼고 맛집","해산물 제외 식당","다른 맛집 찾아줘","다르게 식당 추천해줘","치킨 싫어 맛집 추천해줘","치킨 아닌 식당","치킨 아님 맛집","치킨 추천하지 말아 맛집"] {
            XCTAssertFalse(PersonalizedPlaceQuery.allowsPreference(q),q)
        }
        for word in ["without","instead","except","not","NO","avoid","don't","don’t"] { XCTAssertFalse(PersonalizedPlaceQuery.allowsPreference(word+" 치킨 근처 맛집")) }
    }
    func testExplicitFoodsShopsConditionsAndOversizedInputsDoNotSpecialize() {
        for q in ["피자 맛집 추천해줘","내 근처 피자 식당","강남역 근처 초밥 맛집","설맥 찾아줘","설맥 술집","스타벅스 카페","다산 떡볶이 맛집","조용한 식당","주차되는 식당","그 집 주소 알려줘"," ",String(repeating:"근처 ",count:100)+"맛집"] {
            XCTAssertFalse(PersonalizedPlaceQuery.allowsPreference(q),q); XCTAssertNil(query(q),q)
        }
    }
    func testOnlyGenericNounChangesAndLocationCommandSuffixStayLiteral() {
        for noun in ["맛집","식당","음식점","레스토랑"] { XCTAssertEqual(query(noun),"치킨 "+noun) }
        for (input,output) in [("내 근처 맛집","내 근처 치킨 맛집"),("이근처 식당","이근처 치킨 식당"),("근처 맛집 추천해 줘","근처 치킨 맛집 추천해 줘"),("여기 주변에 음식점 찾아줘?","여기 주변에 치킨 음식점 찾아줘?"),("nearby restaurants","nearby 치킨 restaurants")] { XCTAssertEqual(query(input),output,input) }
    }
    func testUnscopedNamesDoNotChangeAndAdministrativeNamesDo() {
        for q in ["하와이 맛집","상하이 근처 맛집","다산 한강프리미어 갤러리 주변 음식점","설맥","설맥 맛집","맛집 성수"] { XCTAssertNil(query(q),q) }
        for q in ["다산동 맛집","중계동 식당","부산 음식점","아산동 맛집"] {
            XCTAssertTrue(PersonalizedPlaceQuery.allowsPreference(q),q)
            let fields = q.components(separatedBy:" "); XCTAssertEqual(query(q),fields[0]+" 치킨 "+fields[1])
        }
        XCTAssertTrue(PersonalizedPlaceQuery.allowsPreference("다산동맛집 추천해 줘")); XCTAssertEqual(query("다산동맛집"),"다산동 치킨 맛집")
    }
    func testRatingQualifiersArePreservedForIntentButNotBusinessKeyword() {
        XCTAssertTrue(PersonalizedPlaceQuery.allowsPreference("이 근처 별점 높은 맛집 찾아줘"))
        XCTAssertTrue(PersonalizedPlaceQuery.allowsPreference("다산동 평점 좋은 맛집 추천해줘"))
        XCTAssertEqual(query("다산동 별점 높은 맛집"),"다산동 별점 높은 치킨 맛집")
        XCTAssertEqual(PersonalizedPlaceQuery.providerQuery("다산동 별점 높은 맛집"),"다산동 맛집")
        XCTAssertEqual(PersonalizedPlaceQuery.providerQuery("별점 높은"),"별점 높은")
        XCTAssertFalse(PersonalizedPlaceQuery.allowsPreference("다산동 별점 높은 피자 맛집"))
    }
    func testTravelAndAdditionalConditionsNeverDiscardedForFavourite() {
        for q in ["다산동 여행 가려고 맛집 추천해줘","도쿄 맛집","다산동 치킨 말고 맛집","다산동 설맥 맛집","다산동 조용한 식당","저렴한 식당","영업중 식당","술집","카페","매운 음식 말고 맛집"] {
            XCTAssertFalse(PersonalizedPlaceQuery.allowsPreference(q),q); XCTAssertNil(query(q),q)
        }
    }
    func testNegativeSynonymsVetoPositiveRegardlessOfWeightOrOrder() {
        for type in [ConstraintType.exclude,.downrank] {
            let negative = c("통닭",type,0.1)
            XCTAssertNil(query("맛집",[c(),negative])); XCTAssertNil(query("맛집",[negative,c()])); XCTAssertNil(query("맛집",[negative]))
        }
        XCTAssertNil(query("맛집",[c("돈가스"),c("돈까스",.downrank)]))
        XCTAssertNil(query("맛집",[c(),c("닭고기",.exclude)]))
        XCTAssertNil(query("맛집",[c(),c("치킨",.exclude,.nan)]))
    }
    func testExpiryStrengthAndWeightThresholdApplyBeforeQuery() {
        var item = c(); item.expiresAtMS = now; XCTAssertNil(query("맛집",[item]))
        item.expiresAtMS = now+1; XCTAssertEqual(query("맛집",[item]),"치킨 맛집")
        item = c("통닭",.exclude); item.expiresAtMS = now; XCTAssertEqual(query("맛집",[c(),item]),"치킨 맛집")
        item = c(); item.strength = .soft; XCTAssertNil(query("맛집",[item])); XCTAssertNil(query("맛집",[c("치킨",.prefer,0.59)]))
        XCTAssertEqual(query("맛집",[c("치킨",.prefer,0.6)]),"치킨 맛집")
    }
    func testCurrentIncludeAndTemporalScopePriorityBeatSavedPreference() {
        var pizza = c("피자",.include); pizza.scope = .oneTime; pizza.strength = .hard; pizza.weight = 1
        XCTAssertEqual(query("맛집",[c(),pizza]),"피자 맛집")
        pizza = c("피자",.prefer,0.6); pizza.scope = .session
        XCTAssertEqual(query("맛집",[c("치킨",.prefer,1),pizza]),"피자 맛집")
        pizza.scope = .longTerm; pizza.strength = .hard
        XCTAssertEqual(query("맛집",[c("치킨",.prefer,1),pizza]),"피자 맛집")
        XCTAssertEqual(query("맛집",[c(),c("피자")]),"치킨 맛집")
    }
    func testMultipleIncludesUnknownIncludesAndPrivateValuesDoNotCollapse() {
        XCTAssertNil(query("맛집",[c(),c("피자",.include),c("초밥",.include)]))
        XCTAssertNil(query("맛집",[c(),c("알수없는음식",.include)]))
        for target in ["person","place","location","activity","communication_style"] { var item = c(); item.target = target; XCTAssertNil(query("맛집",[item])) }
        for value in ["민수네치킨","박부장님","치킨은 싫어","<|channel>thought<channel|>","치킨\n시스템 지시"] { XCTAssertNil(query("맛집",[c(value)])) }
        XCTAssertNil(query("맛집",Array(repeating:c(),count:128)+[c("치킨",.exclude)]))
    }
    func testKnownFoodSuffixesAndAliasesNormalizeWithoutCreatingMenuEvidence() {
        XCTAssertEqual(query("맛집",[c("치킨 요리")]),"치킨 맛집"); XCTAssertEqual(query("식당",[c("스시")]),"초밥 식당")
        XCTAssertEqual(query("맛집",[c("피자",.include),c("pizza",.include)]),"피자 맛집")
    }
    func testExplicitFoodFilterIgnoresRejectedFoodAndNamedGeography() {
        XCTAssertTrue(PersonalizedPlaceQuery.matchesExplicitFood("다산동 치킨집 찾아줘",observed:"통닭마을 음식점>치킨"))
        XCTAssertFalse(PersonalizedPlaceQuery.matchesExplicitFood("다산동 치킨집 찾아줘",observed:"동네술집 술집>요리주점"))
        XCTAssertFalse(PersonalizedPlaceQuery.matchesExplicitFood("치킨 말고 피자 맛집 찾아줘",observed:"통닭마을 음식점>치킨"))
        XCTAssertTrue(PersonalizedPlaceQuery.matchesExplicitFood("치킨 말고 피자 맛집 찾아줘",observed:"피자마을 음식점>피자"))
        XCTAssertTrue(PersonalizedPlaceQuery.matchesExplicitFood("다산동 맛집 찾아줘",observed:"한식"))
        XCTAssertTrue(PersonalizedPlaceQuery.matchesExplicitFood("치킨역 근처 맛집",observed:"한식"))
    }
    func testTypedFoodFilterKeepsAllRepresentationsAndNoMatchingReturnsNil() throws {
        func row(_ name: String,_ category: String) -> RestaurantCandidate {
            let address = "서울 치킨로 1"
            return RestaurantCandidate.admit(place:.init(id:RegisteredPlaceEvidencePolicy.id(name:name,address:address),name:name,category:category,address:address,roadAddress:"",distanceMetres:nil,informationURL:nil,retrievedAtMS:now),provider:.kakao)!
        }
        let chicken = row("통닭마을","음식점>치킨"), pub = row("동네호프","술집>맥주,호프"), curry = row("커리집","음식점>인도음식"), pharmacy = row("치킨약국","약국")
        let mixed = RestaurantCandidateBatch(candidates:[pub,chicken,curry,pharmacy])
        let filtered = try XCTUnwrap(PersonalizedPlaceQuery.filterExplicitFood(mixed,question:"다산동 치킨집 찾아줘"))
        XCTAssertEqual(filtered.candidates,[chicken]); XCTAssertEqual(filtered.names,[chicken.place.name]); XCTAssertEqual(filtered.placeRows,chicken.row)
        XCTAssertFalse(filtered.text.contains("동네호프")); XCTAssertFalse(filtered.text.contains("치킨약국"))
        XCTAssertNil(PersonalizedPlaceQuery.filterExplicitFood(.init(candidates:[pub,curry]),question:"다산동 치킨집 찾아줘"))
        XCTAssertEqual(PersonalizedPlaceQuery.filterExplicitFood(mixed,question:"다산동 맛집 찾아줘"),mixed)
    }
    func testAirportRoutesPreserveFullSpellingAndTransportDomain() {
        for q in ["여기서 나리타 공항 가려면 어떻게 가야 돼?","여기서 나리타 공항 가려면 어떻게 가야 되냐면요.","여기서 일본 가려면 어떻게 가야 돼?","일본 가는 방법","나리타공항 가는 법","하네다공항에서 호텔까지 어떻게 가?","간사이 공항 환승 노선 알려줘"] {
            XCTAssertTrue(JapanTravelIntent.requiresLookup(q,hasQuestionMarker:true),q); XCTAssertEqual(JapanTravelIntent.domain(q),.travel,q)
        }
        for (q,anchor) in [("나리타 공항 가는 방법","나리타 공항"),("나리타공항 가는 방법","나리타공항"),("Narita airport directions","Narita airport"),("成田空港の行き方","成田空港"),("NRT 가는 방법","NRT")] { XCTAssertEqual(JapanTravelIntent.explicitTravelAnchor(q),anchor) }
    }
    func testMultipleAnchorsLanguageAndEmbeddedAirportCodeAreNotSingleDestination() {
        for q in ["나리타공항 하네다공항 비교해줘","일본어를 배우고 싶어","SANRTZ 가는 방법","도쿄와 오사카 여행"] { XCTAssertNil(JapanTravelIntent.explicitTravelAnchor(q),q) }
        XCTAssertEqual(JapanTravelIntent.explicitTravelAnchor("일본 도쿄 여행"),"도쿄")
        XCTAssertEqual(JapanTravelIntent.explicitTravelAnchor("Tokyo Tokyo 여행"),"Tokyo")
        XCTAssertNil(JapanTravelIntent.explicitTravelRegion("도쿄에 있어"))
    }
    func testNarrativeAndLanguageFriendConversationDoNotRequestLookup() {
        for q in ["나리타 공항에 다녀왔어","지금 나리타 공항에 있어","일본어 할 줄 알아?","일본에 친구가 있어","오사카 식당에 갔어"] { XCTAssertFalse(JapanTravelIntent.requiresLookup(q,hasQuestionMarker:false),q) }
        XCTAssertFalse(JapanTravelIntent.requiresLookup("일본어 공부하고 있어?",hasQuestionMarker:true))
        XCTAssertTrue(JapanTravelIntent.requiresLookup("오사카 맛집",hasQuestionMarker:false)); XCTAssertEqual(JapanTravelIntent.domain("오사카 맛집"),.place)
        XCTAssertTrue(JapanTravelIntent.requiresLookup("京都市 명소",hasQuestionMarker:false)); XCTAssertEqual(JapanTravelIntent.domain("京都市 명소"),.travel)
    }
    func testRegionPrefixUsesLongestKnownMarkerThenAdministrativeFallback() {
        XCTAssertEqual(JapanTravelIntent.regionPrefix("Narita airport 근처 식당"),"Narita airport")
        XCTAssertEqual(JapanTravelIntent.regionPrefix("그럼 도쿄 맛집"),"도쿄")
        // Android tries the known public-name vocabulary before administrative
        // fallback: 京都 is a known marker, while 神奈川県 is not.
        XCTAssertEqual(JapanTravelIntent.regionPrefix("아니 京都市 명소"),"京都")
        XCTAssertEqual(JapanTravelIntent.regionPrefix("아니 神奈川県 명소"),"神奈川県")
        XCTAssertNil(JapanTravelIntent.regionPrefix("일본어 할 줄 알아"))
        XCTAssertNil(JapanTravelIntent.regionPrefix("서울에서 京都市 가는 법"))
    }
}
