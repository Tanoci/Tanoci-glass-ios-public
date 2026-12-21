import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainNavigatePlaceTests: XCTestCase {
    private let now: Int64 = 1_000_000
    private func row(time: Int64 = 1_000_000, coordinates: Bool = true) -> RegisteredPlaceEvidence {
        .init(id:RegisteredPlaceEvidencePolicy.id(name:"시험 카페",address:"서울 강남구 시험로 1"),name:"시험 카페",category:"음식점 > 카페",
              address:"서울 강남구 시험로 1",retrievedAtMS:time,latitude:coordinates ? 37.501 : nil,longitude:coordinates ? 127.101 : nil)
    }
    private func event(_ type: String, _ fields: [String:Any] = [:]) throws -> Data {
        var value = fields; value["type"] = type; return try JSONSerialization.data(withJSONObject:value)
    }
    private func confirmed(_ text: String = "거기로 길 안내해 줘", context: MainPublicSearchConversation, id: String = "u") throws -> OmniToolInput {
        var machine = OmniProtocol()
        for bytes in [try event("session.created"),try event("session.updated"),try event("input_audio_buffer.speech_started",["item_id":id]),
            try event("conversation.item.input_audio_transcription.completed",["item_id":id,"transcript":text])] {
            _ = try machine.receive(bytes); context.receive(from:machine)
        }
        return .init(itemID:id,transcript:text)
    }
    private func call(_ id: String, callID: String = "c") throws -> OmniToolCall {
        .init(responseID:"r",callID:callID,name:"navigate_place",arguments:try OmniProtocol.json(["place_id":id]))
    }
    private func json(_ outputs: [OmniToolOutput]) throws -> [String:Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with:Data(XCTUnwrap(outputs.first).json.utf8)) as? [String:Any])
    }
    private func prepared(_ place: PlaceCandidate = NavigationFixtures.place, mode: TravelMode = .walk) throws -> ConversationWalkingStart {
        .init(id:UUID(),destination:place,origin:try .init(latitude:37.5,longitude:127.1),route:try NavigationFixtures.routes(mode)[0])
    }
    func testNavigationAdmissionRequiresUniqueSameSessionFreshRegistration() async throws {
        let place = row(), snapshot = ConversationNavigationPlaces(sessionID:"s",places:[place])
        XCTAssertNotNil(MainNavigationEvidenceAdmission.place(snapshot,sessionID:"s",placeID:place.id,nowMS:now+300_000))
        for value in [now-1,now+300_001,Int64.max] { XCTAssertNil(MainNavigationEvidenceAdmission.place(snapshot,sessionID:"s",placeID:place.id,nowMS:value)) }
        XCTAssertNil(MainNavigationEvidenceAdmission.place(snapshot,sessionID:"other",placeID:place.id,nowMS:now))
        XCTAssertNil(MainNavigationEvidenceAdmission.place(snapshot,sessionID:"s",placeID:"invented",nowMS:now))
        XCTAssertNil(MainNavigationEvidenceAdmission.place(.init(sessionID:"s",places:[place,place]),sessionID:"s",placeID:place.id,nowMS:now))
        var invalid = place; invalid.id = "fake"
        XCTAssertNil(MainNavigationEvidenceAdmission.place(.init(sessionID:"s",places:[invalid]),sessionID:"s",placeID:invalid.id,nowMS:now))
    }
    func testNavigationIntentRequiresActionAndRejectsQuotedNegatedOrMenuRequests() async {
        for text in ["거기로 길 안내해 줘","여기로 가 주세요","첫 번째로 가자","시험 카페로 데려다 줘","안내해","안내 시작","안내 시작해","안내 시작해 위치 파악해서","길안내 시작해줘","서울역까지 가줘","서울역 가줘","그곳으로 출발","네비 켜줘","가줘","출발해줘"] { XCTAssertTrue(MainNavigatePlaceTools.explicitNavigation(text),text) }
        for text in ["시험 카페","길 안내하지 마","길 안내 취소","길 안내 메뉴 열어줘","길 안내해 줘를 영어로 번역해줘","'거기로 가자'라는 예문","가는 방법 알려줘","길 안내해줘?","안내가 뭐야","길 안내 설명해줘","어디로 가줘"] { XCTAssertFalse(MainNavigatePlaceTools.explicitNavigation(text),text) }
    }
    func testOverseasGoogleSearchUsesGlobalCategoryTermsWithoutRewritingNamedPlaces() {
        XCTAssertEqual(MainMapPlaceTools.googleCategoryQueries(for: "내 주변 맛집"), ["restaurants", "food"])
        XCTAssertEqual(MainMapPlaceTools.googleCategoryQueries(for: "카페"), ["cafes", "coffee shops"])
        XCTAssertEqual(MainMapPlaceTools.googleCategoryQueries(for: "카페 찾아줘"), ["cafes", "coffee shops"])
        XCTAssertEqual(MainMapPlaceTools.googleCategoryQueries(for: "pharmacy"), ["pharmacies"])
        XCTAssertEqual(MainMapPlaceTools.googleCategoryQueries(for: "Cafe Giang"), ["Cafe Giang"])
        XCTAssertEqual(MainMapPlaceTools.googleCategoryQueries(for: "Lầu Hít"), ["Lầu Hít"])
        XCTAssertEqual(MainMapPlaceTools.googleCategoryQueries(for: nil), ["nearby"])
        XCTAssertEqual(MainMapPlaceTools.googleCategoryQueries(for: "주변 건물"), ["nearby"])
    }
    func testNavigationToolDeclaresExactReceiptAndUsesOnlyRegisteredCoordinates() async throws {
        let context = MainPublicSearchConversation(), input = try confirmed(context:context), place = row(); var received: PlaceCandidate?
        let tool = try MainNavigatePlaceTools(conversation:context,available:{true},places:{ .init(sessionID:context.sessionID,places:[place]) },
            start:{ received = $0; return .init(destination:$0.name,confirmed:true) },cancel:{},now:{self.now})
        XCTAssertEqual(tool.configuration.names,["navigate_place"]); XCTAssertEqual(tool.configuration.receiptToolNames,["navigate_place"])
        let result = try json(await tool.execute(calls:[call(place.id)],input:input))
        XCTAssertEqual(received?.latitude,place.latitude); XCTAssertEqual(received?.address,place.displayAddress)
        XCTAssertEqual(result["guidance_started"] as? Bool,true); XCTAssertEqual(result["start_requested"] as? Bool,true)
        XCTAssertNil(result["latitude"]); XCTAssertNil(result["address"])
    }
    func testNavigationMalformedArgumentsNeverPrepareRoute() async throws {
        let context = MainPublicSearchConversation(), input = try confirmed(context:context); var starts = 0
        let tool = try MainNavigatePlaceTools(conversation:context,available:{true},places:{nil},start:{ _ in starts += 1; return .init(failure:.preparationFailed) },cancel:{})
        for args in ["{}","{\"place_id\":null}","{\"place_id\":\"x\",\"query\":\"y\"}","{\"place_id\":\"x\",\"place_id\":\"y\"}"] {
            let result = try json(await tool.execute(calls:[.init(responseID:"r",callID:UUID().uuidString,name:"navigate_place",arguments:args)],input:input))
            XCTAssertEqual(result["error"] as? String,"invalid_arguments")
        }
        XCTAssertEqual(starts,0)
    }
    func testNavigationExpiredOtherSessionAndUnregisteredDestinationsNeverStart() async throws {
        let context = MainPublicSearchConversation(), input = try confirmed(context:context); var starts = 0
        for (session,place,id) in [(context.sessionID,row(time:now-300_001),row().id),("other",row(),row().id),(context.sessionID,row(),"fake")] {
            let tool = try MainNavigatePlaceTools(conversation:context,available:{true},places:{ .init(sessionID:session,places:[place]) },start:{ _ in starts += 1; return .init(failure:.preparationFailed) },cancel:{},now:{self.now})
            let result = try json(await tool.execute(calls:[call(id)],input:input)); XCTAssertEqual(result["error"] as? String,"destination_not_in_current_results")
        }
        XCTAssertEqual(starts,0)
    }
    func testNamedDestinationOpensMapSheetWithoutStartingGuidance() async throws {
        let context = MainPublicSearchConversation()
        let input = try confirmed("남양주 다산점 샤브올데이로 안내해", context: context)
        var searched: String?, starts = 0
        let tool = try MainNavigatePlaceTools(conversation: context, available: { true }, places: { nil },
            start: { _ in starts += 1; return .init(failure: .preparationFailed) }, cancel: {},
            openMapPlace: { name, _ in searched = name; return "샤브올데이 다산점" })
        let call = OmniToolCall(responseID: "r", callID: "c", name: "navigate_place",
            arguments: try OmniProtocol.json(["place_name": "남양주 다산점 샤브올데이"]))
        let result = try json(await tool.execute(calls: [call], input: input))
        XCTAssertNotNil(searched)
        XCTAssertEqual(result["destination"] as? String, "샤브올데이 다산점")
        XCTAssertEqual(result["guidance_started"] as? Bool, false)
        XCTAssertEqual(starts, 0)
    }
    func testShortRestaurantNameCanReachMapSearchWithoutRecentPlaceID() async throws {
        let context = MainPublicSearchConversation()
        let input = try confirmed("다산각으로 안내해", context: context)
        var searched: String?, starts = 0
        let tool = try MainNavigatePlaceTools(conversation: context, available: { true }, places: { nil },
            start: { _ in starts += 1; return .init(failure: .preparationFailed) }, cancel: {},
            openMapPlace: { name, _ in searched = name; return "다산각" })
        let call = OmniToolCall(responseID: "r", callID: "short-name", name: "navigate_place",
            arguments: try OmniProtocol.json(["place_name": "다산각"]))
        let result = try json(await tool.execute(calls: [call], input: input))
        XCTAssertEqual(searched, "다산각")
        XCTAssertEqual(result["guidance_started"] as? Bool, false)
        XCTAssertEqual(starts, 0)
    }
    func testGeneralChatRequiresNavigationToolForGuidanceFollowUp() {
        XCTAssertEqual(MainToolEvidence.required("다산각으로 안내해 그럼",
            declared: ["public_search", "navigate_place"]), "navigate_place")
        XCTAssertEqual(MainToolEvidence.required("안내해",
            declared: ["public_search", "navigate_place"]), "navigate_place")
    }
    func testPlaceNamedInLatestAnswerCanReachMapSearch() async throws {
        let context = MainPublicSearchConversation()
        let first = try confirmed("중식점 찾아줘", context: context)
        context.receive(completed: .init(responseID: "r1", input: first,
            answer: "다산각은 남양주시 다산동에 있는 중식점입니다. 어디로 안내해 드릴까요?"))
        let input = try confirmed("안내해", context: context, id: "u2")
        var searched: String?
        let tool = try MainNavigatePlaceTools(conversation: context, available: { true }, places: { nil },
            start: { _ in .init(failure: .preparationFailed) }, cancel: {},
            openMapPlace: { name, _ in searched = name; return name })
        let call = OmniToolCall(responseID: "r2", callID: "answer-name", name: "navigate_place",
            arguments: try OmniProtocol.json(["place_name": "다산각"]))
        let result = try json(await tool.execute(calls: [call], input: input))
        XCTAssertEqual(searched, "다산각")
        XCTAssertEqual(result["guidance_started"] as? Bool, false)
    }
    func testRegisteredDestinationOpensMapSheetBeforeRoutePreparation() async throws {
        let context = MainPublicSearchConversation()
        let input = try confirmed("시험 카페로 안내해", context: context)
        let place = row()
        var receivedAddress: String?, starts = 0
        let tool = try MainNavigatePlaceTools(conversation: context, available: { true },
            places: { .init(sessionID: context.sessionID, places: [place]) },
            start: { _ in starts += 1; return .init(failure: .preparationFailed) }, cancel: {},
            openMapPlace: { _, evidence in receivedAddress = evidence?.displayAddress; return "시험 카페" }, now: { self.now })
        let result = try json(await tool.execute(calls: [call(place.id)], input: input))
        XCTAssertEqual(receivedAddress, place.displayAddress)
        XCTAssertEqual(result["guidance_started"] as? Bool, false)
        XCTAssertEqual(starts, 0)
    }
    func testNavigationMissingCoordinatesDoNotBorrowCurrentGPSAsDestination() async throws {
        let context = MainPublicSearchConversation(), input = try confirmed(context:context), place = row(coordinates:false); var starts = 0
        let tool = try MainNavigatePlaceTools(conversation:context,available:{true},places:{ .init(sessionID:context.sessionID,places:[place]) },start:{ _ in starts += 1; return .init(failure:.preparationFailed) },cancel:{},now:{self.now})
        let result = try json(await tool.execute(calls:[call(place.id)],input:input)); XCTAssertEqual(result["error"] as? String,"destination_coordinates_missing"); XCTAssertEqual(starts,0)
    }
    func testNavigationRequiresCurrentConfirmedUtteranceAndForeground() async throws {
        let context = MainPublicSearchConversation(), input = try confirmed(context:context), place = row(); var active = false, starts = 0
        let tool = try MainNavigatePlaceTools(conversation:context,available:{active},places:{ .init(sessionID:context.sessionID,places:[place]) },start:{ _ in starts += 1; return .init(failure:.preparationFailed) },cancel:{},now:{self.now})
        let first = try json(await tool.execute(calls:[call(place.id)],input:input)); XCTAssertEqual(first["error"] as? String,"foreground_required")
        active = true; context.reset()
        let second = try json(await tool.execute(calls:[call(place.id)],input:input)); XCTAssertEqual(second["error"] as? String,"confirmed_input_required"); XCTAssertEqual(starts,0)
    }
    func testNavigationDuplicateCallAndUtteranceCannotStartTwice() async throws {
        let context = MainPublicSearchConversation(), input = try confirmed(context:context), place = row(); var starts = 0
        let tool = try MainNavigatePlaceTools(conversation:context,available:{true},places:{ .init(sessionID:context.sessionID,places:[place]) },start:{ _ in starts += 1; return .init(failure:.preparationFailed) },cancel:{},now:{self.now})
        _ = try await tool.execute(calls:[call(place.id)],input:input)
        for callID in ["c","second"] { let result = try json(await tool.execute(calls:[call(place.id,callID:callID)],input:input)); XCTAssertEqual(result["error"] as? String,"duplicate") }
        XCTAssertEqual(starts,1)
    }
    func testNavigationResetRejectsLateResultAndRetainsPhysicalOwner() async throws {
        let context = MainPublicSearchConversation(), input = try confirmed(context:context), place = row(); var wait: CheckedContinuation<ConversationWalkingResult,Never>?, cancels = 0
        let tool = try MainNavigatePlaceTools(conversation:context,available:{true},places:{ .init(sessionID:context.sessionID,places:[place]) },start:{ _ in await withCheckedContinuation { wait = $0 } },cancel:{cancels += 1},now:{self.now})
        let task = Task { try await tool.execute(calls:[call(place.id)],input:input) }
        while wait == nil { await Task.yield() }; tool.reset()
        let result = try json(await tool.execute(calls:[call(place.id,callID:"new")],input:input)); XCTAssertEqual(result["error"] as? String,"busy")
        wait?.resume(returning:.init(destination:place.name,confirmed:true))
        do { _ = try await task.value; XCTFail("old result returned") } catch is CancellationError {} catch { XCTFail("wrong error") }
        XCTAssertEqual(cancels,1)
    }
    func testNavigationCancellationReachesPendingPreparation() async throws {
        let context = MainPublicSearchConversation(), input = try confirmed(context:context), place = row(); var started = false, cancelled = false
        let tool = try MainNavigatePlaceTools(conversation:context,available:{true},places:{ .init(sessionID:context.sessionID,places:[place]) },start:{ _ in
            started = true; do { try await Task.sleep(nanoseconds:5_000_000_000) } catch { cancelled = true; throw error }; return .init(failure:.preparationFailed)
        },cancel:{},now:{self.now})
        let task = Task { try await tool.execute(calls:[call(place.id)],input:input) }; while !started { await Task.yield() }; task.cancel()
        do { _ = try await task.value; XCTFail("cancelled result") } catch is CancellationError {} catch { XCTFail("wrong error") }; XCTAssertTrue(cancelled)
    }
    func testMapPlaceUsesOnlyCurrentRegisteredResultAndReturnsProviderEstimate() async throws {
        let context = MainPublicSearchConversation()
        let input = try confirmed("시험 카페 위치와 도보 시간 알려줘", context: context)
        let place = row()
        var previews = 0
        let tool = try MainMapPlaceTools(conversation: context, available: { true },
            places: { .init(sessionID: context.sessionID, places: [place]) },
nearby: { nil },
selected: { nil },
            preview: { candidate in
                previews += 1
                XCTAssertEqual(candidate.latitude, place.latitude)
                return .init(distanceMeters: 946, timeSeconds: 960, message: "카카오 경로")
}, now: { self.now })
        let unknown = try await tool.execute(calls: [.init(responseID: "r", callID: "unknown", name: "map_place",
            arguments: try OmniProtocol.json(["place_id": "invented", "query": "시험 카페"]))], input: input)
        XCTAssertEqual(try json(unknown)["ok"] as? Bool, false)
        XCTAssertEqual(previews, 0)
        let result = try await tool.execute(calls: [.init(responseID: "r", callID: "valid", name: "map_place",
            arguments: try OmniProtocol.json(["place_id": place.id, "query": place.name]))], input: input)
        XCTAssertEqual(try json(result)["marker_shown"] as? Bool, true)
        XCTAssertEqual(try json(result)["distance_meters"] as? Int, 946)
        XCTAssertEqual(try json(result)["time_seconds"] as? Int, 960)
        XCTAssertEqual(previews, 1)
    }

