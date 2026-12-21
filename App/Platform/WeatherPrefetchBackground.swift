import Foundation
import UIKit
import BackgroundTasks

/// WorkManager's unique KEEP job expressed through iOS scheduling. The one-hour
/// date is an earliest start, not an exact timer or a background GPS subscription.
@MainActor final class WeatherPrefetchBackground {
    static let shared = WeatherPrefetchBackground()
    private let identifier: String, service: PhoneWeatherPrefetch
    private let now: @MainActor () -> Date, batteryReady: @MainActor () -> Bool
    private struct Job {
        let id: UUID, system: BGProcessingTask, work: Task<Void, Never>, cancellation: WeatherPrefetchCancellation
        var systemCompleted = false
    }
    private var job: Job?, scheduling: Task<Void, Never>?
    private var registered = false
    private var queuedDelay: TimeInterval?
    init(identifier: String = (Bundle.main.bundleIdentifier ?? "com.example.tanosi.dev") + ".weather-prefetch",
         service: PhoneWeatherPrefetch? = nil, now: @escaping @MainActor () -> Date = { Date() },
         batteryReady: (@MainActor () -> Bool)? = nil) {
        self.identifier = identifier; self.service = service ?? PhoneWeatherPrefetch(); self.now = now
        self.batteryReady = batteryReady ?? { Self.hasBattery() }
    }
    func register() {
        guard !registered else { scheduleIfNeeded(); return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            Task { @MainActor in
                guard let self, let processing = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
                self.handle(processing)
            }
        }
        scheduleIfNeeded()
    }
    func scheduleIfNeeded(after seconds: TimeInterval = 0) {
        guard registered else { return }
        guard scheduling == nil else { queuedDelay = seconds; return }
        scheduling = Task { [self] in
            defer {
                scheduling = nil
                if let delay = queuedDelay { queuedDelay = nil; scheduleIfNeeded(after: delay) }
            }
            let requests = await BGTaskScheduler.shared.pendingTaskRequests()
            // Preserve an existing request and its original date, including
            // across process launches. Never cancel another feature's request.
            guard !requests.contains(where: { $0.identifier == identifier }) else { return }
            let request = BGProcessingTaskRequest(identifier: identifier)
            request.requiresNetworkConnectivity = true; request.requiresExternalPower = false
            request.earliestBeginDate = now().addingTimeInterval(max(0, min(seconds, 3_600)))
            try? BGTaskScheduler.shared.submit(request)
        }
    }
    private func handle(_ system: BGProcessingTask) {
        guard job == nil else { system.setTaskCompleted(success: false); scheduleIfNeeded(after: 30); return }
        let id = UUID(), cancellation = WeatherPrefetchCancellation()
        system.expirationHandler = { [weak self] in
            // The flag is synchronous even when Apple's callback is off-main.
            cancellation.cancel()
            Task { @MainActor in self?.expire(id) }
        }
        let work = Task { [self] in
            let result = batteryReady() ? await service.run(cancellation: cancellation) : .skipped
            finish(id, result: result)
        }
        job = .init(id: id, system: system, work: work, cancellation: cancellation)
    }
    private func expire(_ id: UUID) {
        guard var current = job, current.id == id, !current.systemCompleted else { return }
        current.cancellation.cancel(); current.work.cancel(); service.cancel()
        current.systemCompleted = true; job = current
        current.system.expirationHandler = nil; current.system.setTaskCompleted(success: false)
        // Keep the physical owner until its suspended native request retires.
        scheduleIfNeeded(after: 30)
    }
    private func finish(_ id: UUID, result: WeatherPrefetchRunResult) {
        guard let current = job, current.id == id else { return }; job = nil
        let success = result != .retry && !current.cancellation.cancelled
        if !current.systemCompleted {
            current.system.expirationHandler = nil; current.system.setTaskCompleted(success: success)
        }
        scheduleIfNeeded(after: success ? 3_600 : 30)
    }
    private static func hasBattery() -> Bool {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        let device = UIDevice.current, previous = UIDevice.current.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true; defer { device.isBatteryMonitoringEnabled = previous }
        if device.batteryState == .charging || device.batteryState == .full { return true }
        // Unknown battery data remains under the OS scheduler's admission.
        return device.batteryLevel < 0 || device.batteryLevel > 0.15
    }
}
