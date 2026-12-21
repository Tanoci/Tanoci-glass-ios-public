import Foundation

public protocol CapturePhotosWriting: Sendable {
    func canSaveWithoutPrompt() async -> Bool
    /// CancellationError and denied/invalidPhoto/failed mean no asset committed.
    /// Once submitted, await the real Photos receipt even after cancellation.
    func saveCapture(_ capture: ImportedCapture, file: URL, allowAuthorizationPrompt: Bool) async throws -> PhotoExportReceipt
    /// Read-only, positive reconciliation. A nil result never means no asset was
    /// committed and must never authorize another submission of a pending item.
    func recoverReceipt(for capture: ImportedCapture) async throws -> PhotoExportReceipt?
}
public extension CapturePhotosWriting {
    func recoverReceipt(for capture: ImportedCapture) async throws -> PhotoExportReceipt? { nil }
}
public struct CaptureExportReport: Equatable, Sendable {
    public let saved: Int
    public let waiting: Int
    public let uncertain: Int
    public let failed: Int
    public let authorizationRequired: Bool
    public let cancelled: Bool
    public var message: String {
        var result = "폰 갤러리 저장 \(saved)개"
        if waiting > 0 { result += " · 저장 대기 \(waiting)개" }
        if failed > 0 { result += " · 저장 실패 \(failed)개" }
        if uncertain > 0 { result += " · 저장 확인 필요 \(uncertain)개" }
        if authorizationRequired { result += "\n" + PhotoExportFailure.denied.message }
        return result
    }
}
/// One instance per original store in the app process, shared by foreground and
/// BGProcessing launches. Per-file pending receipts also survive process death.
public actor CaptureExportCoordinator {
    public enum Mode: Sendable { case userInitiated, automatic }
    private let store: ImportedCaptureStore
    private let writer: any CapturePhotosWriting
    private var running = false
    public init(store: ImportedCaptureStore, writer: any CapturePhotosWriting) { self.store = store; self.writer = writer }
public func run(mode: Mode, selectedIDs: Set<UUID>? = nil) async throws -> CaptureExportReport {
        guard !running else { throw PhotoExportFailure.busy }
        running = true; defer { running = false }
        try await store.prepareForBackgroundExport()
        let rows = try await store.load()
        if mode == .automatic, !rows.contains(where: \.canAutomaticallyExport) {
            return try await report()
        }
        if mode == .automatic, !(await writer.canSaveWithoutPrompt()) {
            return try await report(authorizationRequired: true)
        }
        var needsPermission = false
        for capture in rows where capture.format.exportableToPhotos && (selectedIDs?.contains(capture.id) ?? true) {
            if Task.isCancelled { break }
            if capture.exportState == .saved { continue }
            if capture.exportState == .pending {
                // Only an explicit foreground check scans Photos. Background
                // launches neither prompt nor turn missing evidence into retry.
                if mode == .userInitiated, let attempt = capture.exportAttempt {
                    do {
                        if let receipt = try await writer.recoverReceipt(for: capture) {
                            try await store.finishExport(id: capture.id, attempt: attempt, outcome: .saved(receipt.localIdentifier))
                        }
                    } catch is CancellationError { break }
                    catch { /* Failed lookup/journal write leaves durable uncertainty. */ }
                }
                continue
            }
            if mode == .automatic && !capture.canAutomaticallyExport { continue }
            let file: URL
            let attempt: UUID
            do {
                file = try await store.file(id: capture.id)
                guard let value = try await store.beginExport(id: capture.id, resetRetryBudget: mode == .userInitiated) else { continue }
                attempt = value
            } catch is CancellationError { break }
            catch {
                // Never mark a competing pending/saved attempt retryable.
                try await store.recordExportPreparationFailure(id: capture.id, resetRetryBudget: mode == .userInitiated)
                continue
            }
            do {
                let receipt = try await writer.saveCapture(capture, file: file, allowAuthorizationPrompt: mode == .userInitiated)
                // A failed receipt write leaves pending; do not infer no commit.
                do { try await store.finishExport(id: capture.id, attempt: attempt, outcome: .saved(receipt.localIdentifier)) }
                catch { /* Journal is unchanged; future workers skip uncertainty. */ }
            } catch {
                let knownNotSaved = error is CancellationError || [PhotoExportFailure.denied, .invalidPhoto, .failed].contains(error as? PhotoExportFailure ?? .unknownOutcome)
                do { try await store.finishExport(id: capture.id, attempt: attempt, outcome: knownNotSaved ? .notSaved : .unknown) }
                catch { /* Durable pending remains safer than a duplicate Photos asset. */ }
                if error as? PhotoExportFailure == .denied { needsPermission = true; break }
                if error is CancellationError { break }
            }
        }
        return try await report(authorizationRequired: needsPermission)
    }
    public func report(authorizationRequired: Bool = false) async throws -> CaptureExportReport {
        let rows = try await store.load().filter { $0.format.exportableToPhotos }
        return CaptureExportReport(saved: rows.filter { $0.exportState == .saved }.count,
            waiting: rows.filter(\.canAutomaticallyExport).count,
            uncertain: rows.filter { $0.exportState == .pending }.count,
            failed: rows.filter { $0.exportState == .retryable && !$0.canAutomaticallyExport }.count,
            authorizationRequired: authorizationRequired, cancelled: Task.isCancelled)
    }
}
