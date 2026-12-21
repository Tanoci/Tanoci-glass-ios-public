import Foundation

public enum PhotoExportFailure: Error, Equatable, Sendable {
    case denied, invalidPhoto, busy, failed, unknownOutcome
    public var message: String {
        switch self {
        case .denied: return "사진 앱에 추가할 권한이 필요해요. iPhone 설정에서 타노시의 사진 권한을 확인해 주세요."
        case .invalidPhoto: return "저장할 사진을 읽지 못했어요. 다른 사진을 선택해 주세요."
        case .busy: return "이전 사진 저장을 마무리하고 있어요. 잠시 후 다시 확인해 주세요."
        case .failed: return "사진 앱에 저장하지 못했어요. 저장 공간과 사진 권한을 확인해 주세요."
        case .unknownOutcome: return "사진 저장 결과를 확인하지 못했어요. 중복 저장을 피하려면 먼저 사진 앱에서 확인해 주세요."
        }
    }
}
public struct PhotoExportReceipt: Equatable, Sendable {
    public let localIdentifier: String
    public let alreadySaved: Bool
    public init(localIdentifier: String, alreadySaved: Bool = false) {
        self.localIdentifier = localIdentifier; self.alreadySaved = alreadySaved
    }
}
public protocol PhotoLibraryWriting: Sendable {
    /// Check cancellation before committing. Once committed, await the real
    /// Photos completion even if the caller leaves; cancellation is not rollback.
    func saveJPEG(_ data: Data) async throws -> PhotoExportReceipt
}

/// One Photos transaction at a time, including after a screen's task is cancelled.
/// Successful receipts suppress duplicate taps/retries for this app lifetime.
public actor PhotoExportCoordinator {
    private let writer: any PhotoLibraryWriting
    private var inFlight = false
    private var saved: [UUID: PhotoExportReceipt] = [:]
    private var uncertain: Set<UUID> = []
    public init(writer: any PhotoLibraryWriting) { self.writer = writer }

    public func export(photoID: UUID, jpeg: Data) async throws -> PhotoExportReceipt {
        try Task.checkCancellation()
        if let receipt = saved[photoID] { return PhotoExportReceipt(localIdentifier: receipt.localIdentifier, alreadySaved: true) }
        guard !uncertain.contains(photoID) else { throw PhotoExportFailure.unknownOutcome }
        guard !inFlight else { throw PhotoExportFailure.busy }
        guard jpeg.count >= 4, jpeg.count <= 20 * 1_024 * 1_024,
              jpeg.starts(with: [0xff, 0xd8, 0xff]), jpeg.suffix(2) == Data([0xff, 0xd9]) else {
            throw PhotoExportFailure.invalidPhoto
        }
        // Same bound as the app's managed photo library; no unbounded receipt history.
        guard saved.count + uncertain.count < 1_000 else { throw PhotoExportFailure.failed }
        inFlight = true
        defer { inFlight = false }
        do {
            let receipt = try await writer.saveJPEG(jpeg)
            guard !receipt.localIdentifier.isEmpty, receipt.localIdentifier.utf8.count <= 1_024,
                  receipt.localIdentifier.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                throw PhotoExportFailure.unknownOutcome
            }
            // Do not discard a successful physical receipt because UI was cancelled.
            saved[photoID] = receipt
            return receipt
        } catch {
            if error as? PhotoExportFailure == .unknownOutcome { uncertain.insert(photoID) }
            throw error
        }
    }
}
