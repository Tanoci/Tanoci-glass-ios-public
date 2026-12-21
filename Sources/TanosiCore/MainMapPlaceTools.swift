import Foundation

public struct MapNearbySnapshot: Sendable {
    public let point: NavigationPoint
    public let places: [PlaceCandidate]
    public let shoppingPlaces: [PlaceCandidate]
    public let address: String?
    public let recordedAtMS: Int64

    public init(point: NavigationPoint, places: [PlaceCandidate], shoppingPlaces: [PlaceCandidate] = [], address: String? = nil, recordedAtMS: Int64) {
        self.point = point; self.places = places; self.shoppingPlaces = shoppingPlaces
        self.address = address; self.recordedAtMS = recordedAtMS
    }
}

public struct MapPlacePreview: Sendable {
    public let distanceMeters: Int?
    public let timeSeconds: Int?
    public let message: String

    public init(distanceMeters: Int? = nil, timeSeconds: Int? = nil, message: String) {
        self.distanceMeters = distanceMeters
        self.timeSeconds = timeSeconds
        self.message = message
    }
}

/// Uses only a place admitted from the current search session; the map owns the marker and route.
@MainActor public final class MainMapPlaceTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    private let conversation: MainPublicSearchConversation
    private let available: @MainActor () -> Bool
    private let places: @MainActor () -> ConversationNavigationPlaces?
    private let nearby: @MainActor () -> MapNearbySnapshot?
    private let originPoint: @MainActor () async throws -> NavigationPoint?
    private let usesGoogleMaps: @MainActor () -> Bool
    private let googleNearby: @MainActor (String, NavigationPoint, Int) async throws -> [PlaceCandidate]
    private let googleDetails: @MainActor (String) async throws -> String
    private let selected: @MainActor () -> PlaceCandidate?
    private let resolve: @MainActor (String) async throws -> [PlaceCandidate]
    private let preview: @MainActor (PlaceCandidate) async throws -> MapPlacePreview
    private let requestConfirmation: @MainActor (PlaceCandidate) -> Void
    private let onSearchResults: @MainActor ([PlaceCandidate]) -> Void
    private let now: @MainActor () -> Int64
    private var usedCalls = Set<String>()
    private var busy = false
    private var recentPlaces: [PlaceCandidate] = []

    public init(conversation: MainPublicSearchConversation,
                available: @escaping @MainActor () -> Bool,
                places: @escaping @MainActor () -> ConversationNavigationPlaces?,
                nearby: @escaping @MainActor () -> MapNearbySnapshot?,
                originPoint: @escaping @MainActor () async throws -> NavigationPoint? = { nil },
                usesGoogleMaps: @escaping @MainActor () -> Bool = { false },
                googleNearby: @escaping @MainActor (String, NavigationPoint, Int) async throws -> [PlaceCandidate] = { _, _, _ in [] },
                googleDetails: @escaping @MainActor (String) async throws -> String = { _ in "" },
                selected: @escaping @MainActor () -> PlaceCandidate?,
                resolve: @escaping @MainActor (String) async throws -> [PlaceCandidate] = { _ in [] },
                onSearchResults: @escaping @MainActor ([PlaceCandidate]) -> Void = { _ in },
                preview: @escaping @MainActor (PlaceCandidate) async throws -> MapPlacePreview,
                requestConfirmation: @escaping @MainActor (PlaceCandidate) -> Void = { _ in },
                now: @escaping @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }) throws {
        self.conversation = conversation
        self.available = available
        self.places = places
        self.nearby = nearby
        self.originPoint = originPoint
        self.usesGoogleMaps = usesGoogleMaps
        self.googleNearby = googleNearby
        self.googleDetails = googleDetails
        self.selected = selected
        self.resolve = resolve
        self.preview = preview
        self.requestConfirmation = requestConfirmation
        self.onSearchResults = onSearchResults
        self.now = now
        let declaration: [String: Any] = [
            "type": "function",
            "function": ["name": "map_place",
                         "description": "실제 검색 결과의 장소 이름 query와 place_id(있으면)를 전달해 목적지를 검증하고 지도에 표시. 안내는 시작하지 않음.",
                         "parameters": ["type": "object",
                                        "properties": ["place_id": ["type": "string"], "query": ["type": "string"]],
                                        "required": ["query"], "additionalProperties": false]]]
        let nearbyDeclaration: [String: Any] = ["type": "function", "function": [
            "name": "map_nearby", "description": "현재 지도 공급자에서 주변 장소를 조회. 국내는 카카오 지도, 해외는 Google 지도 결과를 사용.",
            "parameters": ["type": "object", "properties": [:], "additionalProperties": false]]]
        let startDeclaration: [String: Any] = ["type": "function", "function": [
            "name": "start_map_navigation", "description": "사용자가 길 안내를 명시적으로 요청했을 때 목적지 확인 시트를 표시. 실제 안내는 사용자가 시트의 시작 버튼을 누른 뒤에만 실행.",
            "parameters": ["type": "object", "properties": [:], "additionalProperties": false]]]
        configuration = try .init(declarations: JSONSerialization.data(withJSONObject: [declaration, nearbyDeclaration, startDeclaration]),
                                  instructions: "지도에서 현재 위치·주변 건물·가까운 장소를 물으면 map_nearby로 현재 지도 공급자를 검색하세요. 국내 카카오 지도는 기존 카카오 결과와 후기를 사용하고, 해외 Google 지도는 Google Places 결과를 사용하세요. 공급자를 섞지 마세요. Google 후기 내용은 map_place의 실제 Google 상세 결과에 포함된 내용만 요약하고 평점·후기 수·영업 정보는 조회된 값만 답하세요. 주변 장소·피크닉 장소 추천은 별도 위치 요청 없이 허용된 현재 위치를 사용하세요. 같은 대화에서 주변 장소를 찾은 뒤 '다른 곳 찾아줘' 같은 후속 요청이 오면 직전 지역과 업종을 유지해 map_nearby로 재검색하고 날씨나 무관한 검색으로 바꾸지 마세요. 주변 매장이나 업종 검색은 실제 장소를 map_place로 지도에 표시하세요. 대안이 여러 개면 나머지 후보도 간단히 안내하세요. 특정 장소를 말하거나 후보를 선택하면 실제 결과의 이름과 ID로 map_place를 호출하세요. 지도 반경 밖 장소는 public_search로 검색한 뒤 실제 장소명과 place_id를 map_place에 전달해 지도에 표시하세요. 목적지 이름에 ID가 없으면 이름으로 map_place를 호출해 실제 좌표를 확인하세요. 안내 시작 요청에 목적지가 없으면 목적지를 물어보세요. 사용자가 명시적으로 안내를 요청한 뒤에만 start_map_navigation으로 확인 시트를 여세요. 사용자가 확인 시트에서 직접 시작하기 전에는 안내가 시작됐다고 말하지 마세요. 단순 장소 설명에는 안내를 시작하지 마세요. 날씨 질문이나 날씨가 중요한 추천은 current_weather를 조회해 확인된 결과만 답하세요. 조회 실패 시 이유를 설명하고 추측하지 마세요. 눈앞 물건·글자·간판·메뉴 확인은 inspect_view로 새 안경 사진을 분석하고 요청 없이 촬영하지 마세요. 도구 결과를 사용자 요청에 맞게 자연스러운 한국어로 간결하게 설명하세요.",
                                  receiptToolNames: ["start_map_navigation"])
    }

    public func reset() { usedCalls.removeAll(); recentPlaces.removeAll() }

    static func googleCategoryQueries(for target: String?) -> [String] {
        let value = (target ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let category = value
            .replacingOccurrences(of: #"^(내\s*주변|주변|근처|가까운)\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*(찾아줘|찾아\s*줘|추천해줘|검색해줘|찾아|추천|검색)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if ["맛집", "음식점", "식당", "레스토랑", "밥집", "restaurant", "restaurants", "food"].contains(category) {
            return ["restaurants", "food"]
        }
        if category.isEmpty || ["건물", "빌딩", "building", "buildings"].contains(category) { return ["nearby"] }
        if ["카페", "커피숍", "커피", "cafe", "cafes", "coffee shop", "coffee shops"].contains(category) {
            return ["cafes", "coffee shops"]
        }
        if ["편의점", "convenience store", "convenience stores"].contains(category) { return ["convenience stores"] }
        if ["약국", "pharmacy", "pharmacies"].contains(category) { return ["pharmacies"] }
        if ["병원", "clinic", "clinics", "hospital", "hospitals"].contains(category) { return ["hospitals", "clinics"] }
        if ["마트", "슈퍼", "grocery", "groceries", "supermarket", "supermarkets"].contains(category) { return ["supermarkets", "grocery stores"] }
        if ["호텔", "숙소", "hotel", "hotels", "lodging"].contains(category) { return ["hotels"] }
        if ["공원", "park", "parks"].contains(category) { return ["parks"] }
        if ["쇼핑몰", "백화점", "아울렛", "shopping mall", "shopping malls"].contains(category) { return ["shopping malls"] }
        if ["박물관", "museum", "museums"].contains(category) { return ["museums"] }
        if ["주유소", "gas station", "gas stations", "fuel"].contains(category) { return ["gas stations"] }
        if ["은행", "bank", "banks"].contains(category) { return ["banks"] }
        return [target ?? category]
    }

    public func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard calls.count == 1, let call = calls.first,
              ["map_place", "map_nearby", "start_map_navigation"].contains(call.name),
              (1...128).contains(call.callID.utf8.count) else {
            throw VoiceFailure.invalidProtocol
        }
        func output(_ value: [String: Any]) throws -> [OmniToolOutput] {
            [.init(callID: call.callID, json: try OmniProtocol.json(value))]
        }
        guard let args = StrictToolStringObject.parse(call.arguments, maximumUTF16: 1_000),
              (call.name == "map_place"
                  ? (Set(args.keys) == ["query"] || Set(args.keys) == ["query", "place_id"])
                  : args.isEmpty) else {
            return try output(["ok": false, "error": "invalid_arguments",
                               "message": "검색 요청 형식을 확인하지 못했어요. 장소 이름을 다시 말씀해 주세요."])
        }
        guard available(), conversation.priorTurns(for: input) != nil else {
            return try output(["ok": false, "message": "지도 화면에서 다시 질문해 주세요."])
        }
        guard !busy, !usedCalls.contains(call.callID), usedCalls.count < 256 else {
            return try output(["ok": false, "message": "이미 처리한 요청입니다."])
        }
        if call.name == "map_nearby" {
            let snapshot = freshNearby()
            let history = conversation.priorTurns(for: input) ?? []
            let expandedSearch = ConversationPlaceContext.isDistanceExpansionConsent(input.transcript)
            let previousExpansion = history.last.map { ConversationPlaceContext.isDistanceExpansionConsent($0.text) } ?? false
            let followUp = expandedSearch || previousExpansion || input.transcript.range(of: #"다시\s*찾|더\s*찾|찾아\s*봐|찾으라고|검색\s*해|다른\s*곳|멀어도\s*괜찮"#, options: .regularExpression) != nil
            let priorTarget = history.reversed().lazy.filter {
                if case .user = $0.role { return true }
                return false
            }.compactMap { turn -> String? in
                guard !ConversationPlaceContext.isDistanceExpansionConsent(turn.text) else { return nil }
                let plan = ConversationPlaceContext.plan(turn.text)
                return ConversationPlaceContext.searchTarget(turn.text)
                    ?? (plan.currentLocation && turn.text.range(of: #"찾|검색|추천"#, options: .regularExpression) != nil ? plan.query : nil)
                    ?? ConversationNavigationRequest.destinationQuery(turn.text)
            }.first
            let target = (expandedSearch ? priorTarget : ConversationPlaceContext.searchTarget(input.transcript))
                ?? ((followUp || input.transcript.trimmingCharacters(in: .whitespacesAndNewlines) == priorTarget) ? priorTarget : nil)
            if expandedSearch && target == nil {
                return try output(["ok": false, "message": "앞서 찾던 장소가 없어요. 어떤 곳을 더 멀리 찾을까요?"])
            }
            if usesGoogleMaps() {
                let origin: NavigationPoint
                do {
                    guard let point = try await originPoint() else {
                        return try output(["ok": false, "message": "현재 위치를 확인하지 못해 주변 Google 지도 검색을 할 수 없어요. 위치 권한을 확인해 주세요."])
                    }
                    origin = point
                } catch is CancellationError { throw CancellationError() }
                catch {
                    return try output(["ok": false, "message": (error as? NavigationFailure)?.message ?? "현재 위치를 확인하지 못해 주변 Google 지도 검색을 할 수 없어요."])
                }
                let radius = followUp ? 20_000 : 5_000
                let session = conversation.sessionID
                var query = "nearby"
                var matches: [(PlaceCandidate, Int)] = []
                for candidateQuery in Self.googleCategoryQueries(for: target) {
                    query = candidateQuery
                    let results = try await googleNearby(candidateQuery, origin, radius)
                    try Task.checkCancellation()
                    guard available(), session == conversation.sessionID,
                          conversation.priorTurns(for: input) != nil else { throw CancellationError() }
                    matches = results.compactMap { place -> (PlaceCandidate, Int)? in
                        guard let point = try? NavigationPoint(latitude: place.latitude, longitude: place.longitude) else { return nil }
                        let distance = Int(WalkOnRouteGeometry.distance(origin, point))
                        return distance <= radius ? (place, distance) : nil
                    }.sorted { $0.1 < $1.1 }
                    if !matches.isEmpty { break }
                }
                let nearbyMatches = matches.prefix(10)
                usedCalls.insert(call.callID)
                recentPlaces = nearbyMatches.map { $0.0 }
                onSearchResults(recentPlaces)
                return try output(["ok": true, "provider": "google_maps", "query": query, "radius_meters": radius,
                                   "places": nearbyMatches.map { ["place_id": $0.0.id, "name": $0.0.name,
                                                                   "address": $0.0.address, "approx_distance_meters": $0.1] },
                                   "message": nearbyMatches.isEmpty ? "Google 지도에서 현재 위치 반경 내 검색 결과를 찾지 못했어요. 임의의 장소를 추천하지 말고 다른 업종을 물어보세요." : "현재 위치 반경 내 Google 지도 검색 결과입니다. 거리와 장소 이름을 안내하고, 평점·후기는 선택한 장소의 Google 상세 정보만 사용하세요."])
            }
            guard let snapshot else {
                return try output(["ok": false, "message": "현재 위치 주변 카카오 장소를 확인하지 못했어요. 지도 위치 권한과 네트워크를 확인해 주세요."])
            }
            if let target {
                let radius = followUp ? 20_000 : 3_000
                let session = conversation.sessionID
                if expandedSearch { onSearchResults([]) }
                let results = try await resolve(target)
                try Task.checkCancellation()
                guard available(), session == conversation.sessionID,
                      conversation.priorTurns(for: input) != nil else { throw CancellationError() }
                let matches = results.compactMap { place -> (PlaceCandidate, Int)? in
                    guard let point = try? NavigationPoint(latitude: place.latitude, longitude: place.longitude) else { return nil }
                    let distance = Int(WalkOnRouteGeometry.distance(snapshot.point, point))
                    return distance <= radius ? (place, distance) : nil
                }.sorted { $0.1 < $1.1 }.prefix(10)
                usedCalls.insert(call.callID)
                recentPlaces = matches.map { $0.0 }
                onSearchResults(recentPlaces)
                return try output(["ok": true, "provider": "kakao_map", "radius_meters": radius,
                                   "places": matches.map { ["place_id": $0.0.id, "name": $0.0.name,
                                                             "approx_distance_meters": $0.1] },
                                   "message": matches.isEmpty ? "\(target) 검색 결과가 없어요." : "가까운 가게 이름과 거리만 간단히 알려 주세요."])
            }
            usedCalls.insert(call.callID)
            let shoppingRequested = input.transcript.range(of: #"백화점|아울렛|쇼핑몰|복합몰"#, options: .regularExpression) != nil
            let candidates = shoppingRequested ? snapshot.shoppingPlaces : snapshot.places
            let items = candidates.compactMap { place -> (PlaceCandidate, Int)? in
                guard let point = try? NavigationPoint(latitude: place.latitude, longitude: place.longitude) else { return nil }
                return (place, Int(WalkOnRouteGeometry.distance(snapshot.point, point)))
            }.sorted { $0.1 < $1.1 }.prefix(10)
            recentPlaces = items.map(\.0)
            onSearchResults(recentPlaces)
            return try output(["ok": true, "provider": "kakao_map", "radius_meters": shoppingRequested ? 20_000 : 500,
                               "current_address": snapshot.address as Any? ?? NSNull(),
                               "category": shoppingRequested ? "shopping" : "nearby",
                               "places": items.map { ["place_id": $0.0.id, "name": $0.0.name,
                                                       "address": $0.0.address, "category": $0.0.category,
                                                       "phone": $0.0.phone,
                                                       "kakao_place_url": $0.0.kakaoPlaceURL?.absoluteString as Any? ?? NSNull(),
                                                       "approx_distance_meters": $0.1] }])
        }
        if call.name == "start_map_navigation" {
            guard Self.startRequested(input.transcript) else {
                return try output(["ok": false, "needs_destination": true,
                                   "message": "어디까지 안내할까요? 목적지를 알려주시면 실제 장소를 확인해 지도에 표시하고 안내 시작 버튼을 보여드릴게요."])
            }
            let priorQuestions = (conversation.priorTurns(for: input) ?? []).compactMap { turn -> String? in
                if case .user = turn.role { return turn.text }
                return nil
            }
            let priorDestination = priorQuestions.reversed().lazy.compactMap {
                if let named = ConversationNavigationRequest.destinationQuery($0),
                   named.range(of: #"^(?:가장\s*)?가까운\s*(?:곳|데|매장)"#, options: .regularExpression) == nil {
                    return named
                }
                let plan = ConversationPlaceContext.plan($0)
                return plan.currentLocation && $0.range(of: #"찾|검색|추천"#, options: .regularExpression) != nil
                    ? plan.query : nil
            }.first
            let destination = ConversationNavigationRequest.destinationForGuidance(
                input.transcript, priorUserQuestions: priorQuestions,
                latestAssistantAnswer: conversation.latestAnswer(for: input)).map {
                    ConversationNavigationRequest.contextualDestination($0, previous: priorDestination)
                }
            let nearestRequested = input.transcript.range(
                of: #"(?:가장\s*)?가까운\s*(?:곳|데|매장|지점)(?:으로|로)?\s*(?:길\s*)?안내"#,
                options: .regularExpression) != nil ||
                (destination == nil && priorDestination != nil && selected() == nil &&
                 input.transcript.range(of: #"^\s*안내\s*해\s*(?:줘|주세요)?[.!?\s]*$"#, options: .regularExpression) != nil)
            var place: PlaceCandidate? = nearestRequested ? recentPlaces.first : (destination == nil ? selected() : nil)
            if place == nil,
               input.transcript.range(of: #"거기|그곳|그쪽|그리로"#, options: .regularExpression) != nil,
               let answer = conversation.latestAnswer(for: input) {
                place = Self.uniqueMentionedPlace(in: answer, among: recentPlaces)
            }
            if nearestRequested, place == nil, let snapshot = places() {
                let currentPoint = freshNearby()?.point
                let nearest = snapshot.places.compactMap { row -> (PlaceCandidate, Int)? in
                    guard let verified = MainNavigationEvidenceAdmission.place(
                        snapshot, sessionID: conversation.sessionID, placeID: row.id, nowMS: now()),
                        let latitude = verified.latitude, let longitude = verified.longitude,
                        let point = try? NavigationPoint(latitude: latitude, longitude: longitude) else { return nil }
                    let distance = verified.distanceMetres ?? currentPoint.map {
                        Int(WalkOnRouteGeometry.distance($0, point))
                    }
                    guard let distance else { return nil }
                    return (PlaceCandidate(id: verified.id, name: verified.name, address: verified.displayAddress,
                                           latitude: latitude, longitude: longitude), distance)
                }.min { $0.1 < $1.1 }
                place = nearest?.0
            }
            if nearestRequested, place == nil, let priorDestination {
                let results = try await resolve(priorDestination)
                recentPlaces = results
                onSearchResults(results)
                place = results.first
            }
            if !nearestRequested, let destination {
                let recent = ConversationNavigationRequest.guidanceSearchCandidates(destination, in: recentPlaces)
                if recent.matched && recent.places.count == 1 { place = recent.places[0] }
            }
            if place == nil, let destination, !nearestRequested {
                let results = try await resolve(destination)
                let matches = ConversationNavigationRequest.guidanceSearchCandidates(destination, in: results)
                if matches.matched, matches.places.count == 1 { place = matches.places[0] }
                else if matches.matched, matches.places.count > 1 {
                    recentPlaces = matches.places
                    onSearchResults(recentPlaces)
                    let origin = freshNearby()?.point
                    let choices: [[String: Any]] = recentPlaces.map { candidate in
                        let distance = origin.flatMap { point -> Int? in
                            guard let target = try? NavigationPoint(latitude: candidate.latitude, longitude: candidate.longitude) else { return nil }
                            return Int(WalkOnRouteGeometry.distance(point, target))
                        }
                        return ["name": candidate.name, "distance_meters": distance as Any? ?? NSNull()]
                    }
                    return try output(["ok": true, "confirmation_required": false,
                                       "places": choices, "message": "가까운 지점 이름과 거리만 알려 주고 어느 지점으로 안내할지 물어보세요."])
                }
                else if results.count == 1, ConversationNavigationRequest.exactNameMatches(destination, place: results[0]) {
                    place = results[0]
                }
            }
            if place == nil, destination == nil { place = selected() }
            guard let place else {
                return try output(["ok": false, "message": "\(usesGoogleMaps() ? "Google" : "카카오") 지도에서 목적지를 확인하지 못했어요. 지점명과 지역을 알려 주세요."])
            }
            usedCalls.insert(call.callID)
            requestConfirmation(place)
            return try output(["ok": true, "confirmation_required": true,
                               "guidance_started": false, "destination": place.name,
                               "message": "목적지 확인 시트 표시를 요청했습니다. 사용자가 직접 시작하기 전에는 안내를 시작하지 마세요."])
        }
        guard var query = args["query"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              (2...160).contains(query.utf16.count) else { throw VoiceFailure.invalidProtocol }
        let history = conversation.priorTurns(for: input)?.map(\.text).map { PlaceConversationTurn(.user, $0) } ?? []
        let contextPlan = ConversationPlaceContext.plan(input.transcript, history: history)
        if contextPlan.inherited, contextPlan.scope != nil, (2...160).contains(contextPlan.query.utf16.count) {
            query = contextPlan.query
        }
        var place: PlaceCandidate?
        if let id = args["place_id"], !id.isEmpty {
            if let row = MainNavigationEvidenceAdmission.place(places(), sessionID: conversation.sessionID,
                                                                placeID: id, nowMS: now()),
               RegisteredPlaceEvidencePolicy.validCoordinates(latitude: row.latitude, longitude: row.longitude),
               let latitude = row.latitude, let longitude = row.longitude {
                place = PlaceCandidate(id: row.id, name: row.name, address: row.displayAddress,
                                       latitude: latitude, longitude: longitude,
                                       category: row.category, kakaoPlaceURL: row.informationURL.flatMap { URL(string: $0) })
            } else {
                let matches = usesGoogleMaps()
                    ? recentPlaces.filter { $0.id == id }
                    : freshNearby()?.places.filter { $0.id == id } ?? []
                place = matches.count == 1 ? matches.first : nil
            }
            if let candidate = place, !ConversationNavigationRequest.exactNameMatches(query, place: candidate) {
                place = nil
            }
        }
        if place == nil {
            let session = conversation.sessionID
            let searchResults = try await resolve(query)
            try Task.checkCancellation()
            guard available(), conversation.sessionID == session,
                  conversation.priorTurns(for: input) != nil else { throw CancellationError() }
            let matched = ConversationNavigationRequest.guidanceSearchCandidates(query, in: searchResults)
            let candidates = Dictionary(grouping: matched.places.filter {
                !$0.id.isEmpty && (try? NavigationPoint(latitude: $0.latitude, longitude: $0.longitude)) != nil
            }, by: \.id).compactMap { $0.value.first }
            guard matched.matched else {
                return try output(["ok": false, "needs_destination": true,
                                   "message": "\(query) 장소를 지도 검색 결과에서 확인하지 못했어요. 다른 이름이나 지역을 말씀해 주세요."])
            }
            guard candidates.count == 1, let candidate = candidates.first else {
                return try output(["ok": false, "needs_destination_choice": true,
                                   "places": candidates.map { ["name": $0.name, "address": $0.address] },
                                   "message": "\(query)와 일치하는 장소가 여러 곳 있어요. 지역이나 지점명을 더 알려주세요."])
            }
            place = candidate
        }
        guard let place else {
            return try output(["ok": false, "message": "현재 지도 결과에서 장소를 확인하지 못했어요. 다시 검색해 주세요."])
        }
        usedCalls.insert(call.callID)
        busy = true
        defer { busy = false }
        let session = conversation.sessionID
        let result = try await preview(place)
        try Task.checkCancellation()
        guard available(), conversation.sessionID == session,
              conversation.priorTurns(for: input) != nil else { throw CancellationError() }
            recentPlaces = [place]
            onSearchResults(recentPlaces)
        let providerDetails = usesGoogleMaps() ? try? await googleDetails(place.id) : nil
        let detailsObject = providerDetails?.data(using: .utf8).flatMap {
            try? JSONSerialization.jsonObject(with: $0)
        }
        return try output(["ok": true, "provider": usesGoogleMaps() ? "google_maps" : "kakao_map",
                           "name": place.name, "address": place.address,
                           "category": place.category, "phone": place.phone,
                           "kakao_place_url": place.kakaoPlaceURL?.absoluteString as Any? ?? NSNull(),
                           "google_place_details": detailsObject as Any? ?? NSNull(),
                           "google_place_details_available": providerDetails != nil,
                           "marker_shown": true, "distance_meters": result.distanceMeters as Any? ?? NSNull(),
                           "time_seconds": result.timeSeconds as Any? ?? NSNull(), "message": result.message])
    }

    private func freshNearby() -> MapNearbySnapshot? {
        guard let snapshot = nearby(), now() >= snapshot.recordedAtMS,
              now() - snapshot.recordedAtMS <= 60_000 else { return nil }
        return snapshot
    }
    static func uniqueMentionedPlace(in answer: String, among places: [PlaceCandidate]) -> PlaceCandidate? {
        let normalizedAnswer = answer.lowercased().filter { $0.isLetter || $0.isNumber }
        let matches = places.filter { place in
            let name = place.name.lowercased().filter { $0.isLetter || $0.isNumber }
            return name.count >= 3 && normalizedAnswer.contains(name)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func startRequested(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: #"^(?:네|응|좋아|그래)?\s*(?:안내\s*)?시작(?:해(?:\s*(?:줘|주세요))?|해주세요)?[.!?\s]*$"#, options: .regularExpression) != nil
            || MainNavigatePlaceTools.explicitNavigation(trimmed)
    }
}
