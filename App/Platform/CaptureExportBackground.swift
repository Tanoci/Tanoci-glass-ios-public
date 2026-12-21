import Foundation
import UIKit
import BackgroundTasks
import TanosiCore

/// Short assertion requested BEFORE work starts. Expiration ends it immediately;
/// cancellation does not pretend an already submitted Photos change rolled back.
@MainActor final class CaptureBackgroundWindow {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var finished = false
    var isValid: Bool { !finished && identifier != .invalid }
    init(expiration: @escaping @MainActor () -> Void) {
        let created = UIApplication.shared.beginBackgroundTask(withName: "TANOCI capture storage") { [weak self] in
            guard let self, !self.finished else { return }
            self.end(); expiration()
        }
        if finished {
            if created != .invalid { UIApplication.shared.endBackgroundTask(created) }
        } else {
            identifier = created
            if created == .invalid { finished = true }
        }
    }
    func end() {
        guard !finished else { return }
        finished = true; let previous = identifier; identifier = .invalid
        if previous != .invalid { UIApplication.shared.endBackgroundTask(previous) }
    }
}

@MainActor final class CaptureExportBackground {
    static let shared = CaptureExportBackground()
    private static var identifier: String { (Bundle.main.bundleIdentifier ?? "com.example.tanosi.dev") + ".capture-export" }
    private struct Job {
        let id: UUID
        let system: BGProcessingTask
        let work: Task<Void, Never>
    }
    private var job: Job?
    private var scheduling: Task<Void, Never>?
    private var registered = false
    private init() {}
    func register() {
        guard !registered else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: nil) { task in
            Task { @MainActor in
                guard let processing = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
                Self.shared.handle(processing)
            }
        }
    }
    /// Pending requests belong only to this feature. No scan/connection/capture
    /// command is issued by a background export; it uses already accepted files.
    func scheduleIfNeeded() {
        guard registered, scheduling == nil else { return }
        scheduling = Task { [self] in
            defer { scheduling = nil }
            do {
                let hasWork = try await CaptureLibrary.store.load().contains(where: \.canAutomaticallyExport)
                let permission = await PhonePhotoLibrary().canSaveWithoutPrompt()
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
                guard hasWork, permission else { return }
                let request = BGProcessingTaskRequest(identifier: Self.identifier)
                request.requiresNetworkConnectivity = false; request.requiresExternalPower = false
                request.earliestBeginDate = Date().addingTimeInterval(60)
                try BGTaskScheduler.shared.submit(request)
            } catch {
                // Durable rows remain queued for the next foreground. Scheduling
                // denial is not a successful background receipt or a data deletion.
            }
        }
    }
    private func handle(_ system: BGProcessingTask) {
        guard job == nil else { system.setTaskCompleted(success: false); return }
        let id = UUID()
        system.expirationHandler = { [weak self] in
            Task { @MainActor in self?.expire(id) }
        }
        let work = Task { [self] in
            let succeeded: Bool
            do {
                let report = try await CaptureLibrary.exporter.run(mode: .automatic)
                succeeded = !report.cancelled && !report.authorizationRequired && report.waiting == 0 && report.failed == 0 && report.uncertain == 0
            } catch { succeeded = false }
            complete(id, succeeded: succeeded)
        }
        job = Job(id: id, system: system, work: work)
    }
    private func expire(_ id: UUID) {
        guard let current = job, current.id == id else { return }
        job = nil; current.work.cancel(); current.system.expirationHandler = nil
        current.system.setTaskCompleted(success: false)
        scheduleIfNeeded()
    }
    private func complete(_ id: UUID, succeeded: Bool) {
        guard let current = job, current.id == id else { return }
        job = nil; current.system.expirationHandler = nil
        current.system.setTaskCompleted(success: succeeded)
        scheduleIfNeeded()
    }
}
