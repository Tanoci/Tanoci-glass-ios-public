import Foundation

public enum NavigationFailure: Error, Equatable, Sendable {
    case consentRequired, invalidInput, invalidResponse, responseTooLarge, authorization, rateLimit, unavailable, network, timeout
    case routeConsentRequired, locationDenied, locationImprecise, locationUnavailable
    case noRoute, samePoint, originUnavailable, destinationUnavailable, tooFar
    public var message: String {
        switch self {
        case .routeConsentRequired: return "경로를 찾으려면 정확한 출발·목적지 좌표의 서버 전송 안내에 먼저 동의해 주세요."
        case .locationDenied: return "iPhone 설정에서 타노시의 위치 권한을 허용해 주세요."
        case .locationImprecise: return "경로를 찾으려면 iPhone 설정에서 정확한 위치를 허용해 주세요."
        case .locationUnavailable: return "현재 위치를 정확하게 확인하지 못했어요. 위치 설정을 확인한 뒤 다시 시도해 주세요."
        case .noRoute: return "이 구간에서 요청한 이동 방식의 경로를 찾지 못했어요. 이동 방식을 바꾸거나 카카오맵에서 확인해 주세요."
        case .samePoint: return "출발지와 도착지가 같아요. 목적지를 다시 확인해 주세요."
        case .originUnavailable: return "출발지 주변의 길을 찾지 못했어요. 카카오맵에서 출발지를 확인해 주세요."
        case .destinationUnavailable: return "목적지 주변의 길을 찾지 못했어요. 가게 주소와 출입구를 확인해 주세요."
        case .tooFar: return "경로를 계산하기에는 이동 구간이 너무 길어요. 카카오맵에서 교통편을 확인해 주세요."
        case .consentRequired: return "목적지를 검색하려면 서버 전송 안내에 먼저 동의해 주세요."
        case .invalidInput: return "목적지를 240자 이내로 입력해 주세요."
        case .invalidResponse: return "지도 응답을 확인하지 못했어요. 다시 시도해 주세요."
        case .responseTooLarge: return "지도 응답이 너무 커서 표시하지 못했어요."
        case .authorization: return "지도 서비스에 접속할 수 없어요. 카카오맵에서 직접 확인해 주세요."
        case .rateLimit: return "지도 요청이 많아요. 잠시 후 다시 시도해 주세요."
        case .unavailable: return "지도 서비스를 사용할 수 없어요. 카카오맵에서 직접 확인해 주세요."
        case .network: return "지도 서버에 연결하지 못했어요. 인터넷 연결을 확인해 주세요."
        case .timeout: return "지도 응답 시간이 초과됐어요. 다시 시도해 주세요."
        }
    }
}

/// A new opt-in creates a new epoch. Revoking then re-enabling cannot admit an
/// old response. Each purpose owns a separate instance and persisted grant;
/// a destination-search grant never grants location relay.
@MainActor public final class NavigationConsentGate {
    public private(set) var granted: Bool
    private var epoch = UUID()
    public init(granted: Bool = false) { self.granted = granted }
    public func grant() { epoch = UUID(); granted = true }
    public func revoke() { epoch = UUID(); granted = false }
    public func ticket() throws -> UUID {
        guard granted else { throw NavigationFailure.consentRequired }; return epoch
    }
    public func require(_ ticket: UUID) throws {
        guard granted, epoch == ticket else { throw NavigationFailure.consentRequired }
    }
}

