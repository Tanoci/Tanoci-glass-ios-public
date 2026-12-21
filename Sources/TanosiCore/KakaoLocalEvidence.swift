import Foundation

/// Only parsed provider registrations may populate this batch. Text or model
/// output cannot create coordinates, navigation candidates, or registration URLs.
public struct KakaoLocalEvidence: Equatable, Sendable {
    public let text: String, sources: [KakaoWebDocument], places: [RegisteredPlaceEvidence]
    public static func parse(_ data: Data, origin: KakaoSearchOrigin? = nil, retrievedAtMS: Int64) throws -> Self {
        let items = try rows(data)
        guard (1...253_402_300_799_999).contains(retrievedAtMS) else { throw KakaoEvidenceFailure.invalidResponse }
        var places: [RegisteredPlaceEvidence] = [], sources: [KakaoWebDocument] = [], seen = Set<String>()
        for item in items {
            guard let row = item as? [String: Any] else { continue }
            func field(_ name: String, _ limit: Int) -> String { PublicSearchText.clean(row[name] as? String ?? "", limit: limit) }
            let name = field("place_name", 160), address = field("address_name", 240), road = field("road_address_name", 240)
            let display = road.isEmpty ? address : road, providerID = string(row["id"])
            guard (1...20).contains(providerID.utf8.count), providerID.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
            let supplied = string(row["place_url"]), expected = "https://place.map.kakao.com/" + providerID
            let url = supplied == "http://place.map.kakao.com/" + providerID ? expected : supplied
            guard url == expected, !name.isEmpty, !display.isEmpty else { continue }
            let latitude = Double(string(row["y"])), longitude = Double(string(row["x"]))
            let valid = RegisteredPlaceEvidencePolicy.validCoordinates(latitude: latitude, longitude: longitude)
            let distance = origin.flatMap { valid ? metres(from: $0, latitude: latitude!, longitude: longitude!) : nil }
            if let origin, distance == nil || distance! > Double(origin.radiusMetres) { continue }
            guard let place = RegisteredPlaceEvidencePolicy.visible(.init(
                id: RegisteredPlaceEvidencePolicy.id(name: name, address: display), name: name, category: field("category_name", 160),
                address: address, roadAddress: road, distanceMetres: distance.map { Int($0.rounded()) }, informationURL: url,
                retrievedAtMS: retrievedAtMS, latitude: valid ? latitude : nil, longitude: valid ? longitude : nil)),
                  seen.insert(place.id).inserted else { continue }
            let snippet = [name, place.category, display].filter { !$0.isEmpty }.joined(separator: " — ")
            places.append(place)
            sources.append(.init(id: PublicSourceIdentifier.web(url), title: name, snippet: snippet, url: url,
                                 documentDatetime: nil, retrievedAtMS: retrievedAtMS))
        }
        return .init(text: sources.map(\.snippet).joined(separator: "\n"), sources: sources, places: places)
    }
    /// Android's mean-earth-radius haversine, used before rounding or rendering.
    static func metres(from origin: KakaoSearchOrigin, latitude: Double, longitude: Double) -> Double {
        let latDelta = (latitude - origin.latitude) * .pi / 180, lonDelta = (longitude - origin.longitude) * .pi / 180
        let a = pow(sin(latDelta / 2), 2) + cos(origin.latitude * .pi / 180) * cos(latitude * .pi / 180) * pow(sin(lonDelta / 2), 2)
        return 6_371_000 * 2 * atan2(sqrt(max(0, min(1, a))), sqrt(max(0, min(1, 1 - a))))
    }
    /// Resolve the first actual provider result, without substituting phone GPS
    /// or silently choosing a later, unrelated anchor. Matches Android's lookup.
    static func anchor(_ data: Data) throws -> KakaoSearchOrigin {
        guard let row = try rows(data).first as? [String: Any],
              let latitude = Double(string(row["y"])), let longitude = Double(string(row["x"])) else { throw KakaoEvidenceFailure.invalidResponse }
        do { return try .init(latitude: latitude, longitude: longitude) }
        catch { throw KakaoEvidenceFailure.invalidResponse }
    }
    private static func rows(_ data: Data) throws -> [Any] {
        guard data.count <= KakaoSearchRequest.maximumResponseBytes else { throw KakaoEvidenceFailure.responseTooLarge }
        guard let raw = String(data: data, encoding: .utf8) else { throw KakaoEvidenceFailure.invalidResponse }
        guard raw.utf16.count <= KakaoSearchRequest.maximumResponseCharacters else { throw KakaoEvidenceFailure.responseTooLarge }
        guard let root = SearchJSON.parse(raw), let rows = root["documents"] as? [Any], rows.count <= 5 else { throw KakaoEvidenceFailure.invalidResponse }
        return rows
    }
    private static func string(_ value: Any?) -> String {
        if let value = value as? String { return value }
        // JSONObject.optString also accepts JSON numeric IDs/coordinates.
        if let value = value as? NSNumber, SearchJSON.boolean(value) == nil { return value.stringValue }
        return ""
    }
}