func testMapPlaceMalformedArgumentsReturnRecoverableToolError() async throws {
let context = MainPublicSearchConversation()
let input = try confirmed("내 주변 맘스터치 찾아줘", context: context)
let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil },
    nearby: { nil }, selected: { nil }, resolve: { _ in [] },
    preview: { _ in .init(message: "지도에 표시") },
    now: { self.now })
let result = try await tool.execute(calls: [.init(responseID: "r", callID: "bad-args", name: "map_place",
    arguments: "{\"query\":\"맘스터치\",\"unexpected\":true}")], input: input)
XCTAssertEqual(try json(result)["ok"] as? Bool, false)
XCTAssertEqual(try json(result)["error"] as? String, "invalid_arguments")
XCTAssertEqual(try json(result)["message"] as? String,
               "검색 요청 형식을 확인하지 못했어요. 장소 이름을 다시 말씀해 주세요.")
}

    func testMapPlaceResolvesNamedDestinationWhenSearchEvidenceIsMissing() async throws {
        let context = MainPublicSearchConversation()
        let input = try confirmed("보배반점 남양주2청사점으로 안내해줘", context: context)
        let place = PlaceCandidate(id: "kakao-bobaebanjeom", name: "보배반점 남양주2청사점",
                                   address: "경기 남양주시 다산동", latitude: 37.62, longitude: 127.15)
        var selected: PlaceCandidate?
        let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil },
            nearby: { nil }, selected: { selected },
            resolve: { query in
                XCTAssertEqual(query, "보배반점 남양주2청사점")
                return [place]
            },
            preview: { candidate in
                selected = candidate
                return .init(message: "카카오 도보 경로를 지도에 표시했어요.")
            },
            now: { self.now })
        let result = try await tool.execute(calls: [.init(responseID: "r", callID: "resolve", name: "map_place",
            arguments: try OmniProtocol.json(["query": "보배반점 남양주2청사점"]))], input: input)
        XCTAssertEqual(try json(result)["marker_shown"] as? Bool, true)
        XCTAssertEqual(selected?.id, place.id)
    }

    func testMapStartWithoutDestinationAsksForDestinationInsteadOfRepeatingMapError() async throws {
        let context = MainPublicSearchConversation()
        let input = try confirmed("안내 시작해 위치 파악해서", context: context)
        let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil },
            nearby: { nil }, selected: { nil },
            resolve: { _ in [] }, preview: { _ in .init(message: "지도에 표시") },
            now: { self.now })
        let result = try await tool.execute(calls: [.init(responseID: "r", callID: "start", name: "start_map_navigation",
            arguments: try OmniProtocol.json([String: String]()))], input: input)
        XCTAssertEqual(try json(result)["needs_destination"] as? Bool, true)
        XCTAssertEqual(try json(result)["message"] as? String,
                       "안내할 목적지가 아직 선택되지 않았어요. 도착할 장소를 말씀해 주세요.")
    }
