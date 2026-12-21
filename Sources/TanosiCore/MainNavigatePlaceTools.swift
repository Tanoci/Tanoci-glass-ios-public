import Foundation

public struct ConversationNavigationPlaces: Sendable {
    public let sessionID: String, places: [RegisteredPlaceEvidence]
    public init(sessionID: String, places: [RegisteredPlaceEvidence]) { self.sessionID = sessionID; self.places = places }
}
public enum MainNavigationEvidenceAdmission {
    public static func place(_ snapshot: ConversationNavigationPlaces?, sessionID: String, placeID: String, nowMS: Int64) -> RegisteredPlaceEvidence? {
        guard !sessionID.isEmpty, !placeID.isEmpty, let snapshot, snapshot.sessionID == sessionID,
              snapshot.places.filter({ $0.id == placeID }).count == 1,
              let row = snapshot.places.first(where:{ $0.id == placeID }), let place = RegisteredPlaceEvidencePolicy.visible(row),
              nowMS >= place.retrievedAtMS else { return nil }
        let age = nowMS.subtractingReportingOverflow(place.retrievedAtMS)
        return !age.overflow && age.partialValue <= 300_000 ? place : nil
    }
}
public struct ConversationWalkingStart: Sendable {
    public let id: UUID, destination: PlaceCandidate, origin: NavigationPoint, route: NavigationRoute
    public init(id: UUID, destination: PlaceCandidate, origin: NavigationPoint, route: NavigationRoute) {
        self.id = id; self.destination = destination; self.origin = origin; self.route = route
    }
}
public enum ConversationWalkingFailure: String, Sendable {
    case foregroundRequired = "foreground_required", serverConsentRequired = "server_navigation_consent_required"
    case preciseLocationRequired = "precise_location_required", locationServicesDisabled = "location_services_disabled"
    case destinationNotCurrent = "destination_not_in_current_results", coordinatesMissing = "destination_coordinates_missing"
    case explicitNavigationRequired = "explicit_navigation_required", invalidArguments = "invalid_arguments"
    case busy, duplicate, sessionLimit = "session_limit", confirmedInputRequired = "confirmed_input_required"
    case preparationFailed = "route_preparation_failed", preparationTimeout = "route_preparation_timeout"
    case startRejected = "navigation_start_rejected", serviceFailed = "navigation_service_failed"
    public var message: String {
        switch self {
        case .foregroundRequired: return "앱의 AI 대화 화면을 열고 길 안내를 다시 요청해 주세요."
        case .serverConsentRequired: return "길 안내 메뉴에서 정확한 출발·목적지 좌표의 서버 전송에 동의한 뒤 다시 요청해 주세요."
        case .preciseLocationRequired: return "보행 안내에는 정확한 위치 권한이 필요해요. iPhone 설정에서 타노시 위치 접근을 확인해 주세요."
        case .locationServicesDisabled: return "iPhone 위치 서비스가 꺼져 있어요. 위치 서비스를 켜고 다시 요청해 주세요."
        case .destinationNotCurrent: return "현재 대화에서 최근 검색한 장소를 확인하지 못했어요. 목적지를 다시 검색해 주세요."
        case .coordinatesMissing: return "선택한 장소의 실제 좌표가 없어 경로를 준비하지 못했어요."
        case .explicitNavigationRequired: return "선택한 장소로 길 안내를 시작할까요?"
        case .invalidArguments: return "길 안내할 장소를 확인하지 못했어요. 검색한 장소를 다시 선택해 주세요."
        case .busy: return "이전 길 안내 요청을 처리하고 있어요."
        case .duplicate: return "이 발화의 길 안내 요청은 이미 처리했어요. 현재 안내 상태를 확인해 주세요."
        case .sessionLimit: return "AI 대화를 다시 시작한 뒤 길 안내를 요청해 주세요."
        case .confirmedInputRequired: return "길 안내를 요청한 말씀을 확인하지 못했어요. 다시 말씀해 주세요."
        case .preparationFailed: return "보행 경로를 준비하지 못했어요. 목적지와 위치 상태를 확인해 주세요."
        case .preparationTimeout: return "보행 경로 준비 시간이 초과됐어요. 대화는 계속할 수 있어요."
        case .startRejected: return "보행 안내 시작 요청을 적용하지 못했어요. 현재 안내 상태를 확인해 주세요."
        case .serviceFailed: return "보행 위치 서비스의 실행을 확인하지 못했어요. 현재 안내 상태를 확인해 주세요."
        }
    }
}
/// #377: TANOCI is in the background, where walking guidance cannot start: a notification starts it when tapped.
public struct NavigationDeferred: Error, Sendable {
    public let destination: String
    public init(destination: String) { self.destination = destination }
}
/// #377: the destination is far for walking: ask before starting (or say it cannot be walked).
public struct NavigationFar: Error, Sendable {
    public let destination: String, address: String, meters: Int, walkable: Bool
    public init(destination: String, address: String, meters: Int, walkable: Bool) {
        self.destination = destination; self.address = address; self.meters = meters; self.walkable = walkable
    }
}
/// #377: set while a navigate_place call carries confirm_far="yes" (the user agreed to walk a long way).
@MainActor public enum NavigationDistanceConsent { public static var confirmed = false }
/// #377: "다산역" must find the station before shops named "… 다산역점".
public enum NavigationCandidateRanking {
    /// 0: the place itself (same name, or the station of that name), 1: starts with the name, 2: others.
    public static func rank(query: String, name: String, category: String) -> Int {
        func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let wanted = key(query), place = key(name)
        guard !wanted.isEmpty else { return 2 }
        if place == wanted { return 0 }
        let station = category.range(of: #"지하철|전철|기차역|철도역"#, options: .regularExpression) != nil
        if wanted.hasSuffix("역"), station, place.hasPrefix(wanted) { return 0 }
        if place.hasPrefix(wanted), !name.hasSuffix("점") { return 1 }
        return 2
    }
}
/// #377: the destination matched several places; the tool lists them for the user to pick.
public struct NavigationCandidates: Error, Sendable {
    public struct Place: Sendable { public let name: String, address: String, meters: Int?
        public init(name: String, address: String, meters: Int?) { self.name = name; self.address = address; self.meters = meters } }
    public let places: [Place]
    public init(places: [Place]) { self.places = places }
}

public struct ConversationWalkingResult: Sendable {
    public let failure: ConversationWalkingFailure?, destination: String?, startRequested: Bool, guidanceStarted: Bool
    public let detail: String?
    public init(failure: ConversationWalkingFailure, detail: String? = nil, startRequested: Bool = false) {
        self.failure = failure; self.detail = detail; self.startRequested = startRequested; guidanceStarted = false; destination = nil
    }
    public init(destination: String, confirmed: Bool) {
        failure = nil; detail = nil; self.destination = destination; startRequested = true; guidanceStarted = confirmed
    }
    public func json() throws -> String {
        let message = failure.map { detail ?? $0.message } ?? (guidanceStarted
            ? "\(destination ?? "선택한 장소")까지 보행 안내를 시작했어요. 대화는 계속할 수 있어요."
            : "보행 안내 시작을 요청했지만 아직 실행 확인 전이에요. 현재 안내 상태를 확인해 주세요.")
        return try OmniProtocol.json(["ok":failure == nil,"error":failure?.rawValue as Any? ?? NSNull(),
            "guidance_started":guidanceStarted,"start_requested":startRequested,"destination":destination as Any? ?? NSNull(),
            "message":message,"note":"실제 시작 결과입니다. 요청을 반복 실행하지 마세요. 다음 방향은 navigation_state에서 확인하고 위치가 불확실하면 방향·거리를 추측하지 마세요. 대화는 계속됩니다."])
    }
}

/// Android's 22-second cold-fix/route preparation and 1.5-second readiness window.
/// Providers own physical cancellation. An accepted walk is not undone merely
/// because the user begins a new conversational utterance after its start.
@MainActor public struct ConversationWalkingStarter {
    private let accessError: @MainActor () async throws -> ConversationWalkingFailure?
    private let prepare: @MainActor (PlaceCandidate) async throws -> ConversationWalkingStart?
    private let start: @MainActor (ConversationWalkingStart) -> Bool
    private let ready: @MainActor (ConversationWalkingStart) async throws -> Bool
    private let preparationMS: Int, readinessMS: Int
    public init(accessError: @escaping @MainActor () async throws -> ConversationWalkingFailure?,
                prepare: @escaping @MainActor (PlaceCandidate) async throws -> ConversationWalkingStart?,
                start: @escaping @MainActor (ConversationWalkingStart) -> Bool,
                ready: @escaping @MainActor (ConversationWalkingStart) async throws -> Bool,
                preparationMS: Int = 22_000, readinessMS: Int = 1_500) throws {
        guard (1...22_000).contains(preparationMS), (1...1_500).contains(readinessMS) else { throw VoiceFailure.invalidProtocol }
        self.accessError = accessError; self.prepare = prepare; self.start = start; self.ready = ready
        self.preparationMS = preparationMS; self.readinessMS = readinessMS
    }
    private enum Prepared: Sendable { case failure(ConversationWalkingFailure), ready(ConversationWalkingStart?) }
    public func start(_ place: PlaceCandidate) async throws -> ConversationWalkingResult {
        try Task.checkCancellation()
        let prepared: Prepared?
        do {
            prepared = try await bounded(preparationMS) {
                if let failure = try await accessError() { return .failure(failure) }
                try Task.checkCancellation()
                let found = try await prepare(place); try Task.checkCancellation()
                if let failure = try await accessError() { return .failure(failure) }
                try Task.checkCancellation(); return .ready(found)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return .init(failure:.preparationFailed,detail:(error as? NavigationFailure)?.message) }
        try Task.checkCancellation()
        guard let prepared else { return .init(failure:.preparationTimeout) }
        let value: ConversationWalkingStart
        switch prepared {
        case let .failure(failure): return .init(failure:failure)
        case .ready(nil): return .init(failure:.preparationFailed)
        case let .ready(found?): value = found
        }
        guard value.destination == place, value.route.mode == .walk else { return .init(failure:.preparationFailed) }
        guard start(value) else { return .init(failure:.startRejected) }
        let confirmed: Bool?
        do { confirmed = try await bounded(readinessMS) { try await ready(value) } }
        catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return .init(failure:.serviceFailed,startRequested:true) }
        try Task.checkCancellation()
        if confirmed == false { return .init(failure:.serviceFailed,startRequested:true) }
        return .init(destination:place.name,confirmed:confirmed == true)
    }
    private enum Deadline: Error { case expired }
    private func bounded<T: Sendable>(_ milliseconds: Int, _ operation: @escaping @MainActor () async throws -> T) async throws -> T? {
        do {
            return try await withThrowingTaskGroup(of:T.self) { group in
                group.addTask { try await operation() }
                group.addTask { try await Task.sleep(nanoseconds:UInt64(milliseconds)*1_000_000); throw Deadline.expired }
                defer { group.cancelAll() }; let result = try await group.next(); try Task.checkCancellation(); return result
            }
        } catch Deadline.expired { try Task.checkCancellation(); return nil }
    }
}

@MainActor public final class MainNavigatePlaceTools: ConversationToolExecuting {
    public let configuration: OmniToolConfiguration
    private let conversation: MainPublicSearchConversation, available: @MainActor () -> Bool
    private let places: @MainActor () -> ConversationNavigationPlaces?
    private let start: @MainActor (PlaceCandidate) async throws -> ConversationWalkingResult
    private let openMapPlace: (@MainActor (String, RegisteredPlaceEvidence?) async throws -> String?)?
    private let cancel: @MainActor () -> Void, now: @MainActor () -> Int64
    private var generation = UUID(), busy = false, calls = Set<String>(), inputs = Set<String>()
    /// #377 Claude: finds the place (asking for search consent when needed) and starts walking guidance in the
    /// conversation, instead of only opening the route sheet. nil when the place is not clear: the model searches.
    private let guideMapPlace: (@MainActor (String, String?, RegisteredPlaceEvidence?) async throws -> ConversationWalkingResult?)?
    public init(conversation: MainPublicSearchConversation, available: @escaping @MainActor () -> Bool,
                places: @escaping @MainActor () -> ConversationNavigationPlaces?,
                start: @escaping @MainActor (PlaceCandidate) async throws -> ConversationWalkingResult,
                cancel: @escaping @MainActor () -> Void,
        openMapPlace: (@MainActor (String, RegisteredPlaceEvidence?) async throws -> String?)? = nil,
        guideMapPlace: (@MainActor (String, String?, RegisteredPlaceEvidence?) async throws -> ConversationWalkingResult?)? = nil,
                now: @escaping @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970*1_000) }) throws {
        self.conversation = conversation; self.available = available; self.places = places; self.start = start; self.cancel = cancel; self.openMapPlace = openMapPlace; self.guideMapPlace = guideMapPlace; self.now = now
        let declaration: [String:Any] = ["type":"function","function":["name":"navigate_place","description":"길 안내 요청. 검색 결과 ID가 있으면 place_id, 없으면 목적지 이름을 place_name으로 전달합니다. 음성 인식 오타는 바로잡은 정확한 이름(예: '다섯 역'→'다산역')으로 넣고, 후보 중 고른 곳이면 그 주소를 place_address로 함께 넣으세요.",
            "parameters":["type":"object","properties":["place_id":["type":"string"],"place_name":["type":"string"],"place_address":["type":"string"],
                "confirm_far":["type":"string","enum":["yes"],"description":"먼 거리라 물어본 뒤 사용자가 그래도 걸어가겠다고 했을 때만 yes"]],"additionalProperties":false]]]
        configuration = try .init(declarations:JSONSerialization.data(withJSONObject:[declaration]),instructions:
            "명시적인 길 안내 요청에는 navigate_place를 호출하세요. 현재 검색 결과의 정확한 place_id가 있으면 전달하고, 없으면 사용자 발화나 직전 답변에서 확인된 지점명을 place_name으로 전달하세요. ID를 만들지 마세요. 지도에서 실제 장소와 주소를 다시 확인한 뒤 경로를 표시합니다. " + (guideMapPlace == nil ? "사용자가 시작하기 전에는 안내가 시작되지 않습니다. " : "호출하면 앱이 주소를 찾아 바로 보행 안내를 시작하니, 사용자에게 시작할지 다시 묻지 마세요. ") + "성공과 실패 모두 앱 message만 그대로 읽으세요.",receiptToolNames:["navigate_place"])
    }
    private var farConfirmed = false
    public func reset() { generation = UUID(); calls = []; inputs = []; cancel() }
    public func execute(calls batch: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard batch.count == 1, let call = batch.first else { throw VoiceFailure.invalidProtocol }
        func output(_ value: ConversationWalkingResult) throws -> [OmniToolOutput] { [.init(callID:call.callID,json:try value.json())] }
        guard call.name == "navigate_place", (1...128).contains(call.callID.utf8.count),
              let args = StrictToolStringObject.parse(call.arguments,maximumUTF16:1_000),
              Set(args.keys).isSubset(of: ["place_id", "place_name", "place_address", "confirm_far"]), !args.isEmpty,
              args.values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return try output(.init(failure:.invalidArguments)) }
        let id = args["place_id"] ?? ""
        farConfirmed = args["confirm_far"] == "yes"
        // #377: "응", "그래 거기로" or just the place ("다산역") right after the assistant asked about guidance is a request.
        guard ClaudeBrainMode.active || Self.explicitNavigation(input.transcript) ||
              (guideMapPlace != nil && conversation.latestAnswer(for: input)?.contains("안내") == true &&
               (Self.affirmative(input.transcript) || input.transcript.trimmingCharacters(in: .whitespacesAndNewlines).count <= 20))
        else { return try output(.init(failure:.explicitNavigationRequired)) }
        guard ClaudeBrainMode.active || conversation.priorTurns(for:input) != nil else { return try output(.init(failure:.confirmedInputRequired)) }
        guard available() else { return try output(.init(failure:.foregroundRequired)) }
        guard !busy else { return try output(.init(failure:.busy)) }
        guard !calls.contains(call.callID), !inputs.contains(input.itemID) else { return try output(.init(failure:.duplicate)) }
        guard calls.count < 256 else { return try output(.init(failure:.sessionLimit)) }
        guard let row = MainNavigationEvidenceAdmission.place(places(),sessionID:conversation.sessionID,placeID:id,nowMS:now()) else {
            let priorQuestions = conversation.priorTurns(for: input)?.compactMap { turn -> String? in
                if case .user = turn.role { return turn.text }
                return nil
            } ?? []
            let latestAnswer = conversation.latestAnswer(for: input)
            let spokenName = args["place_name"].flatMap { candidate -> String? in
                let normalized = candidate.lowercased().filter { $0.isLetter || $0.isNumber }
                let confirmed = ([input.transcript] + priorQuestions + [latestAnswer].compactMap { $0 }).contains {
                    $0.lowercased().filter { $0.isLetter || $0.isNumber }.contains(normalized)
                }
                return normalized.count >= 2 && confirmed ? candidate : nil
            }
            // #377: the model's place_name comes first: it can correct a misheard name ("다섯 역" → "다산역").
            if let guideMapPlace, let name = args["place_name"]?.trimmingCharacters(in: .whitespacesAndNewlines), name.count >= 2 {
                return try await guide(guideMapPlace, name, args["place_address"], nil, call: call, input: input)
            }
            if let name = ConversationNavigationRequest.destinationForGuidance(input.transcript,
                priorUserQuestions: priorQuestions, latestAssistantAnswer: latestAnswer) ?? spokenName,
                let guideMapPlace {
                return try await guide(guideMapPlace, name, nil, nil, call: call, input: input)
            }
            if let name = ConversationNavigationRequest.destinationForGuidance(input.transcript,
                priorUserQuestions: priorQuestions, latestAssistantAnswer: latestAnswer) ?? spokenName,
                let openMapPlace {
                busy = true
                defer { busy = false }
                do {
                    if let destination = try await openMapPlace(name, nil) {
                        try Task.checkCancellation()
                        calls.insert(call.callID); inputs.insert(input.itemID)
                        return [.init(callID: call.callID, json: try OmniProtocol.json([
                            "ok": true, "destination": destination, "guidance_started": false,
                            "message": "지도에서 \(destination) 길찾기를 열었어요. 경로를 확인한 뒤 안내를 시작할 수 있습니다."
                        ]))]
                    }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    return [.init(callID: call.callID, json: try OmniProtocol.json([
                        "ok": false, "message": (error as? NavigationFailure)?.message ?? "지도에서 장소를 검색하지 못했어요. 다시 시도해 주세요."
                    ]))]
                }
            }
            return try output(.init(failure:.destinationNotCurrent))
        }
        if let guideMapPlace { return try await guide(guideMapPlace, row.name, row.displayAddress, row, call: call, input: input) }
        if let openMapPlace {
            busy = true
            defer { busy = false }
            do {
                if let destination = try await openMapPlace(row.name, row) {
                    try Task.checkCancellation()
                    calls.insert(call.callID); inputs.insert(input.itemID)
                    return [.init(callID: call.callID, json: try OmniProtocol.json([
                        "ok": true, "destination": destination, "guidance_started": false,
                        "message": "지도에서 \(destination) 길찾기를 열었어요. 경로를 확인한 뒤 안내를 시작할 수 있습니다."
                    ]))]
                }
                return try output(.init(failure: .destinationNotCurrent))
            } catch is CancellationError { throw CancellationError() }
            catch {
                return [.init(callID: call.callID, json: try OmniProtocol.json([
                    "ok": false, "message": (error as? NavigationFailure)?.message ?? "지도에서 장소를 검색하지 못했어요. 다시 시도해 주세요."
                ]))]
            }
        }
        guard RegisteredPlaceEvidencePolicy.validCoordinates(latitude:row.latitude,longitude:row.longitude) else { return try output(.init(failure:.coordinatesMissing)) }
        calls.insert(call.callID); inputs.insert(input.itemID); busy = true
        let ticket = generation, session = conversation.sessionID
        defer { busy = false }
        let result = try await start(.init(id:row.id,name:row.name,address:row.displayAddress,latitude:row.latitude!,longitude:row.longitude!))
        try Task.checkCancellation()
        guard generation == ticket, session == conversation.sessionID, ClaudeBrainMode.active || conversation.priorTurns(for:input) != nil, available() else { throw CancellationError() }
        return try output(result)
    }
    private func guide(_ guideMapPlace: @MainActor (String, String?, RegisteredPlaceEvidence?) async throws -> ConversationWalkingResult?,
                       _ name: String, _ address: String?, _ evidence: RegisteredPlaceEvidence?, call: OmniToolCall, input: OmniToolInput) async throws -> [OmniToolOutput] {
        busy = true
        NavigationDistanceConsent.confirmed = farConfirmed
        defer { busy = false; NavigationDistanceConsent.confirmed = false }
        do {
            guard let result = try await guideMapPlace(name, address, evidence) else {
                return [.init(callID: call.callID, json: try OmniProtocol.json([
                    "ok": false, "error": ConversationWalkingFailure.destinationNotCurrent.rawValue,
                    "message": "'\(name)'(으)로 찾은 장소가 없어요. 음성 인식 오타일 수 있으니 사용자 위치 주변의 비슷한 실제 이름(예: '다섯 역'→'다산역')으로 바로잡아 navigate_place를 한 번 더 호출하고, 그래도 없으면 정확한 장소 이름을 물어보세요."]))]
            }
            try Task.checkCancellation()
            calls.insert(call.callID); inputs.insert(input.itemID)
            return [.init(callID: call.callID, json: try result.json())]
        } catch is CancellationError { throw CancellationError() }
        catch let far as NavigationFar {
            let km = String(format: "%.1f", Double(far.meters) / 1_000)
            let message = far.walkable
                ? "\(far.destination)까지 직선거리로 약 \(km)km라 걸어서 \(far.meters / 70)분 넘게 걸려요. 걸어가기 힘들 수 있다고 말하고 그래도 걸어서 갈지 물어보세요. 원하면 navigate_place를 place_name='\(far.destination)', place_address='\(far.address)', confirm_far='yes'로 다시 호출하세요."
                : "\(far.destination)까지 약 \(km)km라 걸어서 안내할 수 없는 거리예요. 대중교통이나 차로 가셔야 한다고 안내하고, 걸어갈 만한 다른 목적지가 있으면 말해 달라고 하세요."
            return [.init(callID: call.callID, json: try OmniProtocol.json([
                "ok": false, "status": far.walkable ? "confirm_distance" : "too_far", "distance_m": far.meters, "message": message]))]
        }
        catch let deferred as NavigationDeferred {
            calls.insert(call.callID); inputs.insert(input.itemID)
            return [.init(callID: call.callID, json: try OmniProtocol.json([
                "ok": true, "status": "notified", "guidance_started": false, "destination": deferred.destination,
                "message": "앱이 백그라운드라 길 안내를 바로 시작할 수 없어 휴대폰에 알림을 보냈어요. 알림을 누르면 \(deferred.destination) 길 안내를 시작해요."]))]
        }
        catch let found as NavigationCandidates {
            // Several places match: the model reads them out and the user picks one by number.
            let list = found.places.prefix(3).enumerated().map { index, place -> [String: Any] in
                var row: [String: Any] = ["number": index + 1, "name": place.name, "address": place.address]
                if let meters = place.meters { row["distance_m"] = meters }
                return row
            }
            return [.init(callID: call.callID, json: try OmniProtocol.json([
                "ok": false, "status": "choose_destination", "candidates": list,
                "message": "'\(name)'과 맞는 곳이 여러 곳이에요. 후보를 번호·이름·주소로 짧게 말하고 고르게 한 뒤, 고른 곳의 name을 place_name, address를 place_address로 navigate_place를 다시 호출하세요."]))]
        }
        catch {
            return [.init(callID: call.callID, json: try OmniProtocol.json([
                "ok": false, "message": (error as? NavigationFailure)?.message ?? "지도에서 장소를 검색하지 못했어요. 다시 시도해 주세요."]))]
        }
    }
    nonisolated static func affirmative(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"^(?:네|넵|응|어|예|그래|좋아|맞아|오케이|ok|okay)?\s*(?:요|어|아)?[,.\s]*(?:그래|좋아|거기로?|거기|그곳으로?)?\s*(?:안내\s*)?(?:해\s*줘|해\s*주세요|가자|가\s*줘|부탁해|해|요)?[.!\s]*$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil && text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 1
    }
    nonisolated public static func explicitNavigation(_ text: String) -> Bool {
        func has(_ pattern: String) -> Bool { text.range(of:pattern,options:.regularExpression) != nil }
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
            !has(#"하지\s*마|말고|취소|아니|않|필요\s*없|번역|예문|문장|표현|뜻|왜|라고|라는|만약|가정|["'“”‘’`]|(?:화면|메뉴).*(?:열|켜)|\?|？|뭐야|무엇|설명"#) else { return false }
        // #377: "다산역까지 길 안내", "다산역 가는 길 알려줘", "1번", "두 번째로" are clear requests even without "해".
        if has(#"(?:까지|으로|로|역|에)\s*길\s*안내|길\s*안내\s*(?:좀|부탁)?\s*$|가는\s*길\s*(?:좀\s*)?(?:알려|안내|찾아)|^\s*(?:[1-9]|첫|두|세|네|다섯)\s*번(?:\s*째)?\s*(?:거|곳|장소)?\s*(?:으로|로)?\s*(?:가\s*(?:줘|주세요|자)|안내\s*해?\s*(?:줘|주세요)?|출발|해\s*(?:줘|주세요)?)?\s*[.!]?\s*$"#) { return true }
        guard !has(#"방법|어떻게|어디|알려\s*줘"#) else { return false }
        return has(#"(?:길\s*)?안내\s*(?:해|해\s*줘|해주세요|시작|시작\s*해(?:\s*(?:줘|주세요))?)|(?:네비|내비|길)\s*(?:켜\s*줘|시작|찾아\s*줘)|데려다\s*(?:줘|주세요)|(?:여기|거기|저기|이곳|그곳|저곳|첫\s*번째|두\s*번째)(?:로|까지)?\s*(?:가\s*(?:줘|주세요|자)|출발|안내\s*해)|(?:로|으로|까지)\s*(?:가\s*(?:줘|주세요|자)|출발|안내\s*해)|[가-힣A-Za-z0-9]{2,}\s+가\s*(?:줘|주세요)|^(?:가\s*(?:줘|주세요)|출발\s*(?:해\s*)?(?:줘|주세요)?)$|(?:길\s*)?안내\s*(?:부탁|해줘요)"#)
    }
}
