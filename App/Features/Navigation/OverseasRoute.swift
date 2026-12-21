import SwiftUI
import CoreLocation
import FirebaseFunctions
import FirebaseAuth
import FirebaseAppCheck
import GoogleMaps
import TanosiCore

struct OverseasPlace: Identifiable {
    let id: String
    let name: String
    let address: String
    let latitude: Double
    let longitude: Double

    var point: NavigationPoint? { try? NavigationPoint(latitude: latitude, longitude: longitude) }
    var candidate: PlaceCandidate {
        PlaceCandidate(id: id, name: name, address: address, latitude: latitude, longitude: longitude)
    }

    init(_ place: PlaceCandidate) {
        self.init(id: place.id, name: place.name, address: place.address,
                  latitude: place.latitude, longitude: place.longitude)
    }

    init(id: String, name: String, address: String, latitude: Double, longitude: Double) {
        self.id = id
        self.name = name
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
    }

    init?(_ value: [String: Any]) {
        guard let id = value["id"] as? String,
              let name = (value["displayName"] as? [String: Any])?["text"] as? String,
              let location = value["location"] as? [String: Any],
              let latitude = location["latitude"] as? Double,
              let longitude = location["longitude"] as? Double,
              (try? NavigationPoint(latitude: latitude, longitude: longitude)) != nil else { return nil }
        self.init(id: id, name: name, address: value["formattedAddress"] as? String ?? "",
                  latitude: latitude, longitude: longitude)
    }
}

struct OverseasRoute {
    struct TransitSection: Identifiable {
        let id = UUID()
        let path: GMSPath?
        let lineName: String?
        let headsign: String?
        let departure: String?
        let arrival: String?
        let departureTime: String?
        let arrivalTime: String?
        let stopCount: Int?
        let minutes: Int

        func distance(to point: NavigationPoint) -> CLLocationDistance {
            guard let path, path.count() > 0 else { return .greatestFiniteMagnitude }
            let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
            return (0..<path.count()).map {
                location.distance(from: CLLocation(latitude: path.coordinate(at: $0).latitude,
                                                   longitude: path.coordinate(at: $0).longitude))
            }.min() ?? .greatestFiniteMagnitude
        }
    }
    struct Cue {
        let text: String
        let end: CLLocationCoordinate2D
        var isCrosswalk: Bool {
            WalkOnManeuver(guidance: text) == .crosswalk || text.localizedCaseInsensitiveContains("crosswalk")
        }
    }
    let id = UUID()
    let distanceMeters: Int
    let minutes: Int
    let provider: String
    let paths: [GMSPath]
    /// True when some steps have no route line. Progress along such a route cannot be measured, so it is not guessed.
    let hasUnlinedSteps: Bool
    let detailedWalkingRoute: NavigationRoute?
    let domesticWalkingRoute: NavigationRoute?
    let guidanceSteps: [Cue]
    let transitSections: [TransitSection]

