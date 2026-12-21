import Foundation

/// A literal, attributed span from a review already matched to this business.
/// This is not an official menu, sales ranking, or availability assertion.
public struct PlaceMenuHighlight: Equatable, Sendable {
    public let name: String, label: String, sourceURL: String
    public init(name: String, label: String, sourceURL: String) {
        self.name = name; self.label = label; self.sourceURL = sourceURL
    }
}

/// Registered business data is separate from review excerpts and the user's GPS.
public struct RegisteredPlaceEvidence: Equatable, Sendable {
    public var id: String, name: String, category: String, address: String, roadAddress: String
    public var distanceMetres: Int?, informationURL: String?, retrievedAtMS: Int64
    public var menuHighlights: [PlaceMenuHighlight], latitude: Double?, longitude: Double?
    public init(id: String, name: String, category: String, address: String, roadAddress: String = "",
                distanceMetres: Int? = nil, informationURL: String? = nil, retrievedAtMS: Int64,
                menuHighlights: [PlaceMenuHighlight] = [], latitude: Double? = nil, longitude: Double? = nil) {
        self.id = id; self.name = name; self.category = category; self.address = address; self.roadAddress = roadAddress
        self.distanceMetres = distanceMetres; self.informationURL = informationURL; self.retrievedAtMS = retrievedAtMS
        self.menuHighlights = menuHighlights; self.latitude = latitude; self.longitude = longitude
    }
    public var displayAddress: String { roadAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? address : roadAddress }
}

public enum RegisteredPlaceEvidencePolicy {
    public static func id(name: String, address: String) -> String {
        "place-" + PublicSourceIdentifier.web(name + "\n" + address).dropFirst(4)
    }
    public static func visible(_ place: RegisteredPlaceEvidence) -> RegisteredPlaceEvidence? {
        func clean(_ value: String, _ limit: Int) -> Bool {
            value.utf16.count <= limit && PublicSearchText.clean(value, limit: limit) == value
        }
        guard !place.name.isEmpty, !place.displayAddress.isEmpty, clean(place.name, 160), clean(place.category, 160),
              clean(place.address, 240), clean(place.roadAddress, 240), place.id == id(name: place.name, address: place.displayAddress),
              (0...253_402_300_799_999).contains(place.retrievedAtMS) else { return nil }
        var result = place
        if !validCoordinates(latitude: place.latitude, longitude: place.longitude) { result.latitude = nil; result.longitude = nil }
        if let distance = place.distanceMetres, !(0...40_100_000).contains(distance) { result.distanceMetres = nil }
        result.informationURL = place.informationURL.flatMap(PublicSearchText.publicURL)
        var names = Set<String>()
        result.menuHighlights = Array(place.menuHighlights.filter {
            (2...40).contains($0.name.utf16.count) && clean($0.name, 40)
                && ["대표", "인기", "시그니처", "언급"].contains($0.label)
                && PublicSearchText.publicURL($0.sourceURL) == $0.sourceURL && names.insert($0.name).inserted
        }.prefix(2))
        return result
    }
    public static func validCoordinates(latitude: Double?, longitude: Double?) -> Bool {
        guard let latitude, let longitude else { return false }
        return latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && !(latitude == 0 && longitude == 0)
    }
    public static func mapURL(_ place: RegisteredPlaceEvidence) -> String? {
        guard let place = visible(place) else { return nil }
        let encoded = (place.displayAddress + " " + place.name).utf8.map { byte -> String in
            switch byte {
            case 65...90, 97...122, 48...57, 45, 46, 95, 42: return String(UnicodeScalar(byte))
            default: return String(format: "%%%02X", byte)
            }
        }.joined()
        return PublicSearchText.publicURL("https://map.naver.com/p/search/" + encoded)
    }
    public static func mapActionID(_ place: RegisteredPlaceEvidence) -> String { place.id + ":map" }
    public static func informationActionID(_ place: RegisteredPlaceEvidence) -> String { place.id + ":information" }
}
