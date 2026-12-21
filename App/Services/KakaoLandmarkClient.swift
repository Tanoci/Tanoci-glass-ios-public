import Foundation
import TanosiCore

/// Route consent covers the route anchors used to find nearby landmarks.
/// Use the route broker so navigation needs no separate REST key.
actor KakaoLandmarkClient: NavigationLandmarkSearching {
    private let transport: KakaoNavigationTransport

    init(consent: NavigationConsentGate) {
        transport = KakaoNavigationTransport(consent: consent)
    }

    func search(anchor: NavigationPoint, category: String) async throws -> [PlaceCandidate] {
        try await search(anchor: anchor, category: category, radiusMeters: 60, size: 1)
    }

    func search(anchor: NavigationPoint, category: String, radiusMeters: Int, size: Int) async throws -> [PlaceCandidate] {
        let url = try NavigationLandmarks.url(anchor: anchor, category: category, radiusMeters: radiusMeters, size: size)
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = parts.percentEncodedQuery else { throw NavigationFailure.invalidInput }
        let body = try JSONSerialization.data(withJSONObject: ["path": parts.path, "query": query])
        return try KakaoPlaceContract.decode(await transport.request(body, route: true))
    }

    func reverseGeocode(anchor: NavigationPoint) async throws -> PlaceCandidate? {
        let body = try KakaoCoordinateAddressContract.request(anchor)
        return try KakaoCoordinateAddressContract.decode(await transport.request(body, route: true), near: anchor)
    }
}
