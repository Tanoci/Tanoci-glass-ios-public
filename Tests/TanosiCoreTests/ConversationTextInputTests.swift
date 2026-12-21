import Foundation
import XCTest
@testable import TanosiCore

final class ConversationTextInputTests: XCTestCase {
    private func event(_ type:String,_ values:[String:Any] = [:]) throws -> Data {
        var values=values;values["type"]=type;return try JSONSerialization.data(withJSONObject:values)
    }
    private func ready() throws -> OmniProtocol {
        var p=OmniProtocol(textInput:true)
        _ = try p.receive(event("session.created"));_ = try p.receive(event("session.updated"));return p
    }
    func testExactIntentTrimsWithoutTruncatingOrNormalizingInterior() {
        XCTAssertEqual(ConversationTextInput.normalize("  첫 줄\n\t둘째 줄  "),"첫 줄\n\t둘째 줄")
        XCTAssertNil(ConversationTextInput.normalize(" \t\n "))
        XCTAssertEqual(ConversationTextInput.normalize(String(repeating:"가",count:4000))?.count,4000)
        XCTAssertNil(ConversationTextInput.normalize(String(repeating:"가",count:4001)))
    }
    func testBoundMatchesAndroidUTF16AndRejectsEmbeddedISOControls() {
        XCTAssertNotNil(ConversationTextInput.normalize(String(repeating:"😀",count:2000)))
        XCTAssertNil(ConversationTextInput.normalize(String(repeating:"😀",count:2001)))
        for scalar in [0,1,13,27,127,128,159] {
            XCTAssertNil(ConversationTextInput.normalize("요청"+String(UnicodeScalar(scalar)!)+"삭제"))
        }
    }
    func testComposerConnectsWhenIdleAndSendsInVoiceSession() {
        XCTAssertEqual(ConversationTextInput.action(draft:"질문",foreground:true,active:false,ready:false,reconnecting:false,pending:false),.connect)
        XCTAssertEqual(ConversationTextInput.action(draft:"질문",foreground:true,active:true,ready:true,reconnecting:false,pending:false),.send)
    }
    func testComposerDisablesBackgroundInvalidUnreadyRecoveryAndPending() {
        for v in [(false,"질문",true,false,false),(true,"",true,false,false),(true,"질문",false,false,false),(true,"질문",true,true,false),(true,"질문",true,false,true)] {
            XCTAssertEqual(ConversationTextInput.action(draft:v.1,foreground:v.0,active:true,ready:v.2,reconnecting:v.3,pending:v.4),.disabled)
        }
        XCTAssertEqual(ConversationTextInput.action(draft:"질문",foreground:true,active:true,ready:true,reconnecting:false,pending:false),.send)
    }
    func testNoSubmissionBeforeReady() throws {
        var p=OmniProtocol(textInput:true)
        XCTAssertThrowsError(try p.submitText("질문",itemID:"t"))
    }
    func testTypedSubmissionCreatesOneLiteralItemAndExplicitResponse() throws {
        var p=try ready();let actions=try p.submitText("  낚시 준비물  ",itemID:"t")
        XCTAssertEqual(p.confirmedUserInput?.transcript,"낚시 준비물")
        XCTAssertEqual(p.currentTurnItemID,"t");XCTAssertTrue(p.turnInProgress)
        let messages=actions.compactMap { if case .send(let s)=$0{return s};return nil }
        XCTAssertEqual(messages.count,2)
        let item=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(messages[0].utf8)) as? [String:Any])
        XCTAssertEqual(item["type"] as? String,"conversation.item.create")
        XCTAssertTrue(messages[0].contains("낚시 준비물"));XCTAssertTrue(messages[1].contains("response.create"))
        XCTAssertThrowsError(try p.submitText("다른 질문",itemID:"t2"))
    }
    func testVoiceSessionAcceptsTypedQuestionThenAnotherSpokenTurn() throws {
        var p = OmniProtocol()
        _ = try p.receive(event("session.created"))
        _ = try p.receive(event("session.updated"))
        _ = try p.receive(event("input_audio_buffer.speech_started", ["item_id":"spoken-1"]))
        _ = try p.receive(event("conversation.item.input_audio_transcription.completed", ["item_id":"spoken-1","transcript":"첫 질문"]))
        _ = try p.receive(event("input_audio_buffer.speech_stopped", ["item_id":"spoken-1"]))
        _ = try p.receive(event("response.created", ["response":["id":"answer-1"]]))
        _ = try p.receive(event("response.text.done", ["response_id":"answer-1","text":"첫 답변"]))
        _ = try p.receive(event("response.done", ["response":["id":"answer-1","status":"completed"]]))
        XCTAssertFalse(p.turnInProgress)

        let actions = try p.submitText("입력 질문", itemID:"typed-1")
        let messages = actions.compactMap { if case .send(let text) = $0 { return text }; return nil }
        XCTAssertEqual(messages.count, 3)
        XCTAssertTrue(messages[0].contains("input_audio_buffer.clear"))
        XCTAssertEqual(p.confirmedUserInput?.transcript, "입력 질문")
        XCTAssertEqual(try p.receive(event("input_audio_buffer.speech_started", ["item_id":"stray"])), [])
        XCTAssertEqual(try p.receive(event("conversation.item.input_audio_transcription.completed", ["item_id":"stray","transcript":"잡음"])), [])
        _ = try p.receive(event("response.created", ["response":["id":"answer-2"]]))
        _ = try p.receive(event("response.text.done", ["response_id":"answer-2","text":"입력 답변"]))
        _ = try p.receive(event("response.done", ["response":["id":"answer-2","status":"completed"]]))
        XCTAssertFalse(p.turnInProgress)
        XCTAssertEqual(try p.receive(event("input_audio_buffer.speech_started", ["item_id":"spoken-2"])), [.interruptOutput, .speechStarted])
    }
    func testMalformedInputDoesNotConsumeTurn() throws {
        var p=try ready()
        XCTAssertThrowsError(try p.submitText("질문\0삭제",itemID:"t"))
        XCTAssertThrowsError(try p.submitText("질문",itemID:""))
        XCTAssertFalse(p.turnInProgress)
        XCTAssertNoThrow(try p.submitText("정상 질문",itemID:"t"))
    }
    func testProviderASRCannotReplaceTypedAuthorityOrInterruptAnswer() throws {
        var p=try ready();_ = try p.submitText("낚시 준비물",itemID:"t")
        _ = try p.receive(event("response.created",["response":["id":"r"]]))
        for type in ["input_audio_buffer.speech_started","input_audio_buffer.speech_stopped","conversation.item.input_audio_transcription.completed","conversation.item.input_audio_transcription.failed"] {
            XCTAssertEqual(try p.receive(event(type,["item_id":"t","transcript":"다른 요청"])),[])
        }
        XCTAssertEqual(p.confirmedUserInput?.transcript,"낚시 준비물")
        XCTAssertEqual(try p.receive(event("response.text.done",["response_id":"r","text":"준비물입니다."])),[.outputText(id:"r",text:"준비물입니다.")])
    }
    func testUnsolicitedResponseCannotStartTextTurn() throws {
        var p=try ready()
        XCTAssertEqual(try p.receive(event("response.created",["response":["id":"r"]])),[])
        XCTAssertEqual(try p.receive(event("response.text.delta",["response_id":"r","delta":"임의 응답"])),[])
        XCTAssertFalse(p.turnInProgress)
    }
    func testCompletedTextTurnRetainsHistoryAndAllowsExplicitNextQuestion() throws {
        var p=try ready();_ = try p.submitText("낚시 준비물",itemID:"t")
        _ = try p.receive(event("response.created",["response":["id":"r"]]))
        _ = try p.receive(event("response.text.done",["response_id":"r","text":"낚싯대입니다."]))
        _ = try p.receive(event("response.done",["response":["id":"r","status":"completed"]]))
        XCTAssertFalse(p.turnInProgress);XCTAssertEqual(p.completedTurn?.input.transcript,"낚시 준비물")
        XCTAssertNoThrow(try p.submitText("초보자 팁",itemID:"t2"))
    }
    @MainActor func testTextTurnIsSavedThroughExistingConversationMemory() async throws {
        let repository=ConversationMemoryRepositoryFixture()
        let saved=ConversationMemory(repository:repository);_ = try await saved.begin(preview:false)
        var p=try ready()
        let actions=try p.submitText("낚시 준비물",itemID:"t")
        saved.receive(actions,from:p,playbackBusy:false,communicationPending:false)
        for packet in [try event("response.created",["response":["id":"r"]]),
                       try event("response.text.done",["response_id":"r","text":"낚싯대를 준비하세요."]),
                       try event("response.done",["response":["id":"r","status":"completed"]])] {
            let result=try p.receive(packet);saved.receive(result,from:p,playbackBusy:false,communicationPending:false)
        }
        saved.poll(playbackBusy:false)
        for _ in 0..<200 where repository.records.isEmpty { try await Task.sleep(nanoseconds:1_000_000) }
        XCTAssertEqual(repository.records.count,1);XCTAssertEqual(repository.records.first?.transcript,"낚시 준비물")
        XCTAssertEqual(repository.records.first?.summary,"낚싯대를 준비하세요.")
    }
    @MainActor func testTextWeatherDateFollowupInheritsCompletedCity() async throws {
        let context=WeatherConversationContext();var p=try ready()
        let first=try p.submitText("도쿄 날씨",itemID:"city");context.receive(first,from:p,playbackBusy:false)
        for packet in [try event("response.created",["response":["id":"r"]]),
                       try event("response.text.done",["response_id":"r","text":"도쿄는 맑아요."]),
                       try event("response.done",["response":["id":"r","status":"completed"]])] {
            let result=try p.receive(packet);context.receive(result,from:p,playbackBusy:false)
        }
        let second=try p.submitText("그럼 내일은?",itemID:"next");context.receive(second,from:p,playbackBusy:false)
        XCTAssertEqual(context.question(for:try XCTUnwrap(p.confirmedUserInput)),"도쿄 날씨 그럼 내일은?")
    }
}

