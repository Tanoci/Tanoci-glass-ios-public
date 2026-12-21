import XCTest
@testable import TanosiCore

final class ConversationPlaceContextTests: XCTestCase {
    private func u(_ s: String) -> PlaceConversationTurn { .init(.user,s) }
    private func a(_ s: String) -> PlaceConversationTurn { .init(.assistant,s) }
    private var nearby: [PlaceConversationTurn] { [u("이 근처 맛집 추천해 줘."),a("버드나무집과 본가제주밥상을 추천해요.")] }
    private var onePlace: [PlaceConversationTurn] { [u("이 근처 술집 찾아줘"),a("설맥 다산점을 추천해요.")] }
    private let branches = ["설맥 다산점","꼬치공방"]
    private let names = ["동네밥상","통닭마을","행복피자"]
    private let spoken = "1번째는 동네밥상입니다. 2번째는 통닭마을입니다. 3번째는 행복피자입니다."
    private let line = "설맥 다산점 — 음식점 > 술집 — 경기 남양주시 다산중앙로 10 — 031-555-0100"
    private func history(_ choice: String = "두번째로 할게") -> [PlaceConversationTurn] { [u("다산동 맛집 추천해줘"),a(spoken),u(choice),a("좋아요.")] }
    private func ref(_ q: String, _ history: [PlaceConversationTurn], _ candidates: [String]? = nil) -> String? {
        ConversationPlaceContext.referencedCandidate(q,history:history,candidates:candidates ?? names)
    }
    func testEllipticalCategoriesInheritOnlyUserNearbyScope() {
        let plan = ConversationPlaceContext.plan("치킨집은 없어?",history:nearby)
        XCTAssertEqual(plan.query,"치킨집"); XCTAssertTrue(plan.currentLocation); XCTAssertTrue(plan.inherited); XCTAssertFalse(plan.locationStatementOnly)
        let next = ConversationPlaceContext.plan("그럼 카페는?",history:nearby+[u("치킨집은 없어?"),a("수원과 부산 치킨집을 추천해요.")])
        XCTAssertEqual(next.query,"카페"); XCTAssertTrue(next.currentLocation)
        XCTAssertNil(ConversationPlaceContext.plan("치킨집은 없어?",history:[a("부산 식당이 좋아요")]).scope)
    }
    func testNewExplicitRegionReplacesAndPersists() {
        let current = ConversationPlaceContext.plan("부산 치킨집 추천해줘",history:nearby)
        XCTAssertEqual(current.scope,.region("부산")); XCTAssertEqual(current.query,"부산 치킨집"); XCTAssertFalse(current.inherited)
        let next = ConversationPlaceContext.plan("카페는?",history:nearby+[u("부산 치킨집 추천해줘")])
        XCTAssertEqual(next.scope,.region("부산")); XCTAssertEqual(next.query,"부산 카페")
    }
    func testRegionOnlyClarificationRetainsDepartmentStoreCategory() {
        let history = [u("백화점 찾아줘 가까운"),u("현대프리미엄아울렛으로 가자")]
        let plan = ConversationPlaceContext.plan("남양주 다산동 지점",history:history)
        XCTAssertEqual(plan.query,"남양주 다산동 프리미엄아울렛")
        XCTAssertEqual(plan.scope,.region("남양주 다산동"))
        XCTAssertTrue(plan.inherited)
        XCTAssertEqual(ConversationNavigationRequest.destinationQuery("현대프리미엄아울렛으로 가자"),"현대프리미엄아울렛")
    }
    func testNamedAnchorCarriesIntoNextCategory() {
        let plan = ConversationPlaceContext.plan("치킨집은 없어?",history:[u("다산동 한강 프리미어 갤러리 근처 맛집 추천해줘")])
        XCTAssertEqual(plan.namedNearby,.init(anchor:"다산동 한강 프리미어 갤러리",target:"치킨집")); XCTAssertFalse(plan.currentLocation)
    }
    func testLocationCorrectionRetriesPriorCategoryAndDoesNotReuseOldDestination() {
        for history in [nearby+[u("치킨집은 없어?"),a("수원 용성통닭을 추천해요.")],[u("부산 치킨집 찾아줘")]] {
            let plan = ConversationPlaceContext.plan("아니, 여긴 다산동 한강 프리미어 갤러리거든. 이 근처로 추천해 줘야지.",history:history)
            XCTAssertEqual(plan.namedNearby,.init(anchor:"다산동 한강 프리미어 갤러리",target:"치킨집")); XCTAssertTrue(plan.inherited); XCTAssertFalse(plan.locationStatementOnly)
        }
    }
    func testStatementOnlyDoesNotRequestSearchAndSurvivesDeicticTurn() {
        let statement = "여기는 다산동 한강 프리미어 갤러리라고."
        let correction = ConversationPlaceContext.plan(statement,history:nearby)
        XCTAssertTrue(correction.locationStatementOnly); XCTAssertEqual(correction.scope,.around(anchor:"다산동 한강 프리미어 갤러리",statedCurrentLocation:true))
        let turns = nearby+[u(statement),a("위치를 정정했어요."),u("이 근처 맛집 추천해줘"),a("주변 맛집을 찾았어요.")]
        XCTAssertEqual(ConversationPlaceContext.plan("치킨집은 없어?",history:turns).namedNearby,.init(anchor:"다산동 한강 프리미어 갤러리",target:"치킨집"))
        XCTAssertTrue(ConversationPlaceContext.plan("현재 위치 근처 치킨집 찾아줘",history:turns).currentLocation)
    }
    func testUnrelatedFactsAndRecipesNeverInheritScope() {
        for q in ["이만기는 어디 출신이야?","치킨 만드는 법 알려줘","카페의 역사를 알려줘"] { XCTAssertNil(ConversationPlaceContext.plan(q,history:nearby).scope,q) }
        XCTAssertNil(ConversationPlaceContext.plan("치킨집은 없어?").scope)
    }
    func testVerifiedScopeOutlivesTrimmedTurnButNotExplicitRegion() {
        let recent = Array(repeating:u("치킨집은 없어?"),count:12), scope = ConversationPlaceScope.around(anchor:"다산동 갤러리",statedCurrentLocation:true)
        XCTAssertEqual(ConversationPlaceContext.plan("카페는?",history:recent,verifiedPreviousScope:scope).namedNearby,.init(anchor:"다산동 갤러리",target:"카페"))
        XCTAssertEqual(ConversationPlaceContext.plan("부산 카페 추천해줘",history:recent,verifiedPreviousScope:scope).scope,.region("부산"))
        XCTAssertNil(ConversationPlaceContext.scope(history:[u("부산 맛집")]+Array(repeating:a("대화"),count:20)))
    }
    func testBareAddressAndMenuReferToOneMentionedVerifiedBranch() {
        for q in ["주소는?","메뉴는?"] {
            XCTAssertTrue(ConversationPlaceContext.isBareDetail(q)); XCTAssertEqual(ref(q,onePlace,branches),"설맥 다산점")
        }
        XCTAssertEqual(ref("주소는?",onePlace+[u("응"),a("알겠어요.")],branches),"설맥 다산점")
    }
    func testUnrelatedSubstantiveAnswerEndsBareReference() {
        XCTAssertNil(ref("거기 주소는?",onePlace+[u("고두심은 누구야?"),a("고두심은 배우예요.")],branches))
        XCTAssertNil(ref("이만기는 어디 출신이야",onePlace,branches))
    }
    func testSharedBrandDoesNotChooseBetweenVerifiedBranches() {
        let candidates = ["설맥 다산점","설맥 별내점"], turns = [a("설맥 다산점과 설맥 별내점이 있어요.")]
        XCTAssertNil(ref("설맥 주소는?",turns,candidates)); XCTAssertNil(ref("거기 주소는?",turns,candidates))
        XCTAssertEqual(ref("거기 주소는?",[a("설맥을 추천해요.")],branches),"설맥 다산점")
    }
    func testOrdinalsUseSpokenOrderInsteadOfStorageOrder() {
        let turns = [a("꼬치공방, 그리고 설맥 다산점이 있어요.")]
        XCTAssertEqual(ref("첫 번째 주소는?",turns,branches),"꼬치공방"); XCTAssertEqual(ref("두 번째 주소는?",turns,branches),"설맥 다산점")
    }
    func testNewAreaAndLiteralRejectionsCannotChooseOldBranch() {
        for q in ["부산 설맥 주소는?","여기는 다산동 한강 프리미어 갤러리라고.","설맥말고 주소 알려줘","안 줘"] { XCTAssertNil(ref(q,onePlace,branches),q) }
    }
    func testCachedFactReusesOnlyActualAddressPhoneAndSelectedRow() {
        let evidence = line+"\n꼬치공방 — 음식점 > 술집 — 경기 남양주시 별내로 20"
        for q in ["주소는?","거기 전화번호는?"] { XCTAssertEqual(ConversationPlaceContext.cachedFactEvidence(q,history:onePlace,evidence:evidence),line) }
        XCTAssertNil(ConversationPlaceContext.cachedFactEvidence("메뉴는?",history:onePlace,evidence:evidence))
        XCTAssertNil(ConversationPlaceContext.cachedFactEvidence("전화번호는?",history:onePlace,evidence:line.components(separatedBy:" — ").dropLast().joined(separator:" — ")))
        XCTAssertNil(ConversationPlaceContext.cachedFactEvidence("주소는?",history:onePlace,evidence:"설맥 다산점 — 음식점"))
        let rows = names.enumerated().map { "\($0.element) — 음식점 — 경기도 남양주시 다산동 \($0.offset+1)" }
        XCTAssertEqual(ConversationPlaceContext.cachedFactEvidence("거기 가는길 알려줘",history:history(),evidence:rows.joined(separator:"\n")),rows[1])
    }
    func testFactAndDocumentDetailUseCorrectSearchKind() {
        for q in ["거기 주소는?","그 집은 어디 있어?","설맥 전화번호 알려줘","이 근처 맛있는 치킨집 찾아줘","맛있는 식당은 없어?","근처 맛있는 카페 추천해줘"] { XCTAssertEqual(ConversationPlaceContext.searchKind(q),.local,q) }
        for q in ["거기 안주는 뭐가 맛있어?","설맥 영업시간은?","치킨집 메뉴는?","그 식당의 후기는 어때?","카페 메뉴 가격 알려줘","맛있는 치킨 메뉴 추천해줘"] { XCTAssertEqual(ConversationPlaceContext.searchKind(q),.general,q) }
        XCTAssertEqual(ConversationPlaceContext.localFactQuery("설맥 다산점 주소 알려줘"),"설맥 다산점")
        XCTAssertFalse(PublicSearchQueryCleaner.isSearchable(ConversationPlaceContext.localFactQuery("거기 주소는?")))
    }
    func testRecentEvidenceSessionFutureExpiryAndOverflowBoundaries() {
        let cached = RecentPlaceSearchEvidence(sessionID:"a",text:line,storedAtMS:1000,scope:.currentLocation)
        XCTAssertTrue(cached.active(sessionID:"a",nowMS:1000)); XCTAssertTrue(cached.active(sessionID:"a",nowMS:301000))
        XCTAssertFalse(cached.active(sessionID:"a",nowMS:301001)); XCTAssertFalse(cached.active(sessionID:"a",nowMS:999))
        XCTAssertFalse(cached.active(sessionID:"b",nowMS:1001)); XCTAssertFalse(cached.active(sessionID:nil,nowMS:1001)); XCTAssertEqual(cached.names,["설맥 다산점"])
        XCTAssertFalse(RecentPlaceSearchEvidence(sessionID:"a",text:line,storedAtMS:Int64.min,scope:nil).active(sessionID:"a",nowMS:Int64.max))
    }
    func testJapanCurrentStatementsAndNextCategoryKeepLiteralAnchor() {
        for (statement,anchor) in [("여기는 일본이야.","일본"),("지금 도쿄에 있어.","도쿄"),("지금 일본이야.","일본"),("여기 도쿄야.","도쿄"),("도쿄에 왔어.","도쿄")] {
            XCTAssertTrue(ConversationPlaceContext.plan(statement).locationStatementOnly,statement)
            XCTAssertEqual(ConversationPlaceContext.plan("이자카야 찾아줘",history:[u(statement),a("위치를 알았어요.")]).namedNearby,.init(anchor:anchor,target:"이자카야"),statement)
        }
        XCTAssertEqual(ConversationPlaceContext.plan("뭐가 유명해?",history:[u("지금 도쿄에 있어.")]).namedNearby,.init(anchor:"도쿄",target:"뭐가 유명해"))
        XCTAssertEqual(ConversationPlaceContext.plan("카페도 찾아줘",history:[u("도쿄 맛집")]).query,"도쿄 카페")
    }
    func testBareNearbyUsesPriorCategoryAndExactSubtype() {
        for (previous,target) in [("다산 맛집 찾아줘","맛집"),("부산 치킨집 찾아줘","치킨집"),("부산 떡볶이 맛집 찾아줘","떡볶이 맛집"),("다산 약국 찾아줘","약국")] {
            for q in ["주변으로 찾아줘.","근처로 찾아줘","근방으로 검색해줘","이 근처에서 찾아줘","내 주변에서 추천해줘"] {
                let plan = ConversationPlaceContext.plan(q,history:[u(previous)])
                XCTAssertEqual(plan.query,target,q); XCTAssertTrue(plan.currentLocation); XCTAssertTrue(plan.inherited)
                XCTAssertNil(ConversationPlaceContext.unresolvedClarification(q,history:[u(previous)],verifiedCandidates:[]))
            }
        }
    }
    func testContextualRecommendationPreservesRawQuestionAndDoesNotReplaceExplicitTarget() {
        let turns = [u("다산 맛집 찾아줘")], raw = "주변으로 찾아줘."
        XCTAssertEqual(ConversationPlaceContext.contextualRecommendationQuestion(raw,history:turns),raw+" 맛집")
        for q in ["주변 치킨집 찾아줘","주변 약국 찾아줘","그 식당 주소 알려줘","근처 식당 후기 알려줘","카페 말고 고깃집 찾아줘","주변 새가게 찾아줘","내 친구 식당 주소 알려줘"] {
            XCTAssertEqual(ConversationPlaceContext.contextualRecommendationQuestion(q,history:turns),q)
        }
    }
    func testRejectedCategoryRequiresOneExplicitReplacement() {
        for (previous,target) in [("치킨집 말고 고깃집 찾아줘","고깃집"),("카페 말고 맛집 찾아줘","맛집"),("카페 빼고 약국 찾아줘","약국"),("치킨집이 아니라 고깃집 찾아줘","고깃집"),("치킨집 아니고 떡볶이 맛집 찾아줘","떡볶이 맛집"),("치킨집 대신 고깃집 찾아줘","고깃집")] {
            XCTAssertEqual(ConversationPlaceContext.plan("주변으로 찾아줘",history:nearby+[u(previous)]).query,target,previous)
        }
        for previous in ["치킨집 말고","치킨집은 빼고 찾아줘","치킨집이 아니라 다른 곳","치킨집 말고 고깃집이나 카페 찾아줘","치킨집은 싫어","치킨집이나 고깃집 찾아줘"] {
            XCTAssertNotNil(ConversationPlaceContext.unresolvedClarification("주변으로 찾아줘",history:nearby+[u(previous)],verifiedCandidates:[]),previous)
            XCTAssertFalse(ConversationPlaceContext.plan("주변으로 찾아줘",history:nearby+[u(previous)]).query.contains("치킨집"),previous)
        }
    }
    func testPrivateNewRecipeAndUnknownTopicsBlockRescopeRevival() {
        for topic in ["엔화 환율 알려줘","김혜수 나이 알아?","치킨 만드는 법 알려줘","내 친구 카페 주소 알려줘","다른 질문이 있어","잠깐 새로운 이야기야"] {
            XCTAssertNotNil(ConversationPlaceContext.unresolvedClarification("주변으로 찾아줘",history:nearby+[u(topic),a("새 질문 답변")],verifiedCandidates:[]),topic)
        }
        for turns in [[],[a("맛집을 찾아드릴까요?")],nearby+Array(repeating:a("대화가 이어졌어요."),count:20)] {
            XCTAssertNotNil(ConversationPlaceContext.unresolvedClarification("주변으로 찾아줘",history:turns,verifiedCandidates:["이전 식당"]))
        }
    }
    func testUnknownAreaDoesNotGuessOlderCurrentRegion() {
        XCTAssertNil(ConversationPlaceContext.plan("가람 맛집 찾아줘",history:nearby).scope)
        XCTAssertNotNil(ConversationPlaceContext.unresolvedClarification("가람 맛집 찾아줘",history:nearby,verifiedCandidates:[]))
        XCTAssertNil(ConversationPlaceContext.unresolvedClarification("주변 새가게 찾아줘",history:[],verifiedCandidates:[]))
        XCTAssertTrue(ConversationPlaceContext.plan("가성비 맛집 추천해줘",history:nearby).currentLocation)
        XCTAssertTrue(ConversationPlaceContext.plan("피자 맛집 찾아줘",history:nearby).currentLocation)
    }
    func testLocationAcknowledgementRetainsCategoryUntilExplicitGPS() {
        let turns = nearby+[u("네"),a("알겠어요."),u("여기는 푸른동 한강 갤러리라고."),a("위치를 정정했어요.")]
        XCTAssertEqual(ConversationPlaceContext.plan("이 근처로 찾아줘",history:turns).namedNearby,.init(anchor:"푸른동 한강 갤러리",target:"맛집"))
        XCTAssertTrue(ConversationPlaceContext.plan("현재 위치 근처로 찾아줘",history:turns).currentLocation)
    }
    func testNewTravelTopicClearsUnrelatedScopeUnlessExactlyOneDestination() {
        for q in ["도쿄 오사카 여행 가려고","여행 갈 예정이야"] {
            XCTAssertNil(ConversationPlaceContext.scope(history:nearby+[u(q)]),q)
            XCTAssertTrue(ConversationPlaceContext.shouldDiscardTravelEvidence(q,history:nearby))
        }
        XCTAssertEqual(ConversationPlaceContext.scope(history:nearby+[u("도쿄 여행 가려고")]),.region("도쿄"))
        XCTAssertEqual(ConversationPlaceContext.scope(history:nearby+[u("여기서 나리타 공항 가려면 어떻게 가야 돼?")]),.region("나리타 공항"))
        XCTAssertFalse(ConversationPlaceContext.shouldDiscardTravelEvidence("도쿄 여행 가려고",history:nearby))
    }
    func testAlternativePlacesKeepPriorScopeAndCategory() {
        let turns = [u("부산 치킨집 찾아줘"),a("확인한 곳이에요.")]
        let plan = ConversationPlaceContext.plan("그럼 다른 곳은 없어?",history:turns)
        XCTAssertEqual(plan.scope,.region("부산")); XCTAssertEqual(plan.query,"부산 치킨집"); XCTAssertTrue(plan.inherited)
        XCTAssertEqual(ConversationPlaceContext.contextualRecommendationQuestion("다른 곳 찾아줘",history:turns),"다른 곳 찾아줘 치킨집")
    }
    func testLastCompleteRegionalRequestSupersedesOnlyCompleteSearch() {
        let plan = ConversationPlaceContext.plan("부산 맛집 찾아줘. 서울 식당 추천해줘")
        XCTAssertEqual(plan.scope,.region("서울")); XCTAssertEqual(plan.query,"서울 식당")
        XCTAssertNotEqual(ConversationPlaceContext.plan("부산 맛집 말고. 서울 식당 추천해줘").query,"서울 식당")
        XCTAssertNotEqual(ConversationPlaceContext.plan("부산 식당 주소는? 서울 식당 추천해줘").query,"서울 식당")
    }
    func testOrdinalSelectionSurvivesAcknowledgementAndBareDirections() {
        for choice in ["두번째로할게","두번째 갈게","두 번째 가게로 하자","그럼 두번째로 할게요"] {
            for q in ["거기 주소 알려줘","거기 가는길 알려줘","가는 길 알려줘"] { XCTAssertEqual(ref(q,history(choice)),"통닭마을",choice+q) }
        }
    }
    func testExplicitNameSelectionAndNewNameTakePriority() {
        XCTAssertEqual(ref("주소는?",history("행복피자로 하자")),"행복피자")
        XCTAssertEqual(ref("메뉴는?",history("통닭마을로 할게")),"통닭마을")
        XCTAssertEqual(ref("행복피자 주소 알려줘",history()),"행복피자")
        XCTAssertEqual(ref("첫번째 주소 알려줘",history()),"동네밥상")
    }
    func testStoredSelectionUsesExactCompleteSpokenListOrder() {
        let turns = [a("1번째는 행복피자입니다. 2번째는 동네밥상입니다. 3번째는 통닭마을입니다."),u("두번째로 할게"),a("좋아요.")]
        XCTAssertEqual(ref("거기 주소는?",turns),"동네밥상")
        for candidates in [["동네밥상","행복피자"],["새식당","통닭마을","행복피자"],[]] { XCTAssertNil(ref("거기 주소는?",history(),candidates)) }
    }
    func testQuestionsAndAssistantSuggestionsDoNotCreateSelection() {
        for q in ["두번째는 어때?","두번째로 할까","두번째 갈까","통닭마을 메뉴 알려줘"] { XCTAssertNil(ref("거기 주소는?",history(q)),q) }
        XCTAssertNil(ref("거기 주소는?",[a(spoken),a("두번째로 정할게요."),u("응"),a("좋아요.")]))
    }
    func testLaterRegionSearchRejectionAndNewTopicInvalidateSelection() {
        for next in ["중계동 맛집 추천해줘","다른 치킨집 다시 추천해줘","카페는?","아니 거긴 말고","취소","오늘 날씨 알려줘","도쿄 여행 갈래","고두심은 누구야?"] {
            XCTAssertNil(ref("거기 주소는?",history()+[u(next),a("알겠어요.")]),next)
        }
        XCTAssertNil(ref("중계동 식당 주소는?",history())); XCTAssertNil(ref("아니 거기 말고 주소 알려줘",history()))
    }
    func testInterveningDetailsKeepChoiceAndNewSelectionReplacesIt() {
        XCTAssertEqual(ref("거기 주소 알려줘",history()+[u("메뉴는?"),a("메뉴 자료를 확인하지 못했어요."),u("응"),a("네.")]),"통닭마을")
        XCTAssertEqual(ref("주소는?",history()+[u("첫번째로 할게"),a("좋아요.")]),"동네밥상")
    }
    func testIncompleteDuplicateAndTrimmedSpokenListsCannotRecoverSelection() {
        for answer in ["2번째는 통닭마을입니다.","1번째는 동네밥상입니다. 2번째는 동네밥상입니다."] {
            XCTAssertNil(ref("거기 주소는?",[a(answer),u("두번째로 할게"),a("좋아요.")]))
        }
        XCTAssertNil(ref("거기 주소는?",[u("두번째로 할게"),a("좋아요.")]))
        XCTAssertNil(ref("거기 주소는?",history()+Array(repeating:[u("응"),a("네.")],count:11).flatMap { $0 }))
    }
    func testBareEvaluationClarifiesOnlyPlaceTopic() {
        XCTAssertNotNil(ConversationPlaceContext.unresolvedClarification("맛있어?",history:nearby,verifiedCandidates:[]))
        XCTAssertNil(ConversationPlaceContext.unresolvedClarification("맛있어?",history:[u("치킨 만드는 법 알려줘")],verifiedCandidates:[]))
        XCTAssertNotNil(ConversationPlaceContext.unresolvedClarification("맛있는 곳이야?",history:[u("치킨 만드는 법 알려줘")],verifiedCandidates:[]))
    }
    func testLiteralGuardsPreserveCorrectionNegationAndLocationAssertions() {
        for q in ["아니, 설맥말고","그거 아니라","여기는 다산동이라고","안 줘","못 먹어"] { XCTAssertTrue(PlaceTranscriptWording.requiresLiteral(q),q) }
        XCTAssertFalse(PlaceTranscriptWording.requiresLiteral("말고기 식당"))
        XCTAssertTrue(PlaceTranscriptWording.isTasteEvaluation("그 집 맛있어?")); XCTAssertFalse(PlaceTranscriptWording.isTasteEvaluation("맛있는 식당"))
    }
}
