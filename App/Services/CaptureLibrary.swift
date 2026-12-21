import Foundation
import FirebaseAuth
import TanosiCore

/// One original-store actor and Photos worker per account, including a
/// BGProcessing launch that does not construct the SwiftUI gallery screen.
enum CaptureLibrary {
    static let scratch = CaptureScratchSpace(temporaryDirectory: FileManager.default.temporaryDirectory)
    @MainActor private static var stores: [String: ImportedCaptureStore] = [:]
    @MainActor private static var exporters: [String: CaptureExportCoordinator] = [:]

    @MainActor static var store: ImportedCaptureStore { store(userID: Auth.auth().currentUser?.uid) }
    @MainActor static var exporter: CaptureExportCoordinator { exporter(userID: Auth.auth().currentUser?.uid) }

    @MainActor static func store(userID: String?) -> ImportedCaptureStore {
        let key = userID ?? "signed-out"
        if let store = stores[key] { return store }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("Tanosi/ImportedCaptures", isDirectory: true)
        let directory: URL
        if let userID {
            if let ownerID = PhoneUserProfileStore.shared.registeredDeviceDataOwnerID {
                directory = AccountDataDirectory.url(for: userID, legacyOwnerID: ownerID, root: root)
            } else {
                let folder = Data(userID.utf8).base64EncodedString()
                    .replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "+", with: "-")
                    .replacingOccurrences(of: "=", with: "")
                directory = root.appendingPathComponent("Accounts", isDirectory: true)
                    .appendingPathComponent(folder, isDirectory: true)
            }
        } else {
            directory = root.appendingPathComponent("SignedOut", isDirectory: true)
        }
        let store = ImportedCaptureStore(directory: directory, temporaryDirectory: FileManager.default.temporaryDirectory,
            digest: { try CaptureFileDigest.sha256($0) })
        stores[key] = store
        return store
    }

    @MainActor static func exporter(userID: String?) -> CaptureExportCoordinator {
        let key = userID ?? "signed-out"
        if let exporter = exporters[key] { return exporter }
        let exporter = CaptureExportCoordinator(store: store(userID: userID), writer: PhonePhotoLibrary())
        exporters[key] = exporter
        return exporter
    }
}
