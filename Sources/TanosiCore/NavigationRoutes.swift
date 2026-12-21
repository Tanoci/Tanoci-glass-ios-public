import Foundation

public struct NavigationPoint: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public init(latitude: Double, longitude: Double) throws {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw NavigationFailure.invalidInput
        }
        self.latitude = latitude; self.longitude = longitude
    }
}
public enum NavigationStepKind: String, Sendable { case walking = "WALKING", bus = "BUS", subway = "SUBWAY" }
public struct NavigationVehicle: Equatable, Sendable { public let name: String; public let type: String }
public struct NavigationStep: Equatable, Sendable {
    public let guidance: String
    public let kind: NavigationStepKind
    public let distanceMeters: Int
    public let timeSeconds: Int
    public let points: [NavigationPoint]
    public let stops: [String]
    public let vehicles: [NavigationVehicle]
    public init(guidance: String, kind: NavigationStepKind, distanceMeters: Int, timeSeconds: Int,
                points: [NavigationPoint], stops: [String] = [], vehicles: [NavigationVehicle] = []) {
        self.guidance = guidance; self.kind = kind; self.distanceMeters = distanceMeters
        self.timeSeconds = timeSeconds; self.points = points; self.stops = stops; self.vehicles = vehicles
    }
}
/// Provider estimates, not current transit arrivals or an active navigation receipt.
public struct NavigationRoute: Equatable, Sendable {
    public let mode: TravelMode
    public let totalDistanceMeters: Int
    public let totalTimeSeconds: Int
    public let steps: [NavigationStep]
    public let landingURL: URL?
    public let transfers: Int?
    public let fareWon: Int?
    public init(mode: TravelMode, totalDistanceMeters: Int, totalTimeSeconds: Int, steps: [NavigationStep],
                landingURL: URL? = nil, transfers: Int? = nil, fareWon: Int? = nil) {
        self.mode = mode; self.totalDistanceMeters = totalDistanceMeters; self.totalTimeSeconds = totalTimeSeconds
        self.steps = steps; self.landingURL = landingURL; self.transfers = transfers; self.fareWon = fareWon
    }
}
public enum NavigationLocationPolicy {
    public static func accepts(point: NavigationPoint, ageSeconds: Double, accuracyMeters: Double) -> Bool {
        (point.latitude != 0 || point.longitude != 0) && accepts(ageSeconds: ageSeconds, accuracyMeters: accuracyMeters)
    }
    public static func accepts(ageSeconds: Double, accuracyMeters: Double) -> Bool {
        ageSeconds.isFinite && (0...120).contains(ageSeconds) && accuracyMeters.isFinite && accuracyMeters > 0 && accuracyMeters <= 100
    }
}
public enum WalkingRouteMode: String, CaseIterable, Sendable {
    case broadFirst = "BROAD_FIRST"
    case shortest = "SHORTEST"
    case accessible = "ACCESSIBLE"

    public var label: String {
        switch self {
case .broadFirst: return "추천"
        case .shortest: return "최단"
case .accessible: return "넓은 길"
        }
    }
}

