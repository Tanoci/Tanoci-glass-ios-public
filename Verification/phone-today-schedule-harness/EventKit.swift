@_exported import Foundation
public enum EKAuthorizationStatus { case notDetermined,restricted,denied,fullAccess,writeOnly }
public enum EKEntityType { case event }
public enum EKEventStatus { case none,canceled }
public enum EKSpan {case thisEvent}
public final class EKCalendar {
    public var allowsContentModifications=true
    public var calendarIdentifier:String
    public init(writable:Bool=true,id:String="default") {allowsContentModifications=writable;calendarIdentifier=id}
}
public final class EKEvent {
    public var title:String?,startDate:Date!,endDate:Date!,isAllDay=false,status=EKEventStatus.none
    public var calendar:EKCalendar?,timeZone:TimeZone?,eventIdentifier:String?
    public init(eventStore:EKEventStore) {}
    public init(_ title:String?,start:Date?,end:Date?,allDay:Bool=false,canceled:Bool=false) {
        self.title=title;startDate=start;endDate=end;isAllDay=allDay;status=canceled ? .canceled : .none
    }
}
public struct EventPredicate { let start:Date,end:Date }
@MainActor public final class EKEventStore {
    public static var access=EKAuthorizationStatus.fullAccess
    public static var requests=0,queries=0
    public static var rows:[EKEvent]=[]
    public static var requestedRange:(Date,Date)?
    public static var onRequest:(@MainActor () async throws -> Bool)?
    public static var onQuery:(@MainActor () -> Void)?
    public static var target:EKCalendar?=EKCalendar()
    public static var calendars:[EKCalendar]=[]
    public static var onCalendars:(@MainActor () -> Void)?
    public func calendars(for type:EKEntityType) -> [EKCalendar] {Self.onCalendars?();return Self.calendars}
    public static var saves=0,saved:EKEvent?,committed:Bool?
    public static var onSave:(@MainActor (EKEvent) throws -> Void)?
    public var defaultCalendarForNewEvents:EKCalendar? {Self.target}
    public func save(_ event:EKEvent,span:EKSpan,commit:Bool) throws {
        Self.saves+=1;Self.saved=event;Self.committed=commit
        if let callback=Self.onSave {try callback(event)} else {event.eventIdentifier="saved-event"}
    }
    public init() {}
    public static func reset() {access = .fullAccess;requests=0;queries=0;rows=[];requestedRange=nil;onRequest=nil;onQuery=nil;target=EKCalendar();calendars=[];onCalendars=nil;saves=0;saved=nil;committed=nil;onSave=nil}
    public static func authorizationStatus(for type:EKEntityType) -> EKAuthorizationStatus { access }
    public func requestFullAccessToEvents() async throws -> Bool {Self.requests+=1;return try await Self.onRequest?() ?? false}
    public func predicateForEvents(withStart start:Date,end:Date,calendars:[EKCalendar]?) -> EventPredicate {Self.requestedRange=(start,end);return .init(start:start,end:end)}
    public func events(matching predicate:EventPredicate) -> [EKEvent] {Self.queries+=1;Self.onQuery?();return Self.rows}
}
