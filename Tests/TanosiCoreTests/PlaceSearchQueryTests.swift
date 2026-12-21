import XCTest
@testable import TanosiCore

final class PlaceSearchQueryTests: XCTestCase {
    func testCurrentPlaceExpressionsRequestPhoneLocation() {
        for text in ["내 근처 맛집 알려줘", "여기 주변에 카페 있어?", "근처 식당 추천해줘", "이근처 치킨집 찾아줘", "지금 위치 근방 카페", "현재 위치 주변 맛집"] {
            XCTAssertTrue(NearbySearchPolicy.requestsCurrentLocation(text), text)
        }
    }
    func testNamedRegionDoesNotRequestPhoneLocation() {
        for text in ["성수동 맛집 알려줘", "강남역 근처 카페", "하와이 근처 카페", "상하이 주변 식당", "갤러리 인근 카페"] {
            XCTAssertFalse(NearbySearchPolicy.requestsCurrentLocation(text), text)
        }
    }
    func testDeicticAndSpokenScaffoldingAreRemovedFromProviderKeywords() {
        let cases = [("내 근처 맛집","맛집"), ("여기 주변에 카페","카페"), ("이근처 치킨집 찾아줘","치킨집"),
                     ("여기 근처 치킨집 좀 검색해 주세요","치킨집"), ("현재 위치 주변 맛집 알려줘","맛집"),
                     ("이 근처에 갈만한 술집이 있어?","술집"), ("여기 주변에 괜찮은 모텔 있어?","모텔")]
        for (input, expected) in cases { XCTAssertEqual(NearbySearchPolicy.searchQuery(input),expected,input) }
    }
    func testNamedBuildingSplitsAnchorAndTarget() {
        XCTAssertEqual(NearbySearchPolicy.namedNearbyQuery("다산 한강프리미어 갤러리 근처 맛집"), .init(anchor:"다산 한강프리미어 갤러리",target:"맛집"))
        XCTAssertEqual(NearbySearchPolicy.namedNearbyQuery("강남역 주변 카페"), .init(anchor:"강남역",target:"카페"))
        XCTAssertEqual(NearbySearchPolicy.namedNearbyQuery("  강남역\n 근방   카페  "), .init(anchor:"강남역",target:"카페"))
    }
    func testCurrentPlaceAndIncompleteQueriesDoNotBecomeNamedAnchor() {
        for text in ["내 근처 맛집", "이근처 식당", "근처 카페", "강남역 주변", "카페", ""] { XCTAssertNil(NearbySearchPolicy.namedNearbyQuery(text)) }
    }
    func testNamesEndingInIDoNotBecomeDeicticAfterCleaning() {
        for (anchor,target) in [("하와이","카페"),("상하이","맛집")] {
            let cleaned = PublicSearchQueryCleaner.cleanPlace("\(anchor) 근처 \(target) 추천해 줘.")
            XCTAssertEqual(cleaned,"\(anchor) 근처 \(target)")
            XCTAssertFalse(NearbySearchPolicy.requestsCurrentLocation(cleaned))
            XCTAssertEqual(NearbySearchPolicy.namedNearbyQuery(cleaned),.init(anchor:anchor,target:target))
            XCTAssertEqual(NearbySearchPolicy.searchQuery(cleaned),cleaned)
        }
    }
    func testUnspacedCurrentReferencesSurviveCleaning() {
        for reference in ["이근처","내근처"] {
            let original = "\(reference) 떡볶이 맛집 추천해 줘.", cleaned = PublicSearchQueryCleaner.cleanPlace(original)
            XCTAssertTrue(NearbySearchPolicy.requestsCurrentLocation(original)); XCTAssertTrue(NearbySearchPolicy.requestsCurrentLocation(cleaned))
            XCTAssertNil(NearbySearchPolicy.namedNearbyQuery(cleaned)); XCTAssertEqual(NearbySearchPolicy.searchQuery(cleaned),"떡볶이 맛집")
        }
    }
    func testFoodSubtypeAndBusinessNamesAreNotReducedToBroadCategory() {
        for food in ["떡볶이", "치킨", "김치찌개", "바비큐"] {
            let cleaned = PublicSearchQueryCleaner.clean("이 근처 \(food) 맛집 추천해 줘.")
            XCTAssertEqual(NearbySearchPolicy.searchQuery(cleaned),"\(food) 맛집")
        }
        XCTAssertEqual(NearbySearchPolicy.searchQuery("이 근처 스타벅스 카페 찾아줘"),"스타벅스 카페")
        XCTAssertEqual(NearbySearchPolicy.searchQuery("내 근처 조개구이 식당 추천해줘"),"조개구이 식당")
        XCTAssertEqual(NearbySearchPolicy.searchQuery("여기 주변 루프탑 바 찾아줘"),"루프탑 바")
    }
    func testMenuExplanationRemainsAnswerContextRatherThanBusinessKeyword() {
        for text in ["다산동 맛집 추천해 줘. 어떤 음식이 좋은지도 알려줘.", "다산동 맛집 추천해줘 어떤 메뉴가 유명한지도 함께 알려줘"] {
            XCTAssertEqual(PublicSearchQueryCleaner.cleanPlace(text),"다산동 맛집")
        }
        XCTAssertEqual(PublicSearchQueryCleaner.cleanPlace("다산동 치킨집 추천해 줘. 왜 추천하는지도 알려줘."),"다산동 치킨집")
    }
    func testExplanationRemovalKeepsFoodAndLaterLocationConstraints() {
        XCTAssertEqual(PublicSearchQueryCleaner.cleanPlace("다산동 닭갈비 맛집 추천해줘. 어떤 음식이 맛있는지도 알려줘."),"다산동 닭갈비 맛집")
        XCTAssertEqual(PublicSearchQueryCleaner.cleanPlace("맛집 추천해줘. 추천 이유도 알려줘. 다산동으로."),"맛집 다산동")
        XCTAssertEqual(PublicSearchQueryCleaner.cleanPlace("어떤 음식이 좋은지 알려줘"),"어떤 음식 좋은지")
    }
    func testPlaceFillersBrokenParticlesAndBlankFallback() {
        XCTAssertEqual(PublicSearchQueryCleaner.cleanPlace("이건 진짜 제발 다산동 맛집으 찾아줘"),"다산동 맛집")
        XCTAssertEqual(PublicSearchQueryCleaner.cleanPlace("정말 치킨집으 추천해줘"),"치킨집")
        XCTAssertEqual(PublicSearchQueryCleaner.cleanPlace("  알려줘  "),"알려줘")
        XCTAssertEqual(NearbySearchPolicy.searchQuery(" 근처 알려줘 "),"근처 알려줘")
    }
    func testOnlyKnownSpacingIsRepaired() {
        XCTAssertEqual(ConversationSpacing.normalize("이 근처 치킨 집 찾 아 줘."),"이 근처 치킨집 찾아줘.")
        XCTAssertEqual(ConversationSpacing.normalize("맛 집 찾 아줘."),"맛집 찾아줘.")
        XCTAssertEqual(PublicSearchQueryCleaner.cleanPlace("다산동 맛집 찾 아줘."),"다산동 맛집")
        XCTAssertEqual(ConversationSpacing.normalize("식 당 찾 아 주 세 요."),"식당 찾아주세요.")
    }
    func testSpacingPreservesNamesNumbersNegationQuotesAndValidGrammar() {
        for text in ["김 민수 010-1234-5678", "치킨 안 줘", "다 산동으로 가", "안 찾아줘?", "'찾 아 줘'라고 써", "아산 근처 식당 추천해 줘.", "`맛 집` 찾 아 줘", "“맛 집” 찾 아 줘"] {
            XCTAssertEqual(ConversationSpacing.normalize(text),text)
        }
    }
    func testSpacingIsIdempotentAndPreservesAllNonWhitespaceCharacters() {
        let text = "이 근처 치킨 집 찾 아 줘. 다산동 맛 집 알 려 줘.", result = ConversationSpacing.normalize(text)
        XCTAssertEqual(text.filter { !$0.isWhitespace },result.filter { !$0.isWhitespace })
        XCTAssertEqual(ConversationSpacing.normalize(result),result)
        let oversized = String(repeating:"가",count:4_001)+" 맛 집 찾 아 줘"
        XCTAssertEqual(ConversationSpacing.normalize(oversized),oversized)
    }
    func testOnlyLettersOrDigitsAreMeaningful() {
        for text in [".","...","！？"," ","🎵"] { XCTAssertFalse(ConversationSpacing.meaningful(text)) }
        for text in ["네","A","3번"] { XCTAssertTrue(ConversationSpacing.meaningful(text)) }
    }
    func testAcknowledgementsAndImpatienceAreNotSearchable() {
        for text in ["네","빨리 알아봐 빨리","찾았어?","알려줘"," "] { XCTAssertFalse(PublicSearchQueryCleaner.isSearchable(text)) }
        XCTAssertTrue(PublicSearchQueryCleaner.isSearchable("아산 근처에 김치찌개 맛집이 있어?"))
        XCTAssertEqual(PublicSearchQueryCleaner.clean("얼마야"),"얼마야")
    }
    func testCoordinateIntentCannotMatchSuffixInsideLetterDigitMarkOrUnderscoreWord() {
        for text in ["상하이근처 카페","A이근처 카페","3이근처 카페","_이근처 카페","a\u{0301}이근처 카페"] {
            XCTAssertFalse(NearbySearchPolicy.requestsCurrentLocation(text),text)
        }
        XCTAssertTrue(NearbySearchPolicy.requestsCurrentLocation("(이 근처) 카페"))
    }
}
