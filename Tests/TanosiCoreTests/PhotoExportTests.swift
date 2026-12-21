import Foundation
import XCTest
@testable import TanosiCore

private actor TestPhotoWriter: PhotoLibraryWriting {
    private(set) var calls = 0
    private var continuation: CheckedContinuation<PhotoExportReceipt, Error>?
    func saveJPEG(_ data: Data) async throws -> PhotoExportReceipt {
        calls += 1
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func finish(_ id: String = "asset/L0/001") {
        let pending = continuation; continuation = nil
        pending?.resume(returning: PhotoExportReceipt(localIdentifier: id))
    }
    func fail() {
        let pending = continuation; continuation = nil
        pending?.resume(throwing: PhotoExportFailure.failed)
    }
}

final class PhotoExportTests: XCTestCase {
    private let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 0xff, 0xd9])
    private func started(_ writer: TestPhotoWriter, count: Int = 1) async {
        for _ in 0..<1_000 {
            let calls = await writer.calls
            if calls == count { return }
            await Task.yield()
        }
        XCTFail("Writer did not start")
    }
    func testPhotoExportInvalidImageDoesNotRequestPhotosAccess() async {
        let writer = TestPhotoWriter(); let exporter = PhotoExportCoordinator(writer: writer)
        do { _ = try await exporter.export(photoID: UUID(), jpeg: Data([1, 2])); XCTFail("Must reject invalid bytes") }
        catch { XCTAssertEqual(error as? PhotoExportFailure, .invalidPhoto) }
        let calls = await writer.calls; XCTAssertEqual(calls, 0)
    }
    func testPhotoExportKnownReceiptSuppressesDuplicateWrite() async throws {
        let writer = TestPhotoWriter(); let exporter = PhotoExportCoordinator(writer: writer); let id = UUID()
        let job = Task { try await exporter.export(photoID: id, jpeg: jpeg) }
        await started(writer); await writer.finish()
        let first = try await job.value
        let again = try await exporter.export(photoID: id, jpeg: jpeg)
        XCTAssertEqual(first.localIdentifier, again.localIdentifier)
        XCTAssertFalse(first.alreadySaved); XCTAssertTrue(again.alreadySaved)
        let calls = await writer.calls; XCTAssertEqual(calls, 1)
    }
    func testPhotoExportConcurrentPhotosCannotOverlapPhysicalWrite() async throws {
        let writer = TestPhotoWriter(); let exporter = PhotoExportCoordinator(writer: writer); let id = UUID()
        let job = Task { try await exporter.export(photoID: id, jpeg: jpeg) }
        await started(writer)
        for next in [id, UUID()] {
            do { _ = try await exporter.export(photoID: next, jpeg: jpeg); XCTFail("Must hold write barrier") }
            catch { XCTAssertEqual(error as? PhotoExportFailure, .busy) }
        }
        await writer.finish(); _ = try await job.value
        let calls = await writer.calls; XCTAssertEqual(calls, 1)
    }
    func testPhotoExportCancellationAfterCommitRetainsReceiptAndBarrier() async throws {
        let writer = TestPhotoWriter(); let exporter = PhotoExportCoordinator(writer: writer); let id = UUID()
        let job = Task { try await exporter.export(photoID: id, jpeg: jpeg) }
        await started(writer); job.cancel()
        do { _ = try await exporter.export(photoID: id, jpeg: jpeg); XCTFail("Cancellation is not rollback") }
        catch { XCTAssertEqual(error as? PhotoExportFailure, .busy) }
        await writer.finish(); _ = try await job.value
        let again = try await exporter.export(photoID: id, jpeg: jpeg)
        XCTAssertTrue(again.alreadySaved)
        let calls = await writer.calls; XCTAssertEqual(calls, 1)
    }
    func testPhotoExportMissingPhysicalReceiptBlocksBlindRetry() async {
        let writer = TestPhotoWriter(); let exporter = PhotoExportCoordinator(writer: writer); let id = UUID()
        let job = Task { try await exporter.export(photoID: id, jpeg: jpeg) }
        await started(writer); await writer.finish("")
        do { _ = try await job.value; XCTFail("Must not report confirmed saved") }
        catch { XCTAssertEqual(error as? PhotoExportFailure, .unknownOutcome) }
        do { _ = try await exporter.export(photoID: id, jpeg: jpeg); XCTFail("No blind retry") }
        catch { XCTAssertEqual(error as? PhotoExportFailure, .unknownOutcome) }
        let calls = await writer.calls; XCTAssertEqual(calls, 1)
    }
    func testPhotoExportConfirmedFailureAllowsExplicitRetry() async throws {
        let writer = TestPhotoWriter(); let exporter = PhotoExportCoordinator(writer: writer); let id = UUID()
        let first = Task { try await exporter.export(photoID: id, jpeg: jpeg) }
        await started(writer); await writer.fail()
        do { _ = try await first.value; XCTFail("Save failed") }
        catch { XCTAssertEqual(error as? PhotoExportFailure, .failed) }
        let retry = Task { try await exporter.export(photoID: id, jpeg: jpeg) }
        await started(writer, count: 2); await writer.finish()
        let receipt = try await retry.value; XCTAssertFalse(receipt.alreadySaved)
        let calls = await writer.calls; XCTAssertEqual(calls, 2)
    }
}
