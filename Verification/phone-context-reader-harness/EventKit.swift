@_exported import Foundation
public enum EKAuthorizationStatus { case notDetermined, restricted, denied, fullAccess, writeOnly }
public enum EKEntityType { case event }
public enum EKEventStatus { case none, canceled }
public extension Notification.Name { static let EKEventStoreChanged = Notification.Name("EKEventStoreChanged") }
public final class EKEvent {
    public var title: String?, startDate: Date?, endDate: Date?, isAllDay: Bool, location: String?
    public var status = EKEventStatus.none
    public init(_ title: String?, start: Date, location: String? = nil, allDay: Bool = false) {
        self.title = title; startDate = start; endDate = start.addingTimeInterval(3_600); self.location = location; isAllDay = allDay
    }
    // Event notes, URLs, attendees and identifiers deliberately unavailable.
}
public struct EventPredicate { public let start: Date, end: Date }
public final class EKEventStore {
    public static var status = EKAuthorizationStatus.fullAccess, reads = 0, visited = 0
    public static var rows: [EKEvent] = [], range: EventPredicate?
    public static var onRead: (() -> Void)?, onRow: ((Int) -> Void)?
    public init() {}
    public static func authorizationStatus(for type: EKEntityType) -> EKAuthorizationStatus { status }
    public func predicateForEvents(withStart start: Date, end: Date, calendars: [String]?) -> EventPredicate {
        Self.range = .init(start: start, end: end); return Self.range!
    }
    public func enumerateEvents(matching predicate: EventPredicate, using block: @escaping (EKEvent, UnsafeMutablePointer<ObjCBool>) -> Void) {
        Self.reads += 1; Self.onRead?()
        for (index,row) in Self.rows.enumerated() {
            Self.onRow?(index); Self.visited += 1
            var stop = ObjCBool(false); block(row, &stop); if stop.boolValue { break }
        }
    }
    public static func reset() { status = .fullAccess; reads = 0; visited = 0; rows = []; range = nil; onRead = nil; onRow = nil }
}