public enum KakaoPlaceContract {
    public static let maximumResponseBytes = 2 * 1_024 * 1_024
    public static func request(query: String) throws -> Data {
        let value = try NavigationInput.query(query)
        let encoded = NavigationInput.encode(value)
        // Broker expects raw URL query text, not a JSON dictionary of parameters.
        return try JSONSerialization.data(withJSONObject: ["path":"/v2/local/search/keyword.json", "query":"query=\(encoded)&size=10"], options: [.sortedKeys])
    }
    public static func requestNearby(query: String, origin: NavigationPoint) throws -> Data {
        let name = try NavigationInput.query(ConversationNavigationRequest.genericCategoryQuery(query) ?? query)
        let food = ["맛집", "식당", "음식점"].contains(name)
        let path = food ? "/v2/local/search/category.json" : "/v2/local/search/keyword.json"
        let radius = food ? 2_000 : 20_000
        let target = food ? "category_group_code=FD6" : "query=\(NavigationInput.encode(name))"
        let parameters = "\(target)&x=\(origin.longitude)&y=\(origin.latitude)&radius=\(radius)&sort=distance&size=15"
        return try JSONSerialization.data(withJSONObject: ["path": path, "query": parameters], options: [.sortedKeys])
    }
    public static func decode(_ data: Data) throws -> [PlaceCandidate] {
        guard data.count <= maximumResponseBytes else { throw NavigationFailure.responseTooLarge }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let documents = root["documents"] as? [[String: Any]], documents.count <= 15 else { throw NavigationFailure.invalidResponse }
        var ids = Set<String>(); var results: [PlaceCandidate] = []
        for item in documents {
            let id = try text(item, "id", limit: 100, required: true)
            let name = try text(item, "place_name", limit: 200, required: true)
            let road = try text(item, "road_address_name", limit: 300, required: false)
            let address = try text(item, "address_name", limit: 300, required: false)
            let category = try text(item, "category_name", limit: 200, required: false)
            let phone = try text(item, "phone", limit: 100, required: false)
            let placeURL = try text(item, "place_url", limit: 300, required: false)
            let url = URLComponents(string: placeURL).flatMap { parts -> URL? in
                guard (1...20).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) }),
                      (parts.scheme == "http" || parts.scheme == "https"),
                      parts.host == "place.map.kakao.com", parts.path == "/\(id)",
                      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
                return URL(string: "https://place.map.kakao.com/\(id)")
            }
            let latitude = try coordinate(item["y"]); let longitude = try coordinate(item["x"])
            guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { throw NavigationFailure.invalidResponse }
            if ids.insert(id).inserted {
                results.append(PlaceCandidate(id: id, name: name, address: road.isEmpty ? address : road,
                                              latitude: latitude, longitude: longitude,
                                              category: category, phone: phone, kakaoPlaceURL: url))
            }
        }
        return results
    }
    private static func text(_ item: [String: Any], _ key: String, limit: Int, required: Bool) throws -> String {
        guard let raw = item[key] else { if required { throw NavigationFailure.invalidResponse }; return "" }
        if raw is NSNull, !required { return "" }
        guard let value = raw as? String, value.utf16.count <= limit,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw NavigationFailure.invalidResponse }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !required || !trimmed.isEmpty else { throw NavigationFailure.invalidResponse }
        return trimmed
    }
    private static func coordinate(_ raw: Any?) throws -> Double {
        // Kakao documents encode coordinates as strings. Never coerce a JSON
        // Boolean to NSNumber (true == 1), or accept NaN/Infinity.
        guard let string = raw as? String, string.utf8.count <= 40,
              let value = Double(string), value.isFinite else { throw NavigationFailure.invalidResponse }
        return value
    }
}

public enum KakaoCoordinateAddressContract {
    public static func request(_ point: NavigationPoint) throws -> Data {
        let query = "x=\(NavigationInput.encode(String(point.longitude)))&y=\(NavigationInput.encode(String(point.latitude)))"
        return try JSONSerialization.data(withJSONObject: ["path": "/v2/local/geo/coord2address.json", "query": query], options: [.sortedKeys])
    }

    public static func decode(_ data: Data, near point: NavigationPoint) throws -> PlaceCandidate? {
        guard data.count <= KakaoPlaceContract.maximumResponseBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let documents = root["documents"] as? [[String: Any]], documents.count <= 1 else {
            throw data.count > KakaoPlaceContract.maximumResponseBytes ? NavigationFailure.responseTooLarge : NavigationFailure.invalidResponse
        }
        guard let document = documents.first else { return nil }
        let road = document["road_address"] as? [String: Any] ?? [:]
        let address = document["address"] as? [String: Any] ?? [:]
        func value(_ key: String) -> String? {
            for source in [road, address] {
                guard let text = source[key] as? String else { continue }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed.utf16.count <= 300,
                   !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) { return trimmed }
            }
            return nil
        }
        guard let name = value("building_name") ?? value("address_name") ?? value("region_3depth_name") else { return nil }
        return PlaceCandidate(id: "0", name: name, address: value("address_name") ?? name,
                              latitude: point.latitude, longitude: point.longitude)
    }
}
public enum NavigationInput {
    public static func query(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Kotlin String.length is UTF-16; use the same boundary on iOS.
        guard !value.isEmpty, value.utf16.count <= 240,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw NavigationFailure.invalidInput }
        return value
    }
    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"))!
    }
}
