import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class WeatherPrefetchTests: XCTestCase {
    private let date=Date(timeIntervalSince1970:1_791_345_600)
    private func point(_ latitude:Double=37.5123) throws -> WeatherCoordinate {try .init(latitude:latitude,longitude:127.0123)}
    private func brief(_ temp:Double=20) throws -> WeatherBrief {try .init(temperature:temp,apparentTemperature:temp,currentCode:0,todayMax:25,todayMin:10)}
    private func cache(_ temp:Double=20) throws -> Data {try JSONEncoder().encode(WeatherCacheEntry(brief:brief(temp),point:point(),fetchedAt:date))}
    private func wait(_ predicate:()->Bool) async throws {
        for _ in 0..<1000 {if predicate(){return};try await Task.sleep(nanoseconds:1_000_000)}
        XCTFail("operation not started");throw WeatherFailure.failed
    }
    func testPrefetchForcesProviderDespiteFreshCache() async throws {
        var data=try cache(),fetches=0
        let repo=WeatherRepository(load:{data},save:{data=$0!},fetch:{point in XCTAssertEqual(point,try self.point());fetches += 1;return try self.brief(24)},now:{self.date.addingTimeInterval(1)})
        let result=try await repo.prefetch(point());XCTAssertEqual(result,.refreshed);XCTAssertEqual(fetches,1)
        let saved=try JSONDecoder().decode(WeatherCacheEntry.self,from:data);XCTAssertEqual(saved.brief.temperature,24);XCTAssertEqual(saved.fetchedAt,date.addingTimeInterval(1))
    }
    func testPrefetchFailureNeverRefreshesTimestampOrFallsBack() async throws {
        let data=try cache();var saves=0
        let repo=WeatherRepository(load:{data},save:{_ in saves += 1},fetch:{_ in throw WeatherFailure.dns},now:{self.date.addingTimeInterval(7200)})
        do {_=try await repo.prefetch(point());XCTFail("stale fallback")}catch{XCTAssertEqual(error as? WeatherFailure,.dns)}
        XCTAssertEqual(saves,0)
    }
    func testPrefetchClearFencesLateWriteAndKeepsPhysicalOwner() async throws {
        var data:Data?=try cache(),waiter:CheckedContinuation<WeatherBrief,Never>?
        let repo=WeatherRepository(load:{data},save:{data=$0},fetch:{_ in await withCheckedContinuation{waiter=$0}},now:{self.date})
        let task=Task {try await repo.prefetch(self.point())};try await wait{waiter != nil};repo.clear()
        do {_=try await repo.prefetch(point());XCTFail("overlapping owner")}catch{XCTAssertEqual(error as? WeatherFailure,.failed)}
        waiter?.resume(returning:try brief());do {_=try await task.value;XCTFail("late write")}catch is CancellationError{}catch{XCTFail("unexpected error")}
        XCTAssertNil(data)
    }
    func testPrefetchCancellationCannotCommit() async throws {
        var data:Data?,waiter:CheckedContinuation<WeatherBrief,Never>?
        let repo=WeatherRepository(load:{data},save:{data=$0},fetch:{_ in await withCheckedContinuation{waiter=$0}},now:{self.date})
        let task=Task {try await repo.prefetch(self.point())};try await wait{waiter != nil};task.cancel();waiter?.resume(returning:try brief())
        do {_=try await task.value;XCTFail("cancelled commit")}catch is CancellationError{}catch{XCTFail("unexpected error")};XCTAssertNil(data)
    }
    func testPrefetchCannotReplaceNewForegroundCache() async throws {
        var data=try cache(),waiter:CheckedContinuation<WeatherBrief,Never>?
        let repo=WeatherRepository(load:{data},save:{data=$0!},fetch:{_ in await withCheckedContinuation{waiter=$0}},now:{self.date})
        let task=Task {try await repo.prefetch(self.point())};try await wait{waiter != nil};data=try cache(25);let newer=data
        waiter?.resume(returning:try brief(19));let result=try await task.value;XCTAssertEqual(result,.cacheChanged);XCTAssertEqual(data,newer)
    }
    func testForegroundCannotReplaceNewPrefetchCache() async throws {
        var data=try cache(),waiter:CheckedContinuation<WeatherBrief,Never>?
        let repo=WeatherRepository(load:{data},save:{data=$0!},fetch:{_ in await withCheckedContinuation{waiter=$0}},now:{self.date.addingTimeInterval(4000)})
        let task=Task {try await repo.current(self.point())};try await wait{waiter != nil};data=try cache(25);let newer=data
        waiter?.resume(returning:try brief(19));let result=try await task.value
        XCTAssertEqual(data,newer);XCTAssertEqual(result.brief.temperature,19);XCTAssertFalse(result.fromCache)
    }
    func testPrefetchExternalClearPreventsResurrection() async throws {
        var data:Data?=try cache(),waiter:CheckedContinuation<WeatherBrief,Never>?
        let repo=WeatherRepository(load:{data},save:{data=$0},fetch:{_ in await withCheckedContinuation{waiter=$0}},now:{self.date})
        let task=Task {try await repo.prefetch(self.point())};try await wait{waiter != nil};data=nil;waiter?.resume(returning:try brief())
        let result=try await task.value;XCTAssertEqual(result,.cacheChanged);XCTAssertNil(data)
    }
    func testPrefetchInvalidClockCannotPersistEntry() async throws {
        var writes=0
        let repo=WeatherRepository(load:{nil},save:{_ in writes += 1},fetch:{_ in try self.brief()},now:{Date(timeIntervalSince1970:0)})
        do {_=try await repo.prefetch(point());XCTFail("invalid date")}catch{XCTAssertEqual(error as? WeatherFailure,.format)};XCTAssertEqual(writes,0)
    }
    func testPrefetchStoresOnlyCoarsePoint() async throws {
        var data:Data?
        let repo=WeatherRepository(load:{data},save:{data=$0},fetch:{_ in try self.brief()},now:{self.date})
        _=try await repo.prefetch(point());let stored=try JSONDecoder().decode(WeatherCacheEntry.self,from:XCTUnwrap(data))
        XCTAssertEqual(stored.latitude,37.5);XCTAssertEqual(stored.longitude,127)
    }
    func testLastKnownStartsEmptyAndNeverInventsLocation() async {
        let store=WeatherLastKnownLocation();XCTAssertNil(store.latest(now:date))
    }
    func testLastKnownKeepsGrantedPrecisionAndOriginalFixTime() async throws {
        let store=WeatherLastKnownLocation();store.record(.init(point:try point(),timestamp:date),now:date)
        let value=try XCTUnwrap(store.latest(now:date));XCTAssertEqual(value.point.latitude,37.5123);XCTAssertEqual(value.point.longitude,127.0123);XCTAssertEqual(value.timestamp,date)
    }
    func testLastKnownChoosesNewestSystemOrObservedFix() async throws {
        let store=WeatherLastKnownLocation();store.record(.init(point:try point(),timestamp:date),now:date)
        let older=store.latest(system:.init(point:try point(35),timestamp:date.addingTimeInterval(-10)),now:date)
        XCTAssertEqual(older?.point.latitude,37.5123)
        let newer=store.latest(system:.init(point:try point(35),timestamp:date.addingTimeInterval(10)),now:date.addingTimeInterval(10))
        XCTAssertEqual(newer?.point.latitude,35)
    }
    func testLastKnownRejectsFutureAndInvalidTimestamps() async throws {
        for invalid in [Date(timeIntervalSince1970:0),Date(timeIntervalSince1970:Double.nan),date.addingTimeInterval(1)] {
            let store=WeatherLastKnownLocation();store.record(.init(point:try point(),timestamp:invalid),now:date);XCTAssertNil(store.latest(now:date))
        }
    }
    func testLastKnownClearAndClockRollbackCannotUseOldFix() async throws {
        let store=WeatherLastKnownLocation();store.record(.init(point:try point(),timestamp:date),now:date)
        XCTAssertNil(store.latest(now:date.addingTimeInterval(-1)));store.clear();XCTAssertNil(store.latest(now:date))
    }
    func testLastKnownDoesNotPretendOldLocationWasNewlyAcquired() async throws {
        let store=WeatherLastKnownLocation();let old=date.addingTimeInterval(-86400)
        store.record(.init(point:try point(),timestamp:old),now:date);XCTAssertEqual(store.latest(now:date)?.timestamp,old)
    }
    func testTwoRepositoryOwnersCannotOverwriteCompletedNewerFetch() async throws {
        var data:Data?,waiter:CheckedContinuation<WeatherBrief,Never>?
        let slow=WeatherRepository(load:{data},save:{data=$0},fetch:{_ in await withCheckedContinuation{waiter=$0}},now:{self.date})
        let fast=WeatherRepository(load:{data},save:{data=$0},fetch:{_ in try self.brief(25)},now:{self.date})
        let task=Task{try await slow.prefetch(self.point())};try await wait{waiter != nil}
        _=try await fast.prefetch(point());let newer=data;waiter?.resume(returning:try brief(19))
        let result=try await task.value;XCTAssertEqual(result,.cacheChanged);XCTAssertEqual(data,newer)
    }
}
