import XCTest
@testable import TanosiCore

private actor LocalEvidenceTransport: KakaoEvidenceTransport {
    var requests: [KakaoSearchRequest] = [], stopped = false
    let replies: [KakaoSearchResponse], delay: UInt64
    init(_ replies: [KakaoSearchResponse], delay: UInt64 = 0) { self.replies = replies; self.delay = delay }
    func send(_ request: KakaoSearchRequest, timeoutMS: Int, totalTimeoutMS: Int) async throws -> KakaoSearchResponse {
        requests.append(request)
        do { if delay > 0 { try await Task.sleep(nanoseconds: delay) } } catch { stopped = true; throw error }
        return replies[min(requests.count-1, replies.count-1)]
    }
}
private actor LocalRequestCount { var value = 0; func increment() { value += 1 } }

final class KakaoLocalEvidenceTests: XCTestCase {
    private let at: Int64 = 1_791_244_800_000
    private func item(_ id: String = "123", latitude: String = "37.5665", longitude: String = "126.9780") -> [String: Any] {
        ["id":id, "place_name":"공개 시험 낚시터", "category_name":"여가 > 낚시터", "address_name":"서울특별시 중구 시험동",
         "road_address_name":"서울특별시 중구 시험로", "place_url":"http://place.map.kakao.com/" + id, "y":latitude, "x":longitude]
    }
    private func data(_ rows: [Any]) throws -> Data { try JSONSerialization.data(withJSONObject: ["documents":rows]) }
    private func evidence(_ rows: [Any], origin: KakaoSearchOrigin? = nil) throws -> KakaoLocalEvidence {
        try .parse(data(rows), origin: origin, retrievedAtMS: at)
    }
    func testFishingRegistrationKeepsActualSourceIdentityCoordinatesAndTime() throws {
        let origin = try KakaoSearchOrigin(latitude:37.5665,longitude:126.9780), result = try evidence([item()],origin:origin)
        XCTAssertEqual(result.places.count,1); XCTAssertEqual(result.sources.count,1)
        let place = try XCTUnwrap(result.places.first), source = try XCTUnwrap(result.sources.first)
        XCTAssertEqual(place.informationURL, "https://place.map.kakao.com/123"); XCTAssertEqual(source.url,place.informationURL)
        XCTAssertEqual(place.id, RegisteredPlaceEvidencePolicy.id(name:place.name,address:place.displayAddress))
        XCTAssertEqual(place.distanceMetres,0); XCTAssertEqual(place.latitude,37.5665); XCTAssertEqual(place.longitude,126.9780)
        XCTAssertEqual(place.retrievedAtMS,at); XCTAssertEqual(source.retrievedAtMS,at); XCTAssertNil(source.documentDatetime)
        XCTAssertEqual(result.text,"공개 시험 낚시터 — 여가 > 낚시터 — 서울특별시 중구 시험로")
    }
    func testExactRegistrationURLMustAgreeWithNumericProviderID() throws {
        for url in ["https://place.map.kakao.com/999", "https://place.map.kakao.com/123?token=fake", "https://place.map.kakao.com/123#x",
                    "https://evil.invalid/123", "https://user:pass@place.map.kakao.com/123", "", "https://place.map.kakao.com/123/"] {
            var row = item(); row["place_url"] = url; XCTAssertTrue(try evidence([row]).places.isEmpty)
        }
        for id in ["not-id", "123\n", "", String(repeating:"1",count:21)] { XCTAssertTrue(try evidence([item(id)]).places.isEmpty) }
    }
    func testMissingNameAddressAndNonStringTextAreExcluded() throws {
        var row = item(); row["place_name"] = 123
        XCTAssertTrue(try evidence([row]).places.isEmpty)
        row = item(); row["address_name"] = ""; row["road_address_name"] = ""
        XCTAssertTrue(try evidence([row]).places.isEmpty)
        row = item(); row["road_address_name"] = ""; row["category_name"] = ""
        XCTAssertEqual(try evidence([row]).text,"공개 시험 낚시터 — 서울특별시 중구 시험동")
    }
    func testProviderMarkupIsCleanedBeforeStableBranchIdentity() throws {
        var row = item(); row["place_name"] = "<b>공개</b> &amp; 시험"; row["road_address_name"] = " 서울\n시험로 "
        let result = try evidence([row]); XCTAssertEqual(result.places.first?.name,"공개 & 시험")
        XCTAssertEqual(result.places.first?.id, RegisteredPlaceEvidencePolicy.id(name:"공개 & 시험",address:"서울 시험로"))
    }
    func testRadiusUsesActualCoordinatesAndNeverSuppliedDistanceField() throws {
        let origin = try KakaoSearchOrigin(latitude:37.5665,longitude:126.9780,radiusMetres:2000)
        var far = item("124",latitude:"38.5",longitude:"128.5"); far["distance"] = "0"
        let result = try evidence([item(),far,item("125",latitude:"NaN",longitude:"0")],origin:origin)
        XCTAssertEqual(result.places.count,1); XCTAssertEqual(result.places[0].distanceMetres,0)
    }
    func testRadiusRejectsFractionBeyondBoundaryBeforeRoundedDisplay() throws {
        let origin = try KakaoSearchOrigin(latitude:0,longitude:10,radiusMetres:2000)
        for metres in [1999.9,2000.1] {
            let lat = metres / 6_371_000 * 180 / Double.pi
            let result = try evidence([item(latitude:String(lat),longitude:"10")],origin:origin)
            XCTAssertEqual(result.places.count,metres < 2000 ? 1 : 0)
            if metres < 2000 { XCTAssertEqual(result.places[0].distanceMetres,2000) }
        }
        XCTAssertEqual(KakaoLocalEvidence.metres(from:try .init(latitude:0,longitude:0),latitude:0,longitude:180),Double.pi*6_371_000,accuracy:0.001)
    }
    func testInvalidCoordinatesAreRemovedWithoutInventedDistanceWhenNoOrigin() throws {
        for lat in ["NaN","Infinity","91","0"] {
            let result = try evidence([item(latitude:lat,longitude:"0")])
            XCTAssertEqual(result.places.count,1); XCTAssertNil(result.places[0].latitude); XCTAssertNil(result.places[0].longitude)
            XCTAssertNil(result.places[0].distanceMetres)
        }
    }
    func testNumericJSONIDAndCoordinatesButNotBooleansMatchAndroidOptString() throws {
        var row = item(); row["id"] = 123; row["y"] = 37.5665; row["x"] = 126.978
        XCTAssertEqual(try evidence([row]).places.first?.latitude,37.5665)
        row["id"] = true; row["place_url"] = "https://place.map.kakao.com/1"
        XCTAssertTrue(try evidence([row]).places.isEmpty)
        row = item(); row["y"] = true; row["x"] = false
        XCTAssertNil(try evidence([row]).places.first?.latitude)
    }
    func testDedupUsesRegisteredBranchNotNameAlone() throws {
        var other = item("124"); other["road_address_name"] = "서울특별시 중구 시험로 2"
        let result = try evidence([item(),item(),other]); XCTAssertEqual(result.places.count,2); XCTAssertEqual(result.sources.count,2)
        XCTAssertNotEqual(result.places[0].id,result.places[1].id)
    }
    func testBoundedShapeUTF8AndClockRejectInvalidReplies() throws {
        for raw in [Data("{}".utf8),Data("{\"documents\":{}}".utf8),Data([0xff]),try data(Array(repeating:item(),count:6))] {
            XCTAssertThrowsError(try KakaoLocalEvidence.parse(raw,retrievedAtMS:at)) { XCTAssertEqual($0 as? KakaoEvidenceFailure,.invalidResponse) }
        }
        for raw in [Data(repeating:65,count:262_145),Data(String(repeating:"가",count:262_145).utf8),Data(repeating:0,count:786_433)] {
            XCTAssertThrowsError(try KakaoLocalEvidence.parse(raw,retrievedAtMS:at)) { XCTAssertEqual($0 as? KakaoEvidenceFailure,.responseTooLarge) }
        }
        for time: Int64 in [-1,0,253_402_300_800_000] { XCTAssertThrowsError(try KakaoLocalEvidence.parse(data([item()]),retrievedAtMS:time)) }
        XCTAssertTrue(try evidence([NSNull(), "text", [:]]).places.isEmpty)
        XCTAssertNoThrow(try KakaoLocalEvidence.parse(data([item()]),retrievedAtMS:253_402_300_799_999))
    }
    func testClientCountsOneActualAttemptAndReturnsBoundedEvidence() async throws {
        let transport = LocalEvidenceTransport([.init(status:200,body:try data([item()]))]), count = LocalRequestCount()
        let client = KakaoLocalEvidenceClient(transport:transport,now:{42},onRequest:{await count.increment()})
        let result = try await client.search(query:"낚시터",origin:.init(latitude:37.5665,longitude:126.978))
        let requests = await transport.requests, attempts = await count.value
        XCTAssertEqual(requests.count,1); XCTAssertEqual(attempts,1); XCTAssertEqual(result.places[0].retrievedAtMS,42)
        XCTAssertTrue(requests[0].containsCoordinates); XCTAssertEqual(requests[0].path,"/v2/local/search/keyword.json")
    }
    func testNamedNearbyUsesAnchorResultThenTargetWithNoPhoneLocationDependency() async throws {
        let transport = LocalEvidenceTransport([.init(status:200,body:try data([["x":"126.978","y":"37.5665"]])),.init(status:200,body:try data([item()]))])
        let count = LocalRequestCount(), client = KakaoLocalEvidenceClient(transport:transport,now:{42},onRequest:{await count.increment()})
        let result = try await client.searchNamedNearby(anchor:"공개 시험 건물",target:"낚시터")
        let requests = await transport.requests, attempts = await count.value
        XCTAssertEqual(attempts,2); XCTAssertEqual(requests.count,2); XCTAssertFalse(requests[0].containsCoordinates); XCTAssertTrue(requests[1].containsCoordinates)
        XCTAssertEqual(requests[1].encodedQuery,try KakaoSearchRequest.local(query:"낚시터",origin:.init(latitude:37.5665,longitude:126.978)).encodedQuery)
        XCTAssertEqual(result.places.first?.distanceMetres,0)
    }
    func testInvalidAnchorNeverFallsBackToSecondResultOrPhoneGPS() async throws {
        for rows: [Any] in [[],[["x":"NaN","y":"37"]],[["x":"127","y":"91"]],[["x":"bad","y":"37"],["x":"127","y":"37"]]] {
            let transport = LocalEvidenceTransport([.init(status:200,body:try data(rows))]), client = KakaoLocalEvidenceClient(transport:transport,now:{42})
            do { _ = try await client.searchNamedNearby(anchor:"기준 건물",target:"카페"); XCTFail("invalid anchor") } catch { XCTAssertEqual(error as? KakaoEvidenceFailure,.invalidResponse) }
            let requests = await transport.requests; XCTAssertEqual(requests.count,1)
        }
    }
    func testInvalidTargetMakesZeroAnchorRequestsAndStatusFailureDoesNotRetry() async throws {
        let transport = LocalEvidenceTransport([.init(status:429)]), client = KakaoLocalEvidenceClient(transport:transport)
        do { _ = try await client.searchNamedNearby(anchor:"공개 건물",target:""); XCTFail("invalid target") } catch { XCTAssertEqual(error as? KakaoEvidenceFailure,.invalidQuery) }
        var requests = await transport.requests; XCTAssertTrue(requests.isEmpty)
        do { _ = try await client.search(query:"카페"); XCTFail("429 accepted") } catch { XCTAssertEqual(error as? KakaoEvidenceFailure,.rateLimit) }
        requests = await transport.requests; XCTAssertEqual(requests.count,1)
    }
    func testLocalDeadlineCancelsProviderAndDoesNotReturnLateEvidence() async throws {
        let transport = LocalEvidenceTransport([.init(status:200,body:try data([item()]))],delay:5_000_000_000)
        let client = KakaoLocalEvidenceClient(transport:transport,timeoutMS:250,now:{42}), start = Date()
        do { _ = try await client.search(query:"카페"); XCTFail("timeout accepted") } catch { XCTAssertEqual(error as? KakaoEvidenceFailure,.network) }
        let stopped = await transport.stopped; XCTAssertTrue(stopped); XCTAssertLessThan(Date().timeIntervalSince(start),2)
    }
    func testCallerCancellationPropagatesAndPreventsSecondStage() async throws {
        let transport = LocalEvidenceTransport([.init(status:200,body:try data([item()]))],delay:5_000_000_000)
        let client = KakaoLocalEvidenceClient(transport:transport), task = Task { try await client.searchNamedNearby(anchor:"건물",target:"카페") }
        for _ in 0..<1000 { if !(await transport.requests).isEmpty { break }; try await Task.sleep(nanoseconds:1_000_000) }
        task.cancel(); do { _ = try await task.value; XCTFail("cancellation ignored") } catch is CancellationError {}
        let stopped = await transport.stopped, requests = await transport.requests
        XCTAssertTrue(stopped); XCTAssertEqual(requests.count,1)
    }
    func testNewRequestClearsPreviousAndRejectsLatePublicationAndClear() async throws {
        let store = PlaceSearchEvidenceStore(), batch = try evidence([item()]), old = await store.begin()
        let initial = await store.publish(.init(sessionID:"s",request:old,query:"카페",turnToken:"t1",evidence:batch))
        XCTAssertTrue(initial)
        let next = await store.begin(), emptied = await store.snapshot; XCTAssertNil(emptied)
        let late = await store.publish(.init(sessionID:"s",request:old,query:"카페",turnToken:"t1",evidence:batch)); XCTAssertFalse(late)
        let current = await store.publish(.init(sessionID:"s",request:next,query:"낚시터",turnToken:"t2",evidence:batch)); XCTAssertTrue(current)
        await store.clear(old); let remaining = await store.snapshot; XCTAssertEqual(remaining?.request,next)
        await store.clear(next); let cleared = await store.snapshot; XCTAssertNil(cleared)
    }
    func testInvalidationAndDifferentStoreCannotReviveCandidates() async throws {
        let store = PlaceSearchEvidenceStore(), other = PlaceSearchEvidenceStore(), ticket = await store.begin(), batch = try evidence([item()])
        _ = await other.begin()
        let foreign = await other.publish(.init(sessionID:"s",request:ticket,query:"카페",evidence:batch)); XCTAssertFalse(foreign)
        await store.invalidate()
        let late = await store.publish(.init(sessionID:"s",request:ticket,query:"카페",evidence:batch)), current = await store.current(ticket)
        XCTAssertFalse(late); XCTAssertFalse(current)
    }
    func testCandidateReadsRemainBoundToSessionAndTurn() async throws {
        let store = PlaceSearchEvidenceStore(), ticket = await store.begin(), batch = try evidence([item()])
        _ = await store.publish(.init(sessionID:"s",request:ticket,query:"카페",turnToken:"t",evidence:batch))
        let matched = await store.evidence(sessionID:"s",turnToken:"t"), wrongSession = await store.evidence(sessionID:"other",turnToken:"t")
        let wrongTurn = await store.evidence(sessionID:"s",turnToken:"old"), absent = await store.evidence(sessionID:"s",turnToken:nil)
        XCTAssertEqual(matched,batch); XCTAssertNil(wrongSession); XCTAssertNil(wrongTurn); XCTAssertNil(absent)
    }
}
