import Foundation
import TanosiCore

/// Remembers what Tanosi asked iOS to ring (name, next ring time, creation order). AlarmKit returns neither the
/// name nor when a relative alarm will next fire, so list/delete-by-name need this local record. It is only a
/// hint: the live alarm list from iOS always decides what still exists.
struct ClockLedger {
    struct Row: Codable, Equatable { let id: UUID; let label: String; let isTimer: Bool; let fireDate: Date?; let createdAt: Date }
    private static let key = "tanosi.clock.ledger.v1"
    private static let limit = 100
    static func rows(defaults: UserDefaults = .standard) -> [Row] {
        guard let data = defaults.data(forKey: key), let rows = try? JSONDecoder().decode([Row].self, from: data) else { return [] }
        return rows
    }
    static func record(_ row: Row, defaults: UserDefaults = .standard) {
        var rows = rows(defaults: defaults).filter { $0.id != row.id }
        rows.append(row)
        save(Array(rows.suffix(limit)), defaults: defaults)
    }
    /// Keep only rows whose alarm still exists in iOS.
    static func prune(keeping ids: Set<UUID>, defaults: UserDefaults = .standard) {
        let current = rows(defaults: defaults)
        let kept = current.filter { ids.contains($0.id) }
        if kept.count != current.count { save(kept, defaults: defaults) }
    }
    private static func save(_ rows: [Row], defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(rows) { defaults.set(data, forKey: key) }
    }
    /// Next time a relative HH:mm alarm rings, from `now`.
    static func nextOccurrence(hour: Int, minute: Int, after now: Date = Date()) -> Date? {
        Calendar.current.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime)
    }
}
