import Foundation
import Photos
import UniformTypeIdentifiers
import UIKit
import TanosiCore

private final class PhotoIdentifierBox: @unchecked Sendable {
    private let lock = NSLock()
    private var identifier: String?
    private var rejected = false
    func store(_ value: String?) { lock.lock(); defer { lock.unlock() }; identifier = value }
    func read() -> String? { lock.lock(); defer { lock.unlock() }; return identifier }
    func reject() { lock.lock(); defer { lock.unlock() }; rejected = true }
    func wasRejected() -> Bool { lock.lock(); defer { lock.unlock() }; return rejected }
}

/// Shared across writer instances: actor reentrancy must not let two captures
/// both observe a missing album and create two TANOCI albums concurrently.
private actor CapturePhotosGate {
    private var occupied = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func acquire() async {
        if !occupied { occupied = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() {
        if waiting.isEmpty { occupied = false }
        else { waiting.removeFirst().resume() }
    }
}

actor PhonePhotoLibrary: PhotoLibraryWriting, CapturePhotosWriting {
    private static let captureGate = CapturePhotosGate()
    func saveMemoryVideo(_ file: URL) async throws {
        guard file.isFileURL, FileManager.default.fileExists(atPath: file.path) else { throw PhotoExportFailure.invalidPhoto }
        let readStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let status: PHAuthorizationStatus
        if readStatus == .authorized || readStatus == .limited { status = readStatus }
        else { status = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
        guard status == .authorized || status == .limited else { throw PhotoExportFailure.denied }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                request.addResource(with: .video, fileURL: file, options: options)
            }, completionHandler: { success, error in
                if success { continuation.resume() }
                else { continuation.resume(throwing: error ?? PhotoExportFailure.failed) }
            })
        }
    }
    func canSaveWithoutPrompt() async -> Bool {
        let albums = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if albums == .authorized || albums == .limited { return true }
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return status == .authorized || status == .limited
    }
    /// Original local file is retained; Photos receives a copy. Once submitted,
    /// cancellation cannot turn a real commit into a retryable failure.
    func saveCapture(_ capture: ImportedCapture, file: URL, allowAuthorizationPrompt: Bool = true) async throws -> PhotoExportReceipt {
        await Self.captureGate.acquire()
        do {
            let receipt = try await commitCapture(capture, file: file, allowAuthorizationPrompt: allowAuthorizationPrompt)
            await Self.captureGate.release()
            return receipt
        } catch {
            await Self.captureGate.release()
            throw error
        }
    }
    private func commitCapture(_ capture: ImportedCapture, file: URL, allowAuthorizationPrompt: Bool) async throws -> PhotoExportReceipt {
        try Task.checkCancellation()
        guard capture.format.exportableToPhotos, file.isFileURL else { throw PhotoExportFailure.invalidPhoto }
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined, allowAuthorizationPrompt,
           await MainActor.run(body: { UIApplication.shared.applicationState == .active }) {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        // Limited Photos access supports asset creation but not user albums.
        // Preserve existing add-only grants without silently requesting access
        // during an automatic/background export.
        let addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard status == .authorized || status == .limited || addStatus == .authorized else { throw PhotoExportFailure.denied }
        try Task.checkCancellation()
        let useAlbum = status == .authorized
        let album = useAlbum ? Self.findCaptureAlbum() : nil
        let identifier = PhotoIdentifierBox()
        return try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                let albumRequest: PHAssetCollectionChangeRequest?
                if useAlbum {
                    if let album { albumRequest = PHAssetCollectionChangeRequest(for: album) }
                    else { albumRequest = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: "TANOCI") }
                    // Abort before creating an asset when an existing album
                    // cannot be changed. A retry cannot duplicate a saved asset.
                    guard albumRequest != nil else { identifier.reject(); return }
                } else { albumRequest = nil }
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                options.uniformTypeIdentifier = UTType(filenameExtension: capture.format.rawValue)?.identifier
                options.originalFilename = "TANOCI-" + capture.filename
                request.addResource(with: capture.format.isVideo ? .video : .photo, fileURL: file, options: options)
                let placeholder = request.placeholderForCreatedAsset
                identifier.store(placeholder?.localIdentifier)
                if let placeholder { albumRequest?.addAssets([placeholder] as NSArray) }
            }, completionHandler: { success, _ in
                if !success || identifier.wasRejected() { continuation.resume(throwing: PhotoExportFailure.failed) }
                else if let value = identifier.read(), !value.isEmpty { continuation.resume(returning: PhotoExportReceipt(localIdentifier: value)) }
                else { continuation.resume(throwing: PhotoExportFailure.unknownOutcome) }
            })
        }
    }
    private static func findCaptureAlbum() -> PHAssetCollection? {
        // Read only user-album metadata, never unrelated photo resources.
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        for index in 0..<albums.count {
            let album = albums.object(at: index)
            if album.localizedTitle == "TANOCI" { return album }
        }
        return nil
    }
    func recoverReceipt(for capture: ImportedCapture) async throws -> PhotoExportReceipt? {
        try Task.checkCancellation()
        guard capture.exportState == .pending, capture.format.exportableToPhotos else { return nil }
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined,
           await MainActor.run(body: { UIApplication.shared.applicationState == .active }) {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        try Task.checkCancellation()
        guard status == .authorized, let album = Self.findCaptureAlbum() else { return nil }
        return try await CapturePhotosReceiptLookup.find(capture, in: album)
    }
    func saveJPEG(_ data: Data) async throws -> PhotoExportReceipt {
        try Task.checkCancellation()
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw PhotoExportFailure.denied }
        try Task.checkCancellation()
        let identifier = PhotoIdentifierBox()
        // No await occurs between the final cancellation check and submission.
        // Photos change blocks run off the main actor; only the locked ID crosses callbacks.
        return try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = "public.jpeg"
                options.originalFilename = "TANOCI.jpg"
                request.addResource(with: .photo, data: data, options: options)
                identifier.store(request.placeholderForCreatedAsset?.localIdentifier)
            }, completionHandler: { success, _ in
                if !success {
                    continuation.resume(throwing: PhotoExportFailure.failed)
                } else if let value = identifier.read(), !value.isEmpty {
                    continuation.resume(returning: PhotoExportReceipt(localIdentifier: value))
                } else {
                    continuation.resume(throwing: PhotoExportFailure.unknownOutcome)
                }
            })
        }
    }
}
