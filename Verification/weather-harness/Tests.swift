import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import CoreLocation
import UIKit
import TanosiCore
@testable import WeatherHarness

final class WeatherURLFixture: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var mode = "ok", requests: [URLRequest] = [], stops = 0
    static let data = Data(#"{"current":{"temperature_2m":20,"apparent_temperature":19,"weather_code":0},"daily":{"time":["2026-10-07","2026-10-08"],"weather_code":[0,61],"temperature_2m_max":[23,21],"temperature_2m_min":[15,14]}}"#.utf8)
    static let cityData = Data(#"{"results":[{"name":"도쿄","country_code":"JP","latitude":35.68,"longitude":139.69,"feature_code":"PPLC"}]}"#.utf8)
    static func reset(_ value: String) { lock.lock(); mode=value;requests=[];stops=0;lock.unlock() }
    static var count: Int { lock.lock();defer{lock.unlock()};return requests.count }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock();Self.requests.append(request);let mode=Self.mode;Self.lock.unlock()
        if mode == "never" { return }
        if mode == "dns" { client?.urlProtocol(self,didFailWithError:URLError(.cannotFindHost));return }
        if mode == "tls" { client?.urlProtocol(self,didFailWithError:URLError(.secureConnectionFailed));return }
        let response=HTTPURLResponse(url:request.url!,statusCode:mode == "http" ? 503 : mode == "redirect" ? 302 : 200,httpVersion:"HTTP/1.1",
            headerFields:["Content-Type":mode == "html" ? "text/html" : "application/json", "Content-Length":mode == "length" ? "256001" : "-1"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        if mode == "chunks" {
            client?.urlProtocol(self,didLoad:Data(repeating:32,count:200_000));client?.urlProtocol(self,didLoad:Data(repeating:32,count:56_001))
        } else if request.url?.host == "geocoding-api.open-meteo.com" {
            let english=URLComponents(url:request.url!,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="language"})?.value=="en"
            let bytes:Data
            if mode == "alias" {bytes=english ? Data(String(decoding:Self.cityData,as:UTF8.self).replacingOccurrences(of:"도쿄",with:"Tokyo").utf8):Data("{}".utf8)}
            else if mode == "unclear" {bytes=Data("{}".utf8)} else {bytes=Self.cityData}
            client?.urlProtocol(self,didLoad:bytes)
        } else { client?.urlProtocol(self,didLoad:mode == "format" ? Data("{}".utf8) : Self.data) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.lock.lock();Self.stops += 1;Self.lock.unlock() }
    static func configuration() -> URLSessionConfiguration { let c=URLSessionConfiguration.ephemeral;c.protocolClasses=[WeatherURLFixture.self];return c }
}
final class WeatherAdapterTests: XCTestCase {
    @MainActor private func access() -> ConversationReadAccess {
        let access = ConversationReadAccess(foreground:{UIApplication.shared.applicationState == .active},background:{UIApplication.shared.applicationState == .background})
        access.bind(UUID()); return access
    }
    @MainActor func testOwnedBackgroundCurrentWeatherFetchesAndCachesWithoutPrompts() async throws {
        setup(.authorizedAlways); WeatherURLFixture.reset("ok"); let access = access(); UIApplication.shared.applicationState = .background
        let defaults = UserDefaults(suiteName:"background-weather-"+UUID().uuidString)!
        defer {defaults.removeObject(forKey:PhoneWeatherLastLocation.cacheKey)}
        let service = PhoneWeatherService(defaults:defaults,client:.init(configuration:WeatherURLFixture.configuration),access:access)
        let task = Task {try await service.read()}; try await wait {CLLocationManager.instances.contains{$0.starts == 1}}
        let manager = CLLocationManager.instances.first{$0.starts == 1}!
        XCTAssertTrue(manager.allowsBackgroundLocationUpdates); manager.send([.init()])
        let result = try await task.value; XCTAssertFalse(result.fromCache); XCTAssertEqual(result.brief.temperature,20)
        XCTAssertEqual(WeatherURLFixture.count,1); XCTAssertNotNil(defaults.data(forKey:PhoneWeatherLastLocation.cacheKey))
        let cached = try await service.read(); XCTAssertTrue(cached.fromCache); XCTAssertEqual(WeatherURLFixture.count,1)
        XCTAssertFalse(manager.allowsBackgroundLocationUpdates); XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.prompts == 0})
    }
    @MainActor func testBackgroundWeatherWhenInUseCannotUseLocationOrCache() async throws {
        setup(); WeatherURLFixture.reset("ok"); let access = access(); UIApplication.shared.applicationState = .background
        let defaults = UserDefaults(suiteName:"background-denied-weather-"+UUID().uuidString)!
        defer {defaults.removeObject(forKey:PhoneWeatherLastLocation.cacheKey)}
        let brief = try OpenMeteoContract.decode(WeatherURLFixture.data)
        defaults.set(try JSONEncoder().encode(WeatherCacheEntry(brief:brief,point:.init(latitude:37,longitude:127),fetchedAt:Date())),forKey:PhoneWeatherLastLocation.cacheKey)
        do {_ = try await PhoneWeatherService(defaults:defaults,access:access).read(); XCTFail("background cache without access")}
        catch {XCTAssertEqual(error as? WeatherFailure,.locationUnavailable)}
        XCTAssertEqual(WeatherURLFixture.count,0); XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.starts == 0 && $0.prompts == 0})
    }
    @MainActor func testOwnedBackgroundNamedWeatherNeedsNoPhoneLocation() async throws {
        setup(.denied); WeatherURLFixture.reset("named"); let access = access(); UIApplication.shared.applicationState = .background
        let service = PhoneWeatherService(defaults:UserDefaults(suiteName:"background-city-"+UUID().uuidString)!,client:.init(configuration:WeatherURLFixture.configuration),access:access)
        let result = try await service.lookup(.init(target:.named("도쿄"),date:.current))
        XCTAssertTrue(result.message.hasPrefix("도쿄의 현재 날씨")); XCTAssertTrue(CLLocationManager.instances.isEmpty); XCTAssertEqual(WeatherURLFixture.count,2)
    }
    @MainActor func testBackgroundWeatherCannotStartWithoutVoiceOwner() async throws {
        setup(.authorizedAlways); let access = access(); access.bind(nil); UIApplication.shared.applicationState = .background
        do {_ = try await PhoneWeatherLocation(access:access).read(); XCTFail("unowned location")}
        catch {XCTAssertEqual(error as? WeatherFailure,.locationUnavailable)}
        XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    @MainActor func testWeatherOwnerReplacementDuringPermissionProbeCannotStartGPS() async throws {
        setup(.authorizedAlways); let access = access(), entered = expectation(description:"owned permission probe"), gate = DispatchSemaphore(value:0)
        CLLocationManager.serviceProbe = {entered.fulfill();gate.wait()}; defer {CLLocationManager.serviceProbe = nil}
        let service = PhoneWeatherService(defaults:UserDefaults(suiteName:"owned-probe-"+UUID().uuidString)!,access:access)
        let task = Task {try await service.read()}; await fulfillment(of:[entered],timeout:2)
        access.bind(UUID()); gate.signal()
        do {_ = try await task.value; XCTFail("replacement adopted read")} catch is CancellationError {} catch {XCTFail("wrong cancellation")}
        XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.starts == 0})
    }
    @MainActor func testWeatherOwnerReplacementAfterHTTPPreventsCacheCommit() async throws {
        setup(.authorizedAlways); WeatherURLFixture.reset("ok"); let access = access()
        let entered = expectation(description:"post HTTP permission probe"), gate = DispatchSemaphore(value:0); var probes = 0
        CLLocationManager.serviceProbe = {probes += 1;if probes == 4 {entered.fulfill();gate.wait()}}; defer {CLLocationManager.serviceProbe = nil}
        let defaults = UserDefaults(suiteName:"owned-http-"+UUID().uuidString)!
        defer {defaults.removeObject(forKey:PhoneWeatherLastLocation.cacheKey)}
        let service = PhoneWeatherService(defaults:defaults,client:.init(configuration:WeatherURLFixture.configuration),access:access)
        let task = Task {try await service.read()}; try await wait {CLLocationManager.instances.contains{$0.starts == 1}}
        CLLocationManager.instances.first{$0.starts == 1}!.send([.init()]); await fulfillment(of:[entered],timeout:2)
        access.bind(UUID()); gate.signal()
        do {_ = try await task.value; XCTFail("old weather cached")} catch is CancellationError {} catch {XCTFail("wrong cancellation")}
        XCTAssertEqual(WeatherURLFixture.count,1); XCTAssertNil(defaults.data(forKey:PhoneWeatherLastLocation.cacheKey))
    }
    @MainActor func testBackgroundCityAliasDropsReplacedOwnerWithoutReadingGPS() async throws {
        setup(.denied); let access = access(); UIApplication.shared.applicationState = .background
        let aliases = PhoneWeatherCityAlias(access:access), task = Task {try await aliases.read("Tokyo",countryCode:nil)}
        try await wait {CLGeocoder.instances.last?.callback != nil}; access.bind(UUID()); UIApplication.shared.applicationState = .active
        CLGeocoder.instances.last!.callback?([CLPlacemark()],nil); let result = try await task.value
        XCTAssertTrue(result.isEmpty); XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    @MainActor func testBackgroundWeatherPermissionDowngradeDropsFixAndStopsUpdates() async throws {
        setup(.authorizedAlways); let access = access(); UIApplication.shared.applicationState = .background
        let reader = PhoneWeatherLocation(access:access), task = Task {try await reader.read()}
        try await wait {CLLocationManager.instances.last?.starts == 1}; let manager = CLLocationManager.instances.last!
        manager.authorize(.authorizedWhenInUse)
        do {_ = try await task.value; XCTFail("downgraded location")}
        catch {XCTAssertEqual(error as? WeatherFailure,.locationUnavailable)}
        XCTAssertNil(manager.delegate); XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
    }
    private func fetch(_ mode: String) async throws -> WeatherBrief {
        WeatherURLFixture.reset(mode)
        return try await OpenMeteoWeatherClient(configuration:WeatherURLFixture.configuration).fetch(.init(latitude:37.51,longitude:127.01))
    }
    func testWeatherHTTPExactSourceParsesResponseAndSendsOnlyWeatherQuery() async throws {
        let result=try await fetch("ok");XCTAssertEqual(result.temperature,20);XCTAssertEqual(result.tomorrowCode,61)
        let req=WeatherURLFixture.requests[0];XCTAssertEqual(req.url?.host,"api.open-meteo.com");XCTAssertEqual(req.httpMethod,"GET")
        XCTAssertEqual(req.value(forHTTPHeaderField:"Accept"),"application/json");XCTAssertNil(req.value(forHTTPHeaderField:"Authorization"));XCTAssertNil(req.httpBody)
    }
    func testWeatherHTTPRejectsStatusAndRedirectResponse() async {
        for mode in ["http","redirect"] { do {_ = try await fetch(mode);XCTFail("status accepted")} catch {XCTAssertEqual((error as? WeatherHTTPFailure)?.status,mode == "http" ? 503:302)};XCTAssertEqual(WeatherURLFixture.count,1) }
    }
    func testWeatherHTTPRedirectDelegateNeverForwardsLocationQuery() {
        let operation=WeatherHTTPQuery(),session=URLSession(configuration:.ephemeral)
        let url=URL(string:"https://api.open-meteo.com/v1/forecast?latitude=37&longitude=127")!
        let task=session.dataTask(with:url);defer {session.invalidateAndCancel()}
        var called=false
        operation.urlSession(session,task:task,willPerformHTTPRedirection:HTTPURLResponse(url:url,statusCode:302,httpVersion:nil,headerFields:nil)!,newRequest:URLRequest(url:URL(string:"https://other.example/")!)) {
            called=true;XCTAssertNil($0)
        }
        XCTAssertTrue(called)
    }
    func testWeatherHTTPRejectsDeclaredAndStreamedOversize() async {
        for mode in ["length","chunks"] { do {_ = try await fetch(mode);XCTFail("oversize accepted")} catch {XCTAssertEqual(error as? WeatherFailure,.format)} }
    }
    func testWeatherHTTPRejectsMIMEAndMalformedJSON() async {
        for mode in ["html","format"] { do {_ = try await fetch(mode);XCTFail("invalid accepted")} catch {XCTAssertEqual(error as? WeatherFailure,.format)} }
    }
    func testWeatherHTTPKeepsDNSAndTLSFailuresTyped() async {
        for (mode,expected) in [("dns",WeatherFailure.dns),("tls",.tls)] { do {_ = try await fetch(mode);XCTFail("failure accepted")} catch {XCTAssertEqual(error as? WeatherFailure,expected)} }
    }
    func testWeatherHTTPCancellationTerminatesNeverCompletingLoad() async throws {
        WeatherURLFixture.reset("never")
        let work=Task {try await fetch("never")}
        for _ in 0..<2000 {if WeatherURLFixture.count>0{break};try await Task.sleep(nanoseconds:1_000_000)}
        work.cancel();do {_ = try await work.value;XCTFail("cancel accepted")} catch is CancellationError {} catch {XCTFail("wrong cancellation")}
    }
    func testWeatherHTTPAbsoluteDeadlineTerminatesNeverCompletingLoad() async {
        do {_ = try await fetch("never");XCTFail("timeout accepted")} catch {XCTAssertEqual(error as? WeatherFailure,.timeout)}
    }
    @MainActor private func setup(_ status:CLAuthorizationStatus = .authorizedWhenInUse) {
        CLLocationManager.enabled=true;CLLocationManager.status=status;CLLocationManager.accuracy = .fullAccuracy
        CLLocationManager.instances=[];CLLocationManager.serviceProbe=nil;CLGeocoder.instances=[];UIApplication.shared.applicationState = .active
    }
    @MainActor private func wait(_ condition:()->Bool) async throws {
        for _ in 0..<2000 {if condition(){return};try await Task.sleep(nanoseconds:1_000_000)}
        XCTFail("callback timeout");throw WeatherFailure.failed
    }
    @MainActor func testWeatherLocationNeverPromptsForMissingOrDeniedPermission() async {
        for status in [CLAuthorizationStatus.notDetermined,.denied,.restricted] {
            setup(status);do {_ = try await PhoneWeatherLocation().read();XCTFail("permission")} catch {XCTAssertEqual(error as? WeatherFailure,.permissionMissing)}
            XCTAssertEqual(CLLocationManager.instances.last?.prompts,0);XCTAssertEqual(CLLocationManager.instances.last?.starts,0)
        }
    }
    @MainActor func testWeatherLocationUsesFreshestValidFixWithoutGeocoder() async throws {
        setup();CLLocationManager.accuracy = .reducedAccuracy;let reader=PhoneWeatherLocation();let work=Task{try await reader.read()}
        try await wait {CLLocationManager.instances.last?.starts==1};let manager=CLLocationManager.instances.last!
        manager.send([.init(age:121),.init(accuracy:251),.init(latitude:0,longitude:0)]);XCTAssertNotNil(manager.delegate)
        manager.send([.init(latitude:38,age:1),.init(latitude:37,age:2)]);let value=try await work.value
        XCTAssertEqual(value.latitude,38);XCTAssertNil(manager.delegate);XCTAssertTrue(CLGeocoder.instances.isEmpty)
    }
    @MainActor func testWeatherLocationTimeoutRetiresListener() async {
        setup();let reader=PhoneWeatherLocation(sleep:{_ in try await Task.sleep(nanoseconds:10_000_000)})
        do {_ = try await reader.read();XCTFail("timeout")} catch {XCTAssertEqual(error as? WeatherFailure,.locationUnavailable)}
        XCTAssertNil(CLLocationManager.instances.last!.delegate);XCTAssertEqual(CLLocationManager.instances.last?.stops,1)
    }
    @MainActor func testWeatherLocationBackgroundAndPermissionRevocationDiscardFix() async throws {
        for revoke in [true,false] {
            setup();let reader=PhoneWeatherLocation();let work=Task{try await reader.read()}
            try await wait {CLLocationManager.instances.last?.starts==1};let manager=CLLocationManager.instances.last!
            if revoke {manager.authorize(.denied)} else {UIApplication.shared.applicationState = .background;manager.send([.init()])}
            do {_ = try await work.value;XCTFail("revoked")} catch {XCTAssertEqual(error as? WeatherFailure,revoke ? .permissionMissing:.locationUnavailable)}
            XCTAssertNil(manager.delegate)
        }
    }
    @MainActor func testWeatherLocationCancelDropsOldManagerCallbacks() async throws {
        setup();let reader=PhoneWeatherLocation();let work=Task{try await reader.read()}
        try await wait {CLLocationManager.instances.last?.starts==1};let old=CLLocationManager.instances.last!
        reader.cancel();do {_ = try await work.value;XCTFail("cancelled")} catch is CancellationError {} catch{XCTFail("wrong cancellation")}
        let next=Task{try await reader.read()};try await wait {CLLocationManager.instances.last !== old && CLLocationManager.instances.last?.starts==1}
        old.send([.init()]);CLLocationManager.instances.last!.send([.init(latitude:40)]);let value = try await next.value;XCTAssertEqual(value.latitude,40)
    }
    @MainActor func testWeatherLocationTaskCancelCannotReturnQueuedFix() async throws {
        setup();let reader=PhoneWeatherLocation();let work=Task{try await reader.read()}
        try await wait {CLLocationManager.instances.last?.starts==1};work.cancel();CLLocationManager.instances.last!.send([.init()])
        do {_ = try await work.value;XCTFail("cancelled result")} catch is CancellationError {} catch{XCTFail("wrong cancellation")}
    }
    @MainActor func testWeatherServiceUsesFreshCacheWithoutGPSOrNetwork() async throws {
        setup();let defaults=UserDefaults(suiteName:"weather-fixture-"+UUID().uuidString)!
        defer {defaults.removeObject(forKey:"tanoci.weather-cache.v1")}
        let brief=try OpenMeteoContract.decode(WeatherURLFixture.data)
        defaults.set(try JSONEncoder().encode(WeatherCacheEntry(brief:brief,point:.init(latitude:37,longitude:127),fetchedAt:Date())),forKey:"tanoci.weather-cache.v1")
        let value=try await PhoneWeatherService(defaults:defaults).read();XCTAssertTrue(value.fromCache)
        XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.starts==0 && $0.prompts==0})
    }
    @MainActor func testWeatherServiceChecksPermissionBeforeCache() async {
        setup(.denied)
        do {_ = try await PhoneWeatherService(defaults:UserDefaults(suiteName:"weather-denied-"+UUID().uuidString)!).read();XCTFail("permission")}
        catch {XCTAssertEqual(error as? WeatherFailure,.permissionMissing)}
        XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.starts==0 && $0.prompts==0})
    }
    @MainActor func testNamedWeatherServiceWorksWithDeniedLocationAndPreservesWearerCache() async throws {
        setup(.denied);WeatherURLFixture.reset("named")
        let defaults=UserDefaults(suiteName:"named-weather-"+UUID().uuidString)!,original=Data("wearer-cache-fixture".utf8)
        defaults.set(original,forKey:"tanoci.weather-cache.v1");defer{defaults.removeObject(forKey:"tanoci.weather-cache.v1")}
        let service=PhoneWeatherService(defaults:defaults,client:.init(configuration:WeatherURLFixture.configuration))
        let result=try await service.lookup(.init(target:.named("도쿄"),date:.current))
        XCTAssertTrue(result.message.hasPrefix("도쿄의 현재 날씨"));XCTAssertTrue(CLLocationManager.instances.isEmpty);XCTAssertTrue(CLGeocoder.instances.isEmpty)
        XCTAssertEqual(defaults.data(forKey:"tanoci.weather-cache.v1"),original);XCTAssertEqual(WeatherURLFixture.count,2)
    }
    @MainActor func testNamedWeatherTomorrowUsesForecastCityDateWithoutPhoneGPS() async throws {
        setup(.denied);WeatherURLFixture.reset("named")
        let service=PhoneWeatherService(defaults:UserDefaults(suiteName:"named-date-"+UUID().uuidString)!,client:.init(configuration:WeatherURLFixture.configuration))
        let result=try await service.lookup(.init(target:.named("도쿄"),date:.offset(1)))
        XCTAssertTrue(result.message.contains("10월 8일 목요일"));XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    @MainActor func testNamedWeatherPlatformAliasRequiresSecondProviderLookup() async throws {
        setup(.denied);WeatherURLFixture.reset("alias")
        let service=PhoneWeatherService(defaults:UserDefaults(suiteName:"named-alias-"+UUID().uuidString)!,client:.init(configuration:WeatherURLFixture.configuration))
        let work=Task{try await service.lookup(.init(target:.named("도쿄"),date:.current))}
        try await wait {CLGeocoder.instances.last?.callback != nil};let coder=CLGeocoder.instances.last!,place=CLPlacemark()
        place.isoCountryCode="JP";place.locality="Tokyo";place.location=CLLocation(latitude:35.68,longitude:139.69)
        XCTAssertEqual(coder.address,"도쿄");XCTAssertEqual(coder.locale?.identifier,"en_US");coder.callback?([place],nil)
        let result=try await work.value;XCTAssertTrue(result.message.contains("도쿄"));XCTAssertEqual(WeatherURLFixture.count,3);XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    @MainActor func testNamedWeatherAmbiguousAliasNeverRequestsForecast() async throws {
        setup();WeatherURLFixture.reset("unclear")
        let service=PhoneWeatherService(defaults:UserDefaults(suiteName:"named-unclear-"+UUID().uuidString)!,client:.init(configuration:WeatherURLFixture.configuration))
        let work=Task{try await service.lookup(.init(target:.named("도쿄"),date:.current))};try await wait {CLGeocoder.instances.last?.callback != nil}
        let first=CLPlacemark(),second=CLPlacemark();first.locality="Tokyo";first.isoCountryCode="JP";second.locality="Tokyo";second.isoCountryCode="JP"
        second.location=CLLocation(latitude:40,longitude:140);CLGeocoder.instances.last!.callback?([first,second],nil)
        do{_ = try await work.value;XCTFail("ambiguous city")}catch{XCTAssertEqual(error as? WeatherLookupFailure,.placeUnclear)}
        XCTAssertEqual(WeatherURLFixture.count,1);XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    @MainActor func testNamedForecastOutOfRangeDoesNotUseToday() async {
        setup();WeatherURLFixture.reset("named")
        let service=PhoneWeatherService(defaults:UserDefaults(suiteName:"named-range-"+UUID().uuidString)!,client:.init(configuration:WeatherURLFixture.configuration))
        do{_ = try await service.lookup(.init(target:.named("도쿄"),date:.offset(3)));XCTFail("wrong day")}catch{XCTAssertEqual(error as? WeatherLookupFailure,.dateOutOfRange)}
    }
    @MainActor func testWeatherCityAliasOnlyPublicCityAndMatchingCountry() async throws {
        setup(.denied);let aliases=PhoneWeatherCityAlias()
        let empty=try await aliases.read("우리 집",countryCode:nil);XCTAssertTrue(empty.isEmpty);XCTAssertTrue(CLGeocoder.instances.isEmpty)
        let work=Task{try await aliases.read("Tokyo",countryCode:"JP")};try await wait {CLGeocoder.instances.last?.callback != nil}
        let wrong=CLPlacemark();wrong.isoCountryCode="US";wrong.locality="Tokyo"
        CLGeocoder.instances.last!.callback?([wrong],nil);let result=try await work.value;XCTAssertTrue(result.isEmpty);XCTAssertTrue(CLLocationManager.instances.isEmpty)
    }
    @MainActor func testWeatherCityAliasTimeoutReturnsNoGuessAndCancelsGeocoder() async throws {
        setup();let aliases=PhoneWeatherCityAlias(sleep:{_ in try await Task.sleep(nanoseconds:10_000_000)})
        let value=try await aliases.read("Tokyo",countryCode:nil);XCTAssertTrue(value.isEmpty);XCTAssertEqual(CLGeocoder.instances.last?.cancels,1)
    }
    @MainActor func testWeatherCityAliasTaskCancellationDropsQueuedCallback() async throws {
        setup();let aliases=PhoneWeatherCityAlias();let work=Task{try await aliases.read("Tokyo",countryCode:nil)}
        try await wait {CLGeocoder.instances.last?.callback != nil};let coder=CLGeocoder.instances.last!
        coder.callback?([CLPlacemark()],nil);work.cancel()
        do{_ = try await work.value;XCTFail("cancelled guess")}catch is CancellationError{}catch{XCTFail("wrong cancellation")}
        XCTAssertEqual(coder.cancels,1)
    }
    @MainActor func testWeatherCityAliasOldCallbackCannotFinishNewQuery() async throws {
        setup();let aliases=PhoneWeatherCityAlias();let old=Task{try await aliases.read("Tokyo",countryCode:nil)}
        try await wait {CLGeocoder.instances.last?.callback != nil};let coder=CLGeocoder.instances.last!;aliases.cancel()
        do{_ = try await old.value;XCTFail("cancel")}catch is CancellationError{}catch{XCTFail("wrong cancellation")}
        let next=Task{try await aliases.read("Paris",countryCode:nil)};try await wait{CLGeocoder.instances.last !== coder}
        coder.callback?([CLPlacemark()],nil);CLGeocoder.instances.last!.callback?([],nil);let value=try await next.value;XCTAssertTrue(value.isEmpty)
    }
    @MainActor func testNamedWeatherServiceCancelPreventsAliasConfirmationAndForecast() async throws {
        setup();WeatherURLFixture.reset("alias")
        let service=PhoneWeatherService(defaults:UserDefaults(suiteName:"named-cancel-"+UUID().uuidString)!,client:.init(configuration:WeatherURLFixture.configuration))
        let work=Task{try await service.lookup(.init(target:.named("도쿄"),date:.current))};try await wait{CLGeocoder.instances.last?.callback != nil}
        let coder=CLGeocoder.instances.last!;service.cancel();coder.callback?([CLPlacemark()],nil)
        do{_ = try await work.value;XCTFail("cancelled service")}catch is CancellationError{}catch{XCTFail("wrong cancellation")}
        XCTAssertEqual(WeatherURLFixture.count,1)
    }
    func testWeatherHTTPRejectsUnapprovedDestinationBeforeNetwork() async {
        WeatherURLFixture.reset("never")
        for value in ["https://other.example/v1/search", "https://api.open-meteo.com/other", "http://api.open-meteo.com/v1/forecast", "https://user@api.open-meteo.com/v1/forecast"] {
            do{_ = try await WeatherHTTPQuery(configuration:WeatherURLFixture.configuration).run(url:URL(string:value)!);XCTFail("destination accepted")}catch{XCTAssertEqual(error as? WeatherFailure,.connection)}
        }
        XCTAssertEqual(WeatherURLFixture.count,0)
    }
    @MainActor func testWeatherServiceCancelDuringPermissionProbeCannotStartGPS() async throws {
        setup();let entered=expectation(description:"probe"),gate=DispatchSemaphore(value:0)
        CLLocationManager.serviceProbe={entered.fulfill();gate.wait()}
        let service=PhoneWeatherService(defaults:UserDefaults(suiteName:"weather-probe-"+UUID().uuidString)!)
        let work=Task{try await service.read()};await fulfillment(of:[entered],timeout:2);service.cancel();gate.signal()
        do{_ = try await work.value;XCTFail("cancelled probe")}catch is CancellationError{}catch{XCTFail("wrong cancellation")}
        XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.starts==0})
    }
}
