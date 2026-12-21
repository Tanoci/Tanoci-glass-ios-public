import Foundation

public struct NavigationLandmarkAnchor: Equatable, Sendable {
    public let stepIndex: Int
    public let point: NavigationPoint
    public let localPath: [NavigationPoint]
}
public enum NavigationLandmarks {
    public static let nearbyCategories = ["CE7", "CS2", "FD6", "BK9"]
    public static let categories = ["CE7", "CS2", "FD6", "BK9", "MT1", "PS3", "SC4", "AC5", "PK6", "OL7", "SW8", "CT1", "AG2", "PO3", "AT4", "AD5", "HP8", "PM9"]
    public static func anchors(_ route: NavigationRoute) -> [NavigationLandmarkAnchor] {
        var result: [NavigationLandmarkAnchor] = []
        let turn = try! NSRegularExpression(pattern: "좌회전|우회전|왼쪽|오른쪽|좌측|우측|유턴")
        for (index, step) in route.steps.enumerated() {
            guard result.count < 6, step.kind == .walking, step.points.count >= 2,
                  step.points.first != step.points.last else { continue }
            let turnMatch = turn.firstMatch(in: step.guidance, range: NSRange(step.guidance.startIndex..., in: step.guidance))
            let immediateTurn = turnMatch.map {
                !matches("(?:후|뒤|지나|까지|미터|[0-9]\\s*m)", (step.guidance as NSString).substring(to: $0.range.location))
            } ?? false
            guard immediateTurn || (turnMatch == nil && matches("직진|계속|따라|이동", step.guidance)) else { continue }
            let origin = step.points[0]
            guard origin.latitude != 0 || origin.longitude != 0,
                  !result.contains(where: { WalkingMath.distance($0.point, origin) < 35 }),
                  let outgoing = step.points.dropFirst().first(where: { WalkingMath.distance(origin, $0) >= 1 }) else { continue }
            var incoming: NavigationPoint?
            if index > 0, route.steps[index - 1].kind == .walking, let last = route.steps[index - 1].points.last,
               WalkingMath.distance(last, origin) <= 10 {
                incoming = route.steps[index - 1].points.reversed().first { WalkingMath.distance($0, origin) >= 1 }
            }
            result.append(NavigationLandmarkAnchor(stepIndex: index, point: origin, localPath: [incoming, origin, outgoing].compactMap { $0 }))
        }
        return result
    }
    public static func select(_ anchors: [NavigationLandmarkAnchor], candidates: [Int: [PlaceCandidate]]) -> [Int: PlaceCandidate] {
        var ids: Set<String> = [], names: Set<String> = [], result: [Int: PlaceCandidate] = [:]
        for anchor in anchors.sorted(by: { $0.stepIndex < $1.stepIndex }).prefix(6) {
            let eligiblePlaces = eligible(anchor, candidates: candidates[anchor.stepIndex] ?? [])
            // Reverse geocoding is a location-label fallback; prefer an actual Kakao place when one exists.
            let rankedPlaces = anchor.localPath.count == 1
                ? eligiblePlaces.filter { $0.id != "0" } + eligiblePlaces.filter { $0.id == "0" }
                : eligiblePlaces
            guard let chosen = rankedPlaces.first(where: {
                !ids.contains($0.id) && !names.contains(normalized($0.name))
            }) else { continue }
            result[anchor.stepIndex] = chosen; ids.insert(chosen.id); names.insert(normalized(chosen.name))
        }
        return result
    }
    public static func eligible(_ anchor: NavigationLandmarkAnchor, candidates: [PlaceCandidate]) -> [PlaceCandidate] {
        var seen: Set<String> = []
        let valid = candidates.filter { place in
            guard matches("^[0-9]{1,30}\\z", place.id), usefulName(place.name),
                  !place.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, place.address.utf16.count <= 300,
                  !place.address.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  let point = try? NavigationPoint(latitude: place.latitude, longitude: place.longitude), point.latitude != 0 || point.longitude != 0,
WalkingMath.distance(anchor.point, point) <= (anchor.localPath.count == 1 ? 500 : 35),
                  (anchor.localPath.count == 1 || distanceToPath(point, path: anchor.localPath) <= 20) else { return false }
            return seen.insert(place.id).inserted
        }
        return valid.sorted { a, b in
            let da = distance(anchor.point, a), db = distance(anchor.point, b)
            if da != db { return da < db }
            let na = normalized(a.name), nb = normalized(b.name)
            return na == nb ? a.id < b.id : na < nb
        }
    }
    public static func label(_ place: PlaceCandidate) -> String { "지도 기준 · \(place.name) 부근" }
    public static func providerNamedHint(_ step: NavigationStep) -> String? {
        let text = step.guidance.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = "^([가-힣A-Za-z0-9][가-힣A-Za-z0-9·.() -]{1,32}?(?:빌딩|타워|은행|백화점|우체국|도서관|병원|역|점))\\s*(?:앞에서|옆에서|부근에서|근처에서|에서)"
        guard let match = (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let name = (text as NSString).substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard usefulName(name), !matches("이동|직진|좌회전|우회전|왼쪽|오른쪽|방향|거리|이후|지나|도착|출발|건너", name) else { return nil }
        return "지도 기준 · \(name) 부근"
    }
public static func url(anchor: NavigationPoint, category: String, radiusMeters: Int = 60, size: Int = 1) throws -> URL {
guard categories.contains(category), (1...500).contains(radiusMeters), (1...15).contains(size) else { throw NavigationFailure.invalidInput }
        var parts = URLComponents(string: "https://dapi.kakao.com/v2/local/search/category.json")!
        let fields = [("category_group_code", category), ("x", String(anchor.longitude)), ("y", String(anchor.latitude)),
("radius", String(radiusMeters)), ("size", String(size)), ("sort", "distance")]
        parts.percentEncodedQuery = fields.map { NavigationInput.encode($0.0) + "=" + NavigationInput.encode($0.1) }.joined(separator: "&")
        return parts.url!
    }
    private static let generic: Set<String> = ["건물", "빌딩", "타워", "은행", "편의점", "카페", "상가", "상가건물", "교차점", "분기점", "지점", "이름없음", "미상", "없음", "null", "unknown"]
    private static let bareChains: Set<String> = ["cu", "씨유", "gs25", "지에스25", "세븐일레븐", "seveneleven", "이마트24", "emart24", "미니스톱", "국민은행", "kb국민은행", "신한은행", "우리은행", "하나은행", "기업은행", "ibk기업은행", "농협", "농협은행", "nh농협은행"]
    private static func usefulName(_ name: String) -> Bool {
        guard (2...60).contains(name.utf16.count), name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        let key = normalized(name)
        return !generic.contains(key) && !bareChains.contains(key) && key.unicodeScalars.contains(where: CharacterSet.letters.contains) &&
            !matches("atm|365|현금|자동화|무인|출장소", key)
    }
    private static func normalized(_ text: String) -> String { text.lowercased().replacingOccurrences(of: "[\\s·.()_-]", with: "", options: .regularExpression) }
    private static func matches(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
    private static func distance(_ point: NavigationPoint, _ place: PlaceCandidate) -> Double {
        guard let candidate = try? NavigationPoint(latitude: place.latitude, longitude: place.longitude) else { return .infinity }
        return WalkingMath.distance(point, candidate)
    }
    private static func distanceToPath(_ point: NavigationPoint, path: [NavigationPoint]) -> Double {
        if path.count == 1 { return WalkingMath.distance(point, path[0]) }
        guard path.count >= 2 else { return .infinity }
        let sx = 111_195 * cos(point.latitude * .pi / 180), sy = 111_195.0
        return zip(path, path.dropFirst()).map { a, b in
            let ax = (a.longitude - point.longitude) * sx, ay = (a.latitude - point.latitude) * sy
            let bx = (b.longitude - point.longitude) * sx, by = (b.latitude - point.latitude) * sy
            let dx = bx - ax, dy = by - ay, length = dx * dx + dy * dy
            let t = length <= 0 ? 0 : max(0, min(1, -(ax * dx + ay * dy) / length))
            return hypot(ax + t * dx, ay + t * dy)
        }.min() ?? .infinity
    }
}

public protocol NavigationLandmarkSearching: Sendable {
    func search(anchor: NavigationPoint, category: String) async throws -> [PlaceCandidate]
    func search(anchor: NavigationPoint, category: String, radiusMeters: Int, size: Int) async throws -> [PlaceCandidate]
    func reverseGeocode(anchor: NavigationPoint) async throws -> PlaceCandidate?
}
public extension NavigationLandmarkSearching {
    func search(anchor: NavigationPoint, category: String, radiusMeters: Int, size: Int) async throws -> [PlaceCandidate] {
        try await search(anchor: anchor, category: category)
    }
    func reverseGeocode(anchor: NavigationPoint) async throws -> PlaceCandidate? { nil }
}

/// Two concurrent anchors, at most six route anchors; current GPS also uses Kakao reverse geocoding. The
/// consumer deadline never waits for an uncooperative provider to acknowledge cancellation.
@MainActor public final class WalkingLandmarkEnrichment {
    private let provider: any NavigationLandmarkSearching
    private let timeout: UInt64
    private let waitForDeadline: @Sendable (UInt64) async throws -> Void
    private var revision = UUID()
    private var anchors: [NavigationLandmarkAnchor] = []
    private var next = 0
    private var responses: [Int: [PlaceCandidate]] = [:]
    private var published: [Int: PlaceCandidate]?
    private var workers: [UUID: Task<Void, Never>] = [:]
    private var reverseLookups: [Int: Task<Void, Never>] = [:]
    private var deadline: Task<Void, Never>?
    private var completion: (@MainActor ([Int: PlaceCandidate]) -> Void)?
    public init(provider: any NavigationLandmarkSearching, timeoutNanoseconds: UInt64 = 15_000_000_000,
                waitForDeadline: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
        self.provider = provider; timeout = max(1, min(15_000_000_000, timeoutNanoseconds))
        self.waitForDeadline = waitForDeadline
    }
    public func start(route: NavigationRoute, currentLocation: NavigationPoint? = nil,
                      currentStepIndex: Int? = nil,
                      onReady: @escaping @MainActor ([Int: PlaceCandidate]) -> Void) {
        cancel()
        var routeAnchors = NavigationLandmarks.anchors(route)
        if let currentLocation, let currentStepIndex, route.steps.indices.contains(currentStepIndex) {
            routeAnchors.removeAll { $0.stepIndex == currentStepIndex }
            anchors = [NavigationLandmarkAnchor(stepIndex: currentStepIndex,
                point: currentLocation, localPath: [currentLocation])] + routeAnchors
        } else {
            anchors = routeAnchors
        }
        anchors = Array(anchors.prefix(6)); completion = onReady
        let ticket = revision
        let wait = waitForDeadline, delay = timeout
        deadline = Task { [weak self] in
            do { try await wait(delay) } catch { return }
            guard let self, revision == ticket else { return }; finish()
        }
        // Defer even the empty result until live GPS startup has returned.
        Task { [weak self] in
            await Task.yield(); guard let self, revision == ticket else { return }; launch(ticket)
        }
    }
    public func cancel() {
        revision = UUID(); deadline?.cancel(); deadline = nil
        workers.values.forEach { $0.cancel() }; workers = [:]
        reverseLookups.values.forEach { $0.cancel() }; reverseLookups = [:]
    completion = nil; responses = [:]; published = nil; anchors = []; next = 0
    }
    private func launch(_ ticket: UUID) {
        guard revision == ticket, completion != nil else { return }
        while workers.count < 2, next < anchors.count {
            let anchor = anchors[next], workerID = UUID(); next += 1
            workers[workerID] = Task { [weak self] in
                guard let self else { return }
                if anchor.localPath.count == 1 {
                    reverseLookups[anchor.stepIndex] = Task { [weak self] in
                        let place = try? await provider.reverseGeocode(anchor: anchor.point)
                        guard let self, revision == ticket else { return }
                        if let place { responses[anchor.stepIndex, default: []].append(place) }
                        reverseLookups.removeValue(forKey: anchor.stepIndex)
                        launch(ticket)
                    }
                }
                if anchor.localPath.count == 1 {
                await withTaskGroup(of: [PlaceCandidate].self) { group in
                for category in NavigationLandmarks.nearbyCategories {
                            group.addTask {
                                do { return try await self.provider.search(anchor: anchor.point, category: category, radiusMeters: 500, size: 3) }
                                catch { return [] }
                            }
                        }
                for await result in group {
                    guard revision == ticket else { return }
                    responses[anchor.stepIndex, default: []] += result
                    publishAvailable()
                }
                return
                    }
            } else {
            await withTaskGroup(of: [PlaceCandidate].self) { group in
                    for category in NavigationLandmarks.categories {
                        group.addTask {
                            do { return try await self.provider.search(anchor: anchor.point, category: category) }
                            catch { return [] }
                        }
                    }
                for await result in group {
                    guard revision == ticket else { return }
                    responses[anchor.stepIndex, default: []] += result
                    publishAvailable()
                }
                }
                }
                guard revision == ticket else { return }; workers.removeValue(forKey: workerID); launch(ticket)
            }
        }
        if workers.isEmpty, next >= anchors.count, reverseLookups.isEmpty { finish() }
    }
 private func publishAvailable() {
 let result = NavigationLandmarks.select(anchors, candidates: responses)
 guard !result.isEmpty, result != published else { return }
 published = result; completion?(result)
 }
 private func finish() {
 let result = NavigationLandmarks.select(anchors, candidates: responses), callback = completion
 let shouldPublish = result != published
 cancel(); if shouldPublish { callback?(result) }
 }
}
