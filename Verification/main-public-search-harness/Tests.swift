import Foundation
import XCTest
import CoreLocation
import UIKit
@testable import TanosiCore
@testable import MainPublicSearchHarness

private actor SourcePageProbe {
    var calls:[String]=[],stopped=0
    let slow:Bool
    init(slow:Bool=false){self.slow=slow}
    func read(_ request:PublicSourcePageRequest) async throws->String? {
        calls.append(request.url.absoluteString)
        if slow {do{try await Task.sleep(nanoseconds:10_000_000_000)}catch{stopped+=1;throw error}}
        return "<main>대한민국 수도 서울 건립 역사 "+String(repeating:"수도에 대한 공개 역사 설명입니다. ",count:20)+"</main>"
    }
}

private actor Transport: KakaoEvidenceTransport {
    var requests: [KakaoSearchRequest] = [], response: KakaoSearchResponse
    var held = false, waiter: CheckedContinuation<Void,Never>?
    init(_ status: Int = 200, _ body: String = "{\"documents\":[]}", held: Bool = false) {
        response = .init(status:status,body:Data(body.utf8)); self.held = held
    }
    func send(_ request: KakaoSearchRequest, timeoutMS: Int, totalTimeoutMS: Int) async throws -> KakaoSearchResponse {
        requests.append(request)
        if held { await withCheckedContinuation { waiter = $0 } }
        return response
    }
    func release() { held = false; waiter?.resume(); waiter = nil }
    func hold() {held=true}
}
private actor Research {
    var queries: [String] = []
    func search(_ query: String) throws -> String {
        queries.append(query)
        return try PublicResearchResult(evidence:"서울 카페의 공개 주소와 운영 안내를 확인한 검색 자료입니다.",
            sources:[.init(title:"공식 공개 자료",url:"https://example.org/source")],searchCount:1,returnedAt:Date()).json()
    }
}
@MainActor final class MainPublicSearchTests: XCTestCase {
    private let place = """
    {"documents":[{"id":"101","place_name":"역삼약국","category_name":"의료,건강 > 약국","address_name":"서울 강남구 역삼동","road_address_name":"서울 강남구 테헤란로 1","place_url":"https://place.map.kakao.com/101","x":"127.0001","y":"37.5001"}]}
    """
    private let web = """
    {"documents":[{"title":"공개 뉴스","contents":"공개 검색 대상에 대한 최근 자료입니다.","url":"https://example.org/news","datetime":"2026-10-07T10:00:00+09:00"}]}
    """
    private func setup(_ status: CLAuthorizationStatus = .authorizedWhenInUse) {
        CLLocationManager.enabled = true; CLLocationManager.status = status; CLLocationManager.accuracy = .fullAccuracy; CLLocationManager.serviceProbe = nil
        CLLocationManager.instances = []; CLGeocoder.instances = []; UIApplication.shared.applicationState = .active
    }
    private func wait(_ predicate: @MainActor () async -> Bool) async throws {
        for _ in 0..<3000 { if await predicate() { return }; try await Task.sleep(nanoseconds:1_000_000) }
        XCTFail("expected operation did not start"); throw VoiceFailure.network
    }
    private func request(_ text: String) async throws -> MainPublicSearchRequest {
        let context = MainPublicSearchConversation(); var machine = OmniProtocol(), captured: MainPublicSearchRequest?
        for (type, fields): (String,[String:Any]) in [
            ("session.created",[:]),("session.updated",[:]),
            ("input_audio_buffer.speech_started",["item_id":"turn"]),
            ("conversation.item.input_audio_transcription.completed",["item_id":"turn","transcript":text])
        ] {
            var value = fields; value["type"] = type
            _ = try machine.receive(JSONSerialization.data(withJSONObject:value)); context.receive(from:machine)
        }
        let tools = try MainPublicSearchTools(conversation:context,available:{true},search:{ captured = $0; return "{\"ok\":false}" })
        _ = try await tools.execute(calls:[.init(responseID:"response",callID:"call",name:"public_search",arguments:try OmniProtocol.json(["query":text]))],input:.init(itemID:"turn",transcript:text))
        return try XCTUnwrap(captured)
    }
    private func json(_ raw: String) throws -> [String:Any] { try XCTUnwrap(JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any]) }
    private func fix() async throws {
        try await wait { CLLocationManager.instances.last?.starts == 1 && CLLocationManager.instances.last?.delegate != nil }
        CLLocationManager.instances.last!.send([.init(latitude:37.5,longitude:127)])
        CLGeocoder.instances.last!.callback?([CLPlacemark()],nil)
    }
    func testNearbySearchComposesRealLocationAndRegisteredEvidenceWithRequestGrants() async throws {
        setup(); let transport = Transport(200,place), research = Research(); var grants: [NavigationConsentGate] = []
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },transport:{ search,coordinate in
            XCTAssertTrue(search.granted); XCTAssertTrue(coordinate.granted); grants = [search,coordinate]; return transport
        })
        let request = try await request("내 근처 약국 찾아줘"), task = Task { try await service.search(request,current:{true}) }
        try await fix(); let result = try json(await task.value)
        XCTAssertEqual(result["ok"] as? Bool,true); XCTAssertEqual(service.sources.count,1); XCTAssertEqual(service.places.first?.name,"역삼약국")
        XCTAssertEqual(service.completedTurnID,"turn"); XCTAssertTrue(result["search_count"] is NSNull); XCTAssertEqual(result["navigation_ready"] as? Bool,true)
        let requests = await transport.requests; XCTAssertEqual(requests.count,1); XCTAssertTrue(requests.first!.containsCoordinates)
        XCTAssertTrue(grants.allSatisfy { !$0.granted }); XCTAssertEqual(CLLocationManager.instances.last?.prompts,0)
        let native = await research.queries; XCTAssertTrue(native.isEmpty)
        let registered = try XCTUnwrap(service.places.first), snapshot = try XCTUnwrap(service.navigationPlaces)
        XCTAssertEqual(snapshot.sessionID,request.sessionID)
        let admitted = MainNavigationEvidenceAdmission.place(snapshot,sessionID:request.sessionID,placeID:registered.id,nowMS:registered.retrievedAtMS)
        XCTAssertEqual(admitted?.latitude,37.5001); XCTAssertEqual(admitted?.longitude,127.0001)
        XCTAssertNil(MainNavigationEvidenceAdmission.place(snapshot,sessionID:"other",placeID:registered.id,nowMS:registered.retrievedAtMS))
        XCTAssertNil(MainNavigationEvidenceAdmission.place(snapshot,sessionID:request.sessionID,placeID:registered.id,nowMS:registered.retrievedAtMS+300_001))
        service.cancel(); XCTAssertNil(service.navigationPlaces)
    }
    func testOrdinaryWebSearchNeverAcquiresOrRelaysGPS() async throws {
        setup(); let transport = Transport(200,web), research = Research(); var coordinateGranted = true
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },transport:{ _,coordinate in coordinateGranted = coordinate.granted; return transport })
        let result = try json(await service.search(request("공개 뉴스 검색해줘"),current:{true}))
        XCTAssertEqual(result["ok"] as? Bool,true); XCTAssertFalse(coordinateGranted); XCTAssertTrue(CLLocationManager.instances.isEmpty)
        let requests = await transport.requests; XCTAssertFalse(requests.isEmpty); XCTAssertTrue(requests.allSatisfy { !$0.containsCoordinates })
        XCTAssertTrue(service.places.isEmpty); XCTAssertFalse(service.sources.isEmpty)
    }
    func testNamedRegionFollowsRegionalNativeResearchWithoutPhoneLocation() async throws {
        setup(); let transport = Transport(), research = Research()
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },transport:{ _,_ in transport })
        let result = try json(await service.search(request("서울 카페 검색해줘"),current:{true}))
        XCTAssertEqual(result["ok"] as? Bool,true); XCTAssertEqual(result["location_scope"] as? String,"query_named_place")
        let requests = await transport.requests, native = await research.queries
        XCTAssertTrue(requests.isEmpty); XCTAssertEqual(native.count,1); XCTAssertTrue(CLLocationManager.instances.isEmpty); XCTAssertTrue(service.places.isEmpty)
    }
    func testDeniedNearbyNeverSearchesAnInventedCity() async throws {
        setup(.denied); let transport = Transport(), research = Research()
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },transport:{ _,_ in transport })
        let result = try json(await service.search(request("내 근처 약국 찾아줘"),current:{true}))
        XCTAssertEqual(result["ok"] as? Bool,false)
        let requests = await transport.requests, native = await research.queries
        XCTAssertTrue(requests.isEmpty); XCTAssertTrue(native.isEmpty); XCTAssertTrue(service.sources.isEmpty); XCTAssertTrue(service.places.isEmpty)
        XCTAssertEqual(CLLocationManager.instances.last?.prompts,0)
    }
    func testEmptyRegistrationsNeverBecomeSuccessfulNearbyEvidence() async throws {
        setup(); let transport = Transport(), research = Research()
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },transport:{ _,_ in transport })
        let request = try await request("내 근처 약국 찾아줘"), task = Task { try await service.search(request,current:{true}) }
        try await fix(); let result = try json(await task.value)
        XCTAssertEqual(result["ok"] as? Bool,false); XCTAssertEqual(result["failure"] as? String,"NO_MATCHING_RESULTS")
        XCTAssertTrue(service.sources.isEmpty); XCTAssertTrue(service.places.isEmpty)
    }
    func testLateCurrentTurnChangePreventsPublishing() async throws {
        setup(); let transport = Transport(200,place,held:true), research = Research(); var current = true
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },transport:{ _,_ in transport })
        let request = try await request("내 근처 약국 찾아줘"), task = Task { try await service.search(request,current:{current}) }
        try await fix(); try await wait { await transport.waiter != nil }; current = false; await transport.release()
        do { _ = try await task.value; XCTFail("stale search published") } catch is CancellationError {} catch { XCTFail("wrong stale error") }
        XCTAssertTrue(service.sources.isEmpty); XCTAssertTrue(service.places.isEmpty); XCTAssertNil(service.completedTurnID)
    }
    func testResetRetainsPhysicalOwnerUntilRetiredAndRejectsLateResults() async throws {
        setup(); let transport = Transport(200,place,held:true), research = Research()
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },transport:{ _,_ in transport })
        let request = try await request("내 근처 약국 찾아줘"), task = Task { try await service.search(request,current:{true}) }
        try await fix(); try await wait { await transport.waiter != nil }; service.cancel()
        do { _ = try await service.search(request,current:{true}); XCTFail("physical owner replaced") } catch { XCTAssertEqual(error as? VoiceFailure,.busy) }
        await transport.release()
        do { _ = try await task.value; XCTFail("cancelled result returned") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        XCTAssertTrue(service.sources.isEmpty); XCTAssertTrue(service.places.isEmpty)
        let next = Task { try await service.search(request,current:{true}) }; try await fix(); let result = try json(await next.value)
        XCTAssertEqual(result["ok"] as? Bool,true); XCTAssertEqual(service.places.count,1)
    }
    func testFailedWebProviderFallsBackToActualResearchReceipt() async throws {
        setup(); let transport = Transport(503), research = Research()
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },transport:{ _,_ in transport })
        let result = try json(await service.search(request("공개 뉴스 검색해줘"),current:{true}))
        XCTAssertEqual(result["ok"] as? Bool,true); let native = await research.queries; XCTAssertEqual(native.count,1)
        XCTAssertFalse(service.sources.isEmpty); XCTAssertTrue(service.places.isEmpty); XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    func testAlreadyCancelledSearchMakesNoProviderOrLocationObjects() async throws {
        setup(); let transport = Transport(), research = Research(); var factories = 0
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },transport:{ _,_ in factories += 1; return transport })
        let request = try await request("내 근처 약국 찾아줘")
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await service.search(request,current:{true}) }
        do { _ = try await task.value; XCTFail("pre-cancel ignored") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        XCTAssertEqual(factories,0); XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    private func personalSession() async throws -> (HermesPersonalization,HermesFixtureTransport,HermesConversationSession) {
        let remote = HermesFixtureTransport(), personal = HermesPersonalization(store:HermesMemoryCredentials(),transport:remote,now:{remote.now})
        _ = try await personal.consentAndEnable()
        let url = "https://nodejs.org/download/release/v22.20.0/docs/api/buffer.html", meta = ReviewedPublicSources.source(url)!
        let source: [String:Any] = ["sector":"tech","title":"Node Buffer","url":url,"text":"Node Buffer 공개 API 설명",
            "checked_at":ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(remote.now)/1000)),
            "expires_at_ms":remote.now+30_000,"license":"MIT","terms_url":meta.termsURL,"attribution":"Node contributors","license_notice":CorpusSearchContract.nodeMITNotice]
        remote.override = { request in
            var result = try JSONSerialization.jsonObject(with:remote.normal(request).body) as! [String:Any]
            if request.endpoint == .tools { result["profile"] = remote.profile(changes:["prepared_sources":[source]]) }
            return .init(status:200,body:try remote.json(result))
        }
        let session = HermesConversationSession(service:personal,searchContextNanoseconds:100_000_000,available:{true})
        _ = try await session.prepare(); return (personal,remote,session)
    }
    func testPreparedCorpusSupplementsActualPublicSearchAndAttachesWorkerContext() async throws {
        setup(); let (_,remote,session) = try await personalSession(), transport = Transport(200,web), research = Research(), corpus = Research()
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },corpus:{ try await corpus.search($0) },
            personalization:session,transport:{ _,_ in transport })
        let result = try json(await service.search(request("Node buffer 검색해줘"),current:{true}))
        XCTAssertEqual(result["ok"] as? Bool,true); XCTAssertNotNil(result["personalization_context"])
        let requests = await transport.requests, queries = await research.queries, anonymous = await corpus.queries
        XCTAssertGreaterThan(requests.count+queries.count,0); XCTAssertTrue(anonymous.isEmpty)
        let encoded = try OmniProtocol.json(result)
        XCTAssertTrue(encoded.contains("buffer.html")); XCTAssertTrue(encoded.contains("license_notice")); XCTAssertFalse(encoded.contains(remote.token))
        XCTAssertTrue(service.sources.contains { $0.url.contains("buffer.html") }); XCTAssertTrue(service.places.isEmpty)
        XCTAssertEqual(try remote.fields(remote.requests.last!)["action"] as? String,"read_profile")
    }
    func testNonmatchingPreparedVersionFallsBackToAnonymousCorpus() async throws {
        setup(); let (_,_,session) = try await personalSession(), transport = Transport(200,web), research = Research(), corpus = Research()
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },corpus:{ try await corpus.search($0) },
            personalization:session,transport:{ _,_ in transport })
        let result = try json(await service.search(request("Node 24 buffer 검색해줘"),current:{true}))
        let anonymous = await corpus.queries; XCTAssertEqual(anonymous.count,1); XCTAssertEqual(result["ok"] as? Bool,true)
        XCTAssertFalse(service.sources.contains { $0.url.contains("buffer.html") })
    }
    func testCancelledSessionUsesOrdinaryProvidersWithoutPrivateWorkerReads() async throws {
        setup(); let (_,remote,session) = try await personalSession(), transport = Transport(200,web), research = Research(), corpus = Research()
        session.cancel(); let count = remote.requests.count
        let service = PhoneMainPublicSearch(location:.init(),research:{ try await research.search($0) },corpus:{ try await corpus.search($0) },
            personalization:session,transport:{ _,_ in transport })
        let result = try json(await service.search(request("Node buffer 검색해줘"),current:{true}))
        XCTAssertEqual(result["ok"] as? Bool,true); XCTAssertNil(result["personalization_context"])
        let anonymous = await corpus.queries; XCTAssertEqual(anonymous.count,1); XCTAssertEqual(remote.requests.count,count)
        XCTAssertFalse(service.sources.contains { $0.url.contains("buffer.html") })
    }

    func testWeatherFallbackUsesOnlyAdministrativeRegionAndNoPermissionPrompt() async throws {
        setup(); let research=Research()
        let service=PhoneWeatherWebSearch(research:{try await research.search($0)})
        let task=Task {try await service.search()};try await fix()
        let result=try json(await task.value), queries=await research.queries
        XCTAssertEqual(result["location_scope"] as? String,"district_only");XCTAssertEqual(result["navigation_ready"] as? Bool,false)
        XCTAssertEqual(queries.count,1);XCTAssertTrue(queries[0].hasSuffix("오늘 현재 날씨"));XCTAssertTrue(queries[0].contains("서울"))
        XCTAssertFalse(queries[0].contains("37.5"));XCTAssertFalse(queries[0].contains("127"));XCTAssertEqual(CLLocationManager.instances.last?.prompts,0)
        XCTAssertNotNil(WeatherSearchFallback.evidence(try OmniProtocol.json(result),primaryError:"weather_dns"))
    }
    func testWeatherFallbackDeniedLocationNeverQueriesResearch() async throws {
        setup(.denied);let research=Research(),service=PhoneWeatherWebSearch(research:{try await research.search($0)})
        let result=try json(await service.search());XCTAssertEqual(result["ok"] as? Bool,false)
        let queries=await research.queries;XCTAssertTrue(queries.isEmpty);XCTAssertEqual(CLLocationManager.instances.last?.prompts,0)
    }
    func testWeatherFallbackCancelDuringLocationDoesNotPublish() async throws {
        setup();let research=Research(),service=PhoneWeatherWebSearch(research:{try await research.search($0)})
        let task=Task {try await service.search()}
        try await wait {CLLocationManager.instances.last?.starts==1};service.cancel()
        do {_=try await task.value;XCTFail("cancel swallowed")}catch is CancellationError{}catch{XCTFail("unexpected error")}
        let queries=await research.queries;XCTAssertTrue(queries.isEmpty)
    }
    func testWeatherFallbackRetainsOwnerUntilCancelledResearchActuallyReturns() async throws {
        setup();let held=HeldWeatherResearch();let service=PhoneWeatherWebSearch(research:{try await held.search($0)})
        let task=Task {try await service.search()};try await fix();try await wait {await held.started}
        service.cancel()
        do {_=try await service.search();XCTFail("second physical job")}catch{XCTAssertEqual(error as? VoiceFailure,.busy)}
        await held.release()
        do {_=try await task.value;XCTFail("late evidence")}catch is CancellationError{}catch{XCTFail("unexpected error")}
    }
}
private actor HeldWeatherResearch {
    var started=false, waiter: CheckedContinuation<Void,Never>?
    func search(_ query:String) async throws -> String {
        started=true;await withCheckedContinuation{waiter=$0}
        return try PublicResearchResult(evidence:"서울 날씨 자료",sources:[.init(title:"날씨",url:"https://example.org/weather")],searchCount:1,returnedAt:Date()).json()
    }
    func release(){waiter?.resume();waiter=nil}
}

