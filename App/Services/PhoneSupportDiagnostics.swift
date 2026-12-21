import Foundation
import UIKit
import AVFoundation
import CoreLocation
import CoreBluetooth
import TanosiCore

@MainActor final class PhoneSupportDiagnostics {
    static let shared = PhoneSupportDiagnostics()
    private let store: SupportReportStore
    private let ring: SupportRing
    private var writer: Task<Void,Never>?, lastRevision: UInt64?, flushing = false
    private var generation = UUID()
    private convenience init() {
        let root = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("TanosiSupport",isDirectory:true)
        self.init(directory:root)
    }
    init(directory:URL,ring:SupportRing = .shared) {store=SupportReportStore(directory:directory);self.ring=ring}
    func stop() {generation=UUID();writer?.cancel();writer=nil}
    func start() {
        guard writer == nil else {return}
        let ticket=UUID();generation=ticket
        writer = Task { [self] in
            guard generation == ticket,!Task.isCancelled else {return}
            let bytes = try? await store.restore()
            guard generation == ticket,!Task.isCancelled else {return}
            if let bytes {ring.restore(bytes)}
            try? await store.cleanup()
            guard generation == ticket,!Task.isCancelled else {return}
            ring.record(.app,"event=1")
            while generation == ticket,!Task.isCancelled {
                await flush()
                do {try await Task.sleep(nanoseconds:2_000_000_000)} catch {return}
            }
        }
    }
    func flush() async {
        guard !flushing else {return}; flushing = true; defer {flushing = false}
        let value = ring.snapshot();guard value.revision != lastRevision else {return}
        do {try await store.checkpoint(value.events);lastRevision=value.revision} catch { /* No raw error, path or private data is logged. */ }
    }
    func snapshot(glassesConnected:Bool?) -> BugReportSnapshot {
        let microphone:SupportEnvironment.Permission
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: microphone = .granted
        case .denied: microphone = .denied
        case .undetermined: microphone = .notDetermined
        @unknown default: microphone = .unknown
        }
        let camera:SupportEnvironment.Permission
        switch AVCaptureDevice.authorizationStatus(for:.video) {
        case .authorized: camera = .granted
        case .denied: camera = .denied
        case .restricted: camera = .restricted
        case .notDetermined: camera = .notDetermined
        @unknown default: camera = .unknown
        }
        let location:SupportEnvironment.Permission
        switch CLLocationManager().authorizationStatus {
        case .authorizedAlways,.authorizedWhenInUse: location = .granted
        case .denied: location = .denied
        case .restricted: location = .restricted
        case .notDetermined: location = .notDetermined
        @unknown default: location = .unknown
        }
        let bluetooth:SupportEnvironment.Permission
        switch CBManager.authorization {
        case .allowedAlways: bluetooth = .granted
        case .denied: bluetooth = .denied
        case .restricted: bluetooth = .restricted
        case .notDetermined: bluetooth = .notDetermined
        @unknown default: bluetooth = .unknown
        }
        let device = UIDevice.current
        let environment = SupportEnvironment(appVersion:Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "",
            build:Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "",osVersion:device.systemVersion,
            deviceFamily:device.userInterfaceIdiom == .phone ? .phone : device.userInterfaceIdiom == .pad ? .tablet : .other,
            glassesConnected:glassesConnected,microphone:microphone,camera:camera,location:location,bluetooth:bluetooth)
        return BugReportSnapshot(capturedAt:Int64(Date().timeIntervalSince1970*1_000),events:ring.snapshot().events,environment:environment)
    }
    func attachment(_ snapshot:BugReportSnapshot,description:String) async throws -> (url:URL,data:Data) {
        let data = try snapshot.render(description:description)
        let url = try await store.create(snapshot,description:description)
        return (url,data)
    }
    static func verifyExport(_ url:URL,expected:Data) async throws {
        try await Task.detached(priority:.utility) {
            let scoped = url.startAccessingSecurityScopedResource();defer {if scoped {url.stopAccessingSecurityScopedResource()}}
            try SupportReportStore.verify(url,expected:expected)
        }.value
    }
}
