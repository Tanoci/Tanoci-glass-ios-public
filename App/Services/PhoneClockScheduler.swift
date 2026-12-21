import Foundation
import TanosiCore

enum PhoneClockAuthorization: Sendable { case notDetermined, authorized, denied }
struct PhoneClockReceipt: Sendable { let id: UUID; let matchesRequest: Bool }
@MainActor protocol PhoneClockPort: AnyObject {
    var supported: Bool { get }
    var authorization: PhoneClockAuthorization { get }
    func requestAuthorization() async throws
    /// ClockFailure is reserved for rejection BEFORE an OS write. Errors after
    /// entering the write must remain an uncertain outcome, never "not saved".
    func schedule(id: UUID, request: ClockRequest) async throws -> PhoneClockReceipt
}

/// Owns authorization and one physical OS commit through retirement. Cancelling
/// a conversation invalidates its receipt; it does not undo an accepted alarm.
@MainActor final class PhoneClockScheduler {
    private let port: any PhoneClockPort, available: @MainActor () -> Bool
    private var owner: UUID?, generation = UUID(), cancelJob: (() -> Void)?
    var isBusy: Bool { owner != nil }
    init(port: any PhoneClockPort, available: @escaping @MainActor () -> Bool) { self.port = port; self.available = available }
    func cancel() { generation = UUID(); cancelJob?() }
    func prepareAccess() async throws {
        try await own { ticket in
            try self.current(ticket); try self.preflight(requirePermission:false)
            if self.port.authorization == .notDetermined { try await self.port.requestAuthorization() }
            try self.current(ticket); try self.preflight(requirePermission:true)
        }
    }
    func schedule(_ request: ClockRequest) async throws -> ClockScheduleOutcome {
        try await own { ticket in
            try self.current(ticket); try self.preflight(requirePermission:true)
            let id = UUID(), receipt: PhoneClockReceipt
            do { receipt = try await self.port.schedule(id:id,request:request) }
            catch is CancellationError { throw CancellationError() }
            catch let rejection as ClockFailure { try self.current(ticket); throw rejection }
            catch { try self.current(ticket); return .unknown }
            try self.current(ticket)
            guard self.port.authorization == .authorized, receipt.id == id, receipt.matchesRequest else { return .unknown }
            return .scheduled
        }
    }
    private func preflight(requirePermission: Bool) throws {
        guard port.supported else { throw ClockFailure.unsupported }
        guard available() else { throw ClockFailure.unavailable }
        guard port.authorization != .denied, !requirePermission || port.authorization == .authorized else { throw ClockFailure.permissionDenied }
    }
    private func current(_ ticket: UUID) throws {
        try Task.checkCancellation(); guard generation == ticket, available() else { throw CancellationError() }
    }
    private func own<T: Sendable>(_ action: @escaping @MainActor (UUID) async throws -> T) async throws -> T {
        try Task.checkCancellation(); guard owner == nil else { throw ClockFailure.busy }
        let id = UUID(), ticket = generation; owner = id
        let task = Task { try await action(ticket) }; cancelJob = { task.cancel() }
        defer { if owner == id { owner = nil; cancelJob = nil } }
        return try await withTaskCancellationHandler { let result = try await task.value; try current(ticket); return result } onCancel: { task.cancel() }
    }
}