func testMapNearbyRequiresFreshKakaoSnapshotAndExplicitStartRequestsConfirmation() async throws {
    let context = MainPublicSearchConversation()
    let input = try confirmed("안내 시작해줘", context: context)
    let place = NavigationFixtures.place
    var confirmation: PlaceCandidate?
    var selected: PlaceCandidate?
    var snapshot: MapNearbySnapshot? = .init(point: try .init(latitude: place.latitude, longitude: place.longitude),
                                             places: [place], recordedAtMS: now - 60_001)
    let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil },
                                     nearby: { snapshot }, selected: { selected },
                                     preview: { place in selected = place; return .init(message: "지도에 표시") },
                                     requestConfirmation: { confirmation = $0 },
                                     now: { self.now })
    func execute(_ name: String, _ id: String, _ arguments: [String: String] = [:]) async throws -> [String: Any] {
        try json(await tool.execute(calls: [.init(responseID: "r", callID: id, name: name,
                                                    arguments: OmniProtocol.json(arguments))], input: input))
    }
    let stale = try await execute("map_nearby", "stale")
    let before = try await execute("start_map_navigation", "before")
    XCTAssertEqual(stale["ok"] as? Bool, false)
    XCTAssertEqual(before["ok"] as? Bool, false)
        XCTAssertEqual(before["needs_destination"] as? Bool, true)
    snapshot = .init(point: try .init(latitude: place.latitude, longitude: place.longitude),
                     places: [place], address: "서울 강남구 시험로 1", recordedAtMS: now)
    let fresh = try await execute("map_nearby", "fresh")
        let preview = try await execute("map_place", "preview", ["place_id": place.id, "query": place.name])
    let started = try await execute("start_map_navigation", "start")
    XCTAssertEqual(fresh["ok"] as? Bool, true)
    XCTAssertEqual(fresh["current_address"] as? String, "서울 강남구 시험로 1")
    XCTAssertEqual(preview["marker_shown"] as? Bool, true)
    XCTAssertEqual(started["confirmation_required"] as? Bool, true)
    XCTAssertEqual(started["guidance_started"] as? Bool, false)
    XCTAssertEqual(confirmation?.id, place.id)
}
func testNearbyDepartmentStoreSearchUsesKakaoShoppingResults() async throws {
    let context = MainPublicSearchConversation()
    let input = try confirmed("가까운 백화점 찾아줘", context: context)
    let cafe = NavigationFixtures.place
    let departmentStore = PlaceCandidate(id: "mall", name: "현대프리미엄아울렛 스페이스원", address: "경기 남양주시", latitude: 37.6, longitude: 127.2)
    let snapshot = MapNearbySnapshot(point: try .init(latitude: 37.5, longitude: 127.1), places: [cafe], shoppingPlaces: [departmentStore], recordedAtMS: now)
    let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil }, nearby: { snapshot },
        selected: { nil }, preview: { _ in .init(message: "지도에 표시") }, now: { self.now })
    let output = try json(await tool.execute(calls: [.init(responseID: "r", callID: "shopping", name: "map_nearby",
        arguments: OmniProtocol.json([String: String]()))], input: input))
    let places = try XCTUnwrap(output["places"] as? [[String: Any]])
    XCTAssertEqual(places.compactMap { $0["name"] as? String }, [departmentStore.name])
    XCTAssertEqual(output["radius_meters"] as? Int, 20_000)
}
func testNamedNavigationRequestCanResolveAndOpenConfirmationWithoutPreviousSelection() async throws {
    let context = MainPublicSearchConversation()
    let input = try confirmed("현대프리미엄아울렛으로 가자", context: context)
    let place = PlaceCandidate(id: "mall", name: "현대프리미엄아울렛", address: "경기 남양주시", latitude: 37.6, longitude: 127.2)
    var confirmation: PlaceCandidate?
    let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil }, nearby: { nil },
        selected: { nil }, resolve: { query in
            XCTAssertEqual(query, "현대프리미엄아울렛")
            return [place]
        }, preview: { _ in .init(message: "지도에 표시") }, requestConfirmation: { confirmation = $0 }, now: { self.now })
    let output = try json(await tool.execute(calls: [.init(responseID: "r", callID: "named-start", name: "start_map_navigation",
        arguments: OmniProtocol.json([String: String]()))], input: input))
    XCTAssertEqual(output["confirmation_required"] as? Bool, true)
    XCTAssertEqual(output["guidance_started"] as? Bool, false)
    XCTAssertFalse((output["message"] as? String ?? "").contains("버튼"))
    XCTAssertEqual(confirmation?.id, place.id)
}
func testMapNavigationAcceptsFollowupStartPhrases() async throws {
    for phrase in ["시작", "안내 시작해줘", "안내 시작해 위치 파악해서", "그럼 안내해줘", "그럼 안내해", "안내해줘 가자"] {
        let context = MainPublicSearchConversation()
        let input = try confirmed(phrase, context: context)
        let place = NavigationFixtures.place
        let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil },
                                         nearby: { nil }, selected: { place },
                                         preview: { _ in .init(message: "지도에 표시") },
                                         now: { self.now })
        let output = try await tool.execute(calls: [.init(responseID: "r", callID: "start", name: "start_map_navigation",
                                                       arguments: OmniProtocol.json([String: String]()))], input: input)
        XCTAssertEqual(try json(output)["confirmation_required"] as? Bool, true, phrase)
        XCTAssertEqual(try json(output)["guidance_started"] as? Bool, false, phrase)
    }
    func testOverseasNearbySearchReadsOriginForEachRequest() async throws {
        let context = MainPublicSearchConversation()
        let input = try confirmed("내 주변 맛집 찾아줘", context: context)
        let fresh = try NavigationPoint(latitude: 37.6, longitude: 127.1)
        let restaurant = PlaceCandidate(id: "restaurant", name: "가까운 식당", address: "남양주시 다산동",
            latitude: 37.6001, longitude: 127.1001)
        var reads = 0
        let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil }, nearby: { nil },
            originPoint: { reads += 1; return fresh }, usesGoogleMaps: { true },
            googleNearby: { _, origin, _ in XCTAssertEqual(origin, fresh); return [restaurant] },
            selected: { nil }, preview: { _ in .init(message: "지도에 표시") })
        let output = try json(await tool.execute(calls: [.init(responseID: "r", callID: "nearby", name: "map_nearby",
            arguments: OmniProtocol.json([String: String]()))], input: input))
        XCTAssertEqual(reads, 1)
        XCTAssertEqual((output["places"] as? [[String: Any]])?.count, 1)
    }
    func testOverseasGuidanceUsesCafeNamedInLatestAnswer() async throws {
        let context = MainPublicSearchConversation()
        let first = try confirmed("내 주변 카페 찾아줘", context: context)
        let point = try NavigationPoint(latitude: 37.6, longitude: 127.1)
        let cafe = PlaceCandidate(id: "vue66", name: "카페 뷰66 미호본점", address: "남양주시 미호로 1",
            latitude: 37.601, longitude: 127.101)
        let other = PlaceCandidate(id: "other", name: "다른 카페", address: "남양주시 미호로 2",
            latitude: 37.602, longitude: 127.102)
        var confirmedPlace: PlaceCandidate?
        let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil }, nearby: { nil },
            originPoint: { point }, usesGoogleMaps: { true }, googleNearby: { _, _, _ in [cafe, other] },
            selected: { nil }, resolve: { _ in XCTFail("The verified result should be reused"); return [] },
            preview: { _ in .init(message: "지도에 표시") }, requestConfirmation: { confirmedPlace = $0 })
        _ = try await tool.execute(calls: [.init(responseID: "r1", callID: "search", name: "map_nearby",
            arguments: OmniProtocol.json([String: String]()))], input: first)
        context.receive(completed: .init(responseID: "r1", input: first,
            answer: "카페 뷰66 미호본점은 밤 10시까지 운영합니다."))
        let followUp = try confirmed("그럼 거기로 안내해", context: context, id: "u2")
        let result = try json(await tool.execute(calls: [.init(responseID: "r2", callID: "start", name: "start_map_navigation",
            arguments: OmniProtocol.json([String: String]()))], input: followUp))
        XCTAssertEqual(result["confirmation_required"] as? Bool, true)
        XCTAssertEqual(confirmedPlace?.id, cafe.id)
    }
}
func testFindingPlacesDoesNotRequestGuidanceConfirmation() async throws {
    let context = MainPublicSearchConversation()
    let input = try confirmed("내 주변 맛집 찾아줘", context: context)
    let place = NavigationFixtures.place
    var confirmationRequests = 0
    let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil },
        nearby: { nil }, selected: { place }, preview: { _ in .init(message: "지도에 표시") },
        requestConfirmation: { _ in confirmationRequests += 1 }, now: { self.now })
    let output = try await tool.execute(calls: [.init(responseID: "r", callID: "no-navigation", name: "start_map_navigation",
        arguments: OmniProtocol.json([String: String]()))], input: input)
    XCTAssertEqual(try json(output)["needs_destination"] as? Bool, true)
    XCTAssertEqual(confirmationRequests, 0)
    }