    init?(_ value: [String: Any], mode: OverseasTravelMode) {
        guard let distance = value["distanceMeters"] as? Int else { return nil }
        distanceMeters = distance
        let seconds = Double((value["duration"] as? String ?? "").dropLast()) ?? 0
        minutes = max(1, Int(ceil(seconds / 60)))
        provider = "Google"
        let legs = value["legs"] as? [[String: Any]] ?? []
        let steps = legs.flatMap { $0["steps"] as? [[String: Any]] ?? [] }
        // Two points are a valid straight route, for walking as well as transit.
        let minimumPolylinePoints = 2
        let parsedTransitSections: [TransitSection]
        if mode == .transit {
            parsedTransitSections = steps.map { step -> TransitSection in
            let details = step["transitDetails"] as? [String: Any] ?? [:]
            let line = details["transitLine"] as? [String: Any] ?? [:]
            let stops = details["stopDetails"] as? [String: Any] ?? [:]
            let departure = stops["departureStop"] as? [String: Any] ?? [:]
            let arrival = stops["arrivalStop"] as? [String: Any] ?? [:]
            let localized = details["localizedValues"] as? [String: Any] ?? [:]
            func time(_ key: String) -> String? {
                ((localized[key] as? [String: Any])?["time"] as? [String: Any])?["text"] as? String
            }
            let duration = Double((step["staticDuration"] as? String ?? "").dropLast()) ?? 0
            return TransitSection(
                path: ((step["polyline"] as? [String: Any])?["encodedPolyline"] as? String)
                    .flatMap { GMSPath(fromEncodedPath: $0) },
                // A boarding step without a line name is still transit; only steps with no transit details are walks.
                lineName: line["nameShort"] as? String ?? line["name"] as? String
                    ?? (step["transitDetails"] == nil ? nil : "대중교통"),
                headsign: details["headsign"] as? String,
                departure: departure["name"] as? String,
                arrival: arrival["name"] as? String,
                departureTime: time("departureTime"), arrivalTime: time("arrivalTime"),
                stopCount: details["stopCount"] as? Int,
                minutes: max(1, Int(ceil(duration / 60))))
            }
        } else {
            parsedTransitSections = []
        }
        transitSections = Self.mergingAdjacentWalks(parsedTransitSections)
        guidanceSteps = steps.compactMap { step in
            guard let encoded = (step["polyline"] as? [String: Any])?["encodedPolyline"] as? String,
                  let path = GMSPath(fromEncodedPath: encoded), path.count() >= 2 else { return nil }
            let details = step["transitDetails"] as? [String: Any] ?? [:]
            let line = details["transitLine"] as? [String: Any] ?? [:]
            let lineName = line["nameShort"] as? String ?? line["name"] as? String
            let providerInstruction = (step["navigationInstruction"] as? [String: Any])?["instructions"] as? String
                ?? "경로를 따라 이동하세요"
            let instruction = mode == .walk
                ? Self.cardinalInstruction(providerInstruction, path: path)
                : lineName.map { "\($0) 탑승" } ?? providerInstruction
            return Cue(text: instruction, end: path.coordinate(at: path.count() - 1))
        }
        var stepPaths: [GMSPath] = []
        // A step without a usable line still has a real length; keep it so remaining distance stays correct.
        var unlinedStepSeen = false
        for step in steps {
            if let encoded = (step["polyline"] as? [String: Any])?["encodedPolyline"] as? String,
               let path = GMSPath(fromEncodedPath: encoded), path.count() >= UInt(minimumPolylinePoints) {
                stepPaths.append(path)
            } else if (step["distanceMeters"] as? Int ?? 0) > 0 {
                unlinedStepSeen = true
            }
        }
        if let encoded = (value["polyline"] as? [String: Any])?["encodedPolyline"] as? String,
                  let path = GMSPath(fromEncodedPath: encoded), path.count() >= UInt(minimumPolylinePoints) {
            paths = [path]
            hasUnlinedSteps = false
        } else if !stepPaths.isEmpty {
            paths = stepPaths
            hasUnlinedSteps = unlinedStepSeen
        } else {
            paths = []
            hasUnlinedSteps = false
        }
        if mode == .walk {
            let segments = steps.compactMap { step -> NavigationStep? in
                guard let encoded = (step["polyline"] as? [String: Any])?["encodedPolyline"] as? String,
                      let path = GMSPath(fromEncodedPath: encoded), path.count() >= 2 else { return nil }
                let points = (0..<Int(path.count())).compactMap { index -> NavigationPoint? in
                    let point = path.coordinate(at: UInt(index))
                    return try? NavigationPoint(latitude: point.latitude, longitude: point.longitude)
                }
                guard points.count >= 2 else { return nil }
                let providerInstruction = (step["navigationInstruction"] as? [String: Any])?["instructions"] as? String
                    ?? "경로를 따라 이동하세요"
                let guidance = Self.cardinalInstruction(providerInstruction, path: path)
                let duration = Double((step["staticDuration"] as? String ?? "").dropLast()) ?? 0
                return NavigationStep(guidance: guidance, kind: .walking,
                    distanceMeters: step["distanceMeters"] as? Int ?? 0,
                    timeSeconds: Int(duration), points: points)
            }
            detailedWalkingRoute = segments.isEmpty ? nil : NavigationRoute(mode: .walk,
                totalDistanceMeters: distance, totalTimeSeconds: Int(seconds), steps: segments)
        } else { detailedWalkingRoute = nil }
        domesticWalkingRoute = nil
    }

