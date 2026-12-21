import Foundation

public enum FeatureIntegration: String, CaseIterable, Sendable {
    case translation, navigation, cameraCapture, liveBroadcast, glassesImport, meeting, photoAnswer
    public var pendingMessage: String {
        switch self {
        case .translation: return "통역 음성 연결을 준비하고 있어요. 선택한 언어는 저장했습니다."
        case .navigation: return "목적지 검색과 경로 미리 보기를 사용할 수 있어요. 이동 중 GPS·음성 안내는 연결을 준비하고 있습니다."
        case .cameraCapture: return "사진 촬영을 준비하고 있어요. 갤러리에서 사진을 선택할 수 있습니다."
        case .liveBroadcast: return "방송 연결과 얼굴 보호 기능을 준비하고 있어요."
        case .glassesImport: return "안경 사진·영상 가져오기를 준비하고 있어요."
        case .meeting: return "회의 녹음과 요약 연결을 준비하고 있어요."
        case .photoAnswer: return "사진에 대한 AI 답변을 준비하고 있어요. 사진 속 글자는 기기에서 읽을 수 있습니다."
        }
    }
}

public struct PlaceCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let address: String
    public let latitude: Double
    public let longitude: Double
    public let category: String
    public let phone: String
    public let kakaoPlaceURL: URL?
    public init(id: String, name: String, address: String, latitude: Double, longitude: Double,
                category: String = "", phone: String = "", kakaoPlaceURL: URL? = nil) {
        self.id = id; self.name = name; self.address = address
        self.latitude = latitude; self.longitude = longitude
        self.category = category; self.phone = phone; self.kakaoPlaceURL = kakaoPlaceURL
    }
}

// Platform adapters plug into these contracts. Construction or opening a screen
// must never start a session, request a permission, or send user content.
public protocol TextRecognizing: Sendable {
    func recognize(jpeg: Data) async throws -> String
}
public protocol PlaceSearching: Sendable {
    func search(query: String, mode: TravelMode) async throws -> [PlaceCandidate]
    func searchNearby(query: String, origin: NavigationPoint) async throws -> [PlaceCandidate]
}
public protocol PhotoAnswering: Sendable {
    func answer(jpeg: Data, question: String) async throws -> String
}
public protocol GlassesMediaImporting: Sendable {
    /// Returns only completely downloaded files. Remote deletion is not implied.
    func importPhotos() async throws -> [Data]
}

public enum FeatureServiceError: Error, Equatable { case notIntegrated(FeatureIntegration), invalidInput, cancelled }
public struct UnavailablePlaceSearch: PlaceSearching {
    public init() {}
    public func search(query: String, mode: TravelMode) async throws -> [PlaceCandidate] {
        do { _ = try NavigationInput.query(query) } catch { throw FeatureServiceError.invalidInput }
        throw FeatureServiceError.notIntegrated(.navigation)
    }
    public func searchNearby(query: String, origin: NavigationPoint) async throws -> [PlaceCandidate] {
        throw FeatureServiceError.notIntegrated(.navigation)
    }
}
public struct UnavailablePhotoAnswer: PhotoAnswering {
    public init() {}
    public func answer(jpeg: Data, question: String) async throws -> String {
        throw FeatureServiceError.notIntegrated(.photoAnswer)
    }
}

public enum NavigationLinks {
    public static func kakaoDestination(_ place: PlaceCandidate) throws -> URL {
        guard !place.name.isEmpty, place.name.utf16.count <= 200,
              place.latitude.isFinite, place.longitude.isFinite,
              (-90...90).contains(place.latitude), (-180...180).contains(place.longitude),
              !place.name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let url = URL(string: "https://map.kakao.com/link/to/\(NavigationInput.encode(place.name)),\(place.latitude),\(place.longitude)") else { throw FeatureServiceError.invalidInput }
        return url
    }
    /// Same external-search route as Android KakaoNavigationLinks.webSearch.
    /// This is a user-triggered system handoff, never a route-start receipt.
    public static func kakaoSearch(_ query: String) throws -> URL {
        do {
            let text = try NavigationInput.query(query)
            guard let url = URL(string: "https://map.kakao.com/link/search/" + NavigationInput.encode(text)) else { throw FeatureServiceError.invalidInput }
            return url
        } catch { throw FeatureServiceError.invalidInput }
    }
}
