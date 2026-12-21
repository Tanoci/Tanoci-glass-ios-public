import Foundation
import XCTest
@testable import TanosiCore

final class KakaoPlaceTests: XCTestCase {
    private func place(_ id: String = "123") -> [String: Any] {
        ["id":id, "place_name":"합성 장소", "road_address_name":"합성 도로명", "address_name":"합성 지번", "x":"127.0", "y":"37.5"]
    }
    private func response(_ docs: [[String: Any]]) throws -> Data { try JSONSerialization.data(withJSONObject: ["documents": docs]) }

    @MainActor func testNavigationConsentStartsDeniedAndRequiresExplicitGrant() async throws {
        let gate = NavigationConsentGate()
        XCTAssertThrowsError(try gate.ticket()) { XCTAssertEqual($0 as? NavigationFailure, .consentRequired) }
        gate.grant(); XCTAssertNoThrow(try gate.require(gate.ticket()))
    }

    @MainActor func testNavigationConsentRevocationAndRegrantRejectOldSearchReceipt() async throws {
        let gate = NavigationConsentGate(granted: true)
        let old = try gate.ticket(); gate.revoke()
        XCTAssertThrowsError(try gate.require(old))
        gate.grant(); XCTAssertThrowsError(try gate.require(old))
        XCTAssertNoThrow(try gate.require(gate.ticket()))
    }

    func testKakaoGatewayBodyEncodesOnlyQueryAndSizeWithoutLocationOrKey() throws {
        let query = "서울&x=1# /?"
        let data = try KakaoPlaceContract.request(query: query)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(Set(object.keys), ["path", "query"])
        XCTAssertEqual(object["path"], "/v2/local/search/keyword.json")
        var components = URLComponents(); components.percentEncodedQuery = object["query"]
        let values = try XCTUnwrap(components.queryItems)
        XCTAssertEqual(values.map(\.name), ["query", "size"])
        XCTAssertEqual(values.first?.value, query); XCTAssertEqual(values.last?.value, "10")
    }

    func testNearbyRequestsBindCurrentCoordinatesAndFoodCategory() throws {
        let origin = try NavigationPoint(latitude: 37.6, longitude: 127.1)
        for (query, path) in [("대성각", "/v2/local/search/keyword.json"), ("맛집", "/v2/local/search/category.json")] {
            let body = try KakaoPlaceContract.requestNearby(query: query, origin: origin)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
            XCTAssertEqual(object["path"], path)
            var components = URLComponents(); components.percentEncodedQuery = object["query"]
            let fields = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(fields["x"], "127.1")
            XCTAssertEqual(fields["y"], "37.6")
            XCTAssertEqual(fields["sort"], "distance")
            XCTAssertEqual(fields[query == "맛집" ? "category_group_code" : "query"], query == "맛집" ? "FD6" : query)
        }
    }
    func testKakaoQueryMatchesAndroidUTF16BoundaryAndRejectsControlCharacters() throws {
        XCTAssertNoThrow(try KakaoPlaceContract.request(query: String(repeating: "가", count: 240)))
        XCTAssertNoThrow(try KakaoPlaceContract.request(query: String(repeating: "😀", count: 120)))
        for value in [" ", "서울\n역", String(repeating: "가", count: 241), String(repeating: "😀", count: 121)] {
            XCTAssertThrowsError(try KakaoPlaceContract.request(query: value))
        }
    }

    func testKakaoPlacesPreserveOrderDeduplicateIDAndPreferRoadAddress() throws {
        var second = place("456"); second["road_address_name"] = ""
        let places = try KakaoPlaceContract.decode(response([place(), place(), second]))
        XCTAssertEqual(places.map(\.id), ["123", "456"])
        XCTAssertEqual(places.map(\.address), ["합성 도로명", "합성 지번"])
        XCTAssertEqual(places[0].latitude, 37.5); XCTAssertEqual(places[0].longitude, 127)
        XCTAssertEqual(try KakaoPlaceContract.decode(response([])), [])
    }

