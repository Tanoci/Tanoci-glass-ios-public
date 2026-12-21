import Foundation
import FirebaseAuth
import FirebaseFunctions
import TanosiCore

actor KakaoPlaceSearch: PlaceSearching {
    private let transport: KakaoNavigationTransport
    init(consent: NavigationConsentGate) { transport = KakaoNavigationTransport(consent: consent) }
    func search(query: String, mode: TravelMode) async throws -> [PlaceCandidate] {
        try KakaoPlaceContract.decode(await transport.request(KakaoPlaceContract.request(query: query)))
    }
    func searchNearby(query: String, origin: NavigationPoint) async throws -> [PlaceCandidate] {
        try KakaoPlaceContract.decode(await transport.request(KakaoPlaceContract.requestNearby(query: query, origin: origin)))
    }
}

actor KakaoRouteService: NavigationRouteProviding {
    private let transport: KakaoNavigationTransport
    init(consent: NavigationConsentGate) { transport = KakaoNavigationTransport(consent: consent) }
    func routes(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode) async throws -> [NavigationRoute] {
        try await routes(origin: origin, destination: destination, mode: mode, walkingMode: .broadFirst)
    }
    func routes(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode,
                walkingMode: WalkingRouteMode) async throws -> [NavigationRoute] {
        do {
            let body = try KakaoRouteContract.request(origin: origin, destination: destination, mode: mode, walkingMode: walkingMode)
            return try KakaoRouteContract.decode(await transport.request(body, route: true), mode: mode)
        } catch {
            NSLog("Kakao walking route %@ failed: %@", walkingMode.rawValue, String(describing: error))
            throw error
        }
    }
}

/// The two clients have independent consent gates. A search-only grant never
/// admits coordinates. Fixed broker, bounded bodies, no redirects/cache/retries.
actor KakaoNavigationTransport {
    private let consent: NavigationConsentGate
    init(consent: NavigationConsentGate) { self.consent = consent }
    func request(_ body: Data, route: Bool = false) async throws -> Data {
        let ticket = try await consent.ticket()
        do {
            guard let broker = try JSONSerialization.jsonObject(with: body) as? [String: String],
                  let path = broker["path"], let query = broker["query"],
                  let components = URLComponents(string: "https://dapi.kakao.com\(path)?\(query)") else {
                throw NavigationFailure.invalidInput
            }
            var parameters = [String: String]()
            for item in components.queryItems ?? [] {
                guard parameters.updateValue(item.value ?? "", forKey: item.name) == nil else {
                    throw NavigationFailure.invalidInput
                }
            }
            let operation: String
            let fields: [String: String]
            switch path {
            case "/v2/local/search/keyword.json":
                if parameters["x"] != nil || parameters["y"] != nil {
                    operation = "searchEvidence"
                    fields = ["path": path, "encodedQuery": query]
                } else {
                    operation = "searchPlaces"; fields = ["query": parameters["query"] ?? ""]
                }
            case "/v2/local/search/category.json":
                operation = "searchCategory"
                fields = ["longitude": parameters["x"] ?? "", "latitude": parameters["y"] ?? "",
                          "category": parameters["category_group_code"] ?? "", "radius": parameters["radius"] ?? "",
                          "size": parameters["size"] ?? ""]
            case "/v2/local/geo/coord2address.json":
                operation = "reverseGeocode"
                fields = ["longitude": parameters["x"] ?? "", "latitude": parameters["y"] ?? ""]
            case "/v2/routing/walk", "/v2/routing/publictraffic":
                operation = path == "/v2/routing/walk" ? "getWalkingRoute" : "getPublicTransitRoute"
                fields = ["startLongitude": parameters["start_x"] ?? "", "startLatitude": parameters["start_y"] ?? "",
                          "endLongitude": parameters["end_x"] ?? "", "endLatitude": parameters["end_y"] ?? "",
                          "startName": parameters["s_name"] ?? "", "endName": parameters["e_name"] ?? "",
                          "routeMode": parameters["route_mode"] ?? ""]
            default: throw NavigationFailure.invalidInput
            }
            try Task.checkCancellation(); try await consent.require(ticket)
            guard Auth.auth().currentUser?.isAnonymous == false else { throw NavigationFailure.authorization }
            let callable = Functions.functions(region: "asia-northeast3").httpsCallable("kakaoProxy")
            callable.timeoutInterval = route ? 20 : 12
            let response = try await callable.call(["operation": operation, "params": fields])
            try await consent.require(ticket)
            try Task.checkCancellation()
            guard JSONSerialization.isValidJSONObject(response.data) else { throw NavigationFailure.invalidResponse }
            let data = try JSONSerialization.data(withJSONObject: response.data)
            guard data.count <= KakaoPlaceContract.maximumResponseBytes else { throw NavigationFailure.responseTooLarge }
            return data
        } catch is CancellationError { throw CancellationError() }
        catch let failure as NavigationFailure { throw failure }
        catch {
            let code = error as NSError
            NSLog("Kakao proxy %@ failed: %@ (%ld)", route ? "route" : "search", code.domain, code.code)
            guard code.domain.lowercased().contains("functions") else { throw NavigationFailure.network }
            switch code.code {
            case 4: throw NavigationFailure.timeout
            case 8: throw NavigationFailure.rateLimit
            case 7, 16: throw NavigationFailure.authorization
            case 14: throw NavigationFailure.unavailable
            default: throw NavigationFailure.network
            }
        }
    }
}
