import Foundation
import XCTest
import CoreLocation
import UIKit
import BackgroundTasks
import TanosiCore
@testable import WeatherPrefetchHarness

@MainActor final class WeatherPrefetchAppTests:XCTestCase {
    private let time=Date(timeIntervalSince1970:1_791_345_600)
    private func setup()->UserDefaults {
        let defaults=UserDefaults(suiteName:"weather-prefetch-test-"+UUID().uuidString)!
        defaults.removeObject(forKey:PhoneWeatherLastLocation.cacheKey)
        PhoneWeatherLastLocation.shared.clear();CLLocationManager.instances=[];CLLocationManager.lastFix=nil
        CLLocationManager.status = .authorizedWhenInUse;CLLocationManager.enabled=true;CLLocationManager.serviceProbe=nil
        UIApplication.shared.applicationState = .background
        UIDevice.current.batteryLevel=1;UIDevice.current.batteryState = .unplugged;UIDevice.current.isBatteryMonitoringEnabled=false;MockPower.low=false
        BGTaskScheduler.shared.reset();return defaults
    }
    private func wait(_ predicate:@MainActor ()->Bool)async throws {
        for _ in 0..<2000 {if predicate(){return};try await Task.sleep(nanoseconds:1_000_000)}
        XCTFail("operation not started");throw WeatherFailure.failed
    }
    private func brief(_ temp:Double=20)throws->WeatherBrief{try .init(temperature:temp,apparentTemperature:temp,currentCode:0,todayMax:25,todayMin:10)}
    private func point()throws->WeatherCoordinate{try .init(latitude:37.5,longitude:127)}
    private func service(_ defaults:UserDefaults,fail:Bool=false)->PhoneWeatherPrefetch {
        .init(defaults:defaults,access:{true},lastLocation:{try? self.point()},fetch:{_ in if fail{throw WeatherFailure.dns};return try self.brief()})
    }
    func testDeniedPermissionSkipsLocationAndNetwork()async throws {
        let defaults=setup();let service=PhoneWeatherPrefetch(defaults:defaults,access:{false},lastLocation:{XCTFail("location read");return nil},fetch:{_ in XCTFail("network");return try self.brief()})
        let result=await service.run(cancellation:.init());XCTAssertEqual(result,.skipped);XCTAssertNil(defaults.data(forKey:PhoneWeatherLastLocation.cacheKey))
    }
    func testNoKnownLocationSkipsNetwork()async throws {
        let defaults=setup();let service=PhoneWeatherPrefetch(defaults:defaults,access:{true},lastLocation:{nil},fetch:{_ in XCTFail("network");return try self.brief()})
        let result=await service.run(cancellation:.init());XCTAssertEqual(result,.skipped)
    }
    func testPrefetchedCacheIsReadByExactForegroundServiceWithoutGPS()async throws {
        let defaults=setup();let result=await service(defaults).run(cancellation:.init());XCTAssertEqual(result,.refreshed)
        UIApplication.shared.applicationState = .active
        let reader=PhoneWeatherService(defaults:defaults);let answer=try await reader.read()
        XCTAssertTrue(answer.fromCache);XCTAssertEqual(answer.brief.temperature,20);XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.starts==0 && $0.prompts==0})
    }
    func testRevocationDuringFetchPreventsSaving()async throws {
        let defaults=setup();var permitted=true
        let service=PhoneWeatherPrefetch(defaults:defaults,access:{permitted},lastLocation:{try? self.point()},fetch:{_ in permitted=false;return try self.brief()})
        let result=await service.run(cancellation:.init());XCTAssertEqual(result,.skipped);XCTAssertNil(defaults.data(forKey:PhoneWeatherLastLocation.cacheKey))
    }
    func testExpiredCancellationFlagPreventsLateSave()async throws {
        let defaults=setup(),flag=WeatherPrefetchCancellation()
        let service=PhoneWeatherPrefetch(defaults:defaults,access:{true},lastLocation:{try? self.point()},fetch:{_ in flag.cancel();return try self.brief()})
        let result=await service.run(cancellation:flag);XCTAssertEqual(result,.retry);XCTAssertNil(defaults.data(forKey:PhoneWeatherLastLocation.cacheKey))
    }
    func testNativeLastKnownPreservesGrantedPrecisionWithoutGPSOrPermissionPrompt()async throws {
        let defaults=setup();CLLocationManager.lastFix = .init(latitude:37.51234,longitude:127.01234)
        var received:WeatherCoordinate?
        let service=PhoneWeatherPrefetch(defaults:defaults,fetch:{received=$0;return try self.brief()})
        let result=await service.run(cancellation:.init());XCTAssertEqual(result,.refreshed)
        XCTAssertEqual(received?.latitude,37.51234);XCTAssertEqual(received?.longitude,127.01234)
        XCTAssertTrue(CLLocationManager.instances.allSatisfy{$0.starts==0 && $0.prompts==0})
    }
    func testObservedLocationAvailableWithoutSystemFix()async throws {
        let defaults=setup();PhoneWeatherLastLocation.shared.record(.init(point:try point(),timestamp:time))
        let service=PhoneWeatherPrefetch(defaults:defaults,fetch:{point in XCTAssertEqual(point.latitude,37.5);return try self.brief()})
        let result=await service.run(cancellation:.init());XCTAssertEqual(result,.refreshed)
    }
    func testForegroundLocationFeedsPassiveStoreAndStopsGPS()async throws {
        _=setup();UIApplication.shared.applicationState = .active
        let location=PhoneWeatherLocation(),task=Task{try await location.read()}
        try await wait{CLLocationManager.instances.last?.starts==1}
        let manager=try XCTUnwrap(CLLocationManager.instances.last);manager.send([.init(latitude:37.5123,longitude:127.0123)])
        _=try await task.value;XCTAssertEqual(PhoneWeatherLastLocation.shared.latest()?.point.latitude,37.5123);XCTAssertEqual(manager.stops,1)
    }
    func testExistingPendingScheduleAndOtherFeatureArePreserved()async throws {
        let defaults=setup(),scheduler=BGTaskScheduler.shared
        let existing=BGProcessingTaskRequest(identifier:"weather");existing.earliestBeginDate=time.addingTimeInterval(123)
        let other=BGProcessingTaskRequest(identifier:"capture");try scheduler.submit(existing);try scheduler.submit(other)
        let owner=WeatherPrefetchBackground(identifier:"weather",service:service(defaults),now:{self.time})
        owner.register();owner.register();try await Task.sleep(nanoseconds:20_000_000)
        XCTAssertEqual(scheduler.registrations,1);XCTAssertEqual(scheduler.submits,2);XCTAssertEqual(scheduler.requests.count,2)
        XCTAssertEqual(existing.earliestBeginDate,time.addingTimeInterval(123))
    }
    func testFirstRegistrationSchedulesNetworkWithoutExternalPower()async throws {
        let defaults=setup(),scheduler=BGTaskScheduler.shared
        let owner=WeatherPrefetchBackground(identifier:"weather",service:service(defaults),now:{self.time})
        owner.register();try await wait{scheduler.requests.count==1}
        let request=scheduler.requests[0];XCTAssertTrue(request.requiresNetworkConnectivity);XCTAssertFalse(request.requiresExternalPower);XCTAssertEqual(request.earliestBeginDate,time)
    }
    func testSuccessfulJobSchedulesNextHourAndCompletesOnce()async throws {
        let defaults=setup(),scheduler=BGTaskScheduler.shared
        let owner=WeatherPrefetchBackground(identifier:"weather",service:service(defaults),now:{self.time})
        owner.register();try await wait{scheduler.requests.count==1};let task=BGProcessingTask();scheduler.launch("weather",task)
        try await wait{task.completions.count==1 && scheduler.requests.count==1}
        XCTAssertEqual(task.completions,[true]);XCTAssertNil(task.expirationHandler);XCTAssertEqual(scheduler.requests[0].earliestBeginDate,time.addingTimeInterval(3600))
    }
    func testProviderFailureSchedulesRetryAndDoesNotClaimRefresh()async throws {
        let defaults=setup(),scheduler=BGTaskScheduler.shared
        let owner=WeatherPrefetchBackground(identifier:"weather",service:service(defaults,fail:true),now:{self.time})
        owner.register();try await wait{scheduler.requests.count==1};let task=BGProcessingTask();scheduler.launch("weather",task)
        try await wait{task.completions.count==1 && scheduler.requests.count==1};XCTAssertEqual(task.completions,[false])
        XCTAssertEqual(scheduler.requests[0].earliestBeginDate,time.addingTimeInterval(30));XCTAssertNil(defaults.data(forKey:PhoneWeatherLastLocation.cacheKey))
    }
    func testLowPowerAndLowBatterySkipNetworkAndRestoreMonitoring()async throws {
        for mode in 0..<2 {
            let defaults=setup(),scheduler=BGTaskScheduler.shared
            MockPower.low=mode==0;UIDevice.current.batteryLevel=mode==1 ? 0.1 : 1
            let service=PhoneWeatherPrefetch(defaults:defaults,access:{XCTFail("battery must skip");return true})
            let owner=WeatherPrefetchBackground(identifier:"weather",service:service,now:{self.time})
            owner.register();try await wait{scheduler.requests.count==1};let task=BGProcessingTask();scheduler.launch("weather",task)
            try await wait{task.completions.count==1};XCTAssertEqual(task.completions,[true]);XCTAssertFalse(UIDevice.current.isBatteryMonitoringEnabled)
        }
    }
    func testChargingAllowsLowBatteryAndRestoresPreviousMonitoring()async throws {
        let defaults=setup(),scheduler=BGTaskScheduler.shared;UIDevice.current.batteryLevel=0.1;UIDevice.current.batteryState = .charging;UIDevice.current.isBatteryMonitoringEnabled=true
        let owner=WeatherPrefetchBackground(identifier:"weather",service:service(defaults),now:{self.time})
        owner.register();try await wait{scheduler.requests.count==1};let task=BGProcessingTask();scheduler.launch("weather",task)
        try await wait{task.completions.count==1};XCTAssertEqual(task.completions,[true]);XCTAssertNotNil(defaults.data(forKey:PhoneWeatherLastLocation.cacheKey));XCTAssertTrue(UIDevice.current.isBatteryMonitoringEnabled)
    }
    func testRegistrationAndSubmissionFailuresCanRetryWithoutDuplicateRegistration()async throws {
        let defaults=setup(),scheduler=BGTaskScheduler.shared;scheduler.failRegister=true
        let owner=WeatherPrefetchBackground(identifier:"weather",service:service(defaults),now:{self.time})
        owner.register();XCTAssertTrue(scheduler.requests.isEmpty);scheduler.failRegister=false;scheduler.failSubmit=true;owner.register()
        try await wait{scheduler.submits==1};scheduler.failSubmit=false;owner.register();try await wait{scheduler.requests.count==1}
        XCTAssertEqual(scheduler.registrations,2)
    }
    func testExpiryCompletesOnceRetainsPhysicalOwnerAndFencesCache()async throws {
        let defaults=setup(),scheduler=BGTaskScheduler.shared;var waiter:CheckedContinuation<WeatherBrief,Never>?,fetches=0
        let service=PhoneWeatherPrefetch(defaults:defaults,access:{true},lastLocation:{try? self.point()},fetch:{_ in fetches += 1;return await withCheckedContinuation{waiter=$0}})
        let owner=WeatherPrefetchBackground(identifier:"weather",service:service,now:{self.time})
        owner.register();try await wait{scheduler.requests.count==1};let first=BGProcessingTask();scheduler.launch("weather",first);try await wait{waiter != nil}
        let expiration=try XCTUnwrap(first.expirationHandler);expiration();try await wait{first.completions.count==1 && scheduler.requests.count==1}
        let second=BGProcessingTask();scheduler.launch("weather",second);try await wait{second.completions.count==1};XCTAssertEqual(second.completions,[false]);XCTAssertEqual(fetches,1)
        expiration();waiter?.resume(returning:try brief());try await Task.sleep(nanoseconds:20_000_000)
        XCTAssertEqual(first.completions,[false]);XCTAssertNil(defaults.data(forKey:PhoneWeatherLastLocation.cacheKey))
    }
    func testCompletionWhilePendingScheduleIsSuspendedStillSchedulesNextHour()async throws {
        let defaults=setup(),scheduler=BGTaskScheduler.shared
        let pending=BGProcessingTaskRequest(identifier:"weather");try scheduler.submit(pending);scheduler.holdPending=true
        let owner=WeatherPrefetchBackground(identifier:"weather",service:service(defaults),now:{self.time})
        owner.register();try await wait{scheduler.pendingWaiter != nil};let task=BGProcessingTask();scheduler.launch("weather",task);try await wait{task.completions.count==1}
        scheduler.release();try await wait{scheduler.requests.count==1};XCTAssertEqual(scheduler.requests[0].earliestBeginDate,time.addingTimeInterval(3600))
    }
    func testWrongTaskTypeDoesNotStartProvider()async throws {
        let defaults=setup(),scheduler=BGTaskScheduler.shared
        let service=PhoneWeatherPrefetch(defaults:defaults,access:{XCTFail("wrong task");return true})
        let owner=WeatherPrefetchBackground(identifier:"weather",service:service);owner.register();try await wait{scheduler.requests.count==1}
        let task=BGTask();scheduler.launch("weather",task);try await wait{task.completions.count==1};XCTAssertEqual(task.completions,[false])
    }
    func testNativeDeniedAuthorizationDoesNotUseRememberedLocation()async throws {
        let defaults=setup();PhoneWeatherLastLocation.shared.record(.init(point:try point(),timestamp:time));CLLocationManager.status = .denied
        let service=PhoneWeatherPrefetch(defaults:defaults,fetch:{_ in XCTFail("permission denied");return try self.brief()})
        let result=await service.run(cancellation:.init());XCTAssertEqual(result,.skipped);XCTAssertNil(PhoneWeatherLastLocation.shared.latest())
    }

    func testCurrentLocationQueryFeedsPassiveObservation()async throws {
        _=setup();UIApplication.shared.applicationState = .active
        let location=PhoneCurrentLocation(),task=Task{try await location.read()}
        try await wait{CLLocationManager.instances.last?.starts==1}
        CLLocationManager.instances.last?.send([.init(latitude:37.51234,longitude:127.01234)])
        XCTAssertEqual(PhoneWeatherLastLocation.shared.latest()?.point.latitude,37.51234)
        location.cancel();_ = try? await task.value
    }
    func testPlaceSearchFeedsPassiveObservationWithoutWaitingForGeocoder()async throws {
        _=setup();UIApplication.shared.applicationState = .active
        let location=PhoneSearchLocation(),task=Task{try await location.read()}
        try await wait{CLLocationManager.instances.last?.starts==1}
        CLLocationManager.instances.last?.send([.init(latitude:37.51234,longitude:127.01234)])
        XCTAssertEqual(PhoneWeatherLastLocation.shared.latest()?.point.latitude,37.51234)
        location.cancel();_ = try? await task.value
    }
    func testRouteStartFeedsAcceptedPassiveObservation()async throws {
        _=setup();UIApplication.shared.applicationState = .active
        let location=NavigationLocation(),task=Task{try await location.currentPoint()}
        try await wait{CLLocationManager.instances.last?.starts==1}
        CLLocationManager.instances.last?.send([.init(latitude:37.51234,longitude:127.01234)])
        _=try await task.value;XCTAssertEqual(PhoneWeatherLastLocation.shared.latest()?.point.latitude,37.51234)
    }
    func testAlreadyStartedWalkFeedsPassiveObservationWithoutExtraGPS()async throws {
        _=setup();UIApplication.shared.applicationState = .active
        let location=WalkingLocation();try location.start(onFix:{_ in},onFailure:{_ in XCTFail("walk failed")})
        let manager=try XCTUnwrap(CLLocationManager.instances.last)
        // Deliver a measured fix after the walk's wall/monotonic anchor, with
        // ordinary sensor latency rather than clock-resolution ambiguity.
        try await Task.sleep(nanoseconds:30_000_000)
        manager.send([.init(latitude:37.51234,longitude:127.01234,age:0.01)])
        XCTAssertEqual(PhoneWeatherLastLocation.shared.latest()?.point.latitude,37.51234);XCTAssertEqual(manager.starts,1)
        location.stop();XCTAssertEqual(manager.stops,1)
    }
}
