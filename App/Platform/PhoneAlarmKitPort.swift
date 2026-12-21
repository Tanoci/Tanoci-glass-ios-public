import Foundation
import UIKit
import SwiftUI
import TanosiCore
#if canImport(AlarmKit)
import AlarmKit
#endif

struct PhoneClockEntry: Identifiable { let id: UUID; let title: String; let state: String }
@MainActor final class PhoneAlarmKitPort: PhoneClockPort {
    /// The in-app assistants schedule only while the app is on screen. Claude's requests arrive while the user is in
    /// the Claude app, so its copy schedules and manages alarms in the background too (permission is still asked in the app).
    private let foregroundOnly: Bool
    init(foregroundOnly: Bool = true) { self.foregroundOnly = foregroundOnly }
    private var canRun: Bool { !foregroundOnly || UIApplication.shared.applicationState == .active }
    var supported: Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }
    var authorization: PhoneClockAuthorization {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            switch AlarmManager.shared.authorizationState {
            case .authorized: return .authorized
            case .notDetermined: return .notDetermined
            case .denied: return .denied
            @unknown default: return .denied
            }
        }
        #endif
        return .denied
    }
    func requestAuthorization() async throws {
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { throw ClockFailure.unavailable }
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            _ = try await AlarmManager.shared.requestAuthorization(); try Task.checkCancellation(); return
        }
        #endif
        throw ClockFailure.unsupported
    }
    func schedule(id: UUID, request: ClockRequest) async throws -> PhoneClockReceipt {
        try Task.checkCancellation()
        guard supported else { throw ClockFailure.unsupported }
        guard canRun else { throw ClockFailure.unavailable }
        guard authorization == .authorized else { throw ClockFailure.permissionDenied }
        // "오늘/내일/모레" alarms need a concrete future date; reject a past time before any OS write.
        if request.dayOffset != nil, Self.fixedDate(request) == nil { throw ClockFailure.pastTime }
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) { return await commit(id:id,request:request) }
        #endif
        throw ClockFailure.unsupported
    }
    func entries() throws -> [PhoneClockEntry] {
        try managementAccess()
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            return try AlarmManager.shared.alarms.map { alarm in
                let title: String
                if let schedule = alarm.schedule {
                    switch schedule {
                    case .relative(let time): title = String(format:"%02d:%02d 타노시 알람",time.time.hour,time.time.minute)
                    case .fixed(let date): title = date.formatted(date:.abbreviated,time:.shortened) + " 타노시 알람"
                    @unknown default: title = "타노시 알람"
                    }
                } else if let duration = alarm.countdownDuration?.preAlert, duration.isFinite, (1...86_400).contains(duration) {
                    title = "\(Int(duration))초 타노시 타이머"
                } else { title = "타노시 타이머" }
                let state: String
                switch alarm.state {
                case .scheduled: state = "예약됨"
                case .countdown: state = "진행 중 · 남은 시간은 잠금화면에서 확인"
                case .paused: state = "일시정지"
                case .alerting: state = "알림 중"
                @unknown default: state = "상태 확인 필요"
                }
                return .init(id:alarm.id,title:title,state:state)
            }.sorted { $0.id.uuidString < $1.id.uuidString }
        }
        #endif
        throw ClockFailure.unsupported
    }
    /// Structured view of the app-owned alarms for the AI chat (list / delete). Names and ring times come from
    /// the local ledger when present; alarms the ledger does not know are still listed with iOS's own schedule.
    func summaries() throws -> [ClockEntrySummary] {
        try managementAccess()
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            let alarms = try AlarmManager.shared.alarms
            let rows = Dictionary(ClockLedger.rows().map { ($0.id,$0) },uniquingKeysWith:{ _,new in new })
            ClockLedger.prune(keeping:Set(alarms.map(\.id)))
            return alarms.map { alarm in
                let isTimer = alarm.schedule == nil
                var fire: Date? = rows[alarm.id]?.fireDate
                if let schedule = alarm.schedule {
                    switch schedule {
                    case .fixed(let date): fire = date
                    case .relative(let time): if fire == nil || fire! < Date() { fire = ClockLedger.nextOccurrence(hour:time.time.hour,minute:time.time.minute) }
                    @unknown default: break
                    }
                }
                return ClockEntrySummary(id:alarm.id,label:rows[alarm.id]?.label ?? (isTimer ? "타노시 타이머" : "타노시 알람"),
                                         kind:isTimer ? .timer : .alarm,fireDate:fire,createdAt:rows[alarm.id]?.createdAt)
            }
        }
        #endif
        throw ClockFailure.unsupported
    }
    /// Cancels exactly these IDs once each and returns the ones iOS no longer lists.
    func cancelOwned(ids: [UUID]) throws -> Set<UUID> {
        var gone = Set<UUID>()
        for id in ids { if try cancelOwned(id:id) { gone.insert(id) } }
        return gone
    }
    /// The OS list is scoped to this app. Recheck before cancelling exactly the
    /// selected ID, then distinguish disappearance from mere request delivery.
    func cancelOwned(id: UUID) throws -> Bool {
        try managementAccess()
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            guard try AlarmManager.shared.alarms.contains(where:{$0.id == id}) else { return true }
            try AlarmManager.shared.cancel(id:id)
            return try !AlarmManager.shared.alarms.contains(where:{$0.id == id})
        }
        #endif
        throw ClockFailure.unsupported
    }
    /// Local calendar date for a day-offset alarm, or nil if it is not at least a few seconds in the future.
    nonisolated static func fixedDate(_ request: ClockRequest, now: Date = Date()) -> Date? {
        guard let offset = request.dayOffset, let hour = request.hour, let minute = request.minute else { return nil }
        let calendar = Calendar.current
        guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)),
              let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
              date > now.addingTimeInterval(5) else { return nil }
        return date
    }
    private func managementAccess() throws {
        guard supported else { throw ClockFailure.unsupported }
        guard canRun else { throw ClockFailure.unavailable }
        guard authorization == .authorized else { throw ClockFailure.permissionDenied }
    }
    #if canImport(AlarmKit)
    @available(iOS 26.0, *)
    private func commit(id: UUID, request: ClockRequest) async -> PhoneClockReceipt {
        let title = LocalizedStringResource(stringLiteral:request.label)
        let stop = AlarmButton(text:"종료",textColor:.white,systemImageName:"stop.fill")
        let alert = AlarmPresentation.Alert(title:title,stopButton:stop)
        let presentation: AlarmPresentation
        let duration: Alarm.CountdownDuration?, schedule: Alarm.Schedule?
        var expectedFixed: Date?
        if let seconds = request.seconds {
            duration = .init(preAlert:TimeInterval(seconds),postAlert:nil); schedule = nil
            presentation = .init(alert:alert,
                countdown:.init(title:title,pauseButton:.init(text:"일시정지",textColor:.white,systemImageName:"pause.fill")),
                paused:.init(title:"일시정지",resumeButton:.init(text:"계속",textColor:.white,systemImageName:"play.fill")))
        } else {
            duration = nil
            if request.dayOffset != nil {
                guard let date = Self.fixedDate(request) else { return .init(id:id,matchesRequest:false) }
                schedule = .fixed(date); expectedFixed = date
            } else {
                schedule = .relative(.init(time:.init(hour:request.hour!,minute:request.minute!),repeats:.never))
            }
            presentation = .init(alert:alert)
        }
        let attributes = AlarmAttributes(presentation:presentation,metadata:TanosiAlarmMetadata(title:request.label),tintColor:TanosiAlarmMetadata.tint)
        let configuration = AlarmManager.AlarmConfiguration(countdownDuration:duration,schedule:schedule,attributes:attributes)
        // No await occurs between this last admission and the OS call. Once it
        // has entered schedule, an error can no longer prove absence of a commit.
        guard !Task.isCancelled, canRun, authorization == .authorized else {
            return .init(id:id,matchesRequest:false)
        }
        do {
            let alarm = try await AlarmManager.shared.schedule(id:id,configuration:configuration)
            let matches: Bool
            if let seconds = request.seconds {
                matches = alarm.schedule == nil && alarm.countdownDuration?.preAlert == TimeInterval(seconds)
                    && alarm.countdownDuration?.postAlert == nil
            } else if request.dayOffset != nil {
                if let actual = alarm.schedule, case .fixed(let date) = actual, let expected = expectedFixed {
                    matches = abs(date.timeIntervalSince(expected)) < 1 && alarm.countdownDuration == nil
                } else { matches = false }
            } else if let actual = alarm.schedule, case .relative(let relative) = actual, case .never = relative.repeats {
                matches = relative.time.hour == request.hour && relative.time.minute == request.minute && alarm.countdownDuration == nil
            } else { matches = false }
            if matches {
                let fire: Date?
                if let seconds = request.seconds { fire = Date().addingTimeInterval(TimeInterval(seconds)) }
                else if let expectedFixed { fire = expectedFixed }
                else { fire = ClockLedger.nextOccurrence(hour:request.hour ?? 0,minute:request.minute ?? 0) }
                ClockLedger.record(.init(id:alarm.id,label:request.label,isTimer:request.seconds != nil,fireDate:fire,createdAt:Date()))
            }
            switch alarm.state {
            case .scheduled, .countdown, .alerting: return .init(id:alarm.id,matchesRequest:matches)
            case .paused: return .init(id:alarm.id,matchesRequest:false)
            @unknown default: return .init(id:alarm.id,matchesRequest:false)
            }
        } catch { return .init(id:id,matchesRequest:false) }
    }
    #endif
}