final class ConversationNavigationRequestTests: XCTestCase {
    func testPromisedDestinationRequiresNamedCompletedGuidance() {
        XCTAssertEqual(ConversationNavigationRequest.promisedDestination(in: "부산동 체육관으로 안내해 드릴게요."), "부산동 체육관")
        XCTAssertEqual(ConversationNavigationRequest.promisedDestination(in: "이호갈비탕앤면옥으로 안내를 시작할게요."), "이호갈비탕앤면옥")
        XCTAssertEqual(ConversationNavigationRequest.promisedDestination(in: "남양주 가온리슈빌로 가는 길을 안내해 드릴게요."), "남양주 가온리슈빌")
XCTAssertEqual(ConversationNavigationRequest.promisedDestination(in: "신선루로 길을 안내해 드릴게요."), "신선루")
XCTAssertTrue(ConversationNavigationRequest.promisesGuidanceStart("네, 안내를 시작합니다."))
XCTAssertFalse(ConversationNavigationRequest.promisesGuidanceStart("길 안내를 시작할까요?"))
        XCTAssertEqual(ConversationNavigationRequest.promisedDestination(in: "남양주 가온리슈빌로 가는 길 안내를 시작하겠습니다."), "남양주 가온리슈빌")
        XCTAssertEqual(ConversationNavigationRequest.promisedDestination(in: "네, 남양주 가온리슈빌로 가는 길 안내를 시작하겠습니다."), "남양주 가온리슈빌")
        XCTAssertEqual(ConversationNavigationRequest.promisedDestination(in: "네, 재호갈비탕으로 길 안내를 시작합니다."), "재호갈비탕")
        XCTAssertEqual(ConversationNavigationRequest.promisedDestination(in: "재호갈비탕으로 길 안내 시작합니다."), "재호갈비탕")
        XCTAssertNil(ConversationNavigationRequest.promisedDestination(in: "남양주 가온리슈빌은 경춘로 364에 있어요. 지금 바로 거기로 안내해 드릴게요."))
        XCTAssertNil(ConversationNavigationRequest.promisedDestination(in: "안내해 드릴게요."))
        XCTAssertNil(ConversationNavigationRequest.promisedDestination(in: "부산동 체육관을 찾았어요."))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("시작해 안내"))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("시작"))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("다시 안내해줘"))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("안내해"))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("그럼 거기로 안내해"))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("길 안내해줘"))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("안내해 가자"))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("길 안내 부탁해"))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("안내 좀 해줘"))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("길찾기 해줘"))
        XCTAssertTrue(ConversationNavigationRequest.isGuidanceFollowUp("안내를 시작해"))
        XCTAssertFalse(ConversationNavigationRequest.isGuidanceFollowUp("번역 시작"))
    }
    func testAddressAndPlaceNameResolveOnlyAtMatchingRoadAddress() {
        let requested = "경춘로 364번지 가온리슈빌 오피스텔"
        XCTAssertEqual(ConversationNavigationRequest.destinationSearchQueries(requested),
                       [requested, "가온리슈빌 오피스텔", "경춘로 364번지"])
        let correct = PlaceCandidate(id: "1", name: "가온리슈빌 오피스텔",
                                     address: "경기도 남양주시 경춘로 364", latitude: 37.6, longitude: 127.1)
        let wrongRoad = PlaceCandidate(id: "2", name: "가온리슈빌 오피스텔",
                                       address: "경기도 남양주시 경춘로 366", latitude: 37.6, longitude: 127.2)
        let wrongNumber = PlaceCandidate(id: "3", name: "가온리슈빌 오피스텔",
                                         address: "경기도 남양주시 경춘로 3640", latitude: 37.6, longitude: 127.3)
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations(requested, in: [correct, wrongRoad, wrongNumber]), [correct])
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("가온리슈빌 오피스텔", in: [correct]), [correct])
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations(requested, in: [correct, correct]).count, 2)
    }
    func testRegionAndPlaceNameRequireMatchingAddress() {
        XCTAssertEqual(ConversationNavigationRequest.destinationSearchQueries("남양주 가온리슈빌"), ["남양주 가온리슈빌", "가온리슈빌", "남양주 리슈빌"])
        XCTAssertEqual(ConversationNavigationRequest.destinationSearchQueries("가온리슈빌 남양주"), ["가온리슈빌 남양주", "가온리슈빌", "남양주 리슈빌"])
        XCTAssertEqual(ConversationNavigationRequest.mentionedRoadAddresses(for: "남양주 가온리슈빌", in: ["가운 리슈빌 오피스텔은 다산동 경춘로 364에 있어요."]), ["경춘로 364"])
        let correct = PlaceCandidate(id: "1", name: "가온리슈빌 오피스텔", address: "경기도 남양주시 경춘로 364", latitude: 37.6, longitude: 127.1)
        let otherRegion = PlaceCandidate(id: "2", name: "가온리슈빌 오피스텔", address: "경기도 고양시 중앙로 20", latitude: 37.7, longitude: 126.9)
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("남양주 가온리슈빌", in: [correct, otherRegion]), [correct])
        let spokenName = PlaceCandidate(id: "3", name: "가운리슈빌 오피스텔", address: "경기도 남양주시 경춘로 364", latitude: 37.6, longitude: 127.1)
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("가온리슈빌 남양주", in: [spokenName, otherRegion]), [spokenName])
        let wrongNumber = PlaceCandidate(id: "4", name: "가운리슈빌 오피스텔", address: "경기도 남양주시 경춘로 3640", latitude: 37.6, longitude: 127.2)
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("남양주 가온리슈빌", in: [spokenName, wrongNumber], requiredRoad: "경춘로 364"), [spokenName])
        XCTAssertFalse(ConversationNavigationRequest.exactNameMatches("남양주 가온리슈빌", place: spokenName))
        XCTAssertTrue(ConversationNavigationRequest.exactNameMatches("남양주 가온리슈빌", place: correct))
    }
    func testPlaceSearchCanRecoverOneVoiceRecognitionTypoForConfirmation() {
        let actual = PlaceCandidate(id: "place", name: "성북동비양도 다산점",
                                   address: "경기 남양주시 다산순환로 20", latitude: 37.6, longitude: 127.1)
        let unrelated = PlaceCandidate(id: "other", name: "전혀 다른 다산점",
                                        address: "경기 남양주시 다산순환로 22", latitude: 37.6, longitude: 127.2)

        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("성북동비양토 다산점", in: [actual]), [actual])
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("성북동비양토 다산점", in: [actual, unrelated]), [actual])
    }
    func testDistrictAndBranchSearchKeepsVerifiedKakaoPlace() {
        let dasan = PlaceCandidate(id: "dasan", name: "샤브올데이 다산신도시점",
                                   address: "경기 남양주시 다산순환로 20", latitude: 37.6, longitude: 127.1)
        let other = PlaceCandidate(id: "other", name: "샤브올데이 별내점",
                                   address: "경기 남양주시 별내동 1", latitude: 37.7, longitude: 127.2)
        XCTAssertEqual(ConversationNavigationRequest.destinationSearchQueries("다산동 샤브올데이").first, "다산동 샤브올데이")
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("다산동 샤브올데이", in: [dasan, other]), [dasan])
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("샤브올데이 다산신도시점", in: [dasan, other]), [dasan])
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("샤브올데", in: [dasan, other]), [dasan, other])
        XCTAssertEqual(ConversationNavigationRequest.contextualDestination("다산신도시 점", previous: "다산동 샤브올데이"), "샤브올데이 다산신도시 점")
        XCTAssertEqual(ConversationNavigationRequest.destinationQuery("안내해줘 다산신도시 점으로"), "다산신도시 점")
    }
    func testGuidanceSearchOffersMapResultsWhenNameIsNotExact() {
        let branch = PlaceCandidate(id: "branch", name: "신선루 다산점", address: "남양주시 다산동",
                                    latitude: 37.6, longitude: 127.1)
        let other = PlaceCandidate(id: "other", name: "신선루 별내점", address: "남양주시 별내동",
                                   latitude: 37.7, longitude: 127.2)
        let candidates = ConversationNavigationRequest.guidanceSearchCandidates("신선루", in: [branch, other])
        XCTAssertFalse(candidates.matched)
        XCTAssertEqual(candidates.places.map(\.id), [branch.id, other.id])
    }
    func testNearbyFoodIntentAndNearestSameName() throws {
        XCTAssertEqual(ConversationNavigationRequest.nearbyFoodSearchQuery("내 주변 맛집 찾아줘"), "맛집")
        XCTAssertNil(ConversationNavigationRequest.nearbyFoodSearchQuery("내 주변 맛집 추천하지 마"))
        XCTAssertTrue(ConversationNavigationRequest.hasExplicitLocation("남양주 다산점"))
        XCTAssertFalse(ConversationNavigationRequest.hasExplicitLocation("대성각"))
        XCTAssertNil(ConversationNavigationRequest.nearbyFoodSearchQuery("대성각으로 안내해"))
        let origin = try NavigationPoint(latitude: 37.6, longitude: 127.1)
        let far = PlaceCandidate(id: "far", name: "대성각", address: "서울 강남구", latitude: 37.5, longitude: 127.0)
        let near = PlaceCandidate(id: "near", name: "대성각 다산점", address: "경기 남양주시", latitude: 37.6001, longitude: 127.1001)
        XCTAssertEqual(ConversationNavigationRequest.nearestMatchingDestination("대성각", in: [far, near], from: origin), near)
        XCTAssertNil(ConversationNavigationRequest.nearestMatchingDestination("다른 상호", in: [far, near], from: origin))
    }

    func testNamedPlaceSelectionSurvivesGuidanceFollowUp() {
        XCTAssertEqual(ConversationNavigationRequest.destinationForGuidance(
            "도원반점 가자", priorUserQuestions: ["다산점 중식점"]), "도원반점")
        XCTAssertEqual(ConversationNavigationRequest.destinationForGuidance(
            "시작해", priorUserQuestions: ["다산점 중식점", "도원반점 가자"]), "도원반점")
    }

    func testGuidanceSearchPrefersUniqueExactBusinessName() {
        let exact = PlaceCandidate(id: "exact", name: "도원반점", address: "경기 남양주시 다산로 1", latitude: 37.6, longitude: 127.1)
        let branch = PlaceCandidate(id: "branch", name: "도원반점 다산점", address: "경기 남양주시 다산로 2", latitude: 37.6, longitude: 127.2)
        let candidates = ConversationNavigationRequest.guidanceSearchCandidates("도원반점", in: [branch, exact])
        XCTAssertTrue(candidates.matched)
        XCTAssertEqual(candidates.places, [exact])
        XCTAssertEqual(ConversationNavigationRequest.guidanceSearchCandidates("도원반점", in: [exact, exact]).places.count, 2)
    }

    func testPlaceSearchAndDirectionsOpenExistingSearch() {
        XCTAssertTrue(ConversationNavigationRequest.isGenericPlaceCategory("중식점"))
        XCTAssertTrue(ConversationNavigationRequest.isGenericPlaceCategory("일식점"))
        XCTAssertEqual(ConversationNavigationRequest.genericCategoryQuery("중식점"), "중식")
        let chinese = PlaceCandidate(id: "chinese", name: "청화루", address: "남양주시", latitude: 37.6, longitude: 127.1, category: "음식점 > 중식")
        let japanese = PlaceCandidate(id: "japanese", name: "하루", address: "남양주시", latitude: 37.6, longitude: 127.1, category: "음식점 > 일식")
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("중식점", in: [chinese, japanese]).map(\.id), ["chinese"])
        XCTAssertEqual(ConversationNavigationRequest.matchingDestinations("맛집", in: [chinese, japanese]).count, 2)
        XCTAssertTrue(ConversationNavigationRequest.isGenericPlaceCategory("치킨집"))
        XCTAssertFalse(ConversationNavigationRequest.isGenericPlaceCategory("딩딩 테라타워"))
        XCTAssertEqual(ConversationNavigationRequest.destinationQuery("남양주 가온리슈빌로 길 안내해"), "남양주 가온리슈빌")
        XCTAssertEqual(ConversationNavigationRequest.destinationQuery("남양주 가온리슈빌 안내해"), "남양주 가온리슈빌")
        XCTAssertNil(ConversationNavigationRequest.destinationQuery("안내시작"))
        XCTAssertNil(ConversationNavigationRequest.destinationQuery("다시 안내해줘"))
        XCTAssertEqual(ConversationNavigationRequest.destinationForGuidance("다시 안내해줘", priorUserQuestions: ["남양주 가온리슈빌로 길 안내해"]), "남양주 가온리슈빌")
        XCTAssertNil(ConversationNavigationRequest.destinationForGuidance("다시 안내해줘", priorUserQuestions: []))
        XCTAssertEqual(ConversationNavigationRequest.destinationForGuidance(
            "거기로 안내해", priorUserQuestions: ["그 중식점으로 안내해"],
            latestAssistantAnswer: "딩딩테라타워가 350m에 있어요."), "딩딩테라타워")
        XCTAssertEqual(ConversationNavigationRequest.destinationForGuidance(
            "거기로 안내해", priorUserQuestions: ["그 중식점으로 안내해"],
            latestAssistantAnswer: "딩딩테라타워가 몇m 에 있어요?"), "딩딩테라타워")
        XCTAssertEqual(ConversationNavigationRequest.destinationQuery("남양주 가온리슈빌 안내해줘"), "남양주 가온리슈빌")
        XCTAssertEqual(ConversationNavigationRequest.destinationForGuidance("시작해", priorUserQuestions: ["남양주 가온리슈빌로 길 안내해"]), "남양주 가온리슈빌")
        XCTAssertNil(ConversationNavigationRequest.destinationForGuidance("시작해", priorUserQuestions: []))
        XCTAssertNil(ConversationNavigationRequest.destinationQuery("중국집 찾아줘"))
        XCTAssertNil(ConversationNavigationRequest.destinationQuery("주변 맘스터치 찾아줘"))
        XCTAssertNil(ConversationNavigationRequest.destinationQuery("스타벅스 찾아줘"))
        XCTAssertNil(ConversationNavigationRequest.destinationForGuidance("다시 안내해줘", priorUserQuestions: ["주변 맘스터치 안내해"]))
        XCTAssertEqual(ConversationNavigationRequest.nearbyGuidanceTarget("주변 맘스터치 안내해"), "맘스터치")
        XCTAssertEqual(ConversationNavigationRequest.nearbyGuidanceTarget("근처 맘스터치로 길 안내해줘"), "맘스터치")
        XCTAssertEqual(ConversationNavigationRequest.nearbyGuidanceTarget("가까운 맘스터치로 안내 시작해"), "맘스터치")
        XCTAssertNil(ConversationNavigationRequest.nearbyGuidanceTarget("주변 맘스터치 찾아줘"))
        XCTAssertEqual(ConversationNavigationRequest.nearestGuidanceFollowUpTarget(
            "가까운곳으로 안내 시작해", priorUserQuestions: ["주변 맘스터치 찾아줘"]), "맘스터치")
        XCTAssertNil(ConversationNavigationRequest.nearestGuidanceFollowUpTarget(
            "가까운곳으로 안내 시작해", priorUserQuestions: []))
        XCTAssertEqual(ConversationPlaceContext.plan("주변 맘스터치 안내해").scope, .currentLocation)
        XCTAssertEqual(ConversationPlaceContext.plan("주변 맘스터치 찾아줘").query, "맘스터치")
        XCTAssertEqual(ConversationPlaceContext.plan("주변 맘스터치 찾아줘").scope, .currentLocation)
        XCTAssertEqual(ConversationPlaceContext.plan("남양주 다산동 주변 맘스터치 찾아줘").query, "맘스터치")
        XCTAssertEqual(MainSearchPolicy.route("주변 맘스터치 찾아줘"), .local)
        XCTAssertEqual(MainSearchPolicy.route("주변 맘스터치 안내해"), .local)
        XCTAssertEqual(MainSearchPolicy.route("남양주 다산동 주변 맘스터치 찾아줘"), .local)
        XCTAssertNotEqual(MainSearchPolicy.route("주변 뉴스 찾아줘"), .local)
        XCTAssertEqual(ConversationNavigationRequest.destinationQuery("서울역 길 안내해줘"), "서울역")
        XCTAssertEqual(ConversationNavigationRequest.destinationQuery("서울역 길 안내해줘?"), "서울역")
        XCTAssertNil(ConversationNavigationRequest.destinationQuery("길 안내해줘"))
    }

    func testNearbyGuidanceUsesNearestVerifiedPlace() {
        let far = RegisteredPlaceEvidence(id: RegisteredPlaceEvidencePolicy.id(name: "맘스터치 먼점", address: "서울 먼곳"), name: "맘스터치 먼점", category: "음식점",
                                          address: "서울 먼곳", distanceMetres: 1_200, retrievedAtMS: 1_000,
                                          latitude: 37.6, longitude: 127.1)
        let near = RegisteredPlaceEvidence(id: RegisteredPlaceEvidencePolicy.id(name: "맘스터치 가까운점", address: "서울 가까운곳"), name: "맘스터치 가까운점", category: "음식점",
                                           address: "서울 가까운곳", distanceMetres: 200, retrievedAtMS: 1_000,
                                           latitude: 37.61, longitude: 127.11)
        let other = RegisteredPlaceEvidence(id: RegisteredPlaceEvidencePolicy.id(name: "다른 가게", address: "서울 기타"), name: "다른 가게", category: "음식점",
                                            address: "서울 기타", distanceMetres: 50, retrievedAtMS: 1_000,
                                            latitude: 37.62, longitude: 127.12)
        let places = ConversationNavigationPlaces(sessionID: "session", places: [far, other, near])
        XCTAssertEqual(ConversationNavigationRequest.nearestNearbyGuidancePlace(
            target: "맘스터치", places: places, nowMS: 1_500)?.id, near.id)
        XCTAssertNil(ConversationNavigationRequest.nearestNearbyGuidancePlace(
            target: "맘스터치", places: places, nowMS: 301_001))
    }