    private static func cardinalInstruction(_ providerInstruction: String, path: GMSPath) -> String {
        let start = path.coordinate(at: 0)
        let end = path.coordinate(at: path.count() - 1)
        let latitudeScale = cos((start.latitude + end.latitude) * .pi / 360)
        let east = (end.longitude - start.longitude) * latitudeScale
        let north = end.latitude - start.latitude
        let bearing = (atan2(east, north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        let directions = ["북쪽", "북동쪽", "동쪽", "남동쪽", "남쪽", "남서쪽", "서쪽", "북서쪽"]
        let direction = directions[Int(((bearing + 22.5) / 45).rounded(.down)) % directions.count]

        switch WalkOnManeuver(guidance: providerInstruction) {
        case .crosswalk: return "\(direction) 방향 횡단보도를 건너세요."
        case .stairs: return "\(direction) 방향 계단을 이용하세요."
        case .left: return "\(direction) 방향으로 좌회전하세요."
        case .right: return "\(direction) 방향으로 우회전하세요."
        case .straight: return "\(direction) 방향으로 이동하세요."
        case .arrival: return "목적지에 도착했습니다."
        }
    }

    private static func mergingAdjacentWalks(_ sections: [TransitSection]) -> [TransitSection] {
        sections.reduce(into: [TransitSection]()) { merged, section in
            guard let previous = merged.last, previous.lineName == nil, section.lineName == nil else {
                merged.append(section)
                return
            }
            merged.removeLast()
            let path = GMSMutablePath()
            for part in [previous.path, section.path].compactMap({ $0 }) {
                for index in 0..<Int(part.count()) {
                    let coordinate = part.coordinate(at: UInt(index))
                    if path.count() == 0 || CLLocation(latitude: path.coordinate(at: path.count() - 1).latitude,
                                                        longitude: path.coordinate(at: path.count() - 1).longitude)
                        .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)) > 1 {
                        path.add(coordinate)
                    }
                }
            }
            merged.append(TransitSection(path: path.count() > 1 ? path : nil, lineName: nil,
                headsign: nil, departure: nil, arrival: nil, departureTime: nil, arrivalTime: nil,
                stopCount: nil, minutes: previous.minutes + section.minutes))
        }
    }

