import Foundation
import TanosiCore
@MainActor enum CaptureLibrary {
    static var store: ImportedCaptureStore!
    static var exporter: CaptureExportCoordinator!
}
@MainActor final class PhonePhotoLibrary: CapturePhotosWriting {
    static var permission = true
    static var hold = false
    static var calls = 0
    static var prompts: [Bool] = []
    static var waiter: CheckedContinuation<PhotoExportReceipt, Error>?
    func canSaveWithoutPrompt() async -> Bool { Self.permission }
    func saveCapture(_ capture: ImportedCapture, file: URL, allowAuthorizationPrompt: Bool) async throws -> PhotoExportReceipt {
        try Task.checkCancellation()
        Self.calls += 1; Self.prompts.append(allowAuthorizationPrompt)
        if Self.hold { return try await withCheckedThrowingContinuation { Self.waiter = $0 } }
        return PhotoExportReceipt(localIdentifier: "bg-committed")
    }
    static func reset() { permission = true; hold = false; calls = 0; prompts = []; waiter = nil }
}