public enum KakaoRouteContract {
    public static let maximumResponseBytes = 2 * 1_024 * 1_024
    public static func request(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode, walkingMode: WalkingRouteMode = .broadFirst) throws -> Data {
        let point = try NavigationPoint(latitude: destination.latitude, longitude: destination.longitude)
        let name = try NavigationInput.query(destination.name)
        var fields = [("start_x", String(origin.longitude)), ("start_y", String(origin.latitude)),
                      ("end_x", String(point.longitude)), ("end_y", String(point.latitude)),
                      ("s_name", "현재 위치"), ("e_name", name), ("input_coord", "WGS84"), ("output_coord", "WGS84")]
        if mode == .walk { fields.append(("route_mode", walkingMode.rawValue)) }
        let query = fields.map { NavigationInput.encode($0.0) + "=" + NavigationInput.encode($0.1) }.joined(separator: "&")
        return try JSONSerialization.data(withJSONObject: ["path": "/v2/routing/" + (mode == .walk ? "walk" : "publictraffic"), "query": query], options: [.sortedKeys])
    }
    public static func decode(_ data: Data, mode: TravelMode) throws -> [NavigationRoute] {
        guard data.count <= maximumResponseBytes else { throw NavigationFailure.responseTooLarge }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw NavigationFailure.invalidResponse }
        switch try text(root, "status", max: 100, required: true) {
        case "OK": break
        case "NO_RESULTS", "ROUTE_RESULT_NOT_FOUND": throw NavigationFailure.noRoute
        case "SAME_POINT", "EQUAL_POINTS": throw NavigationFailure.samePoint
        case "START_LINK_NOT_FOUND", "STARTNODES_NULL": throw NavigationFailure.originUnavailable
        case "END_LINK_NOT_FOUND", "ENDNODES_NULL": throw NavigationFailure.destinationUnavailable
        case "TOO_FAR_AWAY", "TOO_MANY_SEARCH_LINK": throw NavigationFailure.tooFar
        case "INVALID_REQUEST": throw NavigationFailure.invalidInput
        default: throw NavigationFailure.invalidResponse
        }
        var usedPoints = 0
        if mode == .walk {
            let item = try object(root["route"]); let properties = try object(item["properties"])
            let legs = try array(item, "legs", max: 10)
            var steps: [NavigationStep] = []
            for (legIndex, leg) in legs.enumerated() {
                let rows = try array(object(leg), "steps", max: 512)
                for (stepIndex, row) in rows.enumerated() {
                    guard steps.count < 512 else { throw NavigationFailure.responseTooLarge }
                    steps.append(try step(object(row), transit: false,
                        terminal: legIndex == legs.count - 1 && stepIndex == rows.count - 1, used: &usedPoints))
                }
            }
            guard !steps.isEmpty else { throw NavigationFailure.invalidResponse }
            return [try route(properties, mode: mode, steps: steps, landing: text(properties, "landingUrl"))]
        }
        let rows = try array(root, "routes", max: 100)
        guard !rows.isEmpty else { throw NavigationFailure.noRoute }
        let landing = try (root["properties"] as? [String: Any]).map { try text($0, "landingURL") }
        return try rows.prefix(3).map { row in
            let item = try object(row); let stepRows = try array(item, "steps", max: 512)
            guard !stepRows.isEmpty else { throw NavigationFailure.invalidResponse }
            let steps = try stepRows.map { try step(object($0), transit: true, terminal: false, used: &usedPoints) }
            return try route(object(item["properties"]), mode: mode, steps: steps, landing: landing ?? nil)
        }
    }
    public static func trustedLandingURL(_ text: String?) -> URL? {
        guard let text, !text.isEmpty, text.utf16.count <= 4_096,
              let parts = URLComponents(string: text), parts.scheme == "https", parts.host == "map.kakao.com",
              parts.port == nil || parts.port == 443, parts.user == nil, parts.password == nil,
              parts.percentEncodedPath.hasPrefix("/link/"), parts.query == nil, parts.fragment == nil else { return nil }
        return parts.url
    }
    private static func route(_ properties: [String: Any], mode: TravelMode, steps: [NavigationStep], landing: String?) throws -> NavigationRoute {
        NavigationRoute(mode: mode, totalDistanceMeters: try integer(properties, "totalDistance", max: 5_000_000),
            totalTimeSeconds: try integer(properties, "totalTime", max: 604_800), steps: steps, landingURL: trustedLandingURL(landing),
            transfers: mode == .transit ? try optionalInteger(properties, "transfers", max: 100) : nil,
            fareWon: mode == .transit ? try (properties["fare"] as? [String: Any]).flatMap { try optionalInteger($0, "value", max: 1_000_000) } : nil)
    }
    private static func step(_ item: [String: Any], transit: Bool, terminal: Bool, used: inout Int) throws -> NavigationStep {
        let p = try object(item["properties"]); let distance = try integer(p, "distance", max: 5_000_000)
        guard let kind = transit ? NavigationStepKind(rawValue: try text(p, "type", max: 40, required: true) ?? "") : .walking else {
            throw NavigationFailure.invalidResponse
        }
        let path = (item["path"] as? [String: Any])?["points"] as? [Any]
        let coordinateTerminal = !transit && terminal && distance == 0 && path?.isEmpty == true && p["x"] != nil && p["y"] != nil
        let points: [NavigationPoint]
        if let path, !coordinateTerminal {
            guard path.count <= 50_000 - used else { throw NavigationFailure.responseTooLarge }; used += path.count
            points = try path.map { raw in
                guard let pair = raw as? [Any], pair.count == 2 else { throw NavigationFailure.invalidResponse }
                return try point(latitude: pair[1], longitude: pair[0])
            }
        } else if !transit, p["x"] != nil, p["y"] != nil {
            used += 1; guard used <= 50_000 else { throw NavigationFailure.responseTooLarge }
            points = [try point(latitude: p["y"], longitude: p["x"])]
        } else { points = [] }
        return NavigationStep(guidance: try text(p, "guidance", max: 1_000, required: true)!, kind: kind,
            distanceMeters: distance, timeSeconds: try integer(p, "time", max: 604_800), points: points,
            stops: try array(p, "stops", max: 512, optional: true).map { try text(object($0), "name", max: 200, required: true)! },
            vehicles: try array(p, "vehicles", max: 100, optional: true).map {
                let row = try object($0)
                return NavigationVehicle(name: try text(row, "name", max: 100, required: true)!, type: try text(row, "type", max: 100) ?? "")
            })
    }
    private static func point(latitude: Any?, longitude: Any?) throws -> NavigationPoint {
        do { return try NavigationPoint(latitude: number(latitude, allowString: true), longitude: number(longitude, allowString: true)) }
        catch { throw NavigationFailure.invalidResponse }
    }
    private static func number(_ value: Any?, allowString: Bool = false) throws -> Double {
        let result: Double
        // JSONSerialization represents JSON Boolean as NSNumber's char type.
        // Avoid Swift's `as? Bool`, which also bridges numeric 0/1 to Boolean.
        if let n = value as? NSNumber, String(cString: n.objCType) != "c" { result = n.doubleValue }
        else if allowString, let s = value as? String, s.utf8.count <= 80, let n = Double(s) { result = n }
        else { throw NavigationFailure.invalidResponse }
        guard result.isFinite else { throw NavigationFailure.invalidResponse }; return result
    }
    private static func integer(_ obj: [String: Any], _ key: String, max: Int) throws -> Int {
        let n = try number(obj[key]); guard n >= 0, n <= Double(max), n.rounded(.towardZero) == n else { throw NavigationFailure.invalidResponse }; return Int(n)
    }
    private static func optionalInteger(_ obj: [String: Any], _ key: String, max: Int) throws -> Int? {
        guard let value = obj[key], !(value is NSNull) else { return nil }; return try integer(obj, key, max: max)
    }
    private static func object(_ value: Any?) throws -> [String: Any] {
        guard let result = value as? [String: Any] else { throw NavigationFailure.invalidResponse }; return result
    }
    private static func array(_ obj: [String: Any], _ key: String, max: Int, optional: Bool = false) throws -> [Any] {
        if optional && (obj[key] == nil || obj[key] is NSNull) { return [] }
        guard let rows = obj[key] as? [Any] else { throw NavigationFailure.invalidResponse }
        guard rows.count <= max else { throw NavigationFailure.responseTooLarge }; return rows
    }
    private static func text(_ obj: [String: Any], _ key: String, max: Int = 4_096, required: Bool = false) throws -> String? {
        guard let value = obj[key], !(value is NSNull) else {
            if required { throw NavigationFailure.invalidResponse }; return nil
        }
        guard let text = value as? String else { throw NavigationFailure.invalidResponse }
        guard text.utf16.count <= max else { throw NavigationFailure.responseTooLarge }
        guard !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" }) else { throw NavigationFailure.invalidResponse }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !required || !trimmed.isEmpty else { throw NavigationFailure.invalidResponse }; return trimmed
    }
}