    init(_ route: NavigationRoute) {
        distanceMeters = route.totalDistanceMeters
        minutes = max(1, Int(ceil(Double(route.totalTimeSeconds) / 60)))
        provider = "Kakao"
        let path = GMSMutablePath()
        for point in route.steps.flatMap(\.points) {
            path.add(CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude))
        }
        paths = path.count() >= 2 ? [path] : []
        hasUnlinedSteps = false
        domesticWalkingRoute = route.mode == .walk ? route : nil
        detailedWalkingRoute = nil
        transitSections = []
        guidanceSteps = route.steps.compactMap { step in
            guard let end = step.points.last else { return nil }
            return Cue(text: step.guidance, end: CLLocationCoordinate2D(latitude: end.latitude, longitude: end.longitude))
        }
    }

    func walkingRoute(destination: PlaceCandidate) -> NavigationRoute? {
        if let domesticWalkingRoute { return domesticWalkingRoute }
        if let detailedWalkingRoute,
           WalkingGeometryPolicy.inspect(detailedWalkingRoute, destination: destination).accepted {
            return detailedWalkingRoute
        }
        guard let path = paths.first else { return nil }
        let points = (0..<Int(path.count())).compactMap { index -> NavigationPoint? in
            let point = path.coordinate(at: UInt(index))
            return try? NavigationPoint(latitude: point.latitude, longitude: point.longitude)
        }
        let simple = NavigationRoute(mode: .walk, totalDistanceMeters: distanceMeters,
            totalTimeSeconds: minutes * 60,
            steps: [NavigationStep(guidance: "경로를 따라 이동하세요", kind: .walking,
                distanceMeters: distanceMeters, timeSeconds: minutes * 60, points: points)])
        return WalkingGeometryPolicy.inspect(simple, destination: destination).accepted ? simple : nil
    }

    func progress(at point: NavigationPoint) -> (remaining: Int, instruction: String) {
        // Steps without a route line leave gaps in the geometry. Any estimate across them can be wrong, so show
        // the total distance and a plain instruction rather than a guessed remaining distance or off-route state.
        if hasUnlinedSteps { return (distanceMeters, "경로를 따라 이동하세요") }
        var coordinates: [CLLocationCoordinate2D] = []
        // Index i where the step from coordinates[i] to coordinates[i + 1] only joins two consecutive paths:
        // nothing is projected onto it and it has no length of its own.
        var joins = Set<Int>()
        for path in paths {
            if !coordinates.isEmpty { joins.insert(coordinates.count - 1) }
            coordinates += (0..<Int(path.count())).map { path.coordinate(at: UInt($0)) }
        }
        guard coordinates.count >= 2 else { return (distanceMeters, "경로를 확인해 주세요") }
        let here = CLLocation(latitude: point.latitude, longitude: point.longitude)
        func squaredDistance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            let latitude = a.latitude - b.latitude
            let longitude = (a.longitude - b.longitude) * cos(a.latitude * .pi / 180)
            return latitude * latitude + longitude * longitude
        }
        let position = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
        // Measure to the nearest line segment, not the nearest vertex: a long straight stretch has few vertices.
        var nearest = 0
        var along = 0.0
        var separation = CLLocationDistance.greatestFiniteMagnitude
        for index in 0..<(coordinates.count - 1) where !joins.contains(index) {
            let a = coordinates[index], b = coordinates[index + 1]
            let scale = cos(a.latitude * .pi / 180)
            let abX = (b.longitude - a.longitude) * scale, abY = b.latitude - a.latitude
            let apX = (position.longitude - a.longitude) * scale, apY = position.latitude - a.latitude
            let lengthSquared = abX * abX + abY * abY
            let t = lengthSquared > 0 ? min(1, max(0, (apX * abX + apY * abY) / lengthSquared)) : 0
            let projected = CLLocation(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                       longitude: a.longitude + (b.longitude - a.longitude) * t)
            let distance = here.distance(from: projected)
            if distance < separation { separation = distance; nearest = index; along = t }
        }
        guard separation != .greatestFiniteMagnitude else { return (distanceMeters, "경로를 확인해 주세요") }
        guard separation <= 100 else { return (distanceMeters, "경로에서 벗어났어요. 현재 위치를 확인해 주세요") }
        let lengths = (0..<(coordinates.count - 1)).map { index -> CLLocationDistance in
            if joins.contains(index) { return 0 }
            return CLLocation(latitude: coordinates[index].latitude, longitude: coordinates[index].longitude)
                .distance(from: CLLocation(latitude: coordinates[index + 1].latitude, longitude: coordinates[index + 1].longitude))
        }
        let total = lengths.reduce(0, +)
        let left = lengths[nearest] * (1 - along) + lengths.dropFirst(nearest + 1).reduce(0, +)
        let remaining = Int(Double(distanceMeters) * left / max(total, 1))
        if remaining < 25 { return (remaining, "목적지에 가까워졌어요") }
        let cue = guidanceSteps.first { cue in
            guard let index = coordinates.indices.min(by: { a, b in
                squaredDistance(cue.end, coordinates[a]) < squaredDistance(cue.end, coordinates[b])
            }) else { return false }
            return index >= (along > 0 ? nearest + 1 : nearest)
        }
        return (remaining, cue?.text ?? "경로를 따라 이동하세요")
    }
}
