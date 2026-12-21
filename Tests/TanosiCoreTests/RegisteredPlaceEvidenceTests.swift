import XCTest
@testable import TanosiCore

final class RegisteredPlaceEvidenceTests: XCTestCase {
    private func place(_ name: String = "한식당 역삼점", address: String = "서울 강남구 테헤란로 1") -> RegisteredPlaceEvidence {
        .init(id: RegisteredPlaceEvidencePolicy.id(name: name, address: address), name: name, category: "음식점 > 한식",
              address: address, distanceMetres: 350, informationURL: "https://example.org/restaurant", retrievedAtMS: 1_788_800_000_000)
    }
    func testMapSearchPreservesPublicNameAddressAndEscapesPunctuation() throws {
        for name in ["한식당 역삼점", "A&B / 한식? #본점", "O'Cafe + (*) ~"] {
            let item = place(name), url = try XCTUnwrap(RegisteredPlaceEvidencePolicy.mapURL(item))
            let parts = try XCTUnwrap(URLComponents(string: url))
            XCTAssertEqual(parts.scheme, "https"); XCTAssertEqual(parts.host, "map.naver.com")
            XCTAssertNil(parts.query); XCTAssertNil(parts.fragment)
            XCTAssertEqual(String(parts.path.dropFirst("/p/search/".count)), item.displayAddress + " " + name)
            XCTAssertFalse(url.contains("350")); XCTAssertFalse(url.contains("+"))
        }
    }
    func testSameNamedBranchesHaveDifferentSourceAndActionIdentity() {
        let a = place(), b = place(address: "서울 강남구 테헤란로 2")
        XCTAssertNotEqual(a.id, b.id); XCTAssertNotEqual(RegisteredPlaceEvidencePolicy.mapActionID(a), RegisteredPlaceEvidencePolicy.mapActionID(b))
        XCTAssertNotEqual(RegisteredPlaceEvidencePolicy.informationActionID(a), RegisteredPlaceEvidencePolicy.informationActionID(b))
        XCTAssertNotEqual(RegisteredPlaceEvidencePolicy.mapURL(a), RegisteredPlaceEvidencePolicy.mapURL(b))
    }
    func testForgedIdentityDirtyTextAndMissingFieldsCannotCreateActions() {
        var invalid: [RegisteredPlaceEvidence] = []
        var item = place(); item.id = "invented"; invalid.append(item)
        item = place(); item.name = ""; invalid.append(item)
        item = place(); item.address = ""; invalid.append(item)
        item = place("<b>한식당</b>"); invalid.append(item)
        item = place(" Leading"); invalid.append(item)
        item = place("한식\u{200B}당"); invalid.append(item)
        item = place(); item.category = "음식점\n한식"; invalid.append(item)
        for value in invalid { XCTAssertNil(RegisteredPlaceEvidencePolicy.visible(value)); XCTAssertNil(RegisteredPlaceEvidencePolicy.mapURL(value)) }
    }
    func testRegisteredFieldAndTimestampBoundsUseUTF16() {
        for count in [160,161] {
            let value = place(String(repeating: "a", count: count))
            XCTAssertEqual(RegisteredPlaceEvidencePolicy.visible(value) != nil, count == 160)
        }
        XCTAssertNotNil(RegisteredPlaceEvidencePolicy.visible(place(String(repeating: "😀", count: 80))))
        XCTAssertNil(RegisteredPlaceEvidencePolicy.visible(place(String(repeating: "😀", count: 81))))
        for time: Int64 in [-1,0,253_402_300_799_999,253_402_300_800_000] {
            var value = place(); value.retrievedAtMS = time
            XCTAssertEqual(RegisteredPlaceEvidencePolicy.visible(value) != nil, time == 0 || time == 253_402_300_799_999)
        }
    }
    func testRoadAddressControlsStableIdentityAndDisplay() {
        var value = place(); value.roadAddress = "서울 강남구 공개로 2"
        XCTAssertNil(RegisteredPlaceEvidencePolicy.visible(value))
        value.id = RegisteredPlaceEvidencePolicy.id(name: value.name, address: value.roadAddress)
        XCTAssertEqual(RegisteredPlaceEvidencePolicy.visible(value)?.displayAddress, value.roadAddress)
    }
    func testUnsafeHomepageNeverHidesRegistration() throws {
        for url in [nil, "javascript:alert(1)", "https://127.0.0.1/private", "https://user:secret@example.org/"] as [String?] {
            var value = place(); value.informationURL = url
            let visible = try XCTUnwrap(RegisteredPlaceEvidencePolicy.visible(value))
            XCTAssertNil(visible.informationURL); XCTAssertNotNil(RegisteredPlaceEvidencePolicy.mapURL(visible))
        }
    }
    func testUnknownDistanceIsNotZeroAndInvalidCoordinatesAreRemovedTogether() throws {
        for distance in [nil,-1,0,40_100_000,40_100_001] as [Int?] {
            var value = place(); value.distanceMetres = distance
            XCTAssertEqual(RegisteredPlaceEvidencePolicy.visible(value)?.distanceMetres, distance.flatMap { (0...40_100_000).contains($0) ? $0 : nil })
        }
        for (lat, lon) in [(nil,127.0),(37.0,nil),(0.0,0.0),(Double.nan,127.0),(91.0,127.0),(37.0,Double.infinity)] as [(Double?,Double?)] {
            var value = place(); value.latitude = lat; value.longitude = lon
            let visible = try XCTUnwrap(RegisteredPlaceEvidencePolicy.visible(value))
            XCTAssertNil(visible.latitude); XCTAssertNil(visible.longitude)
        }
        var valid = place(); valid.latitude = 37; valid.longitude = 127
        XCTAssertEqual(RegisteredPlaceEvidencePolicy.visible(valid)?.latitude, 37)
    }
    func testReviewMenuHighlightsRemainAttributedBoundedAndDistinct() throws {
        var value = place()
        value.menuHighlights = [
            .init(name: "곰탕", label: "판매1위", sourceURL: "https://example.org/a"),
            .init(name: "짬뽕", label: "인기", sourceURL: "http://example.org/a"),
            .init(name: "<b>짜장</b>", label: "언급", sourceURL: "https://example.org/a"),
            .init(name: "냉면", label: "대표", sourceURL: "https://example.org/a#fragment"),
            .init(name: "갈비", label: "시그니처", sourceURL: "https://example.org/a"),
            .init(name: "갈비", label: "인기", sourceURL: "https://example.org/b"),
            .init(name: "김치찌개", label: "언급", sourceURL: "https://example.org/b"),
            .init(name: "된장찌개", label: "대표", sourceURL: "https://example.org/c")]
        let highlights = try XCTUnwrap(RegisteredPlaceEvidencePolicy.visible(value)).menuHighlights
        XCTAssertEqual(highlights.map(\.name), ["갈비","김치찌개"])
        XCTAssertEqual(highlights.map(\.label), ["시그니처","언급"])
        XCTAssertEqual(highlights.map(\.sourceURL), ["https://example.org/a","https://example.org/b"])
    }
}
