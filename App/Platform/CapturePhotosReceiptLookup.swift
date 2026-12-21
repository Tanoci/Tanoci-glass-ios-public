import Foundation
import Photos
import CryptoKit
import TanosiCore

enum CapturePhotosReceiptLookup {
    static func find(_ capture: ImportedCapture, in album: PHAssetCollection) async throws -> PhotoExportReceipt? {
        guard capture.byteCount > 0, capture.byteCount <= capture.format.maximumBytes else { return nil }
        let assets = PHAsset.fetchAssets(in: album, options: nil)
        let filename = "TANOCI-" + capture.filename
        let kind: PHAssetResourceType = capture.format.isVideo ? .video : .photo
        for index in 0..<assets.count {
            try Task.checkCancellation()
            let asset = assets.object(at: index)
            for resource in PHAssetResource.assetResources(for: asset) where resource.type == kind && resource.originalFilename == filename {
                try Task.checkCancellation()
                // Filename alone is not a receipt. Read only a matching app
                // original and verify byte count plus its persisted SHA-256.
                if await CapturePhotosDigest.matches(resource, bytes: capture.byteCount, hash: capture.sha256) {
                    return PhotoExportReceipt(localIdentifier: asset.localIdentifier, alreadySaved: true)
                }
            }
        }
        try Task.checkCancellation()
        return nil
    }
}

/// Bounded streaming digest: no full video allocation, iCloud download, temporary
/// file, or Photos mutation. Late data/completions after timeout are discarded.
private final class CapturePhotosDigest: @unchecked Sendable {
    private let lock = NSLock()
    private let expectedBytes: Int64
    private let expectedHash: String
    private var digest = SHA256()
    private var bytes: Int64 = 0
    private var lastDataAt = ProcessInfo.processInfo.systemUptime
    private var finished = false
    private var aborted = false
    private var continuation: CheckedContinuation<Bool, Never>?
    private var request: PHAssetResourceDataRequestID?
    private var deadline: Task<Void, Never>?
    private init(bytes: Int64, hash: String) { expectedBytes = bytes; expectedHash = hash }
    static func matches(_ resource: PHAssetResource, bytes: Int64, hash: String) async -> Bool {
        let probe = CapturePhotosDigest(bytes: bytes, hash: hash)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard probe.begin(continuation) else { return }
                let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = false
                let request = PHAssetResourceManager.default().requestData(for: resource, options: options,
                    dataReceivedHandler: { probe.append($0) }, completionHandler: { probe.complete(success: $0 == nil) })
                probe.register(request)
                probe.setDeadline(Task {
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                        if probe.inactive() { probe.abort(); return }
                    }
                })
            }
        } onCancel: { probe.abort() }
    }
    private func begin(_ value: CheckedContinuation<Bool, Never>) -> Bool {
        lock.lock()
        if finished { lock.unlock(); value.resume(returning: false); return false }
        continuation = value; lock.unlock(); return true
    }
    private func register(_ value: PHAssetResourceDataRequestID) {
        lock.lock(); let retired = finished, cancelRequest = aborted
        if !retired { request = value }; lock.unlock()
        if cancelRequest { PHAssetResourceManager.default().cancelDataRequest(value) }
    }
    private func setDeadline(_ value: Task<Void, Never>) {
        lock.lock(); let retired = finished
        if !retired { deadline = value }; lock.unlock()
        if retired { value.cancel() }
    }
    private func append(_ data: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        guard Int64(data.count) <= expectedBytes - bytes else { lock.unlock(); abort(); return }
        bytes += Int64(data.count); digest.update(data: data)
        if !data.isEmpty { lastDataAt = ProcessInfo.processInfo.systemUptime }
        lock.unlock()
    }
    private func inactive() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return finished || ProcessInfo.processInfo.systemUptime - lastDataAt >= 15
    }
    private func complete(success: Bool) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        let matches = success && bytes == expectedBytes && digest.finalize().map { String(format: "%02x", $0) }.joined() == expectedHash
        finished = true; request = nil
        let callback = continuation, timer = deadline; continuation = nil; deadline = nil; lock.unlock()
        timer?.cancel(); callback?.resume(returning: matches)
    }
    private func abort() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true; aborted = true
        let callback = continuation, timer = deadline, id = request
        continuation = nil; deadline = nil; request = nil; lock.unlock()
        if let id { PHAssetResourceManager.default().cancelDataRequest(id) }
        timer?.cancel(); callback?.resume(returning: false)
    }
}