/// Public queries are admitted by the conversation boundary before this adapter.
/// Each real transport attempt is counted once; registration evidence alone does
/// not grant navigation or prove the provider's content is factually correct.
public struct KakaoLocalEvidenceClient: Sendable {
    private let transport: any KakaoEvidenceTransport, broker: Bool, now: @Sendable () -> Int64
    private let onRequest: @Sendable () async -> Void, timeoutMS: Int
    public init(transport: any KakaoEvidenceTransport, broker: Bool = true, timeoutMS: Int = 4_000,
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
                onRequest: @escaping @Sendable () async -> Void = {}) {
        self.transport = transport; self.broker = broker; self.timeoutMS = max(250, min(4_000, timeoutMS))
        self.now = now; self.onRequest = onRequest
    }
    public func search(query: String, origin: KakaoSearchOrigin? = nil) async throws -> KakaoLocalEvidence {
        try Task.checkCancellation()
        let data = try await send(KakaoSearchRequest.local(query: query, origin: origin))
        try Task.checkCancellation()
        return try KakaoLocalEvidence.parse(data, origin: origin, retrievedAtMS: now())
    }
    public func searchNamedNearby(anchor: String, target: String) async throws -> KakaoLocalEvidence {
        try Task.checkCancellation()
        // Validate both stages before the first request; target validation must
        // not send an otherwise unnecessary anchor lookup.
        let first = try KakaoSearchRequest.local(query: anchor)
        _ = try KakaoSearchRequest.local(query: target)
        let origin = try KakaoLocalEvidence.anchor(await send(first))
        try Task.checkCancellation()
        return try await search(query: target, origin: origin)
    }
    public func searchRestaurants(query: String, origin: KakaoSearchOrigin? = nil, requiredRegion: String = "", candidateLimit: Int = 15) async throws -> RestaurantCandidateBatch? {
        try Task.checkCancellation()
        guard origin != nil || !requiredRegion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw KakaoEvidenceFailure.invalidQuery }
        let data = try await send(KakaoSearchRequest.local(query: query, origin: origin, resultSize: candidateLimit))
        try Task.checkCancellation()
        return try RestaurantCandidatePoolPolicy.parseKakao(data, query: query, origin: origin, requiredRegion: requiredRegion,
                                                            retrievedAtMS: now(), candidateLimit: candidateLimit)
    }
    private func send(_ request: KakaoSearchRequest) async throws -> Data {
        try Task.checkCancellation()
        do {
            return try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask {
                    try Task.checkCancellation(); await onRequest(); try Task.checkCancellation()
                    let response = try await transport.send(request, timeoutMS: timeoutMS, totalTimeoutMS: timeoutMS)
                    try Task.checkCancellation()
                    if let failure = KakaoEvidenceFailure.status(response.status, broker: broker) { throw failure }
                    return response.body
                }
                group.addTask { try await Task.sleep(nanoseconds: UInt64(timeoutMS) * 1_000_000); throw KakaoEvidenceFailure.network }
                defer { group.cancelAll() }
                let data = try await group.next()!; try Task.checkCancellation(); return data
            }
        } catch is CancellationError { throw CancellationError() }
        catch let error as KakaoEvidenceFailure { try Task.checkCancellation(); throw error }
        catch { try Task.checkCancellation(); throw KakaoEvidenceFailure.network }
    }
}
