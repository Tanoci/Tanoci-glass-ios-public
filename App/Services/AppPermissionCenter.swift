import ActivityKit
@preconcurrency import AVFoundation
@preconcurrency import Contacts
@preconcurrency import CoreBluetooth
@preconcurrency import CoreLocation
import EventKit
import Foundation
import Photos
import Speech
import UIKit
import UserNotifications
import TanosiCore

/// Reads and asks the iOS permissions of the entry permission screen. It asks only permissions iOS still
/// reports as undecided, one system prompt at a time, so a permission is never asked twice and two prompts
/// never overlap. The features keep their own requests as a fallback; those also ask only undecided ones.
@MainActor final class AppPermissionCenter: ObservableObject {
    @Published private(set) var states: [AppPermissionKind: AppPermissionState] = [:]
    /// The permission whose system prompt is up now.
    @Published private(set) var asking: AppPermissionKind?
    @Published private(set) var askedCount = 0
    @Published private(set) var askTotal = 0
    @Published private(set) var requesting = false

    static let recordKey = "tanosi.permission-overview.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    // MARK: Device record

    var record: PermissionPromptRecord {
        get {
            guard let data = defaults.data(forKey: Self.recordKey),
                  let value = try? JSONDecoder().decode(PermissionPromptRecord.self, from: data) else { return .init() }
            return value
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Self.recordKey) }
        }
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    /// Reads every permission and decides whether the entry screen is shown on this launch.
    func evaluate(firstEntry: Bool) async -> PermissionPromptPolicy.Presentation {
        await refresh()
        return PermissionPromptPolicy.presentation(states: states, record: record, appVersion: Self.appVersion,
                                                   now: Date(), firstEntry: firstEntry)
    }

    func markShown() {
        var next = record
        next.shown = true
        record = next
    }

    /// Closed with X: shown again after the next app version or seven days.
    func markDismissed() {
        var next = record
        next.shown = true
        if !PermissionPromptPolicy.pendingRequests(states: states).isEmpty {
            next.dismissedAt = Date()
            next.dismissedVersion = Self.appVersion
        }
        record = next
    }

    // MARK: Reading

    func refresh() async {
        var next: [AppPermissionKind: AppPermissionState] = [:]
        for kind in AppPermissionKind.allCases { next[kind] = await Self.state(of: kind) }
        states = next
    }

    static func state(of kind: AppPermissionKind) async -> AppPermissionState {
        switch kind {
        case .notifications:
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .notDetermined: return .notDetermined
            case .denied: return .denied
            default: return .granted // authorized, provisional, ephemeral
            }
        case .liveActivities:
            return ActivityAuthorizationInfo().areActivitiesEnabled ? .granted : .denied
        case .backgroundRefresh:
            switch UIApplication.shared.backgroundRefreshStatus {
            case .available: return .granted
            case .denied: return .denied
            case .restricted: return .unavailable
            @unknown default: return .unavailable
            }
        case .location:
            switch CLLocationManager().authorizationStatus {
            case .notDetermined: return .notDetermined
            case .authorizedWhenInUse, .authorizedAlways: return .granted
            case .denied: return .denied
            case .restricted: return .unavailable
            @unknown default: return .unavailable
            }
        case .bluetooth:
            switch CBManager.authorization {
            case .notDetermined: return .notDetermined
            case .allowedAlways: return .granted
            case .denied: return .denied
            case .restricted: return .unavailable
            @unknown default: return .unavailable
            }
        case .microphone:
            switch AVAudioSession.sharedInstance().recordPermission {
            case .undetermined: return .notDetermined
            case .granted: return .granted
            case .denied: return .denied
            @unknown default: return .unavailable
            }
        case .camera:
            return Self.map(AVCaptureDevice.authorizationStatus(for: .video))
        case .photos:
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .notDetermined: return .notDetermined
            case .authorized, .limited: return .granted
            case .denied: return .denied
            case .restricted: return .unavailable
            @unknown default: return .unavailable
            }
        case .calendar:
            switch EKEventStore.authorizationStatus(for: .event) {
            case .notDetermined: return .notDetermined
            case .fullAccess, .writeOnly: return .granted
            case .denied: return .denied
            case .restricted: return .unavailable
            default: return .granted // the deprecated .authorized
            }
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .notDetermined: return .notDetermined
            case .authorized: return .granted
            case .denied: return .denied
            case .restricted: return .unavailable
            default: return .granted // .limited on iOS 18
            }
        case .speechRecognition:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .notDetermined: return .notDetermined
            case .authorized: return .granted
            case .denied: return .denied
            case .restricted: return .unavailable
            @unknown default: return .unavailable
            }
        case .alarms:
            let alarms = PhoneAlarmKitPort()
            guard alarms.supported else { return .unavailable }
            switch alarms.authorization {
            case .notDetermined: return .notDetermined
            case .authorized: return .granted
            case .denied: return .denied
            }
        }
    }

    private static func map(_ status: AVAuthorizationStatus) -> AppPermissionState {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .granted
        case .denied: return .denied
        case .restricted: return .unavailable
        @unknown default: return .unavailable
        }
    }

    // MARK: Asking

    /// Asks every undecided permission in order. Returns true when all were asked; false when the app left the
    /// screen (the rest stays undecided and the screen shows them again).
    func requestPending() async -> Bool {
        guard !requesting else { return false }
        requesting = true
        defer { requesting = false; asking = nil; askedCount = 0; askTotal = 0 }
        await refresh()
        let pending = PermissionPromptPolicy.pendingRequests(states: states)
        askTotal = pending.count
        for (index, kind) in pending.enumerated() {
            // A closing system prompt leaves the app briefly inactive; a new prompt waits for it to be active.
            guard await Self.waitUntilActive() else { await refresh(); return false }
            asking = kind
            askedCount = index + 1
            await request(kind)
            states[kind] = await Self.state(of: kind)
        }
        await refresh()
        return true
    }

    private static func waitUntilActive() async -> Bool {
        for _ in 0..<40 {
            switch UIApplication.shared.applicationState {
            case .active: return true
            case .background: return false
            default: try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        return UIApplication.shared.applicationState == .active
    }

    private func request(_ kind: AppPermissionKind) async {
        switch kind {
        case .notifications:
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        case .liveActivities, .backgroundRefresh:
            break // No prompt exists; only the Settings app changes them.
        case .location:
            await LocationPermissionPrompt().run()
        case .bluetooth:
            await BluetoothPermissionPrompt().run()
        case .microphone:
            _ = await withCheckedContinuation { reply in
                AVAudioSession.sharedInstance().requestRecordPermission { reply.resume(returning: $0) }
            }
        case .camera:
            _ = await AVCaptureDevice.requestAccess(for: .video)
        case .photos:
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .calendar:
            _ = try? await EKEventStore().requestFullAccessToEvents()
        case .contacts:
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        case .speechRecognition:
            _ = await withCheckedContinuation { reply in
                SFSpeechRecognizer.requestAuthorization { reply.resume(returning: $0) }
            }
        case .alarms:
            let alarms = PhoneAlarmKitPort()
            if alarms.supported { try? await alarms.requestAuthorization() }
        }
    }
}

/// Location answers through its delegate. Waits for the answer, at most a minute.
@MainActor private final class LocationPermissionPrompt: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<Void, Never>?

    func run(timeoutNanoseconds: UInt64 = 60_000_000_000) async {
        guard manager.authorizationStatus == .notDetermined else { return }
        await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
            continuation = reply
            manager.delegate = self
            manager.requestWhenInUseAuthorization()
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                self?.finish()
            }
        }
        manager.delegate = nil
    }

    // The delegate is called with the current (undecided) state as soon as it is set: wait for a decision.
    func locationManagerDidChangeAuthorization(_ source: CLLocationManager) {
        guard source.authorizationStatus != .notDetermined else { return }
        finish()
    }

    private func finish() {
        continuation?.resume()
        continuation = nil
    }
}

/// iOS asks for Bluetooth the first time a central manager is created. This one never scans or connects
/// and is released once the answer is known; the glasses driver keeps its own.
@MainActor private final class BluetoothPermissionPrompt: NSObject, CBCentralManagerDelegate {
    private var central: CBCentralManager?
    private var continuation: CheckedContinuation<Void, Never>?

    func run(timeoutNanoseconds: UInt64 = 60_000_000_000) async {
        guard CBManager.authorization == .notDetermined else { return }
        await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
            continuation = reply
            central = CBCentralManager(delegate: self, queue: .main,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: false])
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                self?.finish()
            }
        }
        central?.delegate = nil
        central = nil
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard CBManager.authorization != .notDetermined else { return }
        finish()
    }

    private func finish() {
        continuation?.resume()
        continuation = nil
    }
}
