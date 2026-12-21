import XCTest
@testable import TanosiCore

final class MapToolEvidenceTests: XCTestCase {
    func testNearbyRequestUsesMapToolOnlyWhenAvailable() {
        let mapTools: Set<String> = ["map_nearby", "public_search", "current_weather"]
        XCTAssertEqual(MainToolEvidence.required("주변음식점찾아줘.", declared: mapTools), "map_nearby")
        XCTAssertEqual(MainToolEvidence.required("근처 중심점 찾아줘", declared: mapTools), "map_nearby")
        XCTAssertEqual(MainToolEvidence.required("주변음식점찾아줘.", declared: ["public_search"]), "public_search")
        XCTAssertEqual(MainToolEvidence.required("오늘 날씨 알려줘", declared: mapTools), "current_weather")
    }

    func testAlternativeNearbyPlaceContinuesThePreviousSearch() {
        let history = ["내 주변 음식점 찾아줘"]
        let mapTools: Set<String> = ["map_nearby", "public_search", "current_weather"]

        XCTAssertEqual(MainToolEvidence.required("다른곳 찾아줘", declared: mapTools, priorUserTurns: history), "map_nearby")
        XCTAssertEqual(MainToolEvidence.required("다른곳 찾아줘", declared: ["public_search"], priorUserTurns: history), "public_search")
        XCTAssertEqual(MainToolEvidence.required("다른곳 찾아줘", declared: mapTools, priorUserTurns: ["오늘 날씨 알려줘"]), "public_search")
    }
    func testNamedNearbySearchKeepsItsSubjectAfterRangeExpansion() {
        let tools: Set<String> = ["map_nearby", "public_search"]
        let history = ["내 주변 샤브올데이 찾아줘", "조금 더 멀리"]
        XCTAssertEqual(MainToolEvidence.required("찾아줘", declared: tools, priorUserTurns: history), "map_nearby")
        XCTAssertTrue(ConversationPlaceContext.plan(history[0]).currentLocation)
    }

    func testMapDestinationSearchAndGuidanceStartRequireTheirActions() {
        let mapTools: Set<String> = ["map_place", "map_nearby", "start_map_navigation", "public_search", "current_weather"]

        XCTAssertEqual(MainToolEvidence.required("안동 장소 찾아줘", declared: mapTools), "map_place")
        XCTAssertEqual(MainToolEvidence.required("안내 시작해", declared: mapTools), "start_map_navigation")
        XCTAssertEqual(MainToolEvidence.required("내 주변 음식점 찾아줘", declared: mapTools), "map_nearby")
        XCTAssertEqual(MainToolEvidence.required("가까운 백화점 찾아줘", declared: mapTools), "map_nearby")
        XCTAssertEqual(MainToolEvidence.required("남양주 다산동 지점", declared: mapTools,
                                                priorUserTurns: ["백화점 찾아줘 가까운", "현대프리미엄아울렛으로 가자"]), "map_place")
    }

    func testVisualQuestionRequiresFreshMapPhotoWhenToolIsAvailable() {
        let mapTools: Set<String> = ["map_nearby", "public_search", "current_weather", "inspect_view"]
        XCTAssertEqual(MainToolEvidence.required("이거 뭐야?", declared: mapTools), "inspect_view")
        XCTAssertNil(MainToolEvidence.required("이거 뭐야?", declared: ["map_nearby", "public_search"]))
    }
    func testNamedGuidanceTakesPriorityOverDeviceIntent() {
        let mapTools: Set<String> = ["start_map_navigation", "map_nearby", "public_search"]
        XCTAssertEqual(MainToolEvidence.required("내 주변에 가마치 통닭으로 가자", declared: mapTools), "start_map_navigation")
        XCTAssertEqual(MainToolEvidence.required("한우만으로 안내해", declared: mapTools), "start_map_navigation")
        XCTAssertEqual(MainToolEvidence.required("샤브올데이 찾으라고", declared: mapTools,
                                                 priorUserTurns: ["샤브올데이 안내해"]), "map_nearby")
        XCTAssertEqual(ConversationNavigationRequest.destinationForGuidance("한우만으로 안내해", priorUserQuestions: []), "한우만")
    }

    func testFartherFollowUpKeepsPreviousFoodCategory() {
        let tools: Set<String> = ["map_nearby", "public_search"]
        XCTAssertEqual(MainToolEvidence.required("더 멀리 찾아줘", declared: tools,
                                                 priorUserTurns: ["내 주변 일식점 찾아줘"]), "map_nearby")
        XCTAssertEqual(ConversationPlaceContext.searchTarget("내 주변 일식점 찾아줘"), "일식점")
        XCTAssertEqual(ConversationPlaceContext.searchTarget("내 주변 맛집 찾아줘 일식점으로"), "일식점")
        XCTAssertTrue(ConversationPlaceContext.isDistanceExpansionConsent("더 멀리 찾아줘"))
    }
}
