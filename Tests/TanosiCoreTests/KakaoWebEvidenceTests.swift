import XCTest
@testable import TanosiCore

private actor KakaoEvidenceFixture: KakaoEvidenceTransport {
    let response: KakaoSearchResponse, delay: UInt64
    var requests: [KakaoSearchRequest] = [], limits: [Int] = [], stopped = false
    init(status: Int = 200, body: Data = Data(), delay: UInt64 = 0) { response = .init(status:status,body:body); self.delay=delay }
    func send(_ request: KakaoSearchRequest, timeoutMS: Int, totalTimeoutMS: Int) async throws -> KakaoSearchResponse {
        requests.append(request);limits=[timeoutMS,totalTimeoutMS]
        do { if delay > 0 { try await Task.sleep(nanoseconds:delay) } } catch { stopped=true;throw error }
        return response
    }
}
final class KakaoWebEvidenceTests: XCTestCase {
    private func row(_ url: String = "https://example.org/a", date: String = "2026-09-06T12:00:00+09:00") -> [String:Any] {
        ["url":url,"title":"<b>京都</b> Museum","contents":"Public &amp; historic","datetime":date]
    }
    private func body(_ rows: [Any]) throws -> Data { try JSONSerialization.data(withJSONObject:["documents":rows]) }
    func testKakaoEvidencePreservesActualDatesTextAndStableSourceID() throws {
        let first = try KakaoWebEvidence.parse(body([row()]),query:"京都",retrievedAtMS:12).documents[0]
        let second = try KakaoWebEvidence.parse(body([row()]),query:"other",retrievedAtMS:90).documents[0]
        XCTAssertEqual(first.title,"京都 Museum");XCTAssertEqual(first.snippet,"Public & historic");XCTAssertEqual(first.documentDatetime,"2026-09-06T12:00:00+09:00")
        XCTAssertEqual(first.retrievedAtMS,12);XCTAssertEqual(first.id,second.id);XCTAssertEqual(first.id,"web-b5b10dd0429e69ac7cfa")
        XCTAssertEqual(first.mainSource.publishedAt,first.documentDatetime)
    }
    func testKakaoPublicSourceHashMatchesKnownAndIndependentVectors() {
        for (text,expected) in [("","e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),("abc","ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq","248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),("https://example.org/"+String(repeating:"a",count:100),"37a08c46524160275b87ce6e0fde54ae06a0cde43967aff232353e8878c702f7"),("https://example.org/서울","6d644bf891e0f8192cac34ce723254eaebb20e75b581968fe145c7c038510c62")] {
            XCTAssertEqual(PublicSourceIdentifier.sha256(Array(text.utf8)).map { String(format:"%02x",$0) }.joined(),expected)
        }
    }
    func testKakaoEvidenceFiltersUnsafeAndDuplicateSources() throws {
        let values = ["javascript:alert(1)","https://127.0.0.1/a","https://name:password@example.org/a","http://example.org/a","https://example.org/?token=secret","https://example.org/a","https://example.org/a#b"].map { row($0) }
        let batch = try KakaoWebEvidence.parse(body(values),query:"public",retrievedAtMS:1)
        XCTAssertEqual(batch.documents.count,1);XCTAssertEqual(batch.documents[0].url,"https://example.org/a")
    }
    func testKakaoEvidenceUnknownDatesStayUnknown() throws {
        for value in ["tomorrow","", "2026-99-99"] { XCTAssertNil(try KakaoWebEvidence.parse(body([row(date:value)]),query:"public",retrievedAtMS:1).documents[0].documentDatetime) }
    }
    func testKakaoEvidenceDocumentScanAndTextBounds() throws {
        var rows = (0..<13).map { row("https://example.org/\($0)") }
        for index in rows.indices { rows[index]["title"]=String(repeating:"A",count:600);rows[index]["contents"]=String(repeating:"😀",count:800) }
        let batch = try KakaoWebEvidence.parse(body(rows),query:"public",retrievedAtMS:1,maximumResults:50)
        XCTAssertEqual(batch.documents.count,5);XCTAssertTrue(batch.documents.allSatisfy { $0.title.utf16.count==240 && $0.snippet.utf16.count==700 })
        let absent = try KakaoWebEvidence.parse(body(Array(repeating:NSNull(),count:50)+[row()]),query:"public",retrievedAtMS:1)
        XCTAssertTrue(absent.documents.isEmpty)
    }
    func testKakaoEvidenceByteAndUTF16LimitsRejectRatherThanTruncate() {
        for data in [Data(repeating:65,count:KakaoSearchRequest.maximumResponseBytes+1),Data(repeating:65,count:262_145),Data(String(repeating:"가",count:262_145).utf8)] {
            XCTAssertThrowsError(try KakaoWebEvidence.parse(data,query:"public",retrievedAtMS:1)) { XCTAssertEqual($0 as? KakaoEvidenceFailure,.responseTooLarge) }
        }
    }
    func testKakaoEvidenceMalformedBodyAndNegativeClockStayTyped() {
        for data in [Data("PRIVATE_PAYLOAD".utf8),Data([0xff]),Data("{}".utf8),Data("{\"documents\":{}}".utf8)] {
            XCTAssertThrowsError(try KakaoWebEvidence.parse(data,query:"public",retrievedAtMS:1)) { XCTAssertEqual($0 as? KakaoEvidenceFailure,.invalidResponse);XCTAssertFalse(String(describing:$0).contains("PRIVATE_PAYLOAD")) }
        }
        XCTAssertThrowsError(try KakaoWebEvidence.parse(body([row()]),query:"public",retrievedAtMS:-1))
    }
    func testKakaoWebRequestMatchesFormEncodingAndFixedBrokerSchema() throws {
        let request = try KakaoSearchRequest.webEvidence(query:"京都 & Hotel?x=#",maximumResults:99)
        XCTAssertEqual(request.path,"/v2/search/web");XCTAssertEqual(request.providerURL.host,"dapi.kakao.com");XCTAssertEqual(request.encodedQuery,"query=%E4%BA%AC%E9%83%BD+%26+Hotel%3Fx%3D%23&size=5")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with:request.brokerBody) as? [String:String])
        XCTAssertEqual(Set(root.keys),["path","query"]);XCTAssertEqual(root["query"],request.encodedQuery);XCTAssertFalse(request.containsCoordinates)
        XCTAssertFalse(request.description.contains("Hotel"))
    }
    func testKakaoWebBlogRecencyAndQueryLimits() throws {
        XCTAssertEqual(try KakaoSearchRequest.webEvidence(query:"Public",maximumResults:0,blog:true,recency:true).encodedQuery,"query=Public&size=1&sort=recency")
        XCTAssertEqual(try KakaoSearchRequest.webEvidence(query:"Public",blog:true).path,"/v2/search/blog")
        for query in ["", "x\nsecret",String(repeating:"a",count:401)] { XCTAssertThrowsError(try KakaoSearchRequest.webEvidence(query:query)) }
        XCTAssertNoThrow(try KakaoSearchRequest.webEvidence(query:String(repeating:"a",count:400)))
    }
    func testKakaoOriginAppearsOnlyInExplicitLocalRequest() throws {
        let origin = try KakaoSearchOrigin(latitude:37.5,longitude:127.1)
        let local = try KakaoSearchRequest.local(query:"치킨집",origin:origin,resultSize:15)
        XCTAssertTrue(local.containsCoordinates);XCTAssertTrue(local.encodedQuery.hasSuffix("&x=127.1&y=37.5&radius=5000&sort=distance"))
        let web = try KakaoSearchRequest.webEvidence(query:"치킨집")
        XCTAssertFalse(web.encodedQuery.contains("127.1"));XCTAssertFalse(web.containsCoordinates);XCTAssertFalse(origin.description.contains("37.5"))
        XCTAssertFalse(try KakaoSearchRequest.local(query:"강남역").containsCoordinates)
    }
    func testKakaoOriginAndLocalRequestValidation() {
        for point in [(Double.nan,127.0),(91,127),(-91,127),(37,181),(37,Double.infinity)] { XCTAssertThrowsError(try KakaoSearchOrigin(latitude:point.0,longitude:point.1)) }
        for radius in [0,20_001] { XCTAssertThrowsError(try KakaoSearchOrigin(latitude:37,longitude:127,radiusMetres:radius)) }
        for size in [0,16] { XCTAssertThrowsError(try KakaoSearchRequest.local(query:"카페",resultSize:size)) }
    }
    func testKakaoStatusMappingDistinguishesBrokerMissingConnection() {
        XCTAssertNil(KakaoEvidenceFailure.status(204,broker:true));XCTAssertEqual(KakaoEvidenceFailure.status(403,broker:true),.authorization)
        XCTAssertEqual(KakaoEvidenceFailure.status(429,broker:true),.rateLimit);XCTAssertEqual(KakaoEvidenceFailure.status(503,broker:true),.missingConnection)
        XCTAssertEqual(KakaoEvidenceFailure.status(503,broker:false),.network);XCTAssertEqual(KakaoEvidenceFailure.status(302,broker:true),.network)
    }
    func testKakaoEvidenceClientReturnsActualTypedDocumentsAndBoundsTimeouts() async throws {
        let fixture = KakaoEvidenceFixture(body:try body([row()])), client = KakaoWebEvidenceClient(transport:fixture,now:{42})
        let batch = try await client.search(query:" Public ",timeoutMS:99_000,totalTimeoutMS:99_000,blog:true)
        XCTAssertEqual(batch.query,"Public");XCTAssertEqual(batch.retrievedAtMS,42);XCTAssertEqual(batch.documents.count,1)
        let limits = await fixture.limits, requests = await fixture.requests;XCTAssertEqual(limits,[4_000,8_000]);XCTAssertEqual(requests.count,1);XCTAssertEqual(requests[0].path,"/v2/search/blog")
    }
    func testKakaoEvidenceClientRejectsBeforeIOAndDoesNotRetryFailures() async throws {
        let fixture = KakaoEvidenceFixture(status:429), client = KakaoWebEvidenceClient(transport:fixture)
        do { _ = try await client.search(query:"x\nsecret");XCTFail("invalid accepted") } catch { XCTAssertEqual(error as? KakaoEvidenceFailure,.invalidQuery) }
        var requests = await fixture.requests;XCTAssertEqual(requests.count,0)
        do { _ = try await client.search(query:"Public");XCTFail("rate limit accepted") } catch { XCTAssertEqual(error as? KakaoEvidenceFailure,.rateLimit) }
        requests = await fixture.requests;XCTAssertEqual(requests.count,1)
    }
    func testKakaoEvidenceDeadlineCancelsBlockedRequest() async {
        let fixture = KakaoEvidenceFixture(delay:5_000_000_000), client = KakaoWebEvidenceClient(transport:fixture)
        do { _ = try await client.search(query:"Public",totalTimeoutMS:250);XCTFail("timeout accepted") } catch { XCTAssertEqual(error as? KakaoEvidenceFailure,.network) }
        let stopped = await fixture.stopped;XCTAssertTrue(stopped)
    }
    func testKakaoEvidenceCallerCancellationPropagates() async throws {
        let fixture = KakaoEvidenceFixture(delay:5_000_000_000), client = KakaoWebEvidenceClient(transport:fixture)
        let task = Task { try await client.search(query:"Public") }
        for _ in 0..<1000 { if !(await fixture.requests).isEmpty { break };try await Task.sleep(nanoseconds:1_000_000) }
        task.cancel();do { _ = try await task.value;XCTFail("cancel ignored") } catch is CancellationError {}
        let stopped = await fixture.stopped;XCTAssertTrue(stopped)
    }
}
