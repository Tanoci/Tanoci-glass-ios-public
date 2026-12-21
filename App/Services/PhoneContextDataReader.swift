@preconcurrency import Contacts
@preconcurrency import EventKit
import Foundation
import UIKit
import TanosiCore

struct PhoneContextReadSnapshot: Sendable {
    let events: [PhoneContextCalendarSample], contacts: [PhoneContextContactSample]
    let skippedSources: [String], limitedContacts: Bool
}
enum PhoneContextReadError: Error { case foregroundRequired, changed, limit, invalidDate }

/// Explicit bootstrap reader. No prompts, phone numbers, event bodies, persistence or network.
/// Apple has no STARRED value in this reader: only name-derived roles will be imported.
@MainActor enum PhoneContextDataReader {
    static func read(now: Date = Date()) async throws -> PhoneContextReadSnapshot {
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { throw PhoneContextReadError.foregroundRequired }
        guard now.timeIntervalSince1970.isFinite, (-62_135_596_800...253_402_300_799).contains(now.timeIntervalSince1970) else { throw PhoneContextReadError.invalidDate }
        let calendarAccess = EKEventStore.authorizationStatus(for: .event)
        let contactAccess = CNContactStore.authorizationStatus(for: .contacts)
        let lease = PhoneContextReadLease()
        let center = NotificationCenter.default
        let observers = [Notification.Name.EKEventStoreChanged, .CNContactStoreDidChange, UIApplication.didEnterBackgroundNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { _ in lease.invalidate() }
        }
        defer { observers.forEach(center.removeObserver) }
        let job = Task.detached(priority: .userInitiated) {
            try lease.check()
            var skipped: [String] = [], events: [PhoneContextCalendarSample] = [], contacts: [PhoneContextContactSample] = []
            if calendarAccess == .fullAccess {
                do { events = try calendar(now: now, lease: lease) }
                catch { try lease.check(); skipped.append("캘린더 읽기 실패") }
            } else { skipped.append("캘린더 권한 없음") }
            if permitsContacts(contactAccess) {
                do { contacts = try readContacts(lease: lease) }
                catch { try lease.check(); skipped.append("연락처 읽기 실패") }
            } else { skipped.append("연락처 권한 없음") }
            try lease.check()
            guard EKEventStore.authorizationStatus(for: .event) == calendarAccess,
                  CNContactStore.authorizationStatus(for: .contacts) == contactAccess else { throw PhoneContextReadError.changed }
            return PhoneContextReadSnapshot(events: events, contacts: contacts, skippedSources: skipped, limitedContacts: isLimited(contactAccess))
        }
        let result = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { lease.invalidate(); job.cancel() })
        try Task.checkCancellation(); try lease.check()
        guard UIApplication.shared.applicationState == .active else { throw PhoneContextReadError.foregroundRequired }
        guard EKEventStore.authorizationStatus(for: .event) == calendarAccess,
              CNContactStore.authorizationStatus(for: .contacts) == contactAccess else { throw PhoneContextReadError.changed }
        return result
    }

    nonisolated private static func permitsContacts(_ status: CNAuthorizationStatus) -> Bool {
        status == .authorized || isLimited(status)
    }
    nonisolated private static func isLimited(_ status: CNAuthorizationStatus) -> Bool {
        if #available(iOS 18.0, *) { return status == .limited }
        return false
    }
    nonisolated private static func calendar(now: Date, lease: PhoneContextReadLease) throws -> [PhoneContextCalendarSample] {
        try lease.check()
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw PhoneContextReadError.changed }
        let store = EKEventStore(), from = now.addingTimeInterval(-56 * 86_400), until = now.addingTimeInterval(14 * 86_400)
        let predicate = store.predicateForEvents(withStart: from, end: until, calendars: nil)
        var samples: [PhoneContextCalendarSample] = [], scanned = 0, failure: Error?
        // EventKit does not guarantee enumeration order. Keep the earliest1000 in
        // a bounded array; equal-start events retain encounter order like a stable sort.
        store.enumerateEvents(matching: predicate) { event, stop in
            do {
                try lease.check(); scanned += 1
                guard scanned <= 20_000 else { throw PhoneContextReadError.limit }
                guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw PhoneContextReadError.changed }
                guard event.status != .canceled, let title = event.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      title.utf16.count <= 4_096, let start = event.startDate, let end = event.endDate,
                      start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite, end >= start,
                      start < until, end > from else { return }
                let ms = start.timeIntervalSince1970 * 1_000
                guard ms > Double(Int64.min), ms < Double(Int64.max) else { return }
                let location = event.location.flatMap { $0.utf16.count <= 4_096 && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? $0 : nil }
                let sample = PhoneContextCalendarSample(title: title, startMS: Int64(ms), allDay: event.isAllDay, location: location)
                var low = 0, high = samples.count
                while low < high {
                    let mid = (low + high) / 2
                    if samples[mid].startMS <= sample.startMS { low = mid + 1 } else { high = mid }
                }
                if low < 1_000 { samples.insert(sample, at: low); if samples.count > 1_000 { samples.removeLast() } }
            } catch { failure = error; stop.pointee = true }
        }
        if let failure { throw failure }
        try lease.check()
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw PhoneContextReadError.changed }
        return samples
    }
    nonisolated private static func readContacts(lease: PhoneContextReadLease) throws -> [PhoneContextContactSample] {
        try lease.check()
        guard permitsContacts(CNContactStore.authorizationStatus(for: .contacts)) else { throw PhoneContextReadError.changed }
        let store = CNContactStore()
        let request = CNContactFetchRequest(keysToFetch: [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)])
        request.unifyResults = true
        var result: [PhoneContextContactSample] = [], failure: Error?, scanned = 0
        try store.enumerateContacts(with: request) { contact, stop in
            do {
                try lease.check(); scanned += 1
                guard scanned <= 10_000 else { throw PhoneContextReadError.limit }
                guard permitsContacts(CNContactStore.authorizationStatus(for: .contacts)) else { throw PhoneContextReadError.changed }
                guard let name = CNContactFormatter.string(from: contact, style: .fullName), name.utf16.count <= 500,
                      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                result.append(.init(displayName: name, starred: false))
                if result.count == 500 { stop.pointee = true }
            } catch { failure = error; stop.pointee = true }
        }
        if let failure { throw failure }
        try lease.check()
        return result
    }
}

private final class PhoneContextReadLease: @unchecked Sendable {
    private let lock = NSLock()
    private var invalid = false
    func invalidate() { lock.lock(); invalid = true; lock.unlock() }
    func check() throws {
        try Task.checkCancellation()
        lock.lock(); let changed = invalid; lock.unlock()
        if changed { throw PhoneContextReadError.changed }
    }
}
