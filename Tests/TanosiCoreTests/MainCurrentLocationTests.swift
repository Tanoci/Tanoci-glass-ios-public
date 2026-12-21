import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainCurrentLocationTests: XCTestCase {
    private func state(_ permission: MainLocationState.Permission = .precise, enabled: Bool = true) -> MainLocationState {
        .init(permission: permission, servicesEnabled: enabled, foreground: true, backgroundGranted: false, sessionReady: false, canRequestPermission: permission == .notGranted)
    }
    private func region() -> CurrentRegion { .init(countryCode: "KR", areas: ["대한민국", "서울특별시", "강남구", "역삼동"], subLocality: "역삼동", street: "테헤란로") }
    private func object(_ text: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any] }
    private func call(_ args: String = "{}", id: String = "c") -> OmniToolCall { .init(responseID: "r", callID: id, name: "current_location", arguments: args) }
    private func input(_ text: String = "나 지금 어디야", id: String = "u") -> OmniToolInput { .init(itemID: id, transcript: text) }
    func testNearbyFixBoundariesMatchAndroid() async {
        for age in [0.0, 120.0] { XCTAssertTrue(CurrentRegionFixPolicy.accepts(latitude: 37, longitude: 127, accuracy: 250, age: age)) }
        for age in [-0.1, 120.01, .nan, .infinity] { XCTAssertFalse(CurrentRegionFixPolicy.accepts(latitude: 37, longitude: 127, accuracy: 10, age: age)) }
        for accuracy in [-1.0, 0, 250.01, .nan, .infinity] { XCTAssertFalse(CurrentRegionFixPolicy.accepts(latitude: 37, longitude: 127, accuracy: accuracy, age: 1)) }
    }
    func testInvalidCoordinatesAndNullIslandRejected() async {
        for (lat, lon) in [(0.0, 0.0), (90.1, 1.0), (1.0, 180.1), (Double.nan, 127.0), (37.0, Double.infinity)] {
            XCTAssertFalse(CurrentRegionFixPolicy.accepts(latitude: lat, longitude: lon, accuracy: 10, age: 1))
        }
        XCTAssertTrue(CurrentRegionFixPolicy.accepts(latitude: -90, longitude: -180, accuracy: 1, age: 1))
    }
    func testKoreanRegionAndStreetOnly() async throws {
        let place = region(); XCTAssertEqual(place.region, "대한민국 서울특별시 강남구 역삼동"); XCTAssertEqual(place.neighbourhood, "테헤란로")
        let result = try object(CurrentLocationSnapshot(state: state(), region: place, checkedAt: Date(timeIntervalSince1970: 1)).json())
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual(result["coordinate_fix"] as? String, "validated_recent")
        XCTAssertEqual(result["approximate"] as? Bool, true); XCTAssertEqual(result["country_code"] as? String, "KR")
        XCTAssertEqual(result["search_region"] as? String, "대한민국 서울특별시 강남구 역삼동 테헤란로")
        for name in ["latitude", "longitude", "address", "building", "floor", "accuracy"] { XCTAssertNil(result[name]) }
    }
    func testDuplicateAreasAndCountryCodeValidation() async {
        let value = CurrentRegion(countryCode: " xyz ", areas: ["서울", "서울", " ", nil], subLocality: nil, street: nil)
        XCTAssertNil(value.countryCode); XCTAssertEqual(value.region, "서울"); XCTAssertNil(value.neighbourhood)
        XCTAssertEqual(CurrentRegion(countryCode: " kr ", areas: [], subLocality: nil, street: nil).countryCode, "KR")
    }
    func testNoFullAddressOrUnitLabels() async {
        let value = CurrentRegion(countryCode: "KR", areas: ["서울", "123호", "456층", "12-34번지", "010-1234-5678", "https://private.test", "bad\nlabel"], subLocality: "역삼동 123호", street: "테헤란로 123번지")
        XCTAssertEqual(value.region, "서울"); XCTAssertEqual(value.neighbourhood, "역삼동 테헤란로")
    }
    func testInternationalSublocalityStreetAndCityExclusion() async {
        let value = CurrentRegion(countryCode: "US", areas: ["United States", "New York"], subLocality: "Manhattan", street: "Broadway")
        XCTAssertEqual(value.neighbourhood, "Manhattan Broadway")
        XCTAssertNil(CurrentRegion(countryCode: "JP", areas: ["東京"], subLocality: "渋谷区", street: nil).neighbourhood)
    }
    func testNeighbourhoodFallbackAlreadyInDistrict() async {
        XCTAssertEqual(CurrentRegion(countryCode: "KR", areas: ["서울", "역삼동"], subLocality: "역삼동", street: nil).neighbourhood, "역삼동")
        XCTAssertNil(CurrentRegion(countryCode: "KR", areas: ["서울"], subLocality: "강남구", street: nil).neighbourhood)
    }
    func testUTF16BudgetsDoNotSplitScalars() async {
        let value = CurrentRegion(countryCode: "US", areas: (0..<5).map { String(repeating: "😀", count: 35) + String($0) }, subLocality: String(repeating: "가", count: 80), street: String(repeating: "나", count: 80))
        XCTAssertLessThanOrEqual(value.region.utf16.count, 160); XCTAssertLessThanOrEqual(value.neighbourhood!.utf16.count, 120)
        XCTAssertFalse(value.region.contains("�"))
    }
    func testGeocodingFailureIsNotPermissionFailure() async throws {
        let result = try object(CurrentLocationSnapshot(state: state(.approximate), failure: .placeNameUnavailable).json())
        XCTAssertEqual(result["error"] as? String, "place_name_unavailable"); XCTAssertEqual(result["coordinate_fix"] as? String, "validated_recent")
        XCTAssertTrue((result["message"] as! String).contains("권한 문제는 아니")); XCTAssertNil(result["region"])
    }
    func testNoFixAndEmptyRegionHaveDifferentEvidence() async throws {
        let fix = try object(CurrentLocationSnapshot(state: state(), failure: .locationFixUnavailable).json())
        let empty = try object(CurrentLocationSnapshot(state: state(), region: .init(countryCode: nil, areas: [], subLocality: nil, street: nil)).json())
        XCTAssertEqual(fix["coordinate_fix"] as? String, "unavailable"); XCTAssertEqual(empty["coordinate_fix"] as? String, "validated_recent")
        XCTAssertEqual(empty["ok"] as? Bool, false); XCTAssertEqual(empty["error"] as? String, "place_name_unavailable")
    }
    func testRevokedPermissionSuppressesRegion() async throws {
        let result = try object(CurrentLocationSnapshot(state: state(.notGranted), region: region()).json())
        XCTAssertEqual(result["ok"] as? Bool, false); XCTAssertEqual(result["error"] as? String, "permission_missing"); XCTAssertNil(result["region"])
        XCTAssertEqual(result["coordinate_fix"] as? String, "unavailable")
    }
    func testDisabledServicesAndPermissionTimeoutRemainDistinct() async throws {
        XCTAssertEqual(try object(CurrentLocationSnapshot(state: state(.unknown, enabled: false), failure: .locationFixUnavailable).json())["error"] as? String, "services_disabled")
        let timeout = try object(CurrentLocationSnapshot(state: state(.notGranted), failure: .permissionCancelled).json())
        XCTAssertEqual(timeout["error"] as? String, "permission_cancelled"); XCTAssertTrue((timeout["message"] as! String).contains("완료되지 않아"))
    }
    func testNonfiniteDateCannotProduceSuccess() async throws {
        let value = try object(CurrentLocationSnapshot(state: state(), region: region(), checkedAt: Date(timeIntervalSince1970: .nan)).json())
        XCTAssertEqual(value["ok"] as? Bool, false); XCTAssertEqual(value["error"] as? String, "location_unavailable")
    }
    func testToolRequiresOriginalExplicitIntentAndEmptyArguments() async throws {
        var reads = 0
        let tool = try MainCurrentLocationTools(available: { true }, read: { reads += 1; return .init(state: self.state(), region: self.region()) })
        for text in ["내 위치를 영어로 번역해줘", "날씨 알려줘", "사진 찍어줘", "나 지금 어디야라고 문자 보내줘"] {
            let result = try await tool.execute(calls: [call()], input: input(text)); XCTAssertEqual(try object(result[0].json)["ok"] as? Bool, false)
        }
        for args in ["[]", "{\"latitude\":37}", "{\"x\":\"y\"}", "{} {}"] { _ = try await tool.execute(calls: [call(args)], input: input()) }
        XCTAssertEqual(reads, 0)
        let output = try await tool.execute(calls: [call()], input: input()); XCTAssertEqual(reads, 1); XCTAssertEqual(try object(output[0].json)["ok"] as? Bool, true)
    }
    func testPlaceRecommendationCanReadCurrentRegion() async throws {
        var reads = 0
        let tool = try MainCurrentLocationTools(available: { true }, read: {
            reads += 1
            return .init(state: self.state(), region: self.region())
        })
        let result = try await tool.execute(calls: [call()], input: input("저녁에 피크닉 하기 좋은 장소 추천해줘."))
        XCTAssertEqual(try object(result[0].json)["ok"] as? Bool, true)
        XCTAssertEqual(reads, 1)
    }

    func testSameUtteranceAndCallNeverReadAgain() async throws {
        var reads = 0
        let tool = try MainCurrentLocationTools(available: { true }, read: { reads += 1; return .init(state: self.state(), failure: .locationFixUnavailable) })
        _ = try await tool.execute(calls: [call()], input: input())
        _ = try await tool.execute(calls: [call(id: "other")], input: input())
        _ = try await tool.execute(calls: [call()], input: input(id: "other"))
        XCTAssertEqual(reads, 1)
    }
    func testUnavailableAndThrownErrorsDoNotLeak() async throws {
        enum TestError: Error { case secret }
        var active = false, reads = 0
        let tool = try MainCurrentLocationTools(available: { active }, read: { reads += 1; throw TestError.secret })
        _ = try await tool.execute(calls: [call()], input: input()); XCTAssertEqual(reads, 0)
        active = true
        let output = try await tool.execute(calls: [call()], input: input()); XCTAssertEqual(reads, 1)
        XCTAssertEqual(try object(output[0].json)["error"] as? String, "location_unavailable"); XCTAssertFalse(output[0].json.contains("secret"))
    }
    func testResetDuringAwaitKeepsOwnerUntilReturnAndDiscardsResult() async throws {
        var waiting: CheckedContinuation<CurrentLocationSnapshot, Error>?, cancelled = 0
        let tool = try MainCurrentLocationTools(available: { true }, read: { try await withCheckedThrowingContinuation { waiting = $0 } }, cancel: { cancelled += 1 })
        let work = Task { try await tool.execute(calls: [call()], input: input()) }
        while waiting == nil { await Task.yield() }
        tool.reset(); XCTAssertEqual(cancelled, 1)
        let busy = try await tool.execute(calls: [call(id: "new")], input: input(id: "new")); XCTAssertEqual(try object(busy[0].json)["error"] as? String, "busy")
        waiting!.resume(returning: .init(state: state(), region: region()))
        do { _ = try await work.value; XCTFail("stale result") } catch is CancellationError {} catch { XCTFail("wrong error") }
    }
    func testBackgroundAfterReadDoesNotExposeRegion() async throws {
        var active = true
        let tool = try MainCurrentLocationTools(available: { active }, read: { active = false; return .init(state: self.state(), region: self.region()) })
        let output = try await tool.execute(calls: [call()], input: input())
        XCTAssertEqual(try object(output[0].json)["error"] as? String, "foreground_required"); XCTAssertFalse(output[0].json.contains("테헤란로"))
    }
    func testCancellationDuringReadDoesNotReturnPlace() async throws {
        var waiting: CheckedContinuation<CurrentLocationSnapshot, Error>?
        let tool = try MainCurrentLocationTools(available: { true }, read: { try await withCheckedThrowingContinuation { waiting = $0 } })
        let work = Task { try await tool.execute(calls: [call()], input: input()) }; while waiting == nil { await Task.yield() }
        work.cancel(); waiting!.resume(returning: .init(state: state(), region: region()))
        do { _ = try await work.value; XCTFail("cancelled result") } catch is CancellationError {} catch { XCTFail("wrong error") }
    }
    func testCurrentLocationHas55SecondDeadline() async {
        var liveness = ConversationLiveness(); liveness.observe(.toolCalls(responseID: "r", calls: [call()]), now: 0)
        XCTAssertNil(liveness.poll(now: 54_999)); XCTAssertNotNil(liveness.poll(now: 55_000))
    }
}