func testGuidanceChoicesOnlyIncludeFreshNavigablePlaces() {
    func place(_ name: String, time: Int64, latitude: Double?) -> RegisteredPlaceEvidence {
        RegisteredPlaceEvidence(
            id: RegisteredPlaceEvidencePolicy.id(name: name, address: "남양주시 다산동 62"),
            name: name, category: "restaurant", address: "남양주시 다산동 62",
            retrievedAtMS: time, latitude: latitude, longitude: 127.1)
    }
    let first = place("이호갈비탕앤면옥", time: 301_500, latitude: 37.6)
    let second = place("보리곡간", time: 301_500, latitude: 37.7)
    let stale = place("오래된 장소", time: 1_000, latitude: 37.8)
    let noCoordinate = place("좌표 없는 장소", time: 301_500, latitude: nil)
    let places = ConversationNavigationPlaces(sessionID: "session", places: [first, second, stale, noCoordinate])
    XCTAssertEqual(ConversationNavigationRequest.guidanceChoices(places, nowMS: 302_000).map(\.id), [first.id, second.id])
    XCTAssertTrue(ConversationNavigationRequest.guidanceChoices(places, nowMS: 601_501).isEmpty)
}
func testGuidanceUsesOnlyOneFreshConfirmedPlace() {
        func place(_ name: String) -> RegisteredPlaceEvidence {
            let address = "남양주시 다산동 62"
            return RegisteredPlaceEvidence(
                id: RegisteredPlaceEvidencePolicy.id(name: name, address: address),
                name: name, category: "restaurant", address: address,
                retrievedAtMS: 1_000, latitude: 37.6, longitude: 127.1)
        }
        let target = place("이호갈비탕앤면옥")
        let other = place("보리곡간")
        let places = ConversationNavigationPlaces(sessionID: "session", places: [target, other])
        XCTAssertEqual(ConversationNavigationRequest.confirmedPlace(
            for: "안내해줘", replies: ["이호갈비탕앤면옥은 다산동에 있어요."],
            places: places, nowMS: 1_500)?.id, target.id)
        XCTAssertEqual(ConversationNavigationRequest.confirmedPlace(
            for: "시작해", replies: ["이호갈비탕앤면옥은 다산동에 있어요.", "선택한 장소로 길 안내를 시작할까요?"],
            places: places, nowMS: 1_500)?.id, target.id)
        XCTAssertEqual(ConversationNavigationRequest.confirmedPlace(
            for: "가자", replies: ["이호 갈비탕앤면옥의 위치를 확인하고 있어요."],
            places: places, nowMS: 1_500)?.id, target.id)
        XCTAssertNil(ConversationNavigationRequest.confirmedPlace(
            for: "시작해", replies: ["두 곳 모두 추천해요."],
            places: places, nowMS: 1_500))
        XCTAssertNil(ConversationNavigationRequest.confirmedPlace(
            for: "안내해줘", replies: ["두 곳 모두 추천해요."],
            places: places, nowMS: 1_500))
        XCTAssertNil(ConversationNavigationRequest.confirmedPlace(
            for: "안내해줘", replies: ["이호갈비탕앤면옥"],
            places: places, nowMS: 301_001))
    }

    func testSelectionKeepsEarlierPlaceSearchWhenReferenceIsAmbiguous() {
        XCTAssertEqual(ConversationNavigationRequest.destinationQuery("거기로 해줘", previousPlaceQuery: "중국집"), "중국집")
        XCTAssertEqual(ConversationNavigationRequest.destinationQuery("2번으로 해줘", previousPlaceQuery: "중국집"), "중국집")
        XCTAssertNil(ConversationNavigationRequest.destinationQuery("음악 찾아줘"))
        XCTAssertNil(ConversationNavigationRequest.destinationQuery("거기로 해줘"))
    }
}
