import Foundation
import TanosiCore

/// Owns capture -> in-memory normalization -> isolated analysis. Every async
/// boundary revalidates foreground, privacy, the exact BLE connection and epoch.
@MainActor final class PhoneInspectView {
    typealias Analyze = @MainActor (Data,String,@escaping @Sendable () async -> Bool) async throws -> VisualAnalysisEvidence
    private let available: @MainActor () -> Bool, privacyLocked: @MainActor () -> Bool
    private let target: @MainActor () -> GlassesControlTarget?
    private let capture: @MainActor (GlassesControlTarget) async throws -> Data
    private let normalize: @MainActor (Data) async throws -> Data
    private let analyze: Analyze
    private var job: Task<(VisualAnalysisEvidence,GlassesControlTarget),Error>?, generation = UUID()
    var isBusy: Bool { job != nil }
    init(available: @escaping @MainActor () -> Bool, privacyLocked: @escaping @MainActor () -> Bool,
         target: @escaping @MainActor () -> GlassesControlTarget?,
         capture: @escaping @MainActor (GlassesControlTarget) async throws -> Data,
         normalize: @escaping @MainActor (Data) async throws -> Data, analyze: @escaping Analyze) {
        self.available = available; self.privacyLocked = privacyLocked; self.target = target
        self.capture = capture; self.normalize = normalize; self.analyze = analyze
    }
    func cancel() { generation = UUID(); job?.cancel() }
    func run(_ question: String, onPhoto: @escaping @MainActor (Data) -> Void = { _ in }) async throws -> VisualAnalysisEvidence {
        try Task.checkCancellation()
        guard job == nil else { throw GlassesVisualPhotoFailure.busy }
        guard available() else { throw GlassesVisualPhotoFailure.unavailable }
        guard !privacyLocked() else { throw GlassesVisualPhotoFailure.privacyLocked }
        let ticket = UUID(); generation = ticket
        let task = Task { [self] in
            let target = try await waitForTarget(ticket)
            try require(ticket,target)
            let jpeg: Data
            do {
                var raw: Data?
                for _ in 0..<20 {
                    do { raw = try await capture(target); break }
                    catch GlassesVisualPhotoFailure.busy {
                        try require(ticket,target)
                        try await Task.sleep(for: .milliseconds(250))
                    }
                }
                guard let raw else { throw GlassesVisualPhotoFailure.busy }
                try require(ticket,target)
                jpeg = try await normalize(raw); try require(ticket,target)
            }
            onPhoto(jpeg)
            let evidence = try await analyze(jpeg,question,{ [weak self] in await self?.allows(ticket,target) == true })
            try require(ticket,target); return (evidence,target)
        }
        job = task; defer { generation = UUID(); job = nil }
        return try await withTaskCancellationHandler {
            let (result,target) = try await task.value; try require(ticket,target); return result
        } onCancel: { task.cancel() }
    }
    private func waitForTarget(_ ticket: UUID) async throws -> GlassesControlTarget {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while true {
            try Task.checkCancellation()
            guard generation == ticket else { throw CancellationError() }
            guard available() else { throw GlassesVisualPhotoFailure.unavailable }
            guard !privacyLocked() else { throw GlassesVisualPhotoFailure.privacyLocked }
            if let target = target() { return target }
            guard ContinuousClock.now < deadline else { throw GlassesVisualPhotoFailure.disconnected }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
    }
    private func allows(_ ticket: UUID, _ original: GlassesControlTarget) -> Bool {
        generation == ticket && available() && !privacyLocked() && target() == original
    }
    private func require(_ ticket: UUID, _ original: GlassesControlTarget) throws {
        try Task.checkCancellation(); guard generation == ticket else { throw CancellationError() }
        guard available() else { throw GlassesVisualPhotoFailure.unavailable }
        guard !privacyLocked() else { throw GlassesVisualPhotoFailure.privacyLocked }
        guard target() == original else { throw GlassesVisualPhotoFailure.disconnected }
    }
}
