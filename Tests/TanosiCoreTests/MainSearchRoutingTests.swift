import Foundation
import XCTest
@testable import TanosiCore

/// Android routing/context examples plus Unicode, bounded-history and scope cases.
/// These exercise local policy only; no search provider or native UI is involved.
final class MainSearchRoutingTests: XCTestCase {
    func testNearbyHobbiesUseLocalLookup() {
        for q in ["근처 낚시터 찾아줘", "주변 캠핑장 찾아줘", "가까운 복권방 있어?", "인근 서핑 장소 찾아줘"] {
            XCTAssertEqual(MainSearchPolicy.route(q), .local, q); XCTAssertTrue(MainSearchRequirement.required(q), q)
        }
    }
    func testMusicGenerationRecommendationNeedsEvidenceButDeclarationDoesNot() {
        XCTAssertTrue(MainSearchRequirement.required("음악 만드는 AI가 있어?"))
        XCTAssertEqual(MainSearchPolicy.route("음악 만드는 AI 추천해줘"), .web)
        XCTAssertFalse(MainSearchRequirement.required("음악 만드는 AI를 개발했어"))
    }
    func testSpacedLeaguesRequireGroundedLookup() {
        for q in ["프리미어 리그 순위 알려줘", "K 리그 1 순위", "라 리가 순위", "Premier League standings"] {
            XCTAssertEqual(MainSearchPolicy.route(q), .web, q); XCTAssertTrue(MainSearchRequirement.required(q), q)
        }
    }
    func testCompoundGreetingOrAnswerLanguageDoesNotSuppressSearch() {
        for q in ["안녕하세요 오늘 뉴스 알려줘", "오늘 뉴스 영어로 알려줘", "최신 환율 확인해줘", "최신 뉴스 찾아봐 메모해줘"] {
            XCTAssertFalse(MainSearchPolicy.definitelyDirect(q), q); XCTAssertEqual(MainSearchPolicy.route(q), .web, q)
        }
    }
    func testFactualFreshnessAndExplicitRequestsRouteWeb() {
        for q in ["오늘 삼성전자 주가 얼마야?", "Qwen 최신 모델 뭐야?", "이 제품 지금 가격 얼마야?", "오늘 뉴스 알려줘", "새 휴대폰 스펙", "회사 정보", "행사 일정", "달러 환율", "한국 법률", "인증 규정", "최근 제품 사양", "그 내용을 검색해줘", "찾아봐", "확인해줘", "비트코인 얼마야"] {
            XCTAssertEqual(MainSearchPolicy.route(q), .web, q)
        }
    }
    func testDirectGreetingTranslationAndMemo() {
        for q in ["", "  ", "안녕", "오늘 기분 어때?", "이 문장 영어로 번역해줘", "메모해줘", "오늘 주가 알려줘를 중국어로 번역해줘", "고마워", "지금 내 말 들려?", "안녕하세요！！"] {
            XCTAssertEqual(MainSearchPolicy.route(q), .direct, q); XCTAssertFalse(MainSearchRequirement.required(q), q)
        }
    }
    func testWeatherAndPlaceRoutesRemainDistinct() {
        XCTAssertEqual(MainSearchPolicy.route("근처 치킨집 찾아줘"), .local)
        for q in ["오늘 날씨 알려줘", "도쿄 내일 강수 확률", "서울 미세먼지"] {
            XCTAssertEqual(MainSearchPolicy.route(q), .weather, q); XCTAssertTrue(MainSearchRequirement.required(q), q)
        }
    }
    func testExplicitDeviceCommandsDoNotBecomeSearches() {
        for q in ["영상촬영해줘", "지금 영상촬영해줘", "사진 찍어 줘", "녹화 종료해줘", "알람 맞춰줘", "7시에 알람", "오전 7시 알람 설정해줘", "내일 오전 7시 알람 맞춰줘", "5분 타이머 맞춰줘"] {
            XCTAssertTrue(MainSearchPolicy.definitelyDirect(q), q); XCTAssertEqual(MainSearchPolicy.route(q), .direct, q); XCTAssertFalse(MainSearchRequirement.required(q), q)
        }
    }
    func testDeviceInformationDoesNotExecuteDeviceCommand() {
        for q in ["최신 카메라 녹화 스펙", "알람 설정 방법 검색해줘", "타이머 앱 가격 알려줘"] {
            XCTAssertNil(MainDeviceIntentPolicy.resolve(q), q); XCTAssertFalse(MainSearchPolicy.definitelyDirect(q), q); XCTAssertEqual(MainSearchPolicy.route(q), .web, q)
        }
    }
    func testSportsHobbyAndRepositoryEvidenceRequirements() {
        for q in ["야구 순위 알려줘", "KBO 순위", "축구 경기 일정", "NBA 성적 알려줘", "붕어 낚시 찌맞춤 방법 알려줘", "낚시 채비", "캠핑 장비 추천해줘", "깃허브에서 찾아줘", "GitHub 공개 음악 생성 프로젝트 추천해줘"] {
            XCTAssertTrue(MainSearchPolicy.requiresGroundedLookup(q), q); XCTAssertEqual(MainSearchPolicy.route(q), .web, q); XCTAssertTrue(MainSearchRequirement.required(q), q)
        }
    }
    func testCasualSportOrHobbyDoesNotRequireSearch() {
        for q in ["야구 좋아해", "취미로 낚시를 좋아해", "낚시 장비 샀어", "내가 어제 야구를 했어"] {
            XCTAssertFalse(MainSearchPolicy.requiresGroundedLookup(q), q); XCTAssertFalse(MainSearchRequirement.required(q), q)
        }
    }
    func testPersonalSearchWordsCannotAuthorizePublicLookup() {
        for q in ["내 메일 내용 검색해줘", "내 회의 기록 찾아줘", "내 메일을 읽어줘", "우리 가족 주소 알려줘", "제 대화 기록 요약해줘", "search my emails", "read our contacts"] {
            XCTAssertTrue(PublicSearchQueryPolicy.privateContent(q), q); XCTAssertFalse(PublicSearchQueryPolicy.allowed(q), q); XCTAssertFalse(MainSearchRequirement.required(q), q)
        }
    }
    func testPhoneMessageBodyWeatherRemainsCommunication() {
        let q = "엄마한테 오늘 날씨가 추워라고 문자 보내줘"
        XCTAssertEqual(MainSearchPolicy.route(q), .direct); XCTAssertFalse(MainSearchRequirement.required(q))
    }
    func testAirportFacilitiesOverrideGenericCafeOrPharmacy() {
        for q in ["인천공항 카페 찾아줘", "김포공항 라운지 어디야", "터미널 약국 알려줘", "탑승동 충전 어디야"] {
            XCTAssertTrue(MainSearchPolicy.airportFacility(q)); XCTAssertEqual(MainSearchPolicy.route(q), .web, q); XCTAssertTrue(MainSearchRequirement.required(q), q)
        }
        XCTAssertEqual(MainSearchPolicy.route("공항 흡연실 어디야를 영어로 번역해줘"), .direct)
    }
    func testClassificationIsNarrowerThanAllFreshnessHints() {
        XCTAssertEqual(MainSearchPolicy.route("회사 정보"), .web)
        XCTAssertFalse(MainSearchRequirement.required("회사 정보"))
        XCTAssertFalse(MainSearchRequirement.required("내 일정 알려줘"))
        XCTAssertFalse(MainSearchRequirement.required("길 안내"))
    }
    func testMarketConceptsStayDirect() {
        for q in ["주식은 어떻게 작동해?", "주가는 어떻게 결정돼?", "주식에 대해 알려줘", "주식이 뭔지 알려줘", "삼성전자 주가라는 말의 뜻", "주식 사는 방법 알려줘", "주식 사는 법 알려줘", "주식 투자 방법 알려줘", "시황 보는 방법"] {
            XCTAssertTrue(MainMarketSearchPolicy.educational(q), q); XCTAssertFalse(MainMarketSearchPolicy.requiresLookup(q), q)
            XCTAssertEqual(MainSearchPolicy.route(q), .direct, q); XCTAssertFalse(MainSearchRequirement.required(q), q)
        }
    }
    func testShortMarketSessionAndDatedIndexQuestions() {
        for q in ["오늘 장 어때?", "오늘 장 어때요?", "지금 미국 장 흐름", "오늘 증시는?", "오늘 코스피는?", "지금 나스닥은?", "오늘 국장은?", "지금 미장은?", "오늘 S&P500은?", "현재 KOSPI는?", "현재 nasdaq은?", "현재 상하이 지수는?", "미국 증시 어떻게 움직였어?", "삼성전자 주가 뭐야?"] {
            XCTAssertTrue(MainMarketSearchPolicy.requiresLookup(q), q); XCTAssertEqual(MainSearchPolicy.route(q), .web, q); XCTAssertTrue(MainSearchRequirement.required(q), q)
        }
    }
    func testMarketLikeSyllablesDoNotImplyMarketNews() {
        for q in ["오늘 장 보러 가", "지금 장거리 운전 중이야", "오늘 장비 사용법", "오늘 주식의 뜻 알려줘", "지금 상하이는?", "오늘 장 상황극 보러 가"] { XCTAssertFalse(MainMarketSearchPolicy.requiresLookup(q), q) }
    }
    func testCompanySubjectIsNotGenericCountryOrPronoun() {
        for q in ["삼성전자 주식 얼마야", "삼성전자 주식 가격", "삼성전자 주식 시세", "삼성전자 주식은 얼마야", "삼성전자 주식의 가격", "삼성전자 주가 알려줘"] { XCTAssertEqual(MainMarketSearchPolicy.subject(q), "삼성전자", q) }
        for q in ["오늘 주가", "미국 주가", "그 회사 주가", "코스피 주가", "나의 주식 시세"] { XCTAssertNil(MainMarketSearchPolicy.subject(q), q) }
        XCTAssertEqual(MainMarketSearchPolicy.subject("Apple 주가"), "Apple")
    }
    func testMarketCountryIndexAndCompanySurviveParaphrase() {
        let literal = "오늘 미국 나스닥 시황 어때"
        for model in ["미국 증시", "주식 뉴스", "다우 시황"] { XCTAssertEqual(MainSearchContext.resolve(literal, toolQuery: model).query, literal) }
        XCTAssertEqual(MainSearchContext.resolve("삼성전자 주가 알려줘", toolQuery: "애플 주가 알려줘").query, "삼성전자 주가 알려줘")
    }
    func testMarketFollowupRequiresNearestPublicCompany() {
        for q in ["그 회사 주가 어때?", "그 종목 주가 어때?", "지금 얼마야?", "주가는 얼마야?"] {
            XCTAssertEqual(MainSearchContext.resolveForGuard(q, priorUserTurns: ["삼성전자 주가 알려줘"]).query, "삼성전자 주가 시황 알려줘", q)
        }
        XCTAssertEqual(MainSearchContext.resolveForGuard("지금 얼마야?", priorUserTurns: ["미국 나스닥 시황 알려줘"]).error, "search_subject_required")
        XCTAssertEqual(MainSearchContext.resolveForGuard("지금 얼마야?", priorUserTurns: ["내 계좌 내역 알려줘"]).error, "public_query_required")
    }
    func testGitHubAndCommercialConditionsSurviveParaphrase() {
        let q = MainSearchContext.resolve("깃허브에서 상업적으로 사용할 음악 만드는 AI 찾아줘", toolQuery: "음악 생성 AI").query ?? ""
        XCTAssertTrue(q.contains("GitHub")); XCTAssertTrue(q.contains("라이선스"))
        XCTAssertEqual(MainSearchContext.resolve("깃허브에서 음악 만드는 AI 찾아줘", toolQuery: "GitHub 음악 생성 AI").query, "GitHub 음악 생성 AI")
    }
    func testConcreteModelSubjectKeepsRequestedVenue() {
        XCTAssertEqual(MainSearchContext.resolve("깃허브에서 찾아줘", toolQuery: "음악 만드는 AI").query, "음악 만드는 AI GitHub 공개 저장소")
    }
    func testCommercialFollowupUsesPublicMusicSubjectWithoutLicenseClaim() {
        let q = MainSearchContext.resolveForGuard("그럼 깃허브에서 상업적으로 사용할 수 있는 것 찾아줘", priorUserTurns: ["음악 만드는 AI가 있어?"]).query ?? ""
        XCTAssertTrue(q.contains("음악 만드는 AI")); XCTAssertTrue(q.contains("GitHub")); XCTAssertTrue(q.contains("라이선스 확인"))
    }
    func testRankingFollowupKeepsNearestLeagueNotGenericModelLeague() {
        let history = ["EPL 축구 경기 일정 알려줘", "네"]
        let q = MainSearchContext.resolveForGuard("그럼 순위는?", priorUserTurns: history).query ?? ""
        XCTAssertTrue(q.contains("EPL")); XCTAssertTrue(q.contains("순위")); XCTAssertTrue(MainSearchRequirement.required("그럼 순위는?", priorUserTurns: history))
        XCTAssertTrue(MainSearchContext.resolve("순위는?", toolQuery: "축구 순위", priorUserTurns: history).query?.contains("EPL") == true)
    }
func testRestaurantTypeFollowupStillRequiresAnotherLookup() {
let history = ["내 주변 맛집 추천해줘"]
let query = MainSearchContext.resolveForGuard("일식점으로", priorUserTurns: history).query
XCTAssertNotNil(query)
XCTAssertTrue(query?.contains("일식점") == true)
XCTAssertTrue(MainSearchRequirement.required("일식점으로", priorUserTurns: history))
}
    func testRankingCannotCrossUnrelatedOrPrivateBarrier() {
        for q in ["낚시 채비 알려줘", "내 연락처 찾아줘"] { XCTAssertNil(MainSearchContext.resolveForGuard("순위는?", priorUserTurns: ["EPL 순위 알려줘", q]).query) }
        XCTAssertFalse(MainSearchRequirement.required("순위는?", priorUserTurns: ["내 메일 내용 찾아줘"]))
    }
    func testNewExplicitTopicDoesNotInheritOldCommercialCondition() {
        let q = MainSearchContext.resolve("깃허브에서 영상 만드는 AI 찾아줘", toolQuery: "영상 생성 AI", priorUserTurns: ["상업적 음악 생성 AI 추천해줘"]).query ?? ""
        XCTAssertTrue(q.contains("GitHub")); XCTAssertFalse(q.contains("라이선스")); XCTAssertFalse(q.contains("음악"))
    }
    func testLongAmbiguousCommercialFollowupDoesNotGuess() {
        let result = MainSearchContext.resolveForGuard("그럼 상업적으로 이용할 수 있는 것 중 괜찮은 게 없어?", priorUserTurns: ["음악 만드는 AI가 있어?"])
        XCTAssertNil(result.query); XCTAssertEqual(result.error, "search_subject_required")
    }
    func testGitHubFollowupRestoresNearestUserSubject() {
        let result = MainSearchContext.resolve("깃허브에서 찾아줘", toolQuery: "GitHub", priorUserTurns: ["음악 만드는 AI가 있어?"])
        XCTAssertEqual(result.query, "음악 만드는 AI GitHub 공개 저장소"); XCTAssertNil(result.error)
    }
    func testAlreadyExplicitSubjectIsNotReplacedByOldHistory() {
        let q = "GitHub 음악 만드는 AI 공개 저장소"
        XCTAssertEqual(MainSearchContext.resolve("깃허브에서 찾아줘", toolQuery: q, priorUserTurns: ["낚시 채비 알려줘"]).query, q)
        let new = "GitHub 영상 만드는 AI"
        XCTAssertEqual(MainSearchContext.resolve("깃허브에서 영상 만드는 AI 찾아줘", toolQuery: new, priorUserTurns: ["음악 만드는 AI가 있어?"]).query, new)
    }
    func testGenericSiteWithoutSubjectAsksForSubject() {
        let result = MainSearchContext.resolve("깃허브에서 찾아줘", toolQuery: "GitHub 공개 저장소")
        XCTAssertNil(result.query); XCTAssertEqual(result.error, "search_subject_required")
    }
    func testNewestPersonalTopicStopsHistoryTraversal() {
        for barrier in ["우리 비공개 저장소 코드 봐줘", "내 연락처 찾아줘", "나는 낚시를 좋아해"] {
            let result = MainSearchContext.resolve("깃허브에서 찾아줘", toolQuery: "GitHub", priorUserTurns: ["음악 만드는 AI가 있어?", barrier])
            XCTAssertNil(result.query, barrier); XCTAssertEqual(result.error, "public_query_required", barrier)
        }
    }
    func testNewDeclarativeTopicStopsOldSubjectReuse() {
        XCTAssertEqual(MainSearchContext.resolve("깃허브에서 찾아줘", toolQuery: "GitHub", priorUserTurns: ["음악 만드는 AI가 있어?", "요즘 피곤해"]).error, "search_subject_required")
    }
    func testOnlyFourTurnsCanContributeAndAcknowledgementDoesNotChangeSubject() {
        XCTAssertEqual(MainSearchContext.resolve("깃허브에서 찾아줘", toolQuery: "GitHub", priorUserTurns: ["음악 만드는 AI가 있어?", "네"]).query, "음악 만드는 AI GitHub 공개 저장소")
        XCTAssertNil(MainSearchContext.resolve("깃허브에서 찾아줘", toolQuery: "GitHub", priorUserTurns: ["음악 만드는 AI가 있어?", "네", "응", "그래", "고마워"]).query)
    }
    func testTranscriptAndProposedQueryIndependentlyPassPublicBoundary() {
        for q in ["내 주소", "GitHub 접근 키", "https://localhost/private", "연락 test@example.org", "내 메일 내용 검색해줘"] {
            XCTAssertEqual(MainSearchContext.resolve("깃허브에서 찾아줘", toolQuery: q, priorUserTurns: ["음악 만드는 AI가 있어?"]).error, "public_query_required")
            XCTAssertEqual(MainSearchContext.resolve(q, toolQuery: "GitHub").error, "public_query_required")
        }
    }
    func testDeicticSearchDoesNotInventRepositoryCondition() {
        XCTAssertEqual(MainSearchContext.resolve("그걸 검색해줘", toolQuery: "그거", priorUserTurns: ["음악 만드는 AI가 있어?"]).query, "음악 만드는 AI")
    }
    func testHobbyFollowupKeepsPlaceAcrossAcknowledgementAndFacet() {
        let history = ["동검레저바다낚시터 찾아줘", "좋아요", "거기 어종은?"]
        let q = MainSearchContext.resolveForGuard("그럼 미끼는?", priorUserTurns: history).query ?? ""
        XCTAssertTrue(q.contains("동검레저바다낚시터")); XCTAssertTrue(q.contains("미끼")); XCTAssertTrue(MainSearchRequirement.required("그럼 미끼는?", priorUserTurns: history))
    }
    func testHobbyFollowupCannotCrossNewUnrelatedTopic() {
        for barrier in ["EPL 순위 알려줘", "내 연락처 찾아줘", "요즘 피곤해"] { XCTAssertNil(MainSearchContext.resolveForGuard("어종은?", priorUserTurns: ["동검낚시터 찾아줘", barrier]).query) }
        XCTAssertNil(MainSearchContext.resolveForGuard("물때는?").query)
    }
    func testModelCannotEraseFreshnessDateLeagueOrMusicFunction() {
        for (original, model, retained) in [("지금 EPL 순위 알려줘", "EPL 순위", "지금"), ("2026-10-07 EPL 순위 알려줘", "EPL 순위", "2026-10-07"), ("최근 Node.js 변경 뉴스 찾아줘", "Node.js 변경", "최근"), ("라 리가 순위 알려줘", "축구 순위", "라 리가 순위"), ("깃허브에서 음악 만드는 AI 찾아줘", "공개 AI 저장소", "음악 생성 AI")] {
            XCTAssertTrue(MainSearchContext.resolve(original, toolQuery: model).query?.contains(retained) == true, original)
        }
    }
    func testExpandedQueryMustStillFitPublicBoundary() {
        let model = String(repeating: "a", count: 290)
        XCTAssertEqual(MainSearchContext.resolve("깃허브에서 음악 만드는 AI 찾아줘", toolQuery: model).error, "public_query_required")
        XCTAssertEqual(MainSearchContext.resolve("깃허브에서 찾아줘", toolQuery: "GitHub", priorUserTurns: [String(repeating: "a", count: 301) + "?"]).error, "public_query_required")
    }
    func testLeagueCoverageShapeDoesNotGuessUnspecifiedCompetition() {
        for (q, count) in [("EPL 순위",20), ("K 리그 1 순위",12), ("라 리가 순위",20), ("Bundesliga standings",18), ("세리에 A 순위",20), ("Ligue 1 standings",18)] {
            XCTAssertTrue(PublicSearchLeaguePolicy.footballRanking(q)); XCTAssertEqual(PublicSearchLeaguePolicy.footballLeague(q)?.teams, count)
        }
        XCTAssertTrue(PublicSearchLeaguePolicy.footballRanking("축구 순위")); XCTAssertNil(PublicSearchLeaguePolicy.footballLeague("축구 순위"))
        XCTAssertFalse(PublicSearchLeaguePolicy.footballRanking("EPL 일정"))
    }
}