    func testKakaoMalformedSchemaOversizedResponseAndTooManyPlacesFail() throws {
        for bytes in [Data("{}".utf8), Data("{\"documents\":[null]}".utf8), Data(repeating: 32, count: KakaoPlaceContract.maximumResponseBytes + 1), try response(Array(repeating: place(), count: 16))] {
            XCTAssertThrowsError(try KakaoPlaceContract.decode(bytes))
        }
    }

    func testKakaoCoordinatesRejectNonFiniteSwappedAndOutOfRangeValues() throws {
        for value in ["NaN", "Infinity", "181", "", "not-a-number"] {
            var item = place(); item["x"] = value
            XCTAssertThrowsError(try KakaoPlaceContract.decode(response([item])))
        }
        var swapped = place(); swapped["y"] = "127"; swapped["x"] = "37.5"
        XCTAssertThrowsError(try KakaoPlaceContract.decode(response([swapped])))
        var boolean = place(); boolean["y"] = true
        XCTAssertThrowsError(try KakaoPlaceContract.decode(response([boolean])))
    }

    func testKakaoPlaceFieldsAreBoundedAndMissingOptionalAddressIsAllowed() throws {
        for name in ["", String(repeating: "가", count: 201), "장소\n이름"] {
            var item = place(); item["place_name"] = name
            XCTAssertThrowsError(try KakaoPlaceContract.decode(response([item])))
        }
        var item = place(); item["road_address_name"] = NSNull(); item.removeValue(forKey: "address_name")
        XCTAssertEqual(try KakaoPlaceContract.decode(response([item])).first?.address, "")
    }

    func testKakaoDestinationLinkUsesCoordinatesAndCannotInjectAnotherHost() throws {
        let target = PlaceCandidate(id: "123", name: "서울/../../?next=https://example.org#x", address: "", latitude: 37.5, longitude: 127)
        let url = try NavigationLinks.kakaoDestination(target)
        XCTAssertEqual(url.scheme, "https"); XCTAssertEqual(url.host, "map.kakao.com")
        XCTAssertNil(url.query); XCTAssertNil(url.fragment)
        XCTAssertTrue(url.absoluteString.hasSuffix(",37.5,127.0"))
        XCTAssertTrue(url.absoluteString.contains("%2F"))
    }

    func testKakaoDestinationRefusesInvalidCoordinatesOrName() {
        for target in [PlaceCandidate(id: "1", name: "", address: "", latitude: 37, longitude: 127),
                       PlaceCandidate(id: "1", name: "합성", address: "", latitude: .nan, longitude: 127),
                       PlaceCandidate(id: "1", name: "합성", address: "", latitude: 91, longitude: 127)] {
            XCTAssertThrowsError(try NavigationLinks.kakaoDestination(target))
        }
    }
func testKakaoCoordinateAddressReturnsBuildingNameAtRequestedCoordinate() throws {
    let point = try NavigationPoint(latitude: 37.5, longitude: 127.0)
    let body = try KakaoCoordinateAddressContract.request(point)
    let request = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
    XCTAssertEqual(request["path"], "/v2/local/geo/coord2address.json")
    let payload: [String: Any] = ["documents": [[
        "road_address": ["building_name": "다산한강갤러리", "address_name": "경기 남양주시 합성로"],
        "address": ["region_3depth_name": "다산동", "address_name": "경기 남양주시 다산동"]
    ]]]
    let place = try XCTUnwrap(KakaoCoordinateAddressContract.decode(
        JSONSerialization.data(withJSONObject: payload), near: point))
    XCTAssertEqual(place.name, "다산한강갤러리")
    XCTAssertEqual(place.address, "경기 남양주시 합성로")
    XCTAssertEqual(place.latitude, point.latitude)
    XCTAssertEqual(place.longitude, point.longitude)
}
func testKakaoCoordinateAddressFallsBackToReadableAddressWhenNoBuildingNameExists() throws {
let point = try NavigationPoint(latitude: 37.5, longitude: 127.0)
let payload: [String: Any] = ["documents": [[
"address": ["address_name": "경기 남양주시 다산동"]
]]]
let place = try XCTUnwrap(KakaoCoordinateAddressContract.decode(
JSONSerialization.data(withJSONObject: payload), near: point))
XCTAssertEqual(place.name, "경기 남양주시 다산동")
}

}
