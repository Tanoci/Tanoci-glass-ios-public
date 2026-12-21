import Foundation

public struct PlaceConversationTurn: Equatable, Sendable {
    public enum Role: Sendable { case user, assistant }
    public let role: Role, text: String
    public init(_ role: Role, _ text: String) { self.role = role; self.text = text }
}
public enum ConversationPlaceScope: Equatable, Sendable {
    case currentLocation, around(anchor: String, statedCurrentLocation: Bool = false), region(String)
}
public struct ConversationPlaceSearchPlan: Equatable, Sendable {
    public let query: String, scope: ConversationPlaceScope?, inherited: Bool, locationStatementOnly: Bool
    public var currentLocation: Bool { scope == .currentLocation }
    public var namedNearby: NamedNearbyQuery? {
        guard case let .around(anchor,_) = scope else { return nil }; return .init(anchor:anchor,target:query)
    }
    public var scopeKind: String {
        switch scope { case .currentLocation: return "current_location"; case .around: return "named_anchor"; case .region: return "named_region"; case nil: return "unscoped" }
    }
    public init(query: String, scope: ConversationPlaceScope? = nil, inherited: Bool = false, locationStatementOnly: Bool = false) {
        self.query = query; self.scope = scope; self.inherited = inherited; self.locationStatementOnly = locationStatementOnly
    }
}