func testNearestGuidanceUsesClosestVerifiedMapResult() async throws {
    let context = MainPublicSearchConversation()
    let input = try confirmed("가까운 곳으로 안내해", context: context)
    let near = PlaceCandidate(id: "near", name: "샤브올데이 다산점", address: "남양주시 다산동 1",
                              latitude: 37.6001, longitude: 127.1001)
    let far = PlaceCandidate(id: "far", name: "샤브올데이 구리점", address: "구리시 1",
                             latitude: 37.7, longitude: 127.2)
    let point = try NavigationPoint(latitude: 37.6, longitude: 127.1)
    let tool = try MainMapPlaceTools(conversation: context, available: { true }, places: { nil },
                                     nearby: { .init(point: point, places: [far, near], recordedAtMS: self.now) },
                                     selected: { nil }, preview: { _ in .init(message: "preview") },
                                     requestConfirmation: { place in
                                         XCTAssertEqual(place.id, near.id)
                                     }, now: { self.now })
    _ = try await tool.execute(calls: [.init(responseID: "r", callID: "search", name: "map_nearby",
                                             arguments: try OmniProtocol.json([String: String]()))], input: input)
    let result = try await tool.execute(calls: [.init(responseID: "r", callID: "guide", name: "start_map_navigation",
                                                  arguments: try OmniProtocol.json([String: String]()))], input: input)
    XCTAssertEqual(try json(result)["confirmation_required"] as? Bool, true)
}
    func testWalkingStarterPreflightFailuresNeverObtainLocationOrRoute() async throws {
        for failure in [ConversationWalkingFailure.serverConsentRequired,.foregroundRequired,.preciseLocationRequired,.locationServicesDisabled] {
            var prepares = 0, starts = 0
            let starter = try ConversationWalkingStarter(accessError:{failure},prepare:{ _ in prepares += 1; return nil },start:{ _ in starts += 1; return true },ready:{ _ in true })
            let result = try await starter.start(NavigationFixtures.place); XCTAssertEqual(result.failure,failure); XCTAssertEqual(prepares,0); XCTAssertEqual(starts,0)
        }
    }
    func testWalkingStarterRechecksAccessAfterActualPreparationBeforeStart() async throws {
        var checks = 0, starts = 0; let value = try prepared()
        let starter = try ConversationWalkingStarter(accessError:{ checks += 1; return checks == 2 ? .serverConsentRequired : nil },prepare:{ _ in value },start:{ _ in starts += 1; return true },ready:{ _ in true })
        let result = try await starter.start(value.destination); XCTAssertEqual(result.failure,.serverConsentRequired); XCTAssertEqual(starts,0)
    }
    func testWalkingStarterRejectsMissingMismatchedAndTransitRoutes() async throws {
        let other = PlaceCandidate(id:"other",name:"다른 장소",address:"다른 주소",latitude:37,longitude:127)
        for value in [nil,try prepared(other),try prepared(mode:.transit)] {
            var starts = 0
            let starter = try ConversationWalkingStarter(accessError:{nil},prepare:{ _ in value },start:{ _ in starts += 1; return true },ready:{ _ in true })
            let result = try await starter.start(NavigationFixtures.place); XCTAssertEqual(result.failure,.preparationFailed); XCTAssertEqual(starts,0)
        }
    }
    func testWalkingStarterProviderFailureUsesBoundedPublicFailureMessage() async throws {
        let starter = try ConversationWalkingStarter(accessError:{nil},prepare:{ _ in throw NavigationFailure.noRoute },start:{ _ in XCTFail(); return true },ready:{ _ in true })
        let result = try await starter.start(NavigationFixtures.place); XCTAssertEqual(result.failure,.preparationFailed); XCTAssertEqual(result.detail,NavigationFailure.noRoute.message); XCTAssertFalse(result.startRequested)
    }
    func testWalkingPreparationDeadlineCancelsPhysicalProviderBeforeReturning() async throws {
        var cancelled = false, started = false
        let starter = try ConversationWalkingStarter(accessError:{nil},prepare:{ _ in
            started = true; do { try await Task.sleep(nanoseconds:5_000_000_000) } catch { cancelled = true; throw error }; return nil
        },start:{ _ in XCTFail(); return true },ready:{ _ in true },preparationMS:20)
        let result = try await starter.start(NavigationFixtures.place); XCTAssertTrue(started); XCTAssertTrue(cancelled); XCTAssertEqual(result.failure,.preparationTimeout)
    }
    func testWalkingReadinessConfirmedFailedAndTimeoutReceiptsRemainDistinct() async throws {
        let value = try prepared()
        for mode in 0..<3 {
            var starts = 0
            let starter = try ConversationWalkingStarter(accessError:{nil},prepare:{ _ in value },start:{ _ in starts += 1; return true },ready:{ _ in
                if mode == 2 { try await Task.sleep(nanoseconds:5_000_000_000) }; return mode == 0
            },readinessMS:20)
            let result = try await starter.start(value.destination); XCTAssertEqual(starts,1); XCTAssertTrue(result.startRequested)
            XCTAssertEqual(result.guidanceStarted,mode == 0); XCTAssertEqual(result.failure,mode == 1 ? .serviceFailed : nil)
        }
    }
    func testWalkingCancellationAfterAcceptedStartNeverRetriesOrInventsReadiness() async throws {
        let value = try prepared(); var starts = 0, waiting = false
        let starter = try ConversationWalkingStarter(accessError:{nil},prepare:{ _ in value },start:{ _ in starts += 1; return true },ready:{ _ in waiting = true; try await Task.sleep(nanoseconds:5_000_000_000); return true })
        let task = Task { try await starter.start(value.destination) }; while !waiting { await Task.yield() }; task.cancel()
        do { _ = try await task.value; XCTFail("cancelled result") } catch is CancellationError {} catch { XCTFail("wrong error") }; XCTAssertEqual(starts,1)
    }
    func testNavigationUsesAndroidTwentyFiveSecondToolWindow() async throws {
        var liveness = ConversationLiveness(); liveness.observe(.toolCalls(responseID:"r",calls:[try call(row().id)]),now:100)
        XCTAssertNil(liveness.poll(now:25_099)); XCTAssertEqual(liveness.poll(now:25_100),.responseIdle)
    }
    func testNavigationCanSatisfySearchGuardOnlyForAnExplicitNavigationRequest() async throws {
        for text in ["시험 카페로 길 안내해 줘","시험 카페 검색해줘"] {
            let declarations = ["public_search","navigate_place"].map { ["type":"function","function":["name":$0,"parameters":["type":"object"]]] as [String:Any] }
            var machine = OmniProtocol(tools:try .init(declarations:JSONSerialization.data(withJSONObject:declarations),instructions:"test"))
            for bytes in [try event("session.created"),try event("session.updated"),try event("input_audio_buffer.speech_started",["item_id":"u"]),try event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":text]),try event("response.created",["response":["id":"r"]])] { _ = try machine.receive(bytes) }
            let actions = try machine.receive(event("response.done",["response":["id":"r","status":"completed","output":[["type":"function_call","name":"navigate_place","call_id":"c","arguments":"{}"]]]]))
            let dispatched = actions.contains { if case .toolCalls = $0 { return true }; return false }
            XCTAssertEqual(dispatched,text.contains("길 안내"))
            if dispatched {
                XCTAssertNotNil(machine.confirmedToolInput(responseID:"r"))
                _ = try machine.submitToolOutputs(responseID:"r",outputs:[.init(callID:"c",json:try ConversationWalkingResult(destination:"시험 카페",confirmed:true).json())])
                _ = try machine.receive(event("response.created",["response":["id":"answer"]]))
                let audio = try machine.receive(event("response.audio.delta",["response_id":"answer","delta":Data([1,0]).base64EncodedString()]))
                XCTAssertTrue(audio.contains { if case .audio = $0 { return true }; return false })
            }
        }
    }
    func testSearchGuardAcceptsActualPublicWeatherFallback() async throws {
        let declarations = ["public_search","current_weather"].map { ["type":"function","function":["name":$0,"parameters":["type":"object"]]] as [String:Any] }
        var machine = OmniProtocol(tools:try .init(declarations:JSONSerialization.data(withJSONObject:declarations),instructions:"test"))
        for bytes in [try event("session.created"),try event("session.updated"),try event("input_audio_buffer.speech_started",["item_id":"u"]),try event("conversation.item.input_audio_transcription.completed",["item_id":"u","transcript":"오늘 날씨 어때"]),try event("response.created",["response":["id":"r"]])] { _ = try machine.receive(bytes) }
        let actions = try machine.receive(event("response.done",["response":["id":"r","status":"completed","output":[["type":"function_call","name":"public_search","call_id":"c","arguments":"{}"]]]]))
        XCTAssertTrue(actions.contains { if case .toolCalls = $0 { return true }; return false }); XCTAssertNotNil(machine.confirmedToolInput(responseID:"r"))
    }
}
