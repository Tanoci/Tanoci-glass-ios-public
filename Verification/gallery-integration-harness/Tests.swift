import XCTest
import TanosiCore
@testable import GalleryIntegrationHarness

final class GalleryIntegrationHarnessTests: XCTestCase {
    @MainActor private struct Fixture {
        let root: URL
        let store: ImportedCaptureStore
        let model: GlassesGalleryModel
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("tanoci-gallery-harness-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            GalleryProbe.shared.reset(root)
            store = ImportedCaptureStore(directory: root.appendingPathComponent("originals"), temporaryDirectory: root,
                                         digest: { try CaptureFileDigest.sha256($0) })
            model = GlassesGalleryModel(store: store)
            let device = UUID(); model.configure(currentDevice: { device }, makeConnection: { GlassesMediaConnection() })
        }
        func cleanup() { try? FileManager.default.removeItem(at: root) }
        func files(_ names: [String]) {
            let probe = GalleryProbe.shared; probe.names = names
            for (i, name) in names.enumerated() { probe.files[name] = Data([1, 2, UInt8(i + 3), 4]) }
        }
    }
    @MainActor private func wait(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Expected gallery transition did not arrive"); throw GlassesTransferFailure.incomplete
    }
    @MainActor func testGalleryStagesOriginalsClosesNetworkThenCommitsPhotosAndRemovesTemporaryFiles() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg", "b.mp4"])
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        let probe = GalleryProbe.shared
        XCTAssertEqual(probe.events, ["open", "download", "download", "close", "photos", "photos"])
        XCTAssertEqual(f.model.completed, 2); XCTAssertEqual(f.model.total, 2)
        XCTAssertEqual(f.model.captures.count, 2)
        XCTAssertTrue(f.model.captures.allSatisfy { $0.exportState == .saved })
        XCTAssertTrue(probe.downloads.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        let reopened = try await f.store.load(); XCTAssertEqual(reopened.count, 2)
    }
    @MainActor func testGalleryRepeatedDownloadDoesNotDuplicateOriginalOrPhotosCommit() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        let oldID = f.model.captures.first?.id
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        XCTAssertEqual(f.model.captures.count, 1); XCTAssertEqual(f.model.captures.first?.id, oldID)
        XCTAssertEqual(GalleryProbe.shared.photoCount, 1)
    }
    @MainActor func testGalleryPartialNetworkFailureRetainsAndExportsAlreadyAcceptedFile() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg", "missing.mp4"])
        GalleryProbe.shared.files.removeValue(forKey: "missing.mp4")
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        XCTAssertEqual(f.model.completed, 1); XCTAssertEqual(f.model.total, 2)
        XCTAssertEqual(f.model.message, GlassesTransferFailure.network.message)
        XCTAssertEqual(f.model.captures.first?.exportState, .saved)
        XCTAssertEqual(GalleryProbe.shared.events, ["open", "download", "download", "close", "photos"])
    }
    @MainActor func testGalleryCancellationDuringInspectionRemovesTemporaryWithoutPublishingPartialCapture() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        GalleryProbe.shared.inspect = { _ in f.model.requestStop() }
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        XCTAssertTrue(f.model.captures.isEmpty); XCTAssertEqual(GalleryProbe.shared.photoCount, 0)
        XCTAssertTrue(GalleryProbe.shared.downloads.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertTrue(f.model.message?.contains("중지") == true)
    }
    @MainActor func testGalleryPermissionFailureIsRetryableWithoutAnotherGlassesConnection() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg", "b.jpg"])
        GalleryProbe.shared.photoFailure = .denied
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        XCTAssertEqual(GalleryProbe.shared.photoCount, 1)
        XCTAssertFalse(f.model.captures.contains { $0.exportState == .pending })
        XCTAssertTrue(f.model.exportMessage?.contains(PhotoExportFailure.denied.message) == true)
        GalleryProbe.shared.photoFailure = nil
        f.model.retryPhotosExport(); try await wait { !f.model.busy }
        XCTAssertTrue(f.model.captures.allSatisfy { $0.exportState == .saved })
        XCTAssertEqual(GalleryProbe.shared.events.filter { $0 == "open" }.count, 1)
    }
    @MainActor func testGalleryUnknownPhotosOutcomeCannotBeAutomaticallyRetried() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        GalleryProbe.shared.photoFailure = .unknownOutcome
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        XCTAssertEqual(f.model.captures.first?.exportState, .pending)
        GalleryProbe.shared.photoFailure = nil
        f.model.retryPhotosExport(); try await wait { !f.model.busy }
        XCTAssertEqual(GalleryProbe.shared.photoCount, 1)
        XCTAssertEqual(f.model.captures.first?.exportState, .pending)
        XCTAssertTrue(f.model.exportMessage?.contains("확인 필요 1개") == true)
    }
    @MainActor func testGalleryCancellationAfterPhotosSubmissionStillPersistsActualReceipt() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        GalleryProbe.shared.holdPhoto = true
        f.model.importFromGlasses(); try await wait { GalleryProbe.shared.waiter != nil }
        f.model.requestStop()
        GalleryProbe.shared.waiter?.resume(returning: PhotoExportReceipt(localIdentifier: "already-committed"))
        GalleryProbe.shared.waiter = nil
        try await wait { !f.model.busy }
        XCTAssertEqual(f.model.captures.first?.photosIdentifier, "already-committed")
        XCTAssertEqual(f.model.captures.first?.exportState, .saved)
    }
    @MainActor func testGalleryUnconfirmedLinkRetirementIsVisibleAndDoesNotEraseOriginal() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        GalleryProbe.shared.closeConfirmed = false
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        XCTAssertTrue(f.model.message?.contains("종료를 확인하지 못했어요") == true)
        XCTAssertEqual(f.model.captures.count, 1)
    }
    @MainActor func testGalleryUnsupportedRemoteFileAndAudioAreNotMisreportedAsPhotosAssets() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.opus", "other.bin"])
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        XCTAssertEqual(f.model.completed, 1); XCTAssertEqual(f.model.total, 1)
        XCTAssertEqual(GalleryProbe.shared.photoCount, 0)
        XCTAssertTrue(f.model.message?.contains("지원하지 않는 파일 1개") == true)
        XCTAssertEqual(f.model.captures.first?.format, .opus)
    }
    @MainActor func testGalleryBackgroundAllowsSubmittedPhotosReceiptWithoutHoldingHardwareShutdown() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        let probe = GalleryProbe.shared; probe.holdPhoto = true
        f.model.importFromGlasses(); try await wait { probe.waiter != nil }
        f.model.enterBackground()
        await f.model.stopHardware()
        XCTAssertTrue(f.model.busy); XCTAssertTrue(probe.windows[0].isValid)
        probe.waiter?.resume(returning: PhotoExportReceipt(localIdentifier: "background-receipt")); probe.waiter = nil
        try await wait { !f.model.busy }
        XCTAssertFalse(probe.cancelledAtReceipt)
        XCTAssertEqual(f.model.captures.first?.photosIdentifier, "background-receipt")
        XCTAssertEqual(probe.windows[0].ends, 1)
    }
    @MainActor func testGalleryExpirationEndsAssertionImmediatelyButRetainsLateRealReceipt() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        let probe = GalleryProbe.shared; probe.holdPhoto = true
        f.model.importFromGlasses(); try await wait { probe.waiter != nil }
        probe.windows[0].expire()
        XCTAssertFalse(probe.windows[0].isValid); XCTAssertTrue(f.model.busy)
        probe.waiter?.resume(returning: PhotoExportReceipt(localIdentifier: "expired-receipt")); probe.waiter = nil
        try await wait { !f.model.busy }
        XCTAssertTrue(probe.cancelledAtReceipt)
        XCTAssertEqual(f.model.captures.first?.photosIdentifier, "expired-receipt")
        XCTAssertEqual(probe.windows[0].ends, 1)
    }
    @MainActor func testGalleryNoBackgroundGrantCancelsAtBackgroundAndStillPersistsSubmittedReceipt() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        let probe = GalleryProbe.shared; probe.holdPhoto = true; probe.windowGranted = false
        f.model.importFromGlasses(); try await wait { probe.waiter != nil }
        f.model.enterBackground()
        probe.waiter?.resume(returning: PhotoExportReceipt(localIdentifier: "no-grant-receipt")); probe.waiter = nil
        try await wait { !f.model.busy }
        XCTAssertTrue(probe.cancelledAtReceipt)
        XCTAssertEqual(f.model.captures.first?.photosIdentifier, "no-grant-receipt")
        XCTAssertEqual(probe.windows[0].ends, 0)
    }
    @MainActor func testGalleryBackgroundStopsTransferBeforeAcceptAndRejectsNewUserTransferUntilResume() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        let probe = GalleryProbe.shared
        probe.inspect = { _ in f.model.enterBackground() }
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        XCTAssertTrue(f.model.captures.isEmpty); XCTAssertEqual(probe.photoCount, 0)
        f.model.importFromGlasses(); f.model.retryPhotosExport()
        XCTAssertFalse(f.model.busy); XCTAssertEqual(probe.events.filter { $0 == "open" }.count, 1)
        XCTAssertEqual(probe.windows[0].ends, 1)
    }
    @MainActor func testGalleryForegroundResumesDurableQueueWithoutAuthorizationPromptOrAnotherConnection() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        let probe = GalleryProbe.shared; probe.photoFailure = .denied
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        f.model.enterBackground(); probe.photoFailure = nil
        f.model.resume(); try await wait { !f.model.busy }
        XCTAssertEqual(probe.prompts, [true, false])
        XCTAssertEqual(probe.events.filter { $0 == "open" }.count, 1)
        XCTAssertEqual(f.model.captures.first?.exportState, .saved)
        XCTAssertTrue(probe.windows.allSatisfy { $0.ends == 1 })
    }
    @MainActor func testGalleryForegroundWithoutPermissionDoesNotSubmitPhotosOrConsumeRetryBudget() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        let probe = GalleryProbe.shared; probe.photoFailure = .denied
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        probe.permission = false; probe.photoFailure = nil
        f.model.resume(); try await wait { !f.model.busy }
        XCTAssertEqual(probe.photoCount, 1)
        XCTAssertEqual(f.model.captures.first?.exportAttempts, 1)
        XCTAssertEqual(f.model.captures.first?.exportState, .retryable)
    }
    @MainActor func testGalleryProgressIsBytesOnlyAndLateCancelledUpdateCannotPublishCompletion() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        let probe = GalleryProbe.shared; probe.holdDownload = true
        f.model.importFromGlasses(); try await wait { probe.downloadWaiter != nil }
        XCTAssertEqual(f.model.downloadProgress?.percent, 50); XCTAssertEqual(f.model.completed, 0); XCTAssertTrue(f.model.captures.isEmpty)
        f.model.requestStop(); probe.downloadWaiter?.resume(); probe.downloadWaiter = nil
        try await wait { !f.model.busy }
        var meter = GlassesTransferMeter()
        let late = try XCTUnwrap(meter.sample(received: 4, expected: 4, now: 1))
        await probe.progressCallbacks[0](late)
        XCTAssertNil(f.model.downloadProgress); XCTAssertEqual(f.model.completed, 0)
    }
    @MainActor func testGalleryPreviousFileProgressCannotOverwriteNextFileProgress() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg", "b.jpg"])
        let probe = GalleryProbe.shared; probe.holdDownload = true
        f.model.importFromGlasses(); try await wait { probe.downloadWaiter != nil }
        let first = probe.progressCallbacks[0]
        probe.downloadWaiter?.resume(); probe.downloadWaiter = nil
        try await wait { probe.downloadWaiter != nil && probe.progressCallbacks.count == 2 }
        var meter = GlassesTransferMeter()
        await first(try XCTUnwrap(meter.sample(received: 4, expected: 4, now: 1)))
        XCTAssertEqual(f.model.downloadProgress?.percent, 50); XCTAssertEqual(f.model.completed, 1)
        probe.downloadWaiter?.resume(); probe.downloadWaiter = nil
        try await wait { !f.model.busy }; XCTAssertEqual(f.model.completed, 2); XCTAssertNil(f.model.downloadProgress)
    }
    @MainActor func testGalleryPreviousImportProgressCannotOverwriteNewImportGeneration() async throws {
        let f = try Fixture(); defer { f.cleanup() }; f.files(["a.jpg"])
        let probe = GalleryProbe.shared
        f.model.importFromGlasses(); try await wait { !f.model.busy }
        let old = probe.progressCallbacks[0]; probe.holdDownload = true
        f.model.importFromGlasses(); try await wait { probe.downloadWaiter != nil }
        var meter = GlassesTransferMeter()
        await old(try XCTUnwrap(meter.sample(received: 4, expected: 4, now: 1)))
        XCTAssertEqual(f.model.downloadProgress?.percent, 50); XCTAssertEqual(f.model.completed, 0)
        probe.downloadWaiter?.resume(); probe.downloadWaiter = nil
        try await wait { !f.model.busy }; XCTAssertEqual(probe.photoCount, 1)
    }
}