public enum ConversationNavigationRequest {
    public static func contextualDestination(_ destination: String, previous: String?) -> String {
        let branch = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let previous, branch.replacingOccurrences(of: " ", with: "").hasSuffix("점"),
              !previous.replacingOccurrences(of: " ", with: "").contains(branch.replacingOccurrences(of: " ", with: "")) else { return branch }
        let brand = regionAndName(previous)?.name ?? previous
        guard !brand.isEmpty, !brand.replacingOccurrences(of: " ", with: "").hasSuffix("점") else { return branch }
        return "\(brand) \(branch)"
    }
    private static func regionAndName(_ destination: String) -> (region: String, name: String)? {
        let words = destination.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count > 1 else { return nil }
        if KoreanPublicRegionPolicy.regionPrefix(words[0]) == words[0] || words[0].hasSuffix("동") {
            return (words[0], words.dropFirst().joined(separator: " "))
        }
        if KoreanPublicRegionPolicy.regionPrefix(words[words.count - 1]) == words[words.count - 1] || words[words.count - 1].hasSuffix("동") {
            return (words[words.count - 1], words.dropLast().joined(separator: " "))
        }
        return nil
    }
    public static func isGuidanceFollowUp(_ text: String) -> Bool {
        text.range(of: #"^(?:네|응|좋아|그래)?\s*(?:다시\s*)?(?:시작(?:해)?\s*안내|(?:길\s*)?안내(?:를)?\s*(?:시작(?:해)?|(?:좀\s*)?해\s*(?:줘|주세요|가자)?|부탁해(?:요)?)|길\s*찾기\s*해\s*(?:줘|주세요)|시작(?:해)?|가자|출발해)(?:\s*줘)?[.!?\s]*$|^(?:그럼\s*)?(?:거기|그곳|그쪽)(?:로|으로)?\s*(?:길\s*)?안내(?:해\s*(?:줘|주세요)?)?[.!?\s]*$"#, options: .regularExpression) != nil
    }
    public static func destinationForGuidance(_ question: String, priorUserQuestions: [String], latestAssistantAnswer: String? = nil) -> String? {
        if isGuidanceFollowUp(question) {
            if let answer = latestAssistantAnswer, let place = distanceAnswerPlaceName(answer) { return place }
            return priorUserQuestions.reversed().lazy
                .filter { nearbyGuidanceTarget($0) == nil }
                .compactMap { destinationQuery($0) ?? selectedPlaceName($0) }.first
        }
        return destinationQuery(question) ?? selectedPlaceName(question)
    }
    private static func distanceAnswerPlaceName(_ answer: String) -> String? {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = text.range(of: #"(?:은|는|이|가|까지|에서)\s*(?:(?:약\s*)?(?:몇|[0-9,]+)\s*(?:m|미터|km|킬로미터)|얼마나\s*멀|거리)"#, options: .regularExpression) else { return nil }
        let name = text[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return (2...60).contains(name.count) ? String(name) : nil
    }
    private static func selectedPlaceName(_ question: String) -> String? {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = text.range(of: #"(?:으?로\s*)?가자[.!?\s]*$"#, options: .regularExpression) else { return nil }
        let name = text[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return (2...60).contains(name.count) ? name : nil
    }
    public static func nearbyGuidanceTarget(_ question: String) -> String? {
        guard question.range(of: #"길\s*(?:찾기|안내)|가는\s*길|안내\s*(?:시작|해)"#, options: .regularExpression) != nil,
              let prefix = question.range(of: #"^(?:내\s*위치에서\s*)?(?:주변|근처|가까운)\s+"#, options: .regularExpression) else { return nil }
        let target = question[prefix.upperBound...].replacingOccurrences(
            of: #"(?:로|으로)?\s*(?:(?:가는\s*길|길\s*(?:찾기|안내))(?:\s*해)?|안내\s*(?:시작(?:해)?|해))(?:\s*(?:줘|주세요))?[.!?\s]*$"#,
            with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return target.isEmpty ? nil : target
    }
    public static func nearestGuidanceFollowUpTarget(
        _ question: String, priorUserQuestions: [String]
    ) -> String? {
        guard question.range(of: #"^(?:가장\s*)?가까운\s*(?:곳|데|매장)(?:으로|로)?\s*(?:길\s*)?안내\s*(?:시작(?:해)?|해\s*(?:줘|주세요)?)?[.!?\s]*$"#,
                             options: .regularExpression) != nil else { return nil }
        return priorUserQuestions.reversed().lazy
            .map { ConversationPlaceContext.plan($0) }
            .first { $0.scope != nil && !$0.query.isEmpty }?.query
    }
    public static func nearestNearbyGuidancePlace(
        target: String, places: ConversationNavigationPlaces?, nowMS: Int64
    ) -> PlaceCandidate? {
        guard let places else { return nil }
        let normalizedTarget = target.replacingOccurrences(of: " ", with: "")
        let nearest = places.places.compactMap {
            MainNavigationEvidenceAdmission.place(places, sessionID: places.sessionID, placeID: $0.id, nowMS: nowMS)
        }.filter {
            $0.name.replacingOccurrences(of: " ", with: "").contains(normalizedTarget) &&
            $0.distanceMetres != nil && $0.latitude != nil && $0.longitude != nil
        }.min { ($0.distanceMetres ?? .max) < ($1.distanceMetres ?? .max) }
        guard let nearest, let latitude = nearest.latitude, let longitude = nearest.longitude else { return nil }
        return PlaceCandidate(id: nearest.id, name: nearest.name, address: nearest.displayAddress,
                              latitude: latitude, longitude: longitude)
    }
    public static func destinationSearchQueries(_ destination: String) -> [String] {
        let query = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let road = query.range(of: #"[가-힣0-9]+(?:대로|로|길)\s*\d+(?:-\d+)?(?:번지)?\s+"#, options: .regularExpression) else {
            guard let (region, name) = regionAndName(query) else { return [query] }
            var queries = [query, name]
            let characters = Array(name)
            if characters.count >= 5 { queries.append("\(region) \(String(characters.dropFirst(2)))") }
            return queries
        }
        let placeName = query[road.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let address = query[road].trimmingCharacters(in: .whitespacesAndNewlines)
        return placeName.isEmpty ? [query] : [query, placeName, address]
    }
    public static func mentionedRoadAddresses(for destination: String, in replies: [String]) -> [String] {
        let name = (regionAndName(destination)?.name ?? destination).filter { !$0.isWhitespace }
        guard name.count >= 4 else { return [] }
        let suffix = String(name.suffix(3))
        let roadPattern = #"[가-힣0-9]+(?:대로|로|길)\s*\d+(?:-\d+)?(?:번지)?"#
        return replies.reversed().prefix(4).compactMap { reply in
            guard reply.filter({ !$0.isWhitespace }).contains(suffix),
                  let road = reply.range(of: roadPattern, options: .regularExpression) else { return nil }
            return String(reply[road])
        }
    }
    public static func matchingDestinations(_ destination: String, in places: [PlaceCandidate], requiredRoad: String? = nil) -> [PlaceCandidate] {
        if let category = genericCategoryQuery(destination) {
            let categoryName = category == "음식점" ? "음식점" : category.replacingOccurrences(of: "집", with: "")
            return places.filter { $0.category.contains(categoryName) }
        }
        func normalized(_ text: String) -> String {
            text.replacingOccurrences(of: #"\s+|번지"#, with: "", options: .regularExpression)
        }
        let query = normalized(destination)
        let regionName = regionAndName(destination)
        let region = regionName.map { normalized($0.region) } ?? ""
        let requestedName = normalized(regionName?.name ?? destination)
        func nearName(_ candidateName: String) -> Bool {
            let requested = Array(requestedName)
            let candidate = Array(normalized(candidateName))
            guard requested.count >= 4, candidate.count >= requested.count - 1 else { return false }
            for length in max(0, requested.count - 1)...min(candidate.count, requested.count + 1) {
                let prefix = Array(candidate.prefix(length))
                var left = 0
                var right = 0
                var edits = 0
                while left < requested.count && right < prefix.count {
                    if requested[left] == prefix[right] {
                        left += 1; right += 1
                    } else {
                        edits += 1
                        guard edits <= 1 else { break }
                        if requested.count > prefix.count { left += 1 }
                        else if requested.count < prefix.count { right += 1 }
                        else { left += 1; right += 1 }
                    }
                }
                if edits + requested.count - left + prefix.count - right <= 1 { return true }
            }
            return false
        }
        let roadPattern = #"[가-힣0-9]+(?:대로|로|길)\s*\d+(?:-\d+)?(?:번지)?"#
        let road = destination.range(of: roadPattern, options: .regularExpression)
            .map { normalized(String(destination[$0])) }
        let targetRoad = requiredRoad.map(normalized) ?? road
        return places.filter { place in
            let name = normalized(place.name)
            let address = normalized(place.address)
            let regionMatch = road == nil && !region.isEmpty && requestedName.count >= 4 &&
                (name.contains(requestedName) || nearName(place.name)) &&
                (address.contains(region) || name.contains(region.replacingOccurrences(of: "동", with: "")))
            let unscopedNameMatch = road == nil && region.isEmpty &&
                (nearName(place.name) || (requestedName.count >= 4 && name.contains(requestedName)))
            guard name.count >= 3, query == name || (road != nil && query.contains(name)) || regionMatch || unscopedNameMatch else { return false }
            return targetRoad.map { target in
                place.address.range(of: roadPattern, options: .regularExpression)
                    .map { normalized(String(place.address[$0])) } == target
            } ?? true
        }
    }
    public static func nearbyFoodSearchQuery(_ question: String) -> String? {
        guard NearbySearchPolicy.requestsCurrentLocation(question),
              question.range(of: #"(?:찾아|검색해|추천해)\s*(?:줘|주세요)?[.!?\s]*$"#, options: .regularExpression) != nil,
              let target = ConversationPlaceContext.searchTarget(question),
              isGenericPlaceCategory(target) else { return nil }
        return target
    }
    public static func hasExplicitLocation(_ destination: String) -> Bool {
        regionAndName(destination) != nil ||
            destination.range(of: #"[가-힣0-9]+(?:대로|로|길)\s*\d+"#, options: .regularExpression) != nil
    }
    public static func nearestMatchingDestination(_ destination: String, in places: [PlaceCandidate], from origin: NavigationPoint) -> PlaceCandidate? {
        let requestedName = destination.filter { !$0.isWhitespace }
        guard requestedName.count >= 2 else { return nil }
        let named = places.filter { place in
            let name = place.name.filter { !$0.isWhitespace }
            guard name.hasPrefix(requestedName) else { return false }
            let suffix = name.dropFirst(requestedName.count)
            return suffix.isEmpty || (suffix.count <= 12 && suffix.hasSuffix("점"))
        }
        let candidates = named.isEmpty ? matchingDestinations(destination, in: places) : named
        return candidates.min { first, second in
            let firstPoint = try? NavigationPoint(latitude: first.latitude, longitude: first.longitude)
            let secondPoint = try? NavigationPoint(latitude: second.latitude, longitude: second.longitude)
            return (firstPoint.map { WalkOnRouteGeometry.distance(origin, $0) } ?? .infinity) <
                (secondPoint.map { WalkOnRouteGeometry.distance(origin, $0) } ?? .infinity)
        }
    }
    public static func guidanceSearchCandidates(_ destination: String, in places: [PlaceCandidate], requiredRoad: String? = nil) -> (matched: Bool, places: [PlaceCandidate]) {
        let matches = matchingDestinations(destination, in: places, requiredRoad: requiredRoad)
        let requestedName = (regionAndName(destination)?.name ?? destination).filter { !$0.isWhitespace }
        let exact = matches.filter { $0.name.filter { !$0.isWhitespace } == requestedName }
        if exact.count == 1 { return (true, exact) }
        return matches.isEmpty ? (false, places) : (true, matches)
    }
    public static func exactNameMatches(_ destination: String, place: PlaceCandidate) -> Bool {
        let requestedName = regionAndName(destination)?.name ?? destination
        func normalized(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        return normalized(place.name).contains(normalized(requestedName))
    }
    public static func isGenericPlaceCategory(_ destination: String) -> Bool {
        genericCategoryQuery(destination) != nil
    }
    public static func genericCategoryQuery(_ destination: String) -> String? {
        switch destination.replacingOccurrences(of: " ", with: "") {
        case "맛집", "식당", "음식점", "밥집": return "음식점"
        case "중식점", "중식집", "중국집": return "중식"
        case "일식점", "일식집": return "일식"
        case "한식점", "한식집": return "한식"
        case "양식점", "양식집": return "양식"
        case "치킨집": return "치킨"
        case "고깃집": return "고기"
        case "카페": return "카페"
        default: return nil
        }
    }
    public static func promisedDestination(in answer: String) -> String? {
        guard let marker = answer.range(of: #"(?:으로|로)\s*(?:(?:가는\s*)?길(?:을)?\s*)?안내(?:해\s*드릴게요|(?:를)?\s*시작(?:합니다|할게요|하겠습니다)|하겠습니다)"#, options: .regularExpression) else { return nil }
        let prefix = answer[..<marker.lowerBound]
        let name = String(prefix.split(whereSeparator: { ".!?\n".contains($0) }).last ?? ""[...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:네|예|좋아요)[,，]?\s*"#, with: "", options: .regularExpression)
        guard !name.isEmpty, name.count <= 60,
              name.range(of: #"(?:여기|거기|그곳|이곳)(?:로|으로)?$"#, options: .regularExpression) == nil else { return nil }
        return name
    }
    public static func promisesGuidanceStart(_ answer: String) -> Bool {
        answer.range(of: #"안내(?:를)?\s*시작(?:합니다|할게요|하겠습니다)"#, options: .regularExpression) != nil
    }
    public static func confirmedPlace(for question: String, replies: [String],
                                      places: ConversationNavigationPlaces?, nowMS: Int64) -> PlaceCandidate? {
        let followUp = isGuidanceFollowUp(question)
        guard MainNavigatePlaceTools.explicitNavigation(question) || followUp,
              let places else { return nil }
        let candidates = places.places.compactMap {
            MainNavigationEvidenceAdmission.place(places, sessionID: places.sessionID,
                                                   placeID: $0.id, nowMS: nowMS)
        }.filter { $0.latitude != nil && $0.longitude != nil }
        func candidate(_ reply: String) -> RegisteredPlaceEvidence? {
            let normalized = reply.filter { !$0.isWhitespace }
            let matches = candidates.filter { normalized.contains($0.name.filter { !$0.isWhitespace }) }
            return matches.count == 1 ? matches[0] : nil
        }
        let lastReply = replies.last ?? ""
        let asksToStart = lastReply.range(of: #"길\s*안내.{0,12}시작할까요"#, options: .regularExpression) != nil
        let chosen = followUp
            ? (candidate(lastReply) ?? (asksToStart ? replies.dropLast().reversed().lazy.compactMap(candidate).first : nil))
            : (candidate(question) ?? replies.reversed().lazy.compactMap(candidate).first)
        guard let chosen, let latitude = chosen.latitude, let longitude = chosen.longitude else { return nil }
        return PlaceCandidate(id: chosen.id, name: chosen.name, address: chosen.displayAddress,
                              latitude: latitude, longitude: longitude)
    }
    public static func guidanceChoices(_ places: ConversationNavigationPlaces?, nowMS: Int64) -> [PlaceCandidate] {
        guard let places else { return [] }
        return places.places.compactMap { row in
            guard let verified = MainNavigationEvidenceAdmission.place(
                places, sessionID: places.sessionID, placeID: row.id, nowMS: nowMS),
                let latitude = verified.latitude, let longitude = verified.longitude else { return nil }
            return PlaceCandidate(id: verified.id, name: verified.name, address: verified.displayAddress,
                                  latitude: latitude, longitude: longitude)
        }
    }
    public static func destinationQuery(_ question: String, previousPlaceQuery: String? = nil) -> String? {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isGuidanceFollowUp(text) else { return nil }
        let directions = text.range(of: #"길\s*(?:찾기|안내)|가는\s*길|데려다\s*줘|안내\s*해|(?:로|으로|까지)\s*가\s*(?:자|줘|주세요)"#, options: .regularExpression) != nil
        let namedGo = SearchPattern.first(text, #"^(.+?)(?:로|으로|까지)\s*가\s*(?:줘|주세요|자)$"#, group: 1)
        let selection = previousPlaceQuery != nil &&
            text.range(of: #"(?:로|으로)\s*(?:해\s*줘|해주세요|안내해\s*줘)"#, options: .regularExpression) != nil
        guard directions || selection || namedGo != nil else { return nil }
        let stripped = namedGo ?? text.replacingOccurrences(
            of: #"(?:(?:로|으로)\s*)?(?:가는\s*길|길\s*(?:찾기|안내))(?:\s*(?:해\s*(?:줘|주세요)|알려\s*(?:줘|주세요)|해))?|찾아\s*(?:줘|주세요)|검색해\s*(?:줘|주세요)|데려다\s*줘|(?:로|으로|까지)\s*가\s*(?:자|줘|주세요)|(?:로|으로)\s*(?:해\s*줘|해주세요|안내해\s*줘)|(?:(?:로|으로)\s*)?안내\s*해\s*(?:줘|주세요)?|알려\s*(?:줘|주세요)"#,
            with: "", options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let query = PublicSearchQueryCleaner.cleanPlace(stripped.replacingOccurrences(
            of: #"\s*(?:로|으로|까지)\s*$"#, with: "", options: .regularExpression))
        let reference = ["거기", "그곳", "그걸"].contains(query) ||
            query.range(of: #"^[0-9]+번?$"#, options: .regularExpression) != nil
        return query.isEmpty || reference ? (previousPlaceQuery ?? "") : query
    }
}

/// No IO. Callers supply confirmed chronological turns and only fresh verified
/// scope/candidates; model-generated locations never establish a search region.
public enum ConversationPlaceContext {
    public static func searchTarget(_ question: String) -> String? {
        let cleaned = PublicSearchQueryCleaner.cleanPlace(question)
        let matches = PlaceContextText.matches(cleaned, PLACE_TARGET)
        guard let match = matches.first(where: { PlaceContextText.part(cleaned, $0.range) != "맛집" }) ?? matches.first else { return nil }
        return PlaceContextText.part(cleaned, match.range).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public static func isDistanceExpansionConsent(_ question: String) -> Bool {
        question.range(of: #"멀어도\s*괜찮|멀리\s*(?:있어도|가도)\s*괜찮|거리\s*상관없|더\s*멀리|범위\s*넓혀"#, options: .regularExpression) != nil
    }
    public enum SearchKind: Sendable { case local, general }
    public static func plan(_ question: String, history: [PlaceConversationTurn] = [], verifiedPreviousScope: ConversationPlaceScope? = nil) -> ConversationPlaceSearchPlan {
        let normalized = ConversationSpacing.normalize(trim(question))
        let clauses = FoodText.split(normalized,#"[.!?。]+\s*"#).filter { !trim($0).isEmpty }
        let last = trim(clauses.last ?? "")
        let superseding = clauses.count > 1 && clauses.dropLast().allSatisfy { has($0,PLACE_TARGET) && has($0,SEARCH_REQUEST) }
            && has(last,PLACE_TARGET) && has(last,SEARCH_REQUEST) && explicitRegion(PublicSearchQueryCleaner.cleanPlace(last)) != nil
            && !has(normalized,"말고|제외|비교|아닌|않|싫")
        let current = superseding ? last : normalized, cleaned = PublicSearchQueryCleaner.cleanPlace(current)
        let recentUsers = history.suffix(20).filter { $0.role == .user }.reversed()
        let previous = resolveScope(history,initial:verifiedPreviousScope)
        if let area = locationOnlyRegion(cleaned), let target = recentRescopeCategory(history) {
            return .init(query: "\(area) \(target)", scope: .region(area), inherited: true)
        }
        if let location = currentLocationStatement(current) {
            let tail = String(trim(PlaceContextText.suffix(current,location.end)).drop(while:{ ".,!?".contains($0) }))
            let explicit = placeTarget(tail)
            let wants = explicit != nil || has(tail,SEARCH_REQUEST) || NearbySearchPolicy.requestsCurrentLocation(tail)
            let target = explicit ?? recentUsers.lazy.compactMap { placeTarget($0.text) }.first ?? "맛집"
            return .init(query:target,scope:.around(anchor:location.anchor,statedCurrentLocation:true),inherited:explicit == nil && wants,locationStatementOnly:!wants)
        }
        if let nearby = NearbySearchPolicy.namedNearbyQuery(cleaned) { return .init(query:nearby.target,scope:.around(anchor:nearby.anchor)) }
        if let region = explicitRegion(cleaned) { return .init(query:cleaned,scope:.region(region)) }
        if requestsAlternativePlaces(current), let previous {
            let target = recentRescopeCategory(history) ?? "맛집"
            return .init(query:regionalQuery(target,previous),scope:previous,inherited:true)
        }
        if NearbySearchPolicy.requestsCurrentLocation(current) || NearbySearchPolicy.requestsCurrentLocation(cleaned) {
            let bare = isBareNearbyRescope(current), inherited = isBareNearbyRescope(current) ? recentRescopeCategory(history) : nil
            let area = NearbySearchPolicy.searchQuery(cleaned)
            let target = bare ? (inherited ?? cleaned) : (placeTarget(current) ?? ((!trim(area).isEmpty && !full(area,ONLY_REFERENCE)) ? area : nil) ?? recentUsers.lazy.compactMap { placeTarget($0.text) }.first ?? "맛집")
            let scope: ConversationPlaceScope
            if case .around(_,true) = previous, !has(current,EXPLICIT_GPS) { scope = previous! } else { scope = .currentLocation }
            return .init(query:target,scope:scope,inherited:inherited != nil || scope != .currentLocation)
        }
        if let previous, isEllipticalPlaceSearch(current) { return .init(query:regionalQuery(cleaned,previous),scope:previous,inherited:true) }
        if let target = placeTarget(current), has(current, SEARCH_REQUEST), !has(current, NON_PLACE_TOPIC) {
            return .init(query: target, scope: .currentLocation)
        }
        return .init(query:cleaned)
    }
    public static func scope(history: [PlaceConversationTurn]) -> ConversationPlaceScope? { resolveScope(history,initial:nil) }
    public static func shouldDiscardTravelEvidence(_ question: String, history: [PlaceConversationTurn]) -> Bool {
        let recent = Array((history + [.init(.user,question)]).suffix(20))
        return recent.contains { $0.role == .user && JapanTravelIntent.isTravelPlanning($0.text) } && scope(history:recent) == nil
    }
    public static func contextualRecommendationQuestion(_ question: String, history: [PlaceConversationTurn]) -> String {
        guard isBareNearbyRescope(question) || requestsAlternativePlaces(question), let category = recentRescopeCategory(history) else { return question }
        return question + " " + category
    }
    public static func requestsAlternativePlaces(_ question: String) -> Bool {
        full(trim(question),#"^(?:그럼\s*)?다른\s*곳(?:은|도)?\s*(?:없어|있어|없나요|있나요|추천해\s*줘|찾아\s*줘)[?.! ]*$"#)
    }
    public static func isFactQuestion(_ question: String) -> Bool { has(question,PLACE_FACT) }
    public static func isDetailQuestion(_ question: String) -> Bool {
        detailMarkers.contains { question.contains($0) } || PlaceTranscriptWording.isTasteEvaluation(question) || isBareEvaluation(question)
    }
    public static func searchKind(_ question: String) -> SearchKind {
        if isFactQuestion(question) { return .local }
        if PlaceTranscriptWording.isTasteEvaluation(question) || isBareEvaluation(question) { return .general }
        if has(question,PLACE_TARGET) && !has(question,PLACE_DOCUMENT_DETAIL) { return .local }
        return isDetailQuestion(question) ? .general : .local
    }
    public static func localFactQuery(_ question: String) -> String {
        let name = trim(SearchPattern.replace(SearchPattern.replace(question,FACT_QUERY_WORDS," "),#"[?.!,~…]"#," "))
        return name.isEmpty ? "" : PublicSearchQueryCleaner.cleanPlace(name)
    }
    public static func isBareEvaluation(_ question: String) -> Bool { full(SearchPattern.trimEnd(trim(question),"?!.~… "),BARE_PLACE_EVALUATION) }
    public static func isBareDetail(_ question: String) -> Bool {
        guard isDetailQuestion(question), !has(question,NON_PLACE_TOPIC) else { return false }
        if isBareEvaluation(question) { return true }
        let words = SearchPattern.replace(question,DETAIL_WORDS," "), fillers = SearchPattern.replace(words,DETAIL_FILLERS," ")
        return trim(SearchPattern.replace(fillers,#"[?.!,~…]"#," ")).isEmpty
    }
    public static func unresolvedClarification(_ question: String, history: [PlaceConversationTurn], verifiedCandidates: [String]) -> String? {
        if unknownRestaurantAreaModifier(question) != nil && scope(history:history) != nil { return "어느 지역의 맛집을 찾을까요? 동네나 도시 이름을 말씀해 주세요." }
        if isBareNearbyRescope(question) && recentRescopeCategory(history) == nil { return "주변에서 무엇을 찾을까요? 음식 종류나 찾으시는 장소를 말씀해 주세요." }
        guard isBareEvaluation(question) else { return nil }
        let latest = history.reversed().first { $0.role == .user && !trim($0.text).isEmpty && !full(trim($0.text),ACKNOWLEDGEMENT) }?.text ?? ""
        if !has(question,"곳|집|가게") && (has(latest,NON_PLACE_TOPIC) || latest.contains("인물")) { return nil }
        return referencedCandidate(question,history:history,candidates:verifiedCandidates) == nil ? "어느 가게를 말씀하시는 건가요? 이름을 알려 주세요." : nil
    }
    public static func referencedCandidate(_ question: String, history: [PlaceConversationTurn], candidates: [String]) -> String? {
        guard !candidates.isEmpty, !PlaceTranscriptWording.requiresLiteral(question), currentLocationStatement(question) == nil, !has(question,NON_PLACE_TOPIC) else { return nil }
        let area = explicitRegion(PublicSearchQueryCleaner.cleanPlace(question)) != nil
        let explicit = candidates.filter { question.contains($0) || !area && mentionIndex(question,$0,candidates) >= 0 }
        if explicit.count == 1 { return explicit[0] }; if area { return nil }
        guard has(question,PLACE_REFERENCE) || isBareDetail(question) || full(trim(question),BARE_SELECTED_DIRECTIONS) else { return nil }
        let ordinal = ordinal(question)
        if ordinal == nil, let selected = selectedContinuation(question,history:history,candidates:candidates) { return selected.name }
        guard let answer = history.suffix(8).reversed().first(where:{ $0.role == .assistant && !full(trim($0.text),ACKNOWLEDGEMENT) })?.text else { return nil }
        let mentioned = candidates.filter { mentionIndex(answer,$0,candidates) >= 0 }.sorted { mentionIndex(answer,$0,candidates) < mentionIndex(answer,$1,candidates) }
        if let ordinal { return ordinal < mentioned.count ? mentioned[ordinal] : nil }
        return mentioned.count == 1 ? mentioned[0] : nil
    }
    public static func cachedFactEvidence(_ question: String, history: [PlaceConversationTurn], evidence: String) -> String? {
        guard isFactQuestion(question), !PlaceTranscriptWording.requiresLiteral(question) else { return nil }
        let lines = Array(FoodText.split(evidence,#"\r\n|\n|\r"#).filter { !trim($0).isEmpty }.prefix(5))
        let names = lines.map { trim($0.components(separatedBy:" — ")[0]) }
        guard let selected = referencedCandidate(question,history:history,candidates:names), let line = lines.first(where:{ trim($0.components(separatedBy:" — ")[0]) == selected }), line.components(separatedBy:" — ").count >= 3 else { return nil }
        if has(question,"전화|연락처|번호") && !has(line,#"0[0-9]{1,2}-?[0-9]{3,4}-?[0-9]{4}"#) { return nil }
        return line
    }
    static func explicitRegion(_ question: String) -> String? {
        guard !has(question,NON_PLACE_TOPIC), has(question,PLACE_TARGET) || isDetailQuestion(question) else { return nil }
        return JapanTravelIntent.regionPrefix(question) ?? KoreanPublicRegionPolicy.regionPrefix(question) ?? SearchPattern.first(question,EXPLICIT_REGION,group:1).map(trim)
    }
    private static func resolveScope(_ history: [PlaceConversationTurn], initial: ConversationPlaceScope?) -> ConversationPlaceScope? {
        var scope = initial
        for turn in history.suffix(20) where turn.role == .user {
            if JapanTravelIntent.isTravelPlanning(turn.text) { scope = JapanTravelIntent.explicitTravelRegion(turn.text).map(ConversationPlaceScope.region) }
            else if let next = scopeFromQuestion(turn.text,previous:scope) { scope = next }
        }
        return scope
    }
    private static func scopeFromQuestion(_ question: String, previous: ConversationPlaceScope?) -> ConversationPlaceScope? {
        if let location = currentLocationStatement(question) { return .around(anchor:location.anchor,statedCurrentLocation:true) }
        if let region = JapanTravelIntent.explicitTravelRegion(question) { return .region(region) }
        let cleaned = PublicSearchQueryCleaner.cleanPlace(question)
        if let nearby = NearbySearchPolicy.namedNearbyQuery(cleaned) { return .around(anchor:nearby.anchor) }
        if let region = explicitRegion(cleaned) { return .region(region) }
        if NearbySearchPolicy.requestsCurrentLocation(question) || NearbySearchPolicy.requestsCurrentLocation(cleaned) {
            if case .around(_,true) = previous, !has(question,EXPLICIT_GPS) { return previous }; return .currentLocation
        }
        return nil
    }
    private static func currentLocationStatement(_ question: String) -> (anchor:String,end:Int)? {
        for pattern in locationStatements {
            guard let match = PlaceContextText.matches(question,pattern).first else { continue }
            let anchor = SearchPattern.trimEnd(trim(PlaceContextText.part(question,match.range(at:1))),".,!?")
            guard (2...80).contains(anchor.utf16.count), has(anchor,LOCATION_NOUN) || JapanTravelIntent.isJapanRelated(anchor) else { return nil }
            return (anchor,NSMaxRange(match.range))
        }
        return nil
    }
    private static func placeTarget(_ question: String) -> String? {
        guard !has(question,NON_PLACE_TOPIC) else { return nil }
        let without = currentLocationStatement(question).map { PlaceContextText.suffix(question,$0.end) } ?? question
        let area = NearbySearchPolicy.searchQuery(PublicSearchQueryCleaner.cleanPlace(without))
        let cleaned = explicitRegion(area).map { trim(PlaceContextText.removePrefix(area,$0)) } ?? area
        guard let match = PlaceContextText.matches(cleaned,PLACE_TARGET).first else { return nil }
        return match.range.location <= 12 && !has(PlaceContextText.part(cleaned,NSRange(location:0,length:match.range.location)),LOCATION_NOUN) ? cleaned : PlaceContextText.part(cleaned,match.range)
    }
    private static func isBareNearbyRescope(_ question: String) -> Bool {
        guard question.utf16.count <= 100, NearbySearchPolicy.requestsCurrentLocation(question) else { return false }
        let cleaned = PublicSearchQueryCleaner.cleanPlace(question), remainder = NearbySearchPolicy.searchQuery(cleaned)
        return full(cleaned,BARE_NEARBY_SCOPE) || full(remainder,BARE_NEARBY_SCOPE) || full(remainder,ONLY_REFERENCE)
    }
    private static func recentRescopeCategory(_ history: [PlaceConversationTurn]) -> String? {
        for turn in history.suffix(20).reversed() where turn.role == .user {
            let text = trim(turn.text)
            if text.isEmpty || full(text,ACKNOWLEDGEMENT) { continue }
            if text.utf16.count > 200 || has(text,NON_PLACE_TOPIC) || has(text,RESCOPE_TOPIC_BREAK) { return nil }
            if isBareNearbyRescope(text) || currentLocationStatement(text) != nil && placeTarget(text) == nil { continue }
            let replacement = PlaceContextText.matches(text,RESCOPE_CATEGORY_CONTRAST).last
            let focus = replacement.map { PlaceContextText.suffix(text,NSMaxRange($0.range)) } ?? text
            if has(focus,RESCOPE_CATEGORY_NEGATION) { return nil }
            var seen = Set<String>()
            let targets = SearchPattern.matches(focus,PLACE_TARGET).map { SearchPattern.replace($0,#"\s+"#," ") }.filter { seen.insert($0).inserted }
            return targets.count == 1 ? targets[0] : nil
        }
        return nil
    }
    private static func isEllipticalPlaceSearch(_ question: String) -> Bool {
        question.utf16.count <= 100 && !has(question,NON_PLACE_TOPIC) && (has(question,PLACE_TARGET) || has(question,REGIONAL_FOLLOW_UP)) && explicitRegion(question) == nil && unknownRestaurantAreaModifier(question) == nil
    }
    private static func locationOnlyRegion(_ question: String) -> String? {
        guard question.utf16.count <= 80, !has(question, NON_PLACE_TOPIC),
              full(trim(question), #"^(?:[가-힣]{1,12}\s+){0,3}[가-힣]{1,12}(?:시|군|구|읍|면|동|역)(?:\s*(?:지점|근처|부근|쪽))?$"#) else { return nil }
        return trim(SearchPattern.replace(trim(question), #"\s*(?:지점|근처|부근|쪽)$"#, ""))
    }
    private static func unknownRestaurantAreaModifier(_ question: String) -> String? {
        guard question.utf16.count <= 100, !has(question,NON_PLACE_TOPIC), !NearbySearchPolicy.requestsCurrentLocation(question), !isFactQuestion(question), !isDetailQuestion(question) else { return nil }
        let cleaned = PublicSearchQueryCleaner.cleanPlace(question)
        guard explicitRegion(cleaned) == nil, NearbySearchPolicy.namedNearbyQuery(cleaned) == nil, full(cleaned,UNKNOWN_RESTAURANT_AREA), let modifier = SearchPattern.first(cleaned,UNKNOWN_RESTAURANT_AREA,group:1) else { return nil }
        guard !qualityModifiers.contains(modifier), !full(modifier,RESTAURANT_ADJECTIVE), PersonalizedPlaceQuery.matchesExplicitFood(modifier,observed:"") else { return nil }
        return modifier
    }
    private struct Selection { let name: String? }
    private static func selectedContinuation(_ question: String, history: [PlaceConversationTurn], candidates: [String]) -> Selection? {
        let recent = Array(history.suffix(20)); var invalidated = breaksSelection(question,candidates:candidates)
        for index in recent.indices.reversed() where recent[index].role == .user {
            let text = recent[index].text
            if let subject = selectionSubject(text) {
                guard !invalidated, let answer = recent.prefix(index).reversed().first(where:{ $0.role == .assistant && !full(trim($0.text),ACKNOWLEDGEMENT) })?.text,
                      let spoken = completeSpokenList(answer), spoken.count == candidates.count, Set(spoken) == Set(candidates) else { return .init(name:nil) }
                if full(subject,SELECTION_ORDINAL) {
                    let index = ordinal(subject) ?? -1; return .init(name:index >= 0 && index < spoken.count ? spoken[index] : nil)
                }
                let named = candidates.filter { $0 == subject }; return .init(name:named.count == 1 ? named[0] : nil)
            }
            if breaksSelection(text,candidates:candidates) { invalidated = true }
        }
        return nil
    }
    private static func selectionSubject(_ text: String) -> String? {
        guard !text.contains("?"), !PlaceTranscriptWording.requiresLiteral(text), !has(text,SELECTION_QUESTION), let ending = PlaceContextText.matches(trim(text),SELECTION_ENDING).first else { return nil }
        let subject = trim(SearchPattern.replace(PlaceContextText.part(trim(text),NSRange(location:0,length:ending.range.location)),SELECTION_PREFIX))
        return subject.isEmpty ? nil : subject
    }
    private static func breaksSelection(_ text: String, candidates: [String]) -> Bool {
        if trim(text).isEmpty || full(trim(text),ACKNOWLEDGEMENT) || full(trim(text),SHORT_SELECTION_ACK) { return false }
        if PlaceTranscriptWording.requiresLiteral(text) || has(text,NON_PLACE_TOPIC) || has(text,SELECTION_NEW_TOPIC) || JapanTravelIntent.isTravelPlanning(text) || currentLocationStatement(text) != nil || explicitRegion(PublicSearchQueryCleaner.cleanPlace(text)) != nil { return true }
        if has(text,PLACE_TARGET) && !isDetailQuestion(text) && !candidates.contains(where:{ text.contains($0) }) { return true }
        return !has(text,PLACE_REFERENCE) && !isDetailQuestion(text) && !isFactQuestion(text) && !candidates.contains(where:{ text.contains($0) })
    }
    private static func completeSpokenList(_ answer: String) -> [String]? {
        let rows = PlaceContextText.matches(answer,SPOKEN_PLACE_ENTRY)
        if !rows.isEmpty {
            let numbers = rows.map { row -> Int in let word = PlaceContextText.part(answer,row.range(at:1)); return ["첫":1,"두":2,"세":3][word] ?? Int(word) ?? 0 }
            guard numbers == Array(1...rows.count) else { return nil }
            let names = rows.map { trim(PlaceContextText.part(answer,$0.range(at:2))) }; return Set(names).count == names.count ? names : nil
        }
        return SearchPattern.first(answer,SPOKEN_SINGLE_PLACE,group:1).map { [trim($0)] }
    }
    private static func ordinal(_ question: String) -> Int? {
        for (index,pattern) in [#"첫\s*번째|첫째|1\s*번"#,#"두\s*번째|둘째|2\s*번"#,#"세\s*번째|셋째|3\s*번"#].enumerated() where has(question,pattern) { return index }; return nil
    }
    private static func mentionIndex(_ text: String, _ name: String, _ all: [String]) -> Int {
        let direct = (text as NSString).range(of:name)
        if direct.location != NSNotFound { return direct.location }
        guard let space = name.lastIndex(of:" "), name[space...].hasSuffix("점") else { return -1 }
        let base = String(name[..<space]); guard base.utf16.count >= 2, all.filter({ $0 == base || $0.hasPrefix(base+" ") }).count == 1 else { return -1 }
        let range = (text as NSString).range(of:base); return range.location == NSNotFound ? -1 : range.location
    }
    private static func regionalQuery(_ target: String, _ scope: ConversationPlaceScope) -> String { if case let .region(region) = scope { return region + " " + target }; return target }
    private static func trim(_ text: String) -> String { text.trimmingCharacters(in:.whitespacesAndNewlines) }
    private static func has(_ text: String, _ pattern: String) -> Bool { SearchPattern.has(text,pattern) }
    private static func full(_ text: String, _ pattern: String) -> Bool { SearchPattern.full(text,pattern) }
    private static let qualityModifiers: Set<String> = ["맛난","가성비","혼밥","데이트","회식","루프탑","아침","점심","저녁","야식","야외","실내"]
    private static let detailMarkers = ["안주","메뉴","뭐가 맛","맛있는","대표 음식","추천 음식","가격","후기","리뷰","영업시간","몇 시","예약","주소","어디","어딨","위치","가는 길","길찾기","전화","연락처","몇 층","주차"]
    private static let locationStatements = [
        #"(?:여기는|여기가|여긴|여기|이곳은|현재\s*위치는|지금\s*있는\s*곳은)\s*(.{2,80}?)(?:이거든|거든|이라고|라고|이니까|니까|인데|이에요|예요|입니다|이야|야)(?=[,.!?\s]|$)"#,
        #"(?:나는\s*)?(?:지금|현재)\s+(.{2,80}?)(?:에|에서)\s*(?:있어|있어요|있습니다|있는\s*중이야|와\s*있어)(?=[,.!?\s]|$)"#,
        #"(?:나는\s*)?(?:지금|현재)\s+(.{2,80}?)(?:이에요|예요|입니다|이야|야)(?=[,.!?\s]|$)"#,
        #"(?:나는\s*)?(.{2,80}?)(?:에|에서)\s*(?:왔어|왔어요|도착했어|도착했어요|머물고\s*있어)(?=[,.!?\s]|$)"#
    ]

    static let BARE_PLACE_EVALUATION = #"(?:맛\s*(?:이\s*)?(?:있|없)(?:어(?:요)?|나(?:요)?|니|냐(?:고)?|을까(?:요)?|죠)|맛(?:은|이)?\s*어때(?:요)?|(?:맛있는|괜찮은)\s*(?:곳|집|가게)(?:이야|인가요|인가|예요|이에요|이니|이냐(?:고)?))"#
    static let BARE_SELECTED_DIRECTIONS = #"(?:가는\s*길|길찾기)(?:은|는|을|를)?(?:\s*(?:알려\s*(?:줘|주세요)|해\s*줘))?[.!?\s]*"#
    static let SELECTION_ENDING = #"(?:으로|로)?\s*(?:선택할게|선택하자|선택해\s*줘|정할게|할게|하자|갈게|가자)(?:요)?[.!~…\s]*$"#
    static let SELECTION_PREFIX = #"^(?:(?:그럼|그러면|좋아|응|네|그중에서|그중)\s*[,!]?[\s]*)+"#
    static let SELECTION_ORDINAL = #"(?:첫\s*번째|첫째|두\s*번째|둘째|세\s*번째|셋째|[123]\s*번(?:째)?)(?:\s*(?:가게|곳|집))?"#
    static let SELECTION_QUESTION = #"어때|어떨|할까|갈까|좋을까|어디|주소|메뉴|후기|리뷰"#
    static let SELECTION_NEW_TOPIC = #"날씨|주식|시세|환율|비트코인|농담|노래|영화|다른\s*(?:질문|주제|얘기|이야기)|그만|취소|싫|거절|다시\s*(?:추천|찾아|검색)"#
    static let SHORT_SELECTION_ACK = #"(?:좋아|알았어|오케이|그래)[.!\s]*"#
    static let SPOKEN_PLACE_ENTRY = #"(?<![0-9])([1-5]|첫|두|세)\s*번째는\s+([^.!?\n]{1,160}?)(?:입니다|이에요|예요)(?=[.!?\s]|$)"#
    static let SPOKEN_SINGLE_PLACE = #"확인한\s*곳은\s+([^.!?\n]{1,160}?)(?:입니다|이에요|예요)(?=[.!?\s]|$)"#
    static let REGIONAL_FOLLOW_UP = #"뭐가\s*(?:제일\s*)?유명|어디가\s*(?:제일\s*)?유명|가볼\s*만한|볼거리|관광지|명소|뭘\s*봐|무엇을\s*봐|뭐\s*먹|추천해"#
    static let LOCATION_NOUN = #"[가-힣]{1,}(?:동|구|시|군|읍|면|역)|갤러리|아파트|빌딩|센터|공원|시장|백화점"#
    static let EXPLICIT_REGION = #"^(?:그럼\s+|아니\s+)?((?:(?:서울|부산|대구|인천|광주|대전|울산|세종|제주)|[가-힣]{2,}(?:특별시|광역시|시|군|구|읍|면|동|역)))(?=\s|맛집|식당|술집|카페|치킨)"#
    static let UNKNOWN_RESTAURANT_AREA = #"([가-힣]{2,12})\s*(?:맛집|식당|음식점|레스토랑)(?:\s+.*)?"#
    static let RESTAURANT_ADJECTIVE = #"[가-힣]{2,}(?:있는|없는|하는|되는|나는|한|운|로운|적인)"#
    static let PLACE_TARGET = #"피크닉\s*(?:장소|명소|공원)?|공원|떡볶이\s*맛집|백화점|일식점|일식집|중식점|중식집|중국집|한식점|양식점|영화관|프리미엄아울렛|아울렛|쇼핑몰|복합몰|대형마트|음식점|치킨집|고깃집|맛집|술집|식당|밥집|카페|호프|포차|이자카야|횟집|치킨|모텔|여관|노래방|편의점|약국|주유소|주차장|세차장|미용실"#
    static let PLACE_DOCUMENT_DETAIL = #"안주|메뉴|대표\s*음식|추천\s*음식|가격|후기|리뷰|영업시간|몇\s*시|예약|몇\s*층|주차"#
    static let SEARCH_REQUEST = #"추천|찾아|검색|알려|가까운|근처|주변"#
    static let EXPLICIT_GPS = #"GPS|gps|휴대폰\s*위치|핸드폰\s*위치|스마트폰\s*위치|현재\s*위치|지금\s*위치"#
    static let NON_PLACE_TOPIC = #"출신|고향|나이|몇\s*살|배우|가수|레시피|조리법|만드는\s*법|요리법|역사|뜻이|뜻은|뜻을"#
    static let PLACE_REFERENCE = #"거기|그\s*(?:집|곳|가게|식당)|저\s*(?:집|곳|폰)|방금|아까|첫\s*번째|두\s*번째|세\s*번째|[123]\s*번"#
    static let PLACE_FACT = #"주소|어딨|어딨어|어디\s*(?:있|야|예요)|위치|전화|연락처|가는\s*길|길찾기"#
    static let DETAIL_WORDS = #"주소|위치|전화(?:번호)?|연락처|영업시간|메뉴|안주|가격|후기|리뷰|어딨어|어디야|어디|몇\s*시|뭐가\s*맛있어"#
    static let DETAIL_FILLERS = #"알려\s*(?:줘|주세요)|알아|좀|그럼|그러면|방금|아까|은|는|이|가|을|를|도|요|있어|있나요|어때"#
    static let ONLY_REFERENCE = #"(?:로|으로|추천해줘야지|추천|알려|줘|주세요|여기|거기|이곳|좀|\s)+"#
    static let BARE_NEARBY_SCOPE = #"(?:(?:내|여기|이곳|이|현재\s*위치|지금\s*위치)(?:에서)?\s*)?(?:근처|주변|근방)(?:으로|로|에서|에|의)?(?:만|도)?"#
    static let RESCOPE_TOPIC_BREAK = #"날씨|환율|주식|시세|뉴스|인물|노래|영화(?!관)|다른\s*(?:질문|주제|얘기|이야기)|친구|가족|지인|연락처|주소록|예약번호|비밀번호|계좌|여권|프롬프트"#
    static let RESCOPE_CATEGORY_CONTRAST = #"말고|빼고|아니라|아니고|대신|제외하고"#
    static let RESCOPE_CATEGORY_NEGATION = #"말아|싫|제외|원하지\s*않|아니(?:야|에요|라고|다)"#
    static let ACKNOWLEDGEMENT = #"(?:네|응|좋아요|알겠어요|알겠습니다|맞아요|그렇군요|도움이\s*되셨으면\s*좋겠어요)[.!\s]*"#
    static let FACT_QUERY_WORDS = #"(?:거기|그\s*집|그\s*곳|방금|아까)|(?:주소|위치|전화번호|전화|연락처|가는\s*길|길찾기)(?:는|은|을|를|도)?|어딨어|어디\s*있어|어디야"#

}

/// Literal transcript guards only; no phonetic/ASR substitution is implemented here.
public enum PlaceTranscriptWording {
    public static func isTasteEvaluation(_ text: String) -> Bool { SearchPattern.has(text,TASTE_EVALUATION) }
    public static func requiresLiteral(_ text: String) -> Bool { [CORRECTION,LOCATION_ASSERTION,SEPARATE_NEGATION].contains { SearchPattern.has(text,$0) } }
    static let CORRECTION = #"(?:^|\s)아니(?:요|야|에요|고)?(?:[,!.]|\s|$)|말고(?!기)|아니라"#
    static let LOCATION_ASSERTION = #"(?:여기|여긴|이곳|현재\s*위치|지금\s*위치)(?:는|은|가|이)?\s+.+(?:라고|이라고|거든|거야|이야|입니다|예요|이에요|니까)|(?:여기는|여긴|이곳은)\s+[가-힣]{2,20}(?:시|군|구|읍|면|동|리|역)"#
    static let SEPARATE_NEGATION = #"(?:^|\s)(?:안|못)\s+"#
    static let TASTE_EVALUATION = #"맛\s*(?:(?:이\s*)?(?:있|없)(?:어(?!\s*보이(?:는|던))|나|니|냐|는지|을까|을지|겠|지|죠)|(?:은|이)?\s*(?:어때|어떻|어떤))"#

}

public struct RecentPlaceSearchEvidence: Sendable {
    public static let ttlMS: Int64 = 300_000
    public let sessionID: String, text: String, storedAtMS: Int64, scope: ConversationPlaceScope?
    public init(sessionID: String, text: String, storedAtMS: Int64, scope: ConversationPlaceScope?) {
        self.sessionID = sessionID; self.text = text; self.storedAtMS = storedAtMS; self.scope = scope
    }
    public var names: [String] {
        var seen = Set<String>()
        return Array(FoodText.split(text,#"\r\n|\n|\r"#).filter { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
            .map { $0.components(separatedBy:" — ")[0].trimmingCharacters(in:.whitespacesAndNewlines) }.filter { seen.insert($0).inserted }.prefix(5))
    }
    public func active(sessionID: String?, nowMS: Int64) -> Bool {
        let (age,overflow) = nowMS.subtractingReportingOverflow(storedAtMS)
        return sessionID != nil && sessionID == self.sessionID && !overflow && (0...Self.ttlMS).contains(age)
    }
}

enum PlaceContextText {
    static func matches(_ text: String, _ pattern: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern:pattern) else { return [] }
        return regex.matches(in:text,range:NSRange(location:0,length:text.utf16.count))
    }
    static func part(_ text: String, _ range: NSRange) -> String { (text as NSString).substring(with:range) }
    static func suffix(_ text: String, _ start: Int) -> String { (text as NSString).substring(from:start) }
    static func removePrefix(_ text: String, _ prefix: String) -> String { text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text }
}