private actor OptionalSearchTransport:PerplexitySearchTransport {
    var requests:[PerplexityHTTPRequest]=[],stopped=false,held:PerplexityHTTPRequest.Endpoint?
    init(held:PerplexityHTTPRequest.Endpoint?=nil){self.held=held}
    func post(_ request:PerplexityHTTPRequest) async throws -> PerplexityHTTPResponse {
        requests.append(request)
        if held==request.endpoint {
            do {while held != nil {try await Task.sleep(nanoseconds:1_000_000)}}
            catch {stopped=true;throw error}
        }
        let value:[String:Any]=request.endpoint == .access
            ? ["token":"ps-"+String(repeating:"x",count:48),"expires_at_ms":1_300_000]
            : ["ok":true,"provider":"perplexity_fast","search_executed":true,"search_call_count":1,"cache_hit":false,"evidence":"대한민국 수도 서울 공개 자료","sources":[["title":"공개 출처","url":"https://example.net/capital"]]]
        return .init(status:200,body:try JSONSerialization.data(withJSONObject:value))
    }
    func release(){held=nil}
}
extension MainPublicSearchTests {
    func testActualSearchTelemetryRetainsOnlyCountsWithoutQueryOrSourceURLs() async throws {
        setup();let choice=consent(false),remote=OptionalSearchTransport(),service=service(choice,remote,Transport(200,capital))
        _=try await service.search(request("대한민국 수도"),current:{true})
        let events=SupportRing.shared.snapshot().events.filter{$0.area == .search}
        XCTAssertFalse(events.isEmpty);XCTAssertTrue(events.contains{$0.values["sources"] != nil})
        let text=String(decoding:try BugReportPolicy.encode(events),as:UTF8.self)
        XCTAssertFalse(text.contains("대한민국"));XCTAssertFalse(text.contains("example.org"));XCTAssertFalse(text.contains("https://"))
    }
    private func backgroundAccess() -> ConversationReadAccess {
        let access = ConversationReadAccess(foreground:{UIApplication.shared.applicationState == .active},background:{UIApplication.shared.applicationState == .background})
        access.bind(UUID()); UIApplication.shared.applicationState = .background; return access
    }
    func testBackgroundPublicSearchNeverPresentsUndecidedOptionalConsent() async throws {
        setup(); let access = backgroundAccess(), owner = access.owner, choice = consent(), remote = OptionalSearchTransport()
        let service = service(choice,remote,Transport(200,capital))
        let result = try json(await service.search(request("대한민국 수도"),canPresentConsent:access.mayPresentConsent,current:{access.permits(owner)}))
        XCTAssertEqual(result["ok"] as? Bool,true); XCTAssertFalse(choice.showingChoice)
        let requests = await remote.requests; XCTAssertTrue(requests.isEmpty); XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    func testBackgroundAlreadyAllowedOptionalSearchKeepsExistingChoice() async throws {
        setup(); let access = backgroundAccess(), owner = access.owner, choice = consent(true), remote = OptionalSearchTransport()
        let service = service(choice,remote,Transport(200,capital))
        let result = try json(await service.search(request("대한민국 수도"),canPresentConsent:access.mayPresentConsent,current:{access.permits(owner)}))
        XCTAssertEqual(result["search_count"] as? Int,2); XCTAssertFalse(choice.showingChoice)
        let requests = await remote.requests; XCTAssertEqual(requests.count,2); XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    func testBackgroundSearchCannotPublishUnderReplacementVoice() async throws {
        setup(); let access = backgroundAccess(), owner = access.owner, choice = consent(false), remote = OptionalSearchTransport(), kakao = Transport(200,capital,held:true)
        let service = service(choice,remote,kakao), query = try await request("대한민국 수도")
        let task = Task {try await service.search(query,canPresentConsent:false,current:{access.permits(owner)})}
        try await wait {await kakao.waiter != nil}; access.bind(UUID()); UIApplication.shared.applicationState = .active; await kakao.release()
        do {_ = try await task.value; XCTFail("old owner publication")} catch is CancellationError {} catch {XCTFail("wrong cancellation")}
        XCTAssertTrue(service.sources.isEmpty); XCTAssertNil(service.completedSessionID)
    }
    func testBackgroundNearbyAlwaysUsesBoundedFixAndKeepsVerifiedPlace() async throws {
        setup(.authorizedAlways); let access = backgroundAccess(), owner = access.owner, transport = Transport(200,place)
        let service = PhoneMainPublicSearch(location:.init(access:access),research:{_ in "{\"ok\":false}"},transport:{_,_ in transport})
        let query = try await request("내 근처 약국 찾아줘"), task = Task {try await service.search(query,canPresentConsent:false,current:{access.permits(owner)})}
        try await fix(); let result = try json(await task.value)
        XCTAssertEqual(result["ok"] as? Bool,true); XCTAssertEqual(service.places.first?.name,"역삼약국")
        XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.prompts == 0 && !$0.allowsBackgroundLocationUpdates})
    }
    func testBackgroundWeatherFallbackReadsOnlyBoundedPublicRegion() async throws {
        setup(.authorizedAlways); let access = backgroundAccess(), research = Research()
        let service = PhoneWeatherWebSearch(access:access,research:{try await research.search($0)})
        let task = Task {try await service.search()}; try await fix(); let result = try json(await task.value), queries = await research.queries
        XCTAssertEqual(result["ok"] as? Bool,true); XCTAssertEqual(queries.count,1)
        XCTAssertFalse(queries[0].contains("127.0")); XCTAssertFalse(queries[0].contains("37.5"))
        XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.prompts == 0 && !$0.allowsBackgroundLocationUpdates})
    }
    func testBackgroundWeatherFallbackCannotReturnToReplacementOwner() async throws {
        setup(.authorizedAlways); let access = backgroundAccess(), research = HeldWeatherResearch()
        let service = PhoneWeatherWebSearch(access:access,research:{try await research.search($0)})
        let task = Task {try await service.search()}; try await fix(); try await wait {await research.started}
        access.bind(UUID()); UIApplication.shared.applicationState = .active; await research.release()
        do {_ = try await task.value; XCTFail("old regional weather")} catch is CancellationError {} catch {XCTFail("wrong cancellation")}
    }
    func testProgressCallbackKeepsConfirmedRequestAndOneCoordinatorIdentity() async throws {
        setup();let choice=consent(false),remote=OptionalSearchTransport(),kakao=Transport(200,capital,held:true),service=service(choice,remote,kakao)
        let query=try await request("대한민국 수도");var events:[MainSearchCoordinator.Progress]=[]
        service.onProgress={request,progress in XCTAssertEqual(request.sessionID,query.sessionID);XCTAssertEqual(request.input.itemID,query.input.itemID);events.append(progress)}
        let task=Task{try await service.search(query,current:{true})};try await wait{let held=await kakao.waiter != nil;return !events.isEmpty && held}
        XCTAssertEqual(events.first?.stage,.searching);await kakao.release();_=try await task.value
        XCTAssertEqual(Set(events.map(\.requestID)).count,1)
    }
    func testCancellationRetiresProgressCallbacksBeforeNextInvocation() async throws {
        setup();let choice=consent(false),remote=OptionalSearchTransport(),kakao=Transport(200,capital,held:true),service=service(choice,remote,kakao)
        let query=try await request("대한민국 수도");var events:[MainSearchCoordinator.Progress]=[]
        service.onProgress={_,progress in events.append(progress)}
        let task=Task{try await service.search(query,current:{true})};try await wait{let held=await kakao.waiter != nil;return !events.isEmpty && held}
        service.cancel();let oldCount=events.count,oldIDs=Set(events.map(\.requestID));await kakao.release()
        do{_=try await task.value;XCTFail("cancelled progress result")}catch is CancellationError{}catch{XCTFail("wrong cancellation")}
        try await Task.sleep(nanoseconds:20_000_000);XCTAssertEqual(events.count,oldCount)
        await kakao.hold();let next=Task{try await service.search(query,current:{true})}
        try await wait{let held=await kakao.waiter != nil;return events.count>oldCount && held}
        await kakao.release();_=try await next.value
        XCTAssertGreaterThan(events.count,oldCount);XCTAssertTrue(events.dropFirst(oldCount).allSatisfy{!oldIDs.contains($0.requestID)})
    }
    private func pageService(_ probe:SourcePageProbe,_ body:String?=nil)->PhoneMainPublicSearch {
        let transport=Transport(200,body ?? capital)
        return .init(location:.init(),research:{_ in "{\"ok\":false}"},pageReader:.init(fetch:{try await probe.read($0)}),transport:{_,_ in transport})
    }
    func testFollowupRereadsReturnedSourceWithoutInflatingCurrentReceipt() async throws {
        setup();let probe=SourcePageProbe(),service=pageService(probe),query=try await request("대한민국 수도")
        _=try await service.search(query,current:{true});let result=try json(await service.search(query,current:{true})),calls=await probe.calls
        XCTAssertEqual(calls,["https://example.org/capital"]);XCTAssertEqual(result["source_context_used"] as? Bool,true)
        XCTAssertEqual(result["search_count"] as? Int,1);XCTAssertEqual(result["historical_context_only"] as? Bool,false);XCTAssertEqual(result["followup_page_read_count"] as? Int,1)
        XCTAssertEqual(service.sources.map(\.url),["https://example.org/capital"]);XCTAssertTrue(service.places.isEmpty)
    }
    func testNewSessionCannotRereadPriorSessionSourcePages() async throws {
        setup();let probe=SourcePageProbe(),service=pageService(probe)
        _=try await service.search(request("대한민국 수도"),current:{true});let result=try json(await service.search(request("대한민국 수도"),current:{true})),calls=await probe.calls
        XCTAssertTrue(calls.isEmpty);XCTAssertNil(result["source_context_used"])
    }
    func testStoppingConversationClearsPreviousPageReferences() async throws {
        setup();let probe=SourcePageProbe(),service=pageService(probe),query=try await request("대한민국 수도")
        _=try await service.search(query,current:{true});service.cancel();let result=try json(await service.search(query,current:{true})),calls=await probe.calls
        XCTAssertTrue(calls.isEmpty);XCTAssertNil(result["source_context_used"])
    }
    func testHealthyAppSearchLimitsHistoricalWaitAndDrainsRead() async throws {
        setup();let probe=SourcePageProbe(slow:true),service=pageService(probe),query=try await request("대한민국 수도")
        _=try await service.search(query,current:{true});let start=Date(),result=try json(await service.search(query,current:{true})),stopped=await probe.stopped
        XCTAssertEqual(stopped,1);XCTAssertEqual(result["historical_reference_wait_limited"] as? Bool,true);XCTAssertEqual(result["ok"] as? Bool,true);XCTAssertLessThan(Date().timeIntervalSince(start),2)
    }
    func testAppStopDuringHistoricalReadRetiresItAndDropsPublication() async throws {
        setup();let probe=SourcePageProbe(slow:true),service=pageService(probe),query=try await request("대한민국 수도")
        _=try await service.search(query,current:{true});let task=Task{try await service.search(query,current:{true})}
        try await wait{await probe.calls.count==1};service.cancel()
        do{_=try await task.value;XCTFail("cancelled historical search published")}catch is CancellationError{}catch{XCTFail("wrong cancellation")}
        let stopped=await probe.stopped;XCTAssertEqual(stopped,1);XCTAssertTrue(service.sources.isEmpty);XCTAssertNil(service.completedTurnID)
    }
    func testCurrentCoverageGapReadsOnlyReturnedURLThroughApp() async throws {
        setup();let probe=SourcePageProbe(),service=pageService(probe)
        let result=try json(await service.search(request("대한민국 수도 비교"),current:{true})),calls=await probe.calls
        XCTAssertEqual(calls,["https://example.org/capital"]);XCTAssertEqual(result["page_read_count"] as? Int,1)
        XCTAssertTrue((result["evidence"] as? String ?? "").contains("공개 역사 설명"))
        // The native fallback failed without an execution receipt. A page read
        // cannot turn that unknown total into a fabricated count of one.
        XCTAssertTrue(result["search_count"] is NSNull)
        let receipts=result["retrieval_receipts"] as? [[String:Any]] ?? []
        XCTAssertEqual(receipts.count,2);XCTAssertEqual(receipts.first?["search_count"] as? Int,1);XCTAssertTrue(receipts.last?["search_count"] is NSNull)
    }
    private var capital:String {"{\"documents\":[{\"title\":\"대한민국 수도\",\"contents\":\"대한민국 수도 서울\",\"url\":\"https://example.org/capital\",\"datetime\":\"2026-10-09T10:00:00+09:00\"}]}"}
    private func consent(_ allowed:Bool?=nil)->PhonePerplexityConsent {
        let defaults=UserDefaults(suiteName:"SearchIntegration-"+UUID().uuidString)!
        let model=PhonePerplexityConsent(defaults:defaults,persist:{_ in true})
        if let allowed {model.choose(allowed)};return model
    }
    private func service(_ choice:PhonePerplexityConsent,_ remote:OptionalSearchTransport,_ kakao:Transport)->PhoneMainPublicSearch {
        let client=PerplexitySearchClient(consent:choice.gate,transport:remote,now:{1_000_000})
        return .init(location:.init(),research:{_ in XCTFail("unexpected native fallback");return "{\"ok\":false}"},publicSearchConsent:choice,perplexity:client,transport:{_,_ in kakao})
    }
    func testOptionalConsentPromptDoesNotReplayCurrentQuestion() async throws {
        setup();let choice=consent(),remote=OptionalSearchTransport(),kakao=Transport(200,capital,held:true),service=service(choice,remote,kakao)
        let request=try await request("대한민국 수도"),task=Task{try await service.search(request,current:{true})}
        try await wait {await kakao.waiter != nil};XCTAssertTrue(choice.showingChoice);choice.choose(true);await kakao.release()
        let first=try json(await task.value),before=await remote.requests
        XCTAssertEqual(first["ok"] as? Bool,true);XCTAssertTrue(before.isEmpty)
        let second=try json(await service.search(request,current:{true})),after=await remote.requests
        XCTAssertEqual(after.count,2);XCTAssertEqual(second["provider"] as? String,"kakao_and_perplexity")
    }
    func testDeniedOptionalSearchStillPublishesKakaoEvidence() async throws {
        setup();let choice=consent(false),remote=OptionalSearchTransport(),service=service(choice,remote,Transport(200,capital))
        let result=try json(await service.search(request("대한민국 수도"),current:{true})),calls=await remote.requests
        XCTAssertEqual(result["ok"] as? Bool,true);XCTAssertEqual(result["search_count"] as? Int,1);XCTAssertTrue(calls.isEmpty);XCTAssertFalse(choice.showingChoice)
        XCTAssertEqual(service.sources.map(\.url),["https://example.org/capital"])
    }
    func testAllowedOptionalSearchMergesExactReceiptsWithoutGPS() async throws {
        setup();let choice=consent(true),remote=OptionalSearchTransport(),service=service(choice,remote,Transport(200,capital))
        let result=try json(await service.search(request("대한민국 수도"),current:{true})),calls=await remote.requests
        XCTAssertEqual(result["search_count"] as? Int,2);XCTAssertEqual(service.sources.count,2);XCTAssertTrue(service.places.isEmpty);XCTAssertTrue(CLLocationManager.instances.isEmpty)
        XCTAssertEqual(calls.count,2);let body=try json(String(decoding:calls[1].body,as:UTF8.self))
        XCTAssertEqual(Set(body.keys),["query"]);XCTAssertEqual(body["query"] as? String,"대한민국 수도");XCTAssertEqual((result["retrieval_receipts"] as? [Any])?.count,2)
    }
    func testOffOnDuringAccessCannotRevivePreviousQuestion() async throws {
        setup();let choice=consent(true),remote=OptionalSearchTransport(held:.access),service=service(choice,remote,Transport(200,capital))
        let request=try await request("대한민국 수도"),task=Task{try await service.search(request,current:{true})}
        try await wait {await remote.requests.count==1};choice.choose(false);choice.choose(true);await remote.release()
        let result=try json(await task.value),calls=await remote.requests
        XCTAssertEqual(calls.count,1);XCTAssertEqual(result["ok"] as? Bool,true);XCTAssertEqual(result["search_count"] as? Int,1);XCTAssertEqual(service.sources.count,1)
    }
    func testRevocationAfterSendingDropsEvidenceButKeepsExecutedReceipt() async throws {
        setup();let choice=consent(true),remote=OptionalSearchTransport(held:.search),service=service(choice,remote,Transport(200,capital))
        let request=try await request("대한민국 수도"),task=Task{try await service.search(request,current:{true})}
        try await wait {await remote.requests.count==2};choice.choose(false);await remote.release()
        let result=try json(await task.value)
        XCTAssertEqual(result["search_count"] as? Int,2);XCTAssertEqual(service.sources.count,1);XCTAssertFalse((result["evidence"] as? String ?? "").contains("perplexity"))
    }
    func testCancellationRetiresPhysicalOptionalSearchAndClearsPublication() async throws {
        setup();let choice=consent(true),remote=OptionalSearchTransport(held:.search),service=service(choice,remote,Transport(200,capital))
        let request=try await request("대한민국 수도"),task=Task{try await service.search(request,current:{true})}
        try await wait {await remote.requests.count==2};service.cancel()
        do{_=try await task.value;XCTFail("cancelled result published")}catch is CancellationError{}catch{XCTFail("wrong cancellation")}
        let stopped=await remote.stopped;XCTAssertTrue(stopped);XCTAssertTrue(service.sources.isEmpty);XCTAssertNil(service.completedTurnID)
    }
    func testStaleTurnNeverPublishesCombinedEvidence() async throws {
        setup();let choice=consent(true),remote=OptionalSearchTransport(held:.search),service=service(choice,remote,Transport(200,capital));var current=true
        let request=try await request("대한민국 수도"),task=Task{try await service.search(request,current:{current})}
        try await wait {await remote.requests.count==2};current=false;await remote.release()
        do{_=try await task.value;XCTFail("old turn published")}catch is CancellationError{}catch{XCTFail("wrong cancellation")}
        XCTAssertTrue(service.sources.isEmpty);XCTAssertNil(service.completedTurnID)
    }
    func testNearbyOptionalSearchUsesOnlyPublicNamesPreservingRegisteredIDs() async throws {
        setup();let choice=consent(true),remote=OptionalSearchTransport(),service=service(choice,remote,Transport(200,place))
        let request=try await request("내 근처 약국 찾아줘"),task=Task{try await service.search(request,current:{true})}
        try await fix();let result=try json(await task.value),calls=await remote.requests
        XCTAssertEqual(result["ok"] as? Bool,true);XCTAssertEqual(service.places.count,1);XCTAssertEqual(service.places.first?.name,"역삼약국")
        for call in calls {let body=String(decoding:call.body,as:UTF8.self);XCTAssertFalse(body.contains("127.0001"));XCTAssertFalse(body.contains("37.5001"));XCTAssertFalse(body.contains("priorTurns"))}
        XCTAssertTrue((result["places"] as? [[String:Any]] ?? []).allSatisfy {($0["id"] as? String)==service.places.first?.id})
    }
    func testSameSessionFollowupUsesOnlyReturnedPublicDomainHints() async throws {
        setup();let choice=consent(true),remote=OptionalSearchTransport(),service=service(choice,remote,Transport(200,capital))
        let query=try await request("대한민국 수도")
        _=try await service.search(query,current:{true});_=try await service.search(query,current:{true})
        let calls=await remote.requests,body=try json(String(decoding:calls.last!.body,as:UTF8.self))
        XCTAssertEqual(Set(body["source_domains"] as? [String] ?? []),["example.org","example.net"])
        XCTAssertEqual(Set(body.keys),["query","source_domains"]);XCTAssertEqual(body["query"] as? String,"대한민국 수도")
        service.cancel();_=try await service.search(query,current:{true})
        let after=await remote.requests,last=try json(String(decoding:after.last!.body,as:UTF8.self))
        XCTAssertNil(last["source_domains"])
    }
    func testNewConversationCannotBorrowPreviousSessionDomains() async throws {
        setup();let choice=consent(true),remote=OptionalSearchTransport(),service=service(choice,remote,Transport(200,capital))
        _=try await service.search(request("대한민국 수도"),current:{true})
        _=try await service.search(request("대한민국 수도"),current:{true})
        let calls=await remote.requests,body=try json(String(decoding:calls.last!.body,as:UTF8.self))
        XCTAssertNil(body["source_domains"])
    }
    func testMarketProviderUsesDomesticSelectorsOnlyAndDisclosesNoLiveQuote() async throws {
        for query in ["국내 증시 뉴스","미국 증시 뉴스"] {
            setup();let choice=consent(true),remote=OptionalSearchTransport(),kakao=Transport()
            let client=PerplexitySearchClient(consent:choice.gate,transport:remote,now:{1_000_000})
            let service=PhoneMainPublicSearch(location:.init(),research:{_ in "{\"ok\":false}"},publicSearchConsent:choice,perplexity:client,transport:{_,_ in kakao})
            let r=try json(await service.search(request(query),current:{true})),requests=await remote.requests
            let sent=try XCTUnwrap(requests.first {$0.endpoint == .search}),body=try json(String(decoding:sent.body,as:UTF8.self))
            if query.hasPrefix("국내") {XCTAssertEqual(body["source_domains"] as? [String],MainMarketSourceDirectory.news.map(\.domain))}
            else {XCTAssertNil(body["source_domains"])}
            XCTAssertEqual(r["realtime_quote_available"] as? Bool,false);XCTAssertEqual(r["quote_capability"] as? String,"not_connected")
        }
    }
}
