import XCTest
import EventKit
import UIKit
import TanosiCore
@testable import PhoneTodayScheduleHarness

@MainActor final class PhoneTodayScheduleTests:XCTestCase {
    private func reset() { EKEventStore.reset();UIApplication.shared.applicationState = .active }
    func testGrantedReadUsesLocalDayAndDropsCancelledEvents() async throws {
        reset();let now=Date()
        EKEventStore.rows=[.init("약속",start:now,end:now.addingTimeInterval(60)),.init("취소",start:now,end:now.addingTimeInterval(60),canceled:true)]
        let reader=PhoneTodaySchedule();try await reader.prepareAccess();let value=try await reader.readToday()
        XCTAssertEqual(EKEventStore.requests,0);XCTAssertEqual(EKEventStore.queries,1);XCTAssertEqual(value.events.map(\.title),["약속"])
        let day=Calendar.current.dateInterval(of:.day,for:now)!
        XCTAssertEqual(EKEventStore.requestedRange?.0,day.start);XCTAssertEqual(EKEventStore.requestedRange?.1,day.end)
    }
    func testUndeterminedAndWriteOnlyRequestFullAccessBeforeQuery() async throws {
        for status in [EKAuthorizationStatus.notDetermined,.writeOnly] {
            reset();EKEventStore.access=status;EKEventStore.onRequest={EKEventStore.access = .fullAccess;return true}
            let reader=PhoneTodaySchedule();try await reader.prepareAccess();XCTAssertEqual(EKEventStore.queries,0)
            _=try await reader.readToday();XCTAssertEqual(EKEventStore.requests,1);XCTAssertEqual(EKEventStore.queries,1)
        }
    }
    func testDeniedAndRestrictedNeverPromptOrQuery() async throws {
        for status in [EKAuthorizationStatus.denied,.restricted] {
            reset();EKEventStore.access=status
            do {try await PhoneTodaySchedule().prepareAccess();XCTFail()} catch TodayScheduleFailure.permissionDenied {} catch {XCTFail("\(error)")}
            XCTAssertEqual(EKEventStore.requests,0);XCTAssertEqual(EKEventStore.queries,0)
        }
    }
    func testGrantedBooleanWithoutActualFullAccessIsRejected() async throws {
        reset();EKEventStore.access = .writeOnly;EKEventStore.onRequest={true}
        do {try await PhoneTodaySchedule().prepareAccess();XCTFail()} catch TodayScheduleFailure.permissionDenied {}
        XCTAssertEqual(EKEventStore.queries,0)
    }
    func testRevokedPermissionBetweenPrepareAndReadCannotQuery() async throws {
        reset();let reader=PhoneTodaySchedule();try await reader.prepareAccess();EKEventStore.access = .denied
        do {_=try await reader.readToday();XCTFail()} catch TodayScheduleFailure.permissionDenied {}
        XCTAssertEqual(EKEventStore.queries,0)
    }
    func testPermissionRevokedDuringQueryDropsPreviouslyReadEvents() async throws {
        reset();EKEventStore.onQuery={EKEventStore.access = .denied}
        do {_=try await PhoneTodaySchedule().readToday();XCTFail()} catch TodayScheduleFailure.permissionDenied {}
        XCTAssertEqual(EKEventStore.queries,1)
    }
    func testBackgroundBeforeOrAfterPermissionCannotRead() async throws {
        reset();UIApplication.shared.applicationState = .background
        do {try await PhoneTodaySchedule().prepareAccess();XCTFail()} catch TodayScheduleFailure.foregroundRequired {}
        XCTAssertEqual(EKEventStore.requests,0)
        reset();EKEventStore.access = .notDetermined;EKEventStore.onRequest={EKEventStore.access = .fullAccess;UIApplication.shared.applicationState = .background;return true}
        do {try await PhoneTodaySchedule().prepareAccess();XCTFail()} catch TodayScheduleFailure.foregroundRequired {}
        XCTAssertEqual(EKEventStore.queries,0)
    }
    func testCancelledPermissionWaitNeverQueries() async throws {
        reset();EKEventStore.access = .notDetermined
        var resume:CheckedContinuation<Bool,Never>?
        EKEventStore.onRequest={await withCheckedContinuation{resume=$0}}
        let task=Task {try await PhoneTodaySchedule().prepareAccess()}
        while resume == nil {await Task.yield()};task.cancel();EKEventStore.access = .fullAccess;resume?.resume(returning:true)
        do {try await task.value;XCTFail()} catch is CancellationError {}
        XCTAssertEqual(EKEventStore.queries,0)
    }
    func testMissingEventDatesAreFailureNotEmptyCalendar() async throws {
        reset();EKEventStore.rows=[.init("잘못된 항목",start:nil,end:Date())]
        do {_=try await PhoneTodaySchedule().readToday();XCTFail()} catch TodayScheduleFailure.unavailable {}
    }
    func testPermissionRequestExceptionIsUnavailableNotDenied() async throws {
        reset();EKEventStore.access = .notDetermined;EKEventStore.onRequest={throw VoiceFailure.network}
        do {try await PhoneTodaySchedule().prepareAccess();XCTFail()} catch TodayScheduleFailure.unavailable {}
        XCTAssertEqual(EKEventStore.queries,0)
    }
    private func eventRequest() throws -> CalendarEventRequest {
        try XCTUnwrap(CalendarEventRequest(arguments:#"{"title":"예약","date":"2026-10-08","time":"13:30","duration_minutes":"60"}"#,timeZone:TimeZone(secondsFromGMT:32400)!))
    }
    func testEventSaveCommitsOneNewEventWithConfirmedFields() async throws {
        reset();let request=try eventRequest(),outcome=try await PhoneTodaySchedule().saveEvent(request)
        XCTAssertEqual(outcome,.saved);XCTAssertEqual(EKEventStore.saves,1);XCTAssertEqual(EKEventStore.committed,true)
        let event=try XCTUnwrap(EKEventStore.saved);XCTAssertEqual(event.title,request.title);XCTAssertEqual(event.startDate,request.start)
        XCTAssertEqual(event.endDate,request.end);XCTAssertEqual(event.timeZone,request.timeZone);XCTAssertFalse(event.isAllDay)
        XCTAssertEqual(EKEventStore.queries,0)
    }
    func testEventSaveMissingOrReadOnlyDefaultCalendarDoesNotWrite() async throws {
        for target in [nil,EKCalendar(writable:false)] {
            reset();EKEventStore.target=target
            do{_=try await PhoneTodaySchedule().saveEvent(eventRequest());XCTFail()}catch TodayScheduleFailure.unavailable{}
            XCTAssertEqual(EKEventStore.saves,0)
        }
    }
    func testEventSaveRechecksPermissionBeforeMutation() async throws {
        reset();let reader=PhoneTodaySchedule();try await reader.prepareAccess();EKEventStore.access = .denied
        do{_=try await reader.saveEvent(eventRequest());XCTFail()}catch TodayScheduleFailure.permissionDenied{}
        XCTAssertEqual(EKEventStore.saves,0)
    }
    func testEventSaveRequiresForegroundBeforeMutation() async throws {
        reset();UIApplication.shared.applicationState = .background
        do{_=try await PhoneTodaySchedule().saveEvent(eventRequest());XCTFail()}catch TodayScheduleFailure.foregroundRequired{}
        XCTAssertEqual(EKEventStore.saves,0)
    }
    func testEventSaveExceptionReturnsUnknownWithoutRetry() async throws {
        reset();EKEventStore.onSave={_ in throw VoiceFailure.network}
        let outcome=try await PhoneTodaySchedule().saveEvent(eventRequest());XCTAssertEqual(outcome,.unknown);XCTAssertEqual(EKEventStore.saves,1)
    }
    func testEventSaveMissingIdentifierCannotClaimConfirmedSuccess() async throws {
        reset();EKEventStore.onSave={_ in }
        let outcome=try await PhoneTodaySchedule().saveEvent(eventRequest());XCTAssertEqual(outcome,.unknown);XCTAssertEqual(EKEventStore.saves,1)
    }
    func testEventSaveCancelledTaskDoesNotMutateCalendar() async throws {
        reset();let task=Task{try await PhoneTodaySchedule().saveEvent(eventRequest())};task.cancel()
        do{_=try await task.value;XCTFail()}catch is CancellationError{}
        XCTAssertEqual(EKEventStore.saves,0)
    }
    func testEventSaveFallbackFindsWritableCalendarWhenDefaultUnavailable() async throws {
        reset();EKEventStore.target=EKCalendar(writable:false)
        EKEventStore.calendars=[EKCalendar(writable:false,id:"a"),EKCalendar(id:"c"),EKCalendar(id:"b")]
        let outcome=try await PhoneTodaySchedule().saveEvent(eventRequest())
        XCTAssertEqual(outcome,.saved);XCTAssertEqual(EKEventStore.saved?.calendar?.calendarIdentifier,"b")
    }
    func testEventSavePermissionRevokedWhileSelectingCalendarCannotWrite() async throws {
        reset();EKEventStore.target=nil;EKEventStore.calendars=[EKCalendar()];EKEventStore.onCalendars={EKEventStore.access = .denied}
        do{_=try await PhoneTodaySchedule().saveEvent(eventRequest());XCTFail()}catch TodayScheduleFailure.permissionDenied{}
        XCTAssertEqual(EKEventStore.saves,0)
    }
}
