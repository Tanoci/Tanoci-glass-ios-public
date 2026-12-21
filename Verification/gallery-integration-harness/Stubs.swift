import Foundation
import TanosiCore

enum CaptureFileDigest {
    static func sha256(_ file: URL) throws -> String {
        let value = try Data(contentsOf: file).reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
        return String(repeating: "0", count: 48) + String(format: "%016llx", value)
    }
}
@MainActor final class GalleryProbe {
    static let shared = GalleryProbe()
    var root = URL(fileURLWithPath: "/unused")
    var names: [String] = []
    var files: [String: Data] = [:]
    var events: [String] = []
    var downloads: [URL] = []
    var inspect: ((String) throws -> Void)?
    var photoFailure: PhotoExportFailure?
    var photoCount = 0
    var holdPhoto = false
    var waiter: CheckedContinuation<PhotoExportReceipt, Error>?
    var closeConfirmed = true
    var permission = true
    var prompts: [Bool] = []
    var windows: [CaptureBackgroundWindow] = []
    var windowGranted = true
    var cancelledAtReceipt = false
    var progressCallbacks: [@Sendable (GlassesTransferProgress) async -> Void] = []
    var holdDownload = false
    var downloadWaiter: CheckedContinuation<Void, Never>?
    func reset(_ root: URL) {
        self.root = root; names = []; files = [:]; events = []; downloads = []; inspect = nil
        photoFailure = nil; photoCount = 0; holdPhoto = false; waiter = nil; closeConfirmed = true
        permission = true; prompts = []; windows = []; windowGranted = true
        cancelledAtReceipt = false
        progressCallbacks = []; holdDownload = false; downloadWaiter = nil
    }
}
@MainActor final class CaptureMediaInspector {
    struct Metadata { let format: CaptureFormat; let durationMillis: Int64?; let playbackReady: Bool }
    func inspect(_ file: URL, name: String) async throws -> Metadata {
        try GalleryProbe.shared.inspect?(name)
        try Task.checkCancellation()
        guard let format = CaptureFormat(name: name) else { throw CaptureStoreFailure.invalidMedia }
        return Metadata(format: format, durationMillis: format.isPhoto ? nil : 100, playbackReady: true)
    }
}
@MainActor final class PhonePhotoLibrary: CapturePhotosWriting {
    func canSaveWithoutPrompt() async -> Bool { GalleryProbe.shared.permission }
    func saveCapture(_ capture: ImportedCapture, file: URL, allowAuthorizationPrompt: Bool) async throws -> PhotoExportReceipt {
        try Task.checkCancellation()
        let probe = GalleryProbe.shared; probe.photoCount += 1; probe.events.append("photos")
        probe.prompts.append(allowAuthorizationPrompt)
        XCTAssertFixtureFileExists(file)
        if let failure = probe.photoFailure { throw failure }
        if probe.holdPhoto {
            let receipt: PhotoExportReceipt = try await withCheckedThrowingContinuation { probe.waiter = $0 }
            probe.cancelledAtReceipt = Task.isCancelled
            return receipt
        }
        return PhotoExportReceipt(localIdentifier: "receipt-" + capture.id.uuidString)
    }
    private func XCTAssertFixtureFileExists(_ file: URL) { precondition(FileManager.default.fileExists(atPath: file.path)) }
}
@MainActor enum CaptureLibrary {
    static var store: ImportedCaptureStore { fatalError("Harness must inject fixture store") }
    static var exporter: CaptureExportCoordinator { fatalError("Harness must inject fixture store") }
}
@MainActor final class CaptureBackgroundWindow {
    private let expiration: @MainActor () -> Void
    private(set) var isValid: Bool
    private(set) var ends = 0
    init(expiration: @escaping @MainActor () -> Void) {
        self.expiration = expiration; isValid = GalleryProbe.shared.windowGranted
        GalleryProbe.shared.windows.append(self)
    }
    func end() { guard isValid else { return }; isValid = false; ends += 1 }
    func expire() { guard isValid else { return }; end(); expiration() }
}
@MainActor final class CaptureExportBackground {
    static let shared = CaptureExportBackground()
    func scheduleIfNeeded() {}
}
@MainActor final class GlassesMediaHTTP {
    struct Download { let temporaryURL: URL; let byteCount: Int64 }
    func index() async throws -> GlassesMediaIndex { try GlassesMediaIndex(data: Data(GalleryProbe.shared.names.joined(separator: "\n").utf8)) }
    func download(name: String, onProgress: @escaping @Sendable (GlassesTransferProgress) async -> Void = { _ in }) async throws -> Download {
        try Task.checkCancellation()
        let probe = GalleryProbe.shared; probe.events.append("download")
        guard let data = probe.files[name] else { throw GlassesTransferFailure.network }
        probe.progressCallbacks.append(onProgress)
        var meter = GlassesTransferMeter()
        _ = meter.sample(received: 0, expected: Int64(data.count), now: 0)
        if let progress = meter.sample(received: Int64(data.count / 2), expected: Int64(data.count), now: 1) { await onProgress(progress) }
        if probe.holdDownload { await withCheckedContinuation { probe.downloadWaiter = $0 } }
        try Task.checkCancellation()
        let file = probe.root.appendingPathComponent("tanoci-glasses-" + UUID().uuidString + ".part")
        try data.write(to: file); probe.downloads.append(file)
        return Download(temporaryURL: file, byteCount: Int64(data.count))
    }
}
@MainActor final class GlassesMediaConnection {
    var onFailure: (@MainActor (Error) -> Void)?
    private var closed = false
    func open(device: UUID) async throws -> GlassesMediaHTTP { GalleryProbe.shared.events.append("open"); return GlassesMediaHTTP() }
    func close() async -> Bool {
        if !closed { GalleryProbe.shared.events.append("close"); closed = true }
        return GalleryProbe.shared.closeConfirmed
    }
}
