import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import TanosiCore
@testable import KakaoHTTPHarness

final class KakaoURLFixture: URLProtocol, @unchecked Sendable {
    static let lock=NSLock()
    static var mode="ok",requests:[URLRequest]=[],stopped=0,held:KakaoURLFixture?
    static func reset(_ value:String) { lock.lock();mode=value;requests=[];stopped=0;held=nil;lock.unlock() }
    static func snapshot()->([URLRequest],Int) { lock.lock();defer{lock.unlock()};return(requests,stopped) }
    static func release() { lock.lock();let pending=held;held=nil;lock.unlock();pending?.respond("ok") }
    static func configuration()->URLSessionConfiguration { let c=URLSessionConfiguration.ephemeral;c.protocolClasses=[KakaoURLFixture.self];c.httpAdditionalHeaders=["Authorization":"must-clear"];return c }
    override class func canInit(with request:URLRequest)->Bool{true}
    override class func canonicalRequest(for request:URLRequest)->URLRequest{request}
    override func startLoading() {
        Self.lock.lock();Self.requests.append(request);let mode=Self.mode;if mode=="hold"{Self.held=self};Self.lock.unlock()
        if mode=="never" || mode=="hold"{return};respond(mode)
    }
    func respond(_ mode:String) {
        let status=Int(mode) ?? 200,limit=KakaoSearchRequest.maximumResponseBytes
        let url=mode=="wrongurl" ? URL(string:"https://other.example/")!:request.url!
        let headers=["Content-Type":mode=="html" ? "text/html":"application/json","Content-Length":mode=="length" ? String(limit+1):"-1"]
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:headers)!,cacheStoragePolicy:.notAllowed)
        if mode=="chunks"{client?.urlProtocol(self,didLoad:Data(repeating:32,count:limit));client?.urlProtocol(self,didLoad:Data([32]))}
        else if mode=="local" || mode=="restaurant" {
            var body = #"{"documents":[{"id":"123","place_name":"공개 시험 낚시터","category_name":"여가 > 낚시터","address_name":"서울특별시 중구 시험동","road_address_name":"서울특별시 중구 시험로","place_url":"http://place.map.kakao.com/123","y":"37.5665","x":"126.978"}]}"#
            if mode=="restaurant" { body=body.replacingOccurrences(of:"여가 > 낚시터",with:"음식점 > 한식").replacingOccurrences(of:"공개 시험 낚시터",with:"공개 시험 식당") }
            client?.urlProtocol(self,didLoad:Data(body.utf8))
        }
        else if mode=="pipeline" {
            let payload=(try? JSONSerialization.jsonObject(with:request.httpBody ?? Data())) as? [String:String] ?? [:]
            var components=URLComponents();components.percentEncodedQuery=payload["query"]?.replacingOccurrences(of:"+",with:"%20")
            let query=components.queryItems?.first(where:{$0.name=="query"})?.value ?? ""
            let body:String
            if payload["path"]=="/v2/local/search/keyword.json" {
                body=query.contains("치킨") ? #"{"documents":[]}"# : #"{"documents":[{"id":"123","place_name":"은빛식당","category_name":"음식점 > 한식","address_name":"누리시 푸른동 1","road_address_name":"","place_url":"https://place.map.kakao.com/123","y":"37.5665","x":"126.978"}]}"#
            } else { body = #"{"documents":[{"url":"https://example.org/a","title":"푸른동 은빛식당 후기","contents":"이곳의 대표 메뉴는 들깨 수제비입니다.","datetime":"2026-10-07T00:00:00Z"}]}"# }
            client?.urlProtocol(self,didLoad:Data(body.utf8))
        }
        else if mode=="menu" { client?.urlProtocol(self,didLoad:Data(#"{"documents":[{"url":"https://example.org/a","title":"푸른동 은빛식당 후기","contents":"이곳의 대표 메뉴는 들깨 수제비입니다.","datetime":"2026-10-07T00:00:00Z"}]}"#.utf8)) }
        else { client?.urlProtocol(self,didLoad:Data((status==200 ? #"{"documents":[{"url":"https://example.org/a","title":"Public title","contents":"Public excerpt","datetime":"2026-10-07T00:00:00Z"}]}"#:"PRIVATE_SERVER_BODY").utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading(){Self.lock.lock();Self.stopped += 1;if Self.held === self{Self.held=nil};Self.lock.unlock()}
}
@MainActor final class KakaoHTTPTests:XCTestCase {
    func transport(search:Bool=true,coordinates:Bool=false)->PhoneKakaoEvidenceTransport {
        .init(searchConsent:.init(granted:search),coordinateConsent:.init(granted:coordinates),configuration:{KakaoURLFixture.configuration()})
    }
    func request()throws->KakaoSearchRequest{try .webEvidence(query:"Public 京都 & cafe")}
    func send(_ mode:String)async throws->KakaoSearchResponse{KakaoURLFixture.reset(mode);return try await transport().send(request(),timeoutMS:4000,totalTimeoutMS:8000)}
    func waitForRequest()async throws{for _ in 0..<1000{if !KakaoURLFixture.snapshot().0.isEmpty{return};try await Task.sleep(nanoseconds:1_000_000)};XCTFail("no request")}
    func waitForStop()async throws{for _ in 0..<1000{if KakaoURLFixture.snapshot().1>0{return};try await Task.sleep(nanoseconds:1_000_000)};XCTFail("physical request not stopped")}
    func testBrokerRequestHasExactPathQuerySchemaAndNoCredential()async throws{
        let response=try await send("ok"),actual=KakaoURLFixture.snapshot().0[0]
        XCTAssertEqual(response.status,200);XCTAssertEqual(actual.url,ServiceContract.kakaoURL);XCTAssertEqual(actual.httpMethod,"POST");XCTAssertNil(actual.value(forHTTPHeaderField:"Authorization"))
        XCTAssertEqual(actual.value(forHTTPHeaderField:"Content-Type"),"application/json");XCTAssertEqual(actual.value(forHTTPHeaderField:"Cache-Control"),"no-store")
        XCTAssertEqual(actual.httpBody,try request().brokerBody)
    }
    func testSearchConsentAloneNeverAdmitsCoordinateRelay()async throws{
        KakaoURLFixture.reset("ok");let local=try KakaoSearchRequest.local(query:"카페",origin:.init(latitude:37.5,longitude:127))
        do{_ = try await transport().send(local,timeoutMS:4000,totalTimeoutMS:8000);XCTFail("coordinates sent without grant")}catch{XCTAssertEqual(error as? NavigationFailure,.consentRequired)}
        XCTAssertTrue(KakaoURLFixture.snapshot().0.isEmpty)
        _ = try await transport(coordinates:true).send(local,timeoutMS:4000,totalTimeoutMS:8000);XCTAssertEqual(KakaoURLFixture.snapshot().0.count,1)
    }
    func testDeniedSearchConsentMakesZeroRequests()async throws{
        KakaoURLFixture.reset("ok");do{_ = try await transport(search:false,coordinates:true).send(request(),timeoutMS:4000,totalTimeoutMS:8000);XCTFail("no search grant")}catch{XCTAssertEqual(error as? NavigationFailure,.consentRequired)}
        XCTAssertTrue(KakaoURLFixture.snapshot().0.isEmpty)
    }
    func testRevokedThenRegrantedConsentRejectsOldResponse()async throws{
        KakaoURLFixture.reset("hold");let search=NavigationConsentGate(granted:true),coords=NavigationConsentGate(granted:true)
        let service=PhoneKakaoEvidenceTransport(searchConsent:search,coordinateConsent:coords,configuration:{KakaoURLFixture.configuration()})
        let task=Task{try await service.send(request(),timeoutMS:4000,totalTimeoutMS:8000)}
        try await waitForRequest();search.revoke();search.grant();KakaoURLFixture.release()
        do{_ = try await task.value;XCTFail("stale ticket admitted")}catch{XCTAssertEqual(error as? NavigationFailure,.consentRequired)}
    }
    func testStatusBodiesAndRedirectAreNotForwarded()async throws{
        for code in [302,401,403,429,503]{let result=try await send(String(code));XCTAssertEqual(result.status,code);XCTAssertTrue(result.body.isEmpty);XCTAssertEqual(KakaoURLFixture.snapshot().0.count,1)}
        let operation=KakaoHTTPQuery(configuration:{.ephemeral}),session=URLSession(configuration:.ephemeral),url=ServiceContract.kakaoURL
        defer{session.invalidateAndCancel()};var called=false
        operation.urlSession(session,task:session.dataTask(with:url),willPerformHTTPRedirection:HTTPURLResponse(url:url,statusCode:307,httpVersion:nil,headerFields:nil)!,newRequest:URLRequest(url:URL(string:"https://other.example/")!)){called=true;XCTAssertNil($0)}
        XCTAssertTrue(called)
    }
    func testDeclaredAndStreamedBoundsMIMEAndURL()async{
        for mode in ["length","chunks","html","wrongurl"]{do{_ = try await send(mode);XCTFail("accepted \(mode)")}catch{}}
    }
    func testCancellationAndPrecancelTerminateOrPreventIO()async throws{
        KakaoURLFixture.reset("never");let service=transport(),req=try request(),task=Task{try await service.send(req,timeoutMS:4000,totalTimeoutMS:8000)}
        try await waitForRequest();task.cancel();do{_ = try await task.value;XCTFail("cancel ignored")}catch is CancellationError{}
        try await waitForStop();KakaoURLFixture.reset("never")
        let operation=KakaoHTTPQuery(configuration:{KakaoURLFixture.configuration()});operation.finish(.failure(CancellationError()))
        do{_ = try await operation.run(req,timeoutMS:4000,totalTimeoutMS:8000);XCTFail("pre-cancel ignored")}catch is CancellationError{}
        XCTAssertTrue(KakaoURLFixture.snapshot().0.isEmpty)
    }
    func testTotalDeadlineDisconnectsPhysicalLoad()async throws{
        KakaoURLFixture.reset("never");let start=Date()
        do{_ = try await transport().send(request(),timeoutMS:4000,totalTimeoutMS:250);XCTFail("timeout accepted")}catch{}
        XCTAssertLessThan(Date().timeIntervalSince(start),2);try await waitForStop()
    }
    func testExactEvidenceClientAndBrokerAdapterPreserveMetadata()async throws{
        KakaoURLFixture.reset("ok");let client=KakaoWebEvidenceClient(transport:transport(),now:{42})
        let batch=try await client.search(query:"Public")
        XCTAssertEqual(batch.documents.count,1);XCTAssertEqual(batch.documents[0].id,"web-b5b10dd0429e69ac7cfa")
        XCTAssertEqual(batch.documents[0].retrievedAtMS,42);XCTAssertEqual(batch.documents[0].documentDatetime,"2026-10-07T00:00:00Z")
    }
    func testLocalClientThroughBrokerRetainsBranchAndComputedDistance() async throws {
        KakaoURLFixture.reset("local")
        let client=KakaoLocalEvidenceClient(transport:transport(coordinates:true),now:{42})
        let batch=try await client.search(query:"낚시터",origin:.init(latitude:37.5665,longitude:126.978))
        XCTAssertEqual(batch.places.count,1);XCTAssertEqual(batch.places[0].distanceMetres,0)
        XCTAssertEqual(batch.places[0].informationURL,"https://place.map.kakao.com/123")
        XCTAssertEqual(batch.places[0].retrievedAtMS,42);XCTAssertEqual(batch.sources.count,1)
        let store=PlaceSearchEvidenceStore(),ticket=await store.begin()
        let accepted=await store.publish(.init(sessionID:"session",request:ticket,query:"낚시터",turnToken:"turn",evidence:batch))
        XCTAssertTrue(accepted)
        let actual=await store.evidence(sessionID:"session",turnToken:"turn");XCTAssertEqual(actual,batch)
    }
    func testNamedAnchorTwoStageBrokerRequestsNeverUsePhoneCoordinates() async throws {
        KakaoURLFixture.reset("local")
        let client=KakaoLocalEvidenceClient(transport:transport(coordinates:true),now:{42})
        let batch=try await client.searchNamedNearby(anchor:"공개 시험 건물",target:"낚시터")
        let requests=KakaoURLFixture.snapshot().0;XCTAssertEqual(requests.count,2)
        XCTAssertEqual(requests[0].httpBody,try KakaoSearchRequest.local(query:"공개 시험 건물").brokerBody)
        XCTAssertEqual(requests[1].httpBody,try KakaoSearchRequest.local(query:"낚시터",origin:.init(latitude:37.5665,longitude:126.978)).brokerBody)
        XCTAssertEqual(batch.places.first?.distanceMetres,0)
    }
    func testNamedNearbyWithoutCoordinateGrantStopsAfterAnchorLookup() async throws {
        KakaoURLFixture.reset("local")
        let client=KakaoLocalEvidenceClient(transport:transport(),now:{42})
        do { _ = try await client.searchNamedNearby(anchor:"공개 시험 건물",target:"낚시터");XCTFail("coordinate relay without grant") }
        catch { XCTAssertEqual(error as? KakaoEvidenceFailure,.network) }
        XCTAssertEqual(KakaoURLFixture.snapshot().0.count,1)
    }
    func testRestaurantClientUsesLargerLocalPoolAndRetainsOnlyActualRegistration() async throws {
        KakaoURLFixture.reset("restaurant")
        let client=KakaoLocalEvidenceClient(transport:transport(coordinates:true),now:{42})
        let pool=try await client.searchRestaurants(query:"맛집",origin:.init(latitude:37.5665,longitude:126.978))
        let batch=try XCTUnwrap(RestaurantCandidatePoolPolicy.combine(naver:nil,kakao:pool))
        XCTAssertEqual(batch.names,["공개 시험 식당"]);XCTAssertEqual(batch.places[0].distanceMetres,0)
        XCTAssertTrue(batch.sources.isEmpty);XCTAssertTrue(batch.places[0].menuHighlights.isEmpty)
        XCTAssertEqual(KakaoURLFixture.snapshot().0.first?.httpBody,try KakaoSearchRequest.local(query:"맛집",origin:.init(latitude:37.5665,longitude:126.978),resultSize:15).brokerBody)
    }
    func testActualWebClientEvidenceOnlySuppliesMenuToMatchedRegisteredBusiness() async throws {
        KakaoURLFixture.reset("menu")
        let client=KakaoWebEvidenceClient(transport:transport(),now:{42})
        let docs=try await client.search(query:"푸른동 은빛식당 메뉴 후기").documents
        let address="누리시 푸른동 1"
        for name in ["은빛식당","달빛식당"] {
            let place=RegisteredPlaceEvidence(id:RegisteredPlaceEvidencePolicy.id(name:name,address:address),name:name,category:"음식점 > 한식",address:address,retrievedAtMS:42)
            let candidate=try XCTUnwrap(RestaurantCandidate.admit(place:place,provider:.kakao,reviews:docs))
            if name=="은빛식당" {
                XCTAssertEqual(candidate.place.menuHighlights,[.init(name:"들깨 수제비",label:"대표",sourceURL:"https://example.org/a")])
                XCTAssertEqual(candidate.reviews[0].documentDatetime,"2026-10-07T00:00:00Z")
            } else { XCTAssertTrue(candidate.reviews.isEmpty);XCTAssertTrue(candidate.place.menuHighlights.isEmpty) }
        }
    }
    func testFoodEnricherUsesActualWebAndBlogClientWithoutSendingCoordinates() async throws {
        KakaoURLFixture.reset("menu")
        let client=KakaoWebEvidenceClient(transport:transport(),now:{42})
        let registration=try JSONSerialization.data(withJSONObject:["documents":[["place_name":"은빛식당","category_name":"음식점 > 한식","address_name":"누리시 푸른동 1","road_address_name":""]]])
        let batch=try XCTUnwrap(RestaurantCandidatePoolPolicy.parseKakao(registration,query:"푸른동 맛집",requiredRegion:"푸른동",retrievedAtMS:42))
        let enriched=try await KakaoRestaurantEnricher(client:client).enrich(batch)
        XCTAssertEqual(enriched.names,["은빛식당"]);XCTAssertEqual(enriched.supportedCount,1)
        XCTAssertEqual(enriched.places[0].menuHighlights,[.init(name:"들깨 수제비",label:"대표",sourceURL:"https://example.org/a")])
        XCTAssertEqual(enriched.sources.count,1)
        let requests=KakaoURLFixture.snapshot().0;XCTAssertEqual(requests.count,2)
        let bodies=try requests.map { try XCTUnwrap(JSONSerialization.jsonObject(with:try XCTUnwrap($0.httpBody)) as? [String:String]) }
        XCTAssertEqual(Set(bodies.compactMap { $0["path"] }),["/v2/search/web","/v2/search/blog"])
        XCTAssertTrue(bodies.allSatisfy { !($0["query"] ?? "").contains("&x=") && !($0["query"] ?? "").contains("&y=") })
    }
    func testRestaurantPipelineUsesRealBrokerClientsFallbackFoodEvidenceAndTicketPublication() async throws {
        KakaoURLFixture.reset("pipeline")
        let adapter=transport(),client=KakaoRestaurantLookup(local:.init(transport:adapter,now:{42}),web:.init(transport:adapter,now:{42}),configured:{true})
        let preference=SilentConstraint(type:.prefer,target:"food",value:"치킨",weight:0.8,strength:.medium,scope:.longTerm,disclosure:.neverDisclose)
        let result=try await client.search(.init(question:"푸른동 맛집 찾아줘",conditions:[preference],nowMS:42))
        guard case let .found(food)=result.outcome else{return XCTFail("pipeline did not return actual registration")}
        XCTAssertEqual(result.registrationAttempts,2);XCTAssertTrue(result.providerResponded)
        XCTAssertEqual(food.names,["은빛식당"]);XCTAssertEqual(food.sources.count,1)
        XCTAssertEqual(food.places[0].menuHighlights,[.init(name:"들깨 수제비",label:"대표",sourceURL:"https://example.org/a")])
        XCTAssertNil(food.places[0].distanceMetres)
        let requests=KakaoURLFixture.snapshot().0;XCTAssertEqual(requests.count,4)
        XCTAssertEqual(requests[0].httpBody,try KakaoSearchRequest.local(query:"푸른동 치킨 맛집",resultSize:15).brokerBody)
        XCTAssertEqual(requests[1].httpBody,try KakaoSearchRequest.local(query:"푸른동 맛집",resultSize:15).brokerBody)
        let last=try requests.suffix(2).map{try XCTUnwrap(JSONSerialization.jsonObject(with:try XCTUnwrap($0.httpBody)) as? [String:String])}
        XCTAssertEqual(Set(last.compactMap{$0["path"]}),["/v2/search/web","/v2/search/blog"])
        let store=PlaceSearchEvidenceStore(),ticket=await store.begin()
        let published=try await client.publish(result,to:store,ticket:ticket,sessionID:"s",turnToken:"t",storedAtMS:42)
        XCTAssertTrue(published);let snapshot=await store.restaurantEvidence(sessionID:"s",turnToken:"t")
        XCTAssertEqual(snapshot?.evidence.names,food.names);XCTAssertEqual(snapshot?.scope,.region("푸른동"))
    }
    func testRestaurantPipelineMissingBrokerConnectionStopsBeforeFallbackAndReviews() async throws {
        KakaoURLFixture.reset("503")
        let adapter=transport(),client=KakaoRestaurantLookup(local:.init(transport:adapter,now:{42}),web:.init(transport:adapter,now:{42}),configured:{true})
        let preference=SilentConstraint(type:.prefer,target:"food",value:"치킨",weight:0.8,strength:.medium,scope:.longTerm,disclosure:.neverDisclose)
        let result=try await client.search(.init(question:"푸른동 맛집 찾아줘",conditions:[preference],nowMS:42))
        guard case let .failed(reason)=result.outcome else{return XCTFail("expected missing connection")}
        XCTAssertEqual(reason,.connectionMissing);XCTAssertEqual(result.registrationAttempts,1);XCTAssertFalse(result.providerResponded)
        XCTAssertEqual(KakaoURLFixture.snapshot().0.count,1)
    }
    func testRestaurantDeferredAnchorContinuesThroughActualLocalClientAndFallback() async throws {
        KakaoURLFixture.reset("pipeline")
        let adapter=transport(coordinates:true),local=KakaoLocalEvidenceClient(transport:adapter,now:{42})
        let restaurants=KakaoRestaurantLookup(local:local,web:.init(transport:adapter,now:{42}),configured:{true})
        let generic=KakaoGenericPlaceLookup(client:local,configured:{true}),question="푸른역 근처 맛집 찾아줘"
        let preference=SilentConstraint(type:.prefer,target:"food",value:"치킨",weight:0.8,strength:.medium,scope:.longTerm,disclosure:.neverDisclose)
        let first=try await restaurants.search(.init(question:question,conditions:[preference],nowMS:42))
        guard case let .deferred(execution,plan)=first.outcome else{return XCTFail("anchor should defer")}
        XCTAssertTrue(KakaoURLFixture.snapshot().0.isEmpty)
        let result=try await generic.search(originalQuestion:question,execution:execution,placePlan:plan,conditions:[preference],nowMS:42)
        guard case let .found(evidence)=result.outcome else{return XCTFail("missing actual registration")}
        XCTAssertEqual(result.lookupAttempts,2);XCTAssertTrue(result.providerResponded)
        XCTAssertEqual(evidence.places.map(\.name),["은빛식당"]);XCTAssertEqual(evidence.places[0].distanceMetres,0)
        let requests=KakaoURLFixture.snapshot().0;XCTAssertEqual(requests.count,4)
        let anchor=try KakaoSearchRequest.local(query:"푸른역").brokerBody,origin=try KakaoSearchOrigin(latitude:37.5665,longitude:126.978)
        XCTAssertEqual(requests[0].httpBody,anchor);XCTAssertEqual(requests[2].httpBody,anchor)
        XCTAssertEqual(requests[1].httpBody,try KakaoSearchRequest.local(query:"치킨 맛집",origin:origin).brokerBody)
        XCTAssertEqual(requests[3].httpBody,try KakaoSearchRequest.local(query:"맛집",origin:origin).brokerBody)
        let store=PlaceSearchEvidenceStore(),ticket=await store.begin()
        let published=try await generic.publish(result,to:store,ticket:ticket,sessionID:"s",turnToken:"t")
        XCTAssertTrue(published);let saved=await store.evidence(sessionID:"s",turnToken:"t");XCTAssertEqual(saved,evidence)
    }
    func testGenericAnchorContinuationCannotRelayCoordinatesWithoutGrant() async throws {
        KakaoURLFixture.reset("local")
        let adapter=transport(),local=KakaoLocalEvidenceClient(transport:adapter,now:{42})
        let restaurants=KakaoRestaurantLookup(local:local,web:.init(transport:adapter,now:{42}),configured:{true})
        let question="푸른역 근처 약국 찾아줘"
        let first=try await restaurants.search(.init(question:question,nowMS:42))
        guard case let .deferred(execution,plan)=first.outcome else{return XCTFail("expected generic continuation")}
        let result=try await KakaoGenericPlaceLookup(client:local,configured:{true}).search(originalQuestion:question,execution:execution,placePlan:plan,nowMS:42)
        guard case let .failed(failure)=result.outcome else{return XCTFail("coordinate request must fail")}
        XCTAssertEqual(failure,.providerFailed);XCTAssertFalse(result.providerResponded);XCTAssertEqual(result.lookupAttempts,1)
        let requests=KakaoURLFixture.snapshot().0;XCTAssertEqual(requests.count,1)
        XCTAssertEqual(requests[0].httpBody,try KakaoSearchRequest.local(query:"푸른역").brokerBody)
    }
}
