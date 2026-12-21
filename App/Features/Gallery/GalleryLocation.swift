import SwiftUI
import UIKit
import AVKit
import TanosiCore
import FirebaseAuth
import CoreLocation
import ImageIO
import CoreText
import MapKit
import Intents

struct GalleryCoordinate: Codable, Equatable {
    let latitude: Double
    let longitude: Double

    var mapPoint: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    var isValid: Bool { CLLocationCoordinate2DIsValid(mapPoint) && latitude.isFinite && longitude.isFinite && (latitude != 0 || longitude != 0) }

    static func embedded(in data: Data) -> Self? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return embedded(in: source)
    }

    static func embedded(at url: URL) -> Self? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return embedded(in: source)
    }

    private static func embedded(in source: CGImageSource) -> Self? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              let latitude = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
              let longitude = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue,
              let latitudeRef = (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased(),
              let longitudeRef = (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased(),
              ["N", "S"].contains(latitudeRef), ["E", "W"].contains(longitudeRef) else { return nil }
        let north = latitudeRef == "N"
        let east = longitudeRef == "E"
        let point = Self(latitude: north ? latitude : -latitude, longitude: east ? longitude : -longitude)
        return point.isValid ? point : nil
    }
}

@MainActor final class GalleryPhotoLocations: ObservableObject {
    static let shared = GalleryPhotoLocations()
    @Published private(set) var points: [String: GalleryCoordinate] = [:]
    private var accountID: String?

    func switchAccount(_ userID: String?) {
        accountID = userID
        guard let userID else { points = [:]; return }
        points = (try? Data(contentsOf: file(for: userID)))
            .flatMap { try? JSONDecoder().decode([String: GalleryCoordinate].self, from: $0) } ?? [:]
        points = points.filter { $0.value.isValid }
    }

    func record(_ point: GalleryCoordinate, for id: String, userID: String?) {
        record([id: point], userID: userID)
    }

    /// Saves several locations with one read and one write of the account's file.
    /// Returns false when the file could not be written.
    @discardableResult
    func record(_ batch: [String: GalleryCoordinate], userID: String?) -> Bool {
        let valid = batch.filter { $0.value.isValid && ($0.key.hasPrefix("phone-") || $0.key.hasPrefix("glasses-")) }
        guard userID != nil, !valid.isEmpty else { return true }
        var saved = (try? Data(contentsOf: file(for: userID)))
            .flatMap { try? JSONDecoder().decode([String: GalleryCoordinate].self, from: $0) } ?? [:]
        saved.merge(valid) { $1 }
        do {
            let destination = file(for: userID)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: destination, options: [.atomic, .completeFileProtection])
            if accountID == userID { points = saved }
            AccountStateBackup.schedule()
            return true
        } catch {
            // A location failure must not undo a saved photo.
            return false
        }
    }

    /// The account's saved locations, for the encrypted account-state backup.
    /// nil: there is no location file. `.some(nil)`: it could not be read (any error other
    /// than a missing file, so a temporary access failure never looks like "no locations").
    func backupData(userID: String) -> Data?? {
        do { return .some(try Data(contentsOf: file(for: userID))) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { return .some(nil) }
    }

    /// Merges locations restored from the cloud after a reinstall. False when they could not be saved.
    func restore(_ data: Data, userID: String) -> Bool {
        guard let points = try? JSONDecoder().decode([String: GalleryCoordinate].self, from: data) else { return false }
        return record(points, userID: userID)
    }

    func removeAll(userID: String) {
        try? FileManager.default.removeItem(at: file(for: userID).deletingLastPathComponent())
        if accountID == userID { points = [:] }
    }

    func recordCapture(_ data: Data, id: UUID, userID: String?) async {
        let point: GalleryCoordinate?
        if let embedded = GalleryCoordinate.embedded(in: data) { point = embedded }
        else { point = await GalleryLocationFix.shared.read(requestPermission: true) }
        if let point { record(point, for: "phone-\(id)", userID: userID) }
    }

    func remove(_ id: String, userID: String?) {
        guard userID != nil else { return }
        var saved = (try? Data(contentsOf: file(for: userID)))
            .flatMap { try? JSONDecoder().decode([String: GalleryCoordinate].self, from: $0) } ?? [:]
        guard saved.removeValue(forKey: id) != nil else { return }
        guard let data = try? JSONEncoder().encode(saved),
              (try? data.write(to: file(for: userID), options: [.atomic, .completeFileProtection])) != nil else { return }
        if accountID == userID { points = saved }
        // Keep the cloud copy in step, so a reinstall does not bring a removed location back.
        AccountStateBackup.schedule()
    }

    private func file(for userID: String?) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("Tanosi/GalleryLocations", isDirectory: true)
        let directory = userID.map { AccountDataDirectory.isolatedURL(for: $0, root: root) }
            ?? root.appendingPathComponent("SignedOut", isDirectory: true)
        return directory.appendingPathComponent("locations.json")
    }
}

@MainActor final class GalleryLocationFix: NSObject, CLLocationManagerDelegate {
    static let shared = GalleryLocationFix()
    private let manager = CLLocationManager()
    private var pending: CheckedContinuation<GalleryCoordinate?, Never>?
    private var pendingToken: UUID?
    private var deadline: Task<Void, Never>?
    private var activation: Task<Void, Never>?
    private var locating = false

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func read(requestPermission: Bool) async -> GalleryCoordinate? {
        guard pending == nil, !Task.isCancelled, UIApplication.shared.applicationState == .active else { return nil }
        // Each request owns a token so a stale timer or a cancelled caller can only end its own request.
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending = continuation
                pendingToken = token
                locating = false
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    self?.finish(nil, token: token)
                }
                switch manager.authorizationStatus {
                case .authorizedAlways, .authorizedWhenInUse: start()
                case .notDetermined where requestPermission: manager.requestWhenInUseAuthorization()
                default: finish(nil)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(nil, token: token) }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard pending != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: start()
        case .denied, .restricted: finish(nil)
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fix = locations.last { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 200 && abs($0.timestamp.timeIntervalSinceNow) < 30 }
        finish(fix.map { GalleryCoordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) })
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { finish(nil) }

    private func start() {
        guard !locating else { return }
        guard UIApplication.shared.applicationState != .background else { finish(nil); return }
        if UIApplication.shared.applicationState == .inactive {
            guard activation == nil else { return }
            activation = Task { [weak self] in
                while UIApplication.shared.applicationState == .inactive {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard self?.pending != nil else { return }
                }
                self?.activation = nil
                self?.start()
            }
            return
        }
        locating = true
        manager.requestLocation()
    }

    private func finish(_ value: GalleryCoordinate?, token: UUID) {
        guard pendingToken == token else { return }
        finish(value)
    }

    private func finish(_ value: GalleryCoordinate?) {
        pendingToken = nil
        deadline?.cancel(); deadline = nil
        activation?.cancel(); activation = nil
        manager.stopUpdatingLocation()
        locating = false
        pending?.resume(returning: value?.isValid == true ? value : nil)
        pending = nil
    }
}