@MainActor final class MainSearchTurnContextTests: XCTestCase {
    func testSameTurnCorrectionReplacesInOriginalOrder() async {
        let context = MainSearchTurnContext()
        context.confirm(turnID: "1", text: "음악 만드는 AI 있어?"); context.confirm(turnID: "2", text: "낚시 채비 알려줘")
        context.confirm(turnID: "1", text: "음악 생성 AI 찾아줘")
        XCTAssertEqual(context.recent(), ["음악 생성 AI 찾아줘", "낚시 채비 알려줘"])
    }
    func testOldestTurnEvictedAfterFourth() async {
        let context = MainSearchTurnContext()
        for i in 1...5 { context.confirm(turnID: String(i), text: "공개 질문 \(i)") }
        XCTAssertEqual(context.recent(), ["공개 질문 2", "공개 질문 3", "공개 질문 4", "공개 질문 5"])
    }
    func testClearRemovesSubjectAndPrivateBarriers() async {
        let context = MainSearchTurnContext(); context.confirm(turnID: "1", text: "음악 만드는 AI 찾아줘"); context.clear()
        XCTAssertTrue(context.recent().isEmpty)
        XCTAssertNil(MainSearchContext.resolveForGuard("깃허브에서 찾아줘", priorUserTurns: context.recent()).query)
    }
    func testPrivateTopicRemainsLocalBarrier() async {
        let context = MainSearchTurnContext(); context.confirm(turnID: "1", text: "음악 만드는 AI 찾아줘"); context.confirm(turnID: "2", text: "내 메일 내용 찾아줘")
        XCTAssertEqual(context.recent().count, 2)
        XCTAssertEqual(MainSearchContext.resolveForGuard("깃허브에서 찾아줘", priorUserTurns: context.recent()).error, "public_query_required")
    }
    func testBlankIDOrTextCannotEvictOrEraseValidTurn() async {
        let context = MainSearchTurnContext(); context.confirm(turnID: "1", text: "음악 생성 AI 찾아줘")
        context.confirm(turnID: " ", text: "잘못된 발화"); context.confirm(turnID: "1", text: " \n"); context.confirm(turnID: "2", text: "")
        XCTAssertEqual(context.recent(), ["음악 생성 AI 찾아줘"])
    }
    func testStoredTextUsesUTF16LimitWithoutSplittingScalar() async {
        let context = MainSearchTurnContext(); context.confirm(turnID: "1", text: String(repeating: "가", count: 599) + "😀검색")
        XCTAssertEqual(context.recent().first?.utf16.count, 599)
        context.confirm(turnID: "1", text: String(repeating: "😀", count: 400))
        XCTAssertEqual(context.recent().first?.utf16.count, 600); XCTAssertEqual(context.recent().first?.count, 300)
    }
}
