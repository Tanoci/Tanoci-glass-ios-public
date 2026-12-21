import EventKit
import UIKit
import TanosiCore

/// EventKit object stays on MainActor; no event objects cross executors.
@MainActor final class PhoneTodaySchedule {
    private let store=EKEventStore()
    /// TANOCI AI reads and writes only while the app is on screen. Claude's copy also works in the background
    /// (asking for calendar permission still needs the app on screen).
    private let foregroundOnly: Bool
    init(foregroundOnly: Bool = true) { self.foregroundOnly = foregroundOnly }
    private var canRun: Bool { !foregroundOnly || UIApplication.shared.applicationState == .active }
    func prepareAccess() async throws {
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { throw TodayScheduleFailure.foregroundRequired }
        let status=EKEventStore.authorizationStatus(for:.event)
        if status == .notDetermined || status == .writeOnly {
            let granted:Bool
            do { granted=try await store.requestFullAccessToEvents() }
            catch { try Task.checkCancellation();throw TodayScheduleFailure.unavailable }
            try Task.checkCancellation()
            guard granted else { throw TodayScheduleFailure.permissionDenied }
            // Permission dismissal can still be inactive. Never display the
            // private-data confirmation over another system alert or background.
            for _ in 0..<40 {
                if UIApplication.shared.applicationState != .inactive { break }
                try await Task.sleep(nanoseconds:50_000_000)
            }
        }
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { throw TodayScheduleFailure.foregroundRequired }
        guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else { throw TodayScheduleFailure.permissionDenied }
    }
    func readToday() async throws -> TodayScheduleSnapshot {
        try Task.checkCancellation()
        guard canRun else { throw TodayScheduleFailure.foregroundRequired }
        guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else { throw TodayScheduleFailure.permissionDenied }
        let calendar=Calendar.current,now=Date()
        guard let day=calendar.dateInterval(of:.day,for:now) else { throw TodayScheduleFailure.unavailable }
        let predicate=store.predicateForEvents(withStart:day.start,end:day.end,calendars:nil)
        let events=store.events(matching:predicate).filter{$0.status != .canceled}
        try Task.checkCancellation()
        guard canRun else { throw TodayScheduleFailure.foregroundRequired }
        guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else { throw TodayScheduleFailure.permissionDenied }
        guard events.count<=10_000 else { throw TodayScheduleFailure.unavailable }
        let rows=try events.map { event -> TodayScheduleEvent in
            guard let start=event.startDate,let end=event.endDate else { throw TodayScheduleFailure.unavailable }
            return .init(title:event.title ?? "제목 없는 일정",start:start,end:end,allDay:event.isAllDay)
        }
        return try TodayScheduleSnapshot(events:rows,now:now,calendar:calendar)
    }
    func saveEvent(_ request:CalendarEventRequest) async throws -> CalendarEventSaveOutcome {
        try Task.checkCancellation()
        guard canRun else {throw TodayScheduleFailure.foregroundRequired}
        guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else {throw TodayScheduleFailure.permissionDenied}
        var target=store.defaultCalendarForNewEvents
        if target?.allowsContentModifications != true {
            target=store.calendars(for:.event).filter(\.allowsContentModifications)
                .sorted{$0.calendarIdentifier<$1.calendarIdentifier}.first
        }
        guard let calendar=target,calendar.allowsContentModifications else {throw TodayScheduleFailure.unavailable}
        let event=EKEvent(eventStore:store)
        event.calendar=calendar;event.title=request.title;event.startDate=request.start;event.endDate=request.end
        event.timeZone=request.timeZone;event.isAllDay=false
        try Task.checkCancellation()
        guard canRun else {throw TodayScheduleFailure.foregroundRequired}
        guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else {throw TodayScheduleFailure.permissionDenied}
        // One committed save only. An uncertain receipt never triggers a retry.
        do {try store.save(event,span:.thisEvent,commit:true)} catch {return .unknown}
        guard let id=event.eventIdentifier,!id.isEmpty else {return .unknown}
        return .saved
    }
}
