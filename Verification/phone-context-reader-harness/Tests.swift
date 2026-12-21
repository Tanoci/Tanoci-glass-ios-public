import XCTest
import Contacts
import EventKit
import UIKit
@testable import PhoneContextReaderHarness

@MainActor final class PhoneContextReaderTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_785_121_200)
    func reset() { CNContactStore.reset(); EKEventStore.reset(); UIApplication.shared.applicationState = .active }
    func rejected(_ work: () async throws -> Void) async {
        do { try await work(); XCTFail("Stale/private read accepted") } catch {}
    }
    func testDeniedSourcesNeverFetchOrPrompt() async throws {
        reset(); EKEventStore.status = .denied; CNContactStore.status = .denied
        let result = try await PhoneContextDataReader.read(now: now)
        XCTAssertTrue(result.events.isEmpty); XCTAssertTrue(result.contacts.isEmpty)
        XCTAssertEqual(result.skippedSources, ["캘린더 권한 없음","연락처 권한 없음"])
        XCTAssertEqual(EKEventStore.reads, 0); XCTAssertEqual(CNContactStore.reads, 0)
    }
    func testReadUses56DayPast14DayFutureAndOnlyMinimalFields() async throws {
        reset(); EKEventStore.rows = [.init("모임", start: now, location: "판교")]; CNContactStore.rows = [.init("엄마")]
        let result = try await PhoneContextDataReader.read(now: now)
        XCTAssertEqual(EKEventStore.range?.start, now.addingTimeInterval(-56 * 86400))
        XCTAssertEqual(EKEventStore.range?.end, now.addingTimeInterval(14 * 86400))
        XCTAssertEqual(result.events.first?.location, "판교"); XCTAssertEqual(result.contacts.first?.displayName, "엄마")
        XCTAssertEqual(CNContactStore.request?.keys.compactMap { $0 as? String }, ["name-only"])
        XCTAssertEqual(CNContactStore.request?.unifyResults, true); XCTAssertEqual(result.contacts.first?.starred, false)
    }
    func testUnsortedCalendarKeepsEarliest1000RatherThanFirst1000() async throws {
        reset(); EKEventStore.rows = (0..<1005).reversed().map { .init("일정\($0)", start: now.addingTimeInterval(Double($0))) }
        let result = try await PhoneContextDataReader.read(now: now)
        XCTAssertEqual(result.events.count, 1000); XCTAssertEqual(result.events.first?.title, "일정0"); XCTAssertEqual(result.events.last?.title, "일정999")
        XCTAssertEqual(EKEventStore.visited, 1005)
    }
    func testContactEnumerationStopsAt500AcceptedNames() async throws {
        reset(); CNContactStore.rows = (0..<510).map { .init("이름\($0)") }
        let result = try await PhoneContextDataReader.read(now: now)
        XCTAssertEqual(result.contacts.count, 500); XCTAssertEqual(CNContactStore.visited, 500)
        XCTAssertFalse(result.contacts.contains { $0.starred })
    }
    func testLimitedContactsAreMarkedWithoutFullAccessClaim() async throws {
        reset(); CNContactStore.status = .limited; CNContactStore.rows = [.init("엄마")]
        let result = try await PhoneContextDataReader.read(now: now)
        XCTAssertTrue(result.limitedContacts); XCTAssertEqual(result.contacts.count, 1)
    }
    func testCanceledAndOutOfWindowEventsDoNotEnterSamples() async throws {
        reset(); let canceled = EKEvent("취소", start: now); canceled.status = .canceled
        let invalid = EKEvent("역전", start: now); invalid.endDate = now.addingTimeInterval(-1)
        EKEventStore.rows = [canceled,invalid,.init("과거",start:now.addingTimeInterval(-60*86400)),.init("미래",start:now.addingTimeInterval(15*86400)),.init("정상",start:now)]
        let result = try await PhoneContextDataReader.read(now: now)
        XCTAssertEqual(result.events.map(\.title), ["정상"])
    }
    func testBlankAndOversizeFieldsAreExcluded() async throws {
        reset(); EKEventStore.rows = [.init(" ",start:now),.init(String(repeating:"가",count:4097),start:now),.init("정상",start:now,location:String(repeating:"장",count:4097))]
        CNContactStore.rows = [.init(nil),.init(" \n"),.init(String(repeating:"가",count:501)),.init("엄마")]
        let result = try await PhoneContextDataReader.read(now:now)
        XCTAssertEqual(result.events.count,1);XCTAssertNil(result.events[0].location);XCTAssertEqual(result.contacts.map(\.displayName),["엄마"])
    }
    func testCalendarChangeInvalidatesEntireSnapshot() async {
        reset(); EKEventStore.onRead = { NotificationCenter.default.post(name:.EKEventStoreChanged,object:nil) }
        await rejected { _ = try await PhoneContextDataReader.read(now:self.now) }
        XCTAssertEqual(CNContactStore.reads,0)
    }
    func testContactsChangeInvalidatesEntireSnapshot() async {
        reset(); CNContactStore.onRead = { NotificationCenter.default.post(name:.CNContactStoreDidChange,object:nil) }
        await rejected { _ = try await PhoneContextDataReader.read(now:self.now) }
    }
    func testCalendarRevocationBeforeEnumerationCompletesIsRejected() async {
        reset(); EKEventStore.rows = [.init("일정",start:now)];EKEventStore.onRow = { _ in EKEventStore.status = .denied }
        await rejected { _ = try await PhoneContextDataReader.read(now:self.now) }
    }
    func testContactRevocationBeforeReturnIsRejected() async {
        reset(); CNContactStore.rows = [.init("엄마")];CNContactStore.onRow = { _ in CNContactStore.status = .denied }
        await rejected { _ = try await PhoneContextDataReader.read(now:self.now) }
    }
    func testBackgroundCannotStartRead() async {
        reset(); UIApplication.shared.applicationState = .background
        await rejected { _ = try await PhoneContextDataReader.read(now:self.now) }
        XCTAssertEqual(EKEventStore.reads,0);XCTAssertEqual(CNContactStore.reads,0)
    }
    func testBackgroundNotificationDuringReadInvalidatesLease() async {
        reset(); EKEventStore.onRead = { NotificationCenter.default.post(name:UIApplication.didEnterBackgroundNotification,object:nil) }
        await rejected { _ = try await PhoneContextDataReader.read(now:self.now) }
    }
    func testPreCancelledTaskCannotRead() async {
        reset(); let date = now
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await PhoneContextDataReader.read(now:date) }
        await rejected { _ = try await task.value };XCTAssertEqual(EKEventStore.reads,0);XCTAssertEqual(CNContactStore.reads,0)
    }
    func testContactIOFailureKeepsSuccessfulCalendarAndGenericReason() async throws {
        reset();EKEventStore.rows = [.init("일정",start:now)]
        CNContactStore.onRead = { throw NSError(domain:"private-address-book",code:1) }
        let result = try await PhoneContextDataReader.read(now:now)
        XCTAssertEqual(result.events.count,1);XCTAssertTrue(result.contacts.isEmpty);XCTAssertEqual(result.skippedSources,["연락처 읽기 실패"])
    }
    func testExcessiveEventEnumerationStopsAndDropsPartialCalendar() async throws {
        reset(); let row = EKEvent("일정",start:now);EKEventStore.rows = Array(repeating:row,count:20005)
        let result = try await PhoneContextDataReader.read(now:now)
        XCTAssertEqual(EKEventStore.visited,20001);XCTAssertTrue(result.events.isEmpty);XCTAssertEqual(result.skippedSources,["캘린더 읽기 실패"])
    }
    func testExcessiveBlankContactsStopWithoutPartialImport() async throws {
        reset();CNContactStore.rows = Array(repeating:.init(""),count:10005)
        let result = try await PhoneContextDataReader.read(now:now)
        XCTAssertEqual(CNContactStore.visited,10001);XCTAssertTrue(result.contacts.isEmpty);XCTAssertEqual(result.skippedSources,["연락처 읽기 실패"])
    }
    func testInvalidClockCannotRead() async {
        reset();await rejected { _ = try await PhoneContextDataReader.read(now:Date(timeIntervalSince1970:.infinity)) }
        XCTAssertEqual(EKEventStore.reads,0);XCTAssertEqual(CNContactStore.reads,0)
    }
    func testWriteOnlyCalendarAndUndecidedContactsAreSkipped() async throws {
        reset();EKEventStore.status = .writeOnly;CNContactStore.status = .notDetermined
        let result = try await PhoneContextDataReader.read(now:now)
        XCTAssertEqual(result.skippedSources.count,2);XCTAssertEqual(EKEventStore.reads,0);XCTAssertEqual(CNContactStore.reads,0)
    }
    func testEqualEventTimesPreserveEncounterOrder() async throws {
        reset();EKEventStore.rows = [.init("두번째",start:now),.init("첫번째",start:now),.init("세번째",start:now)]
        let result = try await PhoneContextDataReader.read(now:now)
        XCTAssertEqual(result.events.map(\.title),["두번째","첫번째","세번째"])
    }
    func testCancellationDuringNativeEnumerationDropsSnapshot() async {
        reset(); let entered = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0), date = now
        EKEventStore.rows = [.init("일정",start:now)]
        EKEventStore.onRow = { _ in entered.signal(); _ = release.wait(timeout:.now()+3) }
        let task = Task { try await PhoneContextDataReader.read(now:date) }
        let arrived = await Task.detached { entered.wait(timeout:.now()+3) == .success }.value
        XCTAssertTrue(arrived); task.cancel(); release.signal()
        await rejected { _ = try await task.value }; XCTAssertEqual(CNContactStore.reads,0)
    }
    func testBackgroundStateRecheckedAfterWorkerEvenWithoutNotification() async {
        reset(); let entered = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0), date = now
        CNContactStore.rows = [.init("엄마")]
        CNContactStore.onRead = { entered.signal(); _ = release.wait(timeout:.now()+3) }
        let task = Task { try await PhoneContextDataReader.read(now:date) }
        let arrived = await Task.detached { entered.wait(timeout:.now()+3) == .success }.value
        XCTAssertTrue(arrived); UIApplication.shared.applicationState = .background; release.signal()
        await rejected { _ = try await task.value }
    }
}
