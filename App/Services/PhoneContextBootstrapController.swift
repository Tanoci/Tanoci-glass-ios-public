import Foundation
import Combine
import UIKit
import TanosiCore

/// Owns one physical bootstrap/delete operation through cancellation and disk commit.
/// Customer UI/answer integration must use this owner, never independent store instances.
@MainActor final class PhoneContextBootstrapController: ObservableObject {
    struct Dependencies {
        let prepare: @MainActor () async throws -> Void
        let read: @MainActor (Date) async throws -> PhoneContextReadSnapshot
        let count: @MainActor () async throws -> Int
        let apply: @MainActor ([PhoneContextRelationPlan], Int64) async throws -> Int
        let clear: @MainActor () async throws -> Void
        let available: @MainActor () -> Bool
        let now: @MainActor () -> Date
        let timeZone: @MainActor () -> TimeZone
    }
    enum Phase: Equatable { case idle, checking, permissions, reading, saving, deleting, stopping }
    struct Summary: Equatable {
        let calendarEvents: Int, contacts: Int, written: Int, skipped: [String], limitedContacts: Bool
    }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var activeRelationCount: Int?
    @Published private(set) var summary: Summary?
    @Published private(set) var message: String?
    var busy: Bool { task != nil }
    private let dependencies: Dependencies, timeoutNanoseconds: UInt64
    private var generation = UUID(), physical: UUID?
    private var task: Task<Void, Never>?, deadline: Task<Void, Never>?

    init(dependencies: Dependencies, timeoutNanoseconds: UInt64 = 45_000_000_000) {
        self.dependencies = dependencies; self.timeoutNanoseconds = timeoutNanoseconds
    }
    static func live() throws -> PhoneContextBootstrapController {
        let store = try PhoneContextCrypto.makeStore()
        return .init(dependencies: .init(prepare: {
            // Both permissions are optional. Denied sources are skipped by the reader.
            do { try await PhoneTodaySchedule().prepareAccess() }
            catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
            try await waitForForeground()
            do { try await PhoneContactSearch.prepareAccess() }
            catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
            try await waitForForeground()
        }, read: { try await PhoneContextDataReader.read(now: $0) }, count: { try await store.activeCount() },
            apply: { try await store.apply($0, nowMS: $1) }, clear: { try await store.clear() },
            available: { UIApplication.shared.applicationState == .active }, now: { Date() }, timeZone: { .current }))
    }
    func refresh() { run(.checking) { owner in
        let count = try await owner.dependencies.count(); try owner.ensure()
        owner.activeRelationCount = count
    } }
    func start() { run(.permissions) { owner in
        try await owner.dependencies.prepare(); try owner.ensure()
        owner.phase = .reading
        let date = owner.dependencies.now(), zone = owner.dependencies.timeZone()
        let milliseconds = date.timeIntervalSince1970 * 1_000
        guard milliseconds.isFinite, milliseconds > Double(Int64.min), milliseconds < Double(Int64.max) else { throw PhoneContextReadError.invalidDate }
        let nowMS = Int64(milliseconds), input = try await owner.dependencies.read(date)
        try owner.ensure()
        let derivation = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return PhoneContextDerivation.derive(events: input.events, contacts: input.contacts, nowMS: nowMS, timeZone: zone)
        }
        let derived = try await withTaskCancellationHandler(operation: { try await derivation.value }, onCancel: { derivation.cancel() })
        try owner.ensure(); owner.phase = .saving
        let written = try await owner.dependencies.apply(derived.plans, nowMS)
        try owner.ensure()
        // A failed count after commit must not say that nothing was stored.
        owner.summary = .init(calendarEvents: derived.calendarEventsScanned, contacts: derived.contactsScanned,
            written: written, skipped: input.skippedSources, limitedContacts: input.limitedContacts)
        do { let count = try await owner.dependencies.count(); try owner.ensure(); owner.activeRelationCount = count }
        catch { try owner.ensure(); owner.activeRelationCount = nil; owner.message = "맞춤 정보 저장 후 개수를 확인하지 못했어요. 새로 확인해 주세요." }
    } }
    func clear() { run(.deleting) { owner in
        try await owner.dependencies.clear(); try owner.ensure()
        owner.activeRelationCount = 0; owner.summary = nil; owner.message = "일정·연락처에서 만든 맞춤 정보를 삭제했어요."
    } }
    func cancel() {
        guard task != nil else { return }
        generation = UUID(); task?.cancel(); deadline?.cancel(); deadline = nil; phase = .stopping
    }
    private func run(_ initial: Phase, work: @escaping @MainActor (PhoneContextBootstrapController) async throws -> Void) {
        guard !busy, dependencies.available() else { return }
        let token = UUID(); generation = token; physical = token; phase = initial; message = nil
        task = Task { [self] in
            defer {
                if physical == token { deadline?.cancel(); deadline = nil; task = nil; physical = nil; phase = .idle }
            }
            do { try ensure(); try await work(self) }
            catch is CancellationError {}
            catch {
                if generation == token {
                    activeRelationCount = nil
                    message = phase == .saving ? "맞춤 정보 저장 결과를 확인하지 못했어요. 새로 확인해 주세요." : initial == .deleting ? "맞춤 정보를 삭제하지 못했어요." : initial == .checking ? "맞춤 정보를 읽지 못했어요." : "맞춤 정보를 만들지 못했어요. 권한과 저장 공간을 확인해 주세요."
                }
            }
        }
        deadline = Task { [weak self, timeoutNanoseconds] in
            do { try await Task.sleep(nanoseconds: timeoutNanoseconds) } catch { return }
            guard let self, self.physical == token, self.generation == token else { return }
            self.cancel(); self.message = "처리가 오래 걸려 중단했어요. 진행 중인 권한 창이나 저장 작업이 끝나면 다시 확인할 수 있어요."
        }
    }
    private func ensure() throws {
        try Task.checkCancellation()
        guard physical == generation, dependencies.available() else { throw CancellationError() }
    }
    private static func waitForForeground() async throws {
        for _ in 0..<60 {
            try Task.checkCancellation()
            if UIApplication.shared.applicationState != .inactive { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { throw PhoneContextReadError.foregroundRequired }
    }
}
