import XCTest
@testable import TanosiCore

final class CaptureExportCoordinatorTests: XCTestCase {
    func testPendingReceiptCanBePositivelyRecoveredWithoutSecondSubmission() async throws {
        let f = try Fixture(); defer { f.clean() }; let capture = try await f.add()
        _ = try await f.store.beginExport(id: capture.id)
        await f.writer.setRecovered("existing-asset")
        let report = try await f.coordinator.run(mode: .userInitiated)
        XCTAssertEqual(report.saved, 1); XCTAssertEqual(report.uncertain, 0)
        let rows = try await f.store.load(); XCTAssertEqual(rows[0].photosIdentifier, "existing-asset")
        let writes = await f.writer.calls, reads = await f.writer.recoveryCalls
        XCTAssertEqual(writes, 0); XCTAssertEqual(reads, 1)
    }
    func testMissingReceiptNeverAuthorizesAnotherAssetSubmission() async throws {
        let f = try Fixture(); defer { f.clean() }; let capture = try await f.add()
        let attempt = try await f.store.beginExport(id: capture.id)
        _ = try await f.coordinator.run(mode: .userInitiated)
        let report = try await f.coordinator.run(mode: .userInitiated)
        XCTAssertEqual(report.uncertain, 1); XCTAssertEqual(report.waiting, 0)
        let rows = try await f.store.load(); XCTAssertEqual(rows[0].exportAttempt, attempt)
        let writes = await f.writer.calls; XCTAssertEqual(writes, 0)
    }
    func testReceiptLookupFailurePreservesPendingJournal() async throws {
        let f = try Fixture(); defer { f.clean() }; let capture = try await f.add()
        _ = try await f.store.beginExport(id: capture.id); await f.writer.setRecoveryFailure(.denied)
        let report = try await f.coordinator.run(mode: .userInitiated)
        XCTAssertEqual(report.uncertain, 1); let writes = await f.writer.calls; XCTAssertEqual(writes, 0)
    }
    func testEmptyRecoveredIdentifierCannotResolveUncertainty() async throws {
        let f = try Fixture(); defer { f.clean() }; let capture = try await f.add()
        _ = try await f.store.beginExport(id: capture.id); await f.writer.setRecovered("")
        let report = try await f.coordinator.run(mode: .userInitiated)
        XCTAssertEqual(report.saved, 0); XCTAssertEqual(report.uncertain, 1)
    }
    func testAutomaticPendingCheckDoesNotScanPhotos() async throws {
        let f = try Fixture(); defer { f.clean() }; let capture = try await f.add()
        _ = try await f.store.beginExport(id: capture.id); await f.writer.setRecovered("existing")
        let report = try await f.coordinator.run(mode: .automatic)
        XCTAssertEqual(report.uncertain, 1); let reads = await f.writer.recoveryCalls; XCTAssertEqual(reads, 0)
    }
    func testAlreadySavedReceiptNeverRequestsReconciliation() async throws {
        let f = try Fixture(); defer { f.clean() }; _ = try await f.add()
        _ = try await f.coordinator.run(mode: .userInitiated)
        _ = try await f.coordinator.run(mode: .userInitiated)
        let reads = await f.writer.recoveryCalls, writes = await f.writer.calls
        XCTAssertEqual(reads, 0); XCTAssertEqual(writes, 1)
    }
    func testReceiptRecoveredAfterCallerCancellationStillPersists() async throws {
        let f = try Fixture(); defer { f.clean() }; let capture = try await f.add()
        _ = try await f.store.beginExport(id: capture.id); await f.writer.setRecoveryHold(true)
        let task = Task { try await f.coordinator.run(mode: .userInitiated) }
        for _ in 0..<200 {
            let ready = await f.writer.recoveryWaiting
            if ready { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let waiting = await f.writer.recoveryWaiting; XCTAssertTrue(waiting)
        task.cancel(); await f.writer.finishRecovery("verified-before-cancel")
        let report = try await task.value; XCTAssertEqual(report.saved, 1); XCTAssertTrue(report.cancelled)
        let writes = await f.writer.calls; XCTAssertEqual(writes, 0)
    }
    func testSelectedExportDoesNotSaveUnselectedGlassesPhoto() async throws {
        let f = try Fixture(); defer { f.clean() }
        let selected = try await f.add()
        let other = try await f.add(bytes: [5, 6, 7, 8], name: "b.jpg")
        _ = try await f.coordinator.run(mode: .userInitiated, selectedIDs: [selected.id])
        let rows = try await f.store.load()
        XCTAssertEqual(rows.first { $0.id == selected.id }?.exportState, .saved)
        XCTAssertEqual(rows.first { $0.id == other.id }?.exportState, .notRequested)
        let calls = await f.writer.calls
        XCTAssertEqual(calls, 1)
    }

    private struct Fixture {
        let root: URL
        let store: ImportedCaptureStore
        let writer = PhotosProbe()
        var coordinator: CaptureExportCoordinator { CaptureExportCoordinator(store: store, writer: writer) }
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("tanoci-export-tests-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = ImportedCaptureStore(directory: root.appendingPathComponent("originals"), temporaryDirectory: root, digest: { file in
                let bytes = try Data(contentsOf: file)
                let sum = bytes.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
                return String(repeating: "0", count: 48) + String(format: "%016llx", sum)
            })
        }
        func add(bytes: [UInt8] = [1, 2, 3, 4], name: String = "a.jpg") async throws -> ImportedCapture {
            let url = root.appendingPathComponent("tanoci-glasses-" + UUID().uuidString + ".part")
            try Data(bytes).write(to: url)
            return try await store.accept(temporary: url, sourceName: name, format: .jpeg, byteCount: Int64(bytes.count), durationMillis: nil, playbackReady: true)
        }
        func clean() { try? FileManager.default.removeItem(at: root) }
    }
    private func waitForSubmission(_ writer: PhotosProbe) async throws {
        for _ in 0..<200 {
            let waiting = await writer.waiting
            if waiting { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Photos submission did not arrive"); throw PhotoExportFailure.failed
    }
    func testExportWorkerPersistsSuccessAndDoesNotSubmitAgain() async throws {
        let f = try Fixture(); defer { f.clean() }; _ = try await f.add()
        let first = try await f.coordinator.run(mode: .userInitiated)
        let second = try await f.coordinator.run(mode: .automatic)
        XCTAssertEqual(first.saved, 1); XCTAssertEqual(second.saved, 1); XCTAssertEqual(second.waiting, 0)
        let calls = await f.writer.calls; XCTAssertEqual(calls, 1)
    }
    func testExportWorkerUnknownReceiptSurvivesReplacementWorkerWithoutDuplicate() async throws {
        let f = try Fixture(); defer { f.clean() }; _ = try await f.add()
        await f.writer.setFailure(.unknownOutcome)
        let first = try await f.coordinator.run(mode: .userInitiated)
        await f.writer.setFailure(nil)
        let second = try await f.coordinator.run(mode: .automatic)
        XCTAssertEqual(first.uncertain, 1); XCTAssertEqual(second.uncertain, 1)
        let calls = await f.writer.calls; XCTAssertEqual(calls, 1)
    }
    func testExportWorkerAutomaticRunNeverPromptsForPermission() async throws {
        let f = try Fixture(); defer { f.clean() }; _ = try await f.add()
        await f.writer.setAuthorized(false)
        let report = try await f.coordinator.run(mode: .automatic)
        XCTAssertTrue(report.authorizationRequired); XCTAssertEqual(report.waiting, 1)
        let calls = await f.writer.calls; XCTAssertEqual(calls, 0)
        await f.writer.setFailure(.denied)
        let manual = try await f.coordinator.run(mode: .userInitiated)
        XCTAssertTrue(manual.authorizationRequired)
        let prompts = await f.writer.prompts; XCTAssertEqual(prompts, [true])
    }
    func testExportWorkerNoQueuedWorkDoesNotReportUnnecessaryPermissionFailure() async throws {
        let f = try Fixture(); defer { f.clean() }
        await f.writer.setAuthorized(false)
        let empty = try await f.coordinator.run(mode: .automatic)
        XCTAssertFalse(empty.authorizationRequired); XCTAssertEqual(empty.waiting, 0)
        _ = try await f.add(); await f.writer.setAuthorized(true)
        _ = try await f.coordinator.run(mode: .automatic)
        await f.writer.setAuthorized(false)
        let saved = try await f.coordinator.run(mode: .automatic)
        XCTAssertFalse(saved.authorizationRequired); XCTAssertEqual(saved.saved, 1)
        let calls = await f.writer.calls; XCTAssertEqual(calls, 1)
    }
    func testExportWorkerAutomaticRetriesAreBoundedAndExplicitActionStartsNewBudget() async throws {
        let f = try Fixture(); defer { f.clean() }; _ = try await f.add()
        await f.writer.setFailure(.failed)
        for _ in 0..<3 { _ = try await f.coordinator.run(mode: .automatic) }
        let exhausted = try await f.coordinator.run(mode: .automatic)
        let count = await f.writer.calls; XCTAssertEqual(count, 3)
        XCTAssertEqual(exhausted.waiting, 0); XCTAssertEqual(exhausted.failed, 1)
        let manual = try await f.coordinator.run(mode: .userInitiated)
        XCTAssertEqual(manual.waiting, 1); XCTAssertEqual(manual.failed, 0)
        await f.writer.setFailure(nil)
        let recovered = try await f.coordinator.run(mode: .automatic)
        XCTAssertEqual(recovered.saved, 1)
        let rows = try await f.store.load(); XCTAssertEqual(rows[0].exportAttempts, 2)
    }
    func testExportWorkerMissingSourceConsumesBoundedRetryWithoutCallingPhotos() async throws {
        let f = try Fixture(); defer { f.clean() }; let capture = try await f.add()
        let file = try await f.store.file(id: capture.id); try FileManager.default.removeItem(at: file)
        for _ in 0..<4 { _ = try await f.coordinator.run(mode: .automatic) }
        let report = try await f.coordinator.report(); XCTAssertEqual(report.failed, 1)
        let calls = await f.writer.calls; XCTAssertEqual(calls, 0)
    }
    func testExportWorkerCancellationAfterSubmissionRetainsActualPhotosReceipt() async throws {
        let f = try Fixture(); defer { f.clean() }; _ = try await f.add()
        await f.writer.setHold(true)
        let worker = f.coordinator
        let task = Task { try await worker.run(mode: .userInitiated) }
        try await waitForSubmission(f.writer); task.cancel()
        await f.writer.finish()
        let report = try await task.value
        XCTAssertEqual(report.saved, 1); XCTAssertTrue(report.cancelled)
        let rows = try await f.store.load(); XCTAssertEqual(rows[0].photosIdentifier, "committed")
    }
    func testExportWorkerRejectsConcurrentForegroundAndBackgroundBatch() async throws {
        let f = try Fixture(); defer { f.clean() }; _ = try await f.add()
        await f.writer.setHold(true)
        let worker = f.coordinator, task = Task { try await worker.run(mode: .userInitiated) }
        try await waitForSubmission(f.writer)
        do { _ = try await worker.run(mode: .automatic); XCTFail() }
        catch { XCTAssertEqual(error as? PhotoExportFailure, .busy) }
        await f.writer.finish(); _ = try await task.value
        let calls = await f.writer.calls; XCTAssertEqual(calls, 1)
    }
    func testExportWorkerInvalidSuccessfulIdentifierRemainsUncertain() async throws {
        let f = try Fixture(); defer { f.clean() }; _ = try await f.add()
        await f.writer.setIdentifier("")
        let report = try await f.coordinator.run(mode: .userInitiated)
        XCTAssertEqual(report.saved, 0); XCTAssertEqual(report.uncertain, 1); XCTAssertEqual(report.waiting, 0)
    }
    func testExportJournalDecodesOlderVersionOneWithoutResettingPendingReceipt() async throws {
        let f = try Fixture(); defer { f.clean() }; let capture = try await f.add()
        let attempt = try await f.store.beginExport(id: capture.id)
        let file = f.root.appendingPathComponent("originals/captures-v1.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        var rows = json["captures"] as! [[String: Any]]; rows[0].removeValue(forKey: "exportAttempts"); json["captures"] = rows
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let restored = try await f.store.load()
        XCTAssertEqual(restored[0].exportAttempts, 1); XCTAssertEqual(restored[0].exportAttempt, attempt)
        XCTAssertEqual(restored[0].exportState, .pending)
    }
    func testExportJournalRejectsInvalidRetryBudgetWithoutOverwritingIndex() async throws {
        let f = try Fixture(); defer { f.clean() }; _ = try await f.add()
        let file = f.root.appendingPathComponent("originals/captures-v1.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        var rows = json["captures"] as! [[String: Any]]; rows[0]["exportAttempts"] = 99; json["captures"] = rows
        let data = try JSONSerialization.data(withJSONObject: json); try data.write(to: file)
        do { _ = try await f.store.load(); XCTFail() } catch { XCTAssertEqual(error as? CaptureStoreFailure, .corruptIndex) }
        XCTAssertEqual(try Data(contentsOf: file), data)
    }
}
private actor PhotosProbe: CapturePhotosWriting {
    private var recovered: String?
    private var recoveryFailure: PhotoExportFailure?
    private var recoveryHold = false
    private var recoveryContinuation: CheckedContinuation<PhotoExportReceipt?, Never>?
    private(set) var recoveryCalls = 0
    var recoveryWaiting: Bool { recoveryContinuation != nil }
    func setRecovered(_ value: String?) { recovered = value }
    func setRecoveryFailure(_ value: PhotoExportFailure?) { recoveryFailure = value }
    func setRecoveryHold(_ value: Bool) { recoveryHold = value }
    func finishRecovery(_ value: String) {
        let waiting = recoveryContinuation; recoveryContinuation = nil
        waiting?.resume(returning: PhotoExportReceipt(localIdentifier: value, alreadySaved: true))
    }
    func recoverReceipt(for capture: ImportedCapture) async throws -> PhotoExportReceipt? {
        recoveryCalls += 1
        if let recoveryFailure { throw recoveryFailure }
        if recoveryHold { return await withCheckedContinuation { recoveryContinuation = $0 } }
        return recovered.map { PhotoExportReceipt(localIdentifier: $0, alreadySaved: true) }
    }
    private var authorized = true
    private var failure: PhotoExportFailure?
    private var identifier = "committed"
    private var hold = false
    private var continuation: CheckedContinuation<PhotoExportReceipt, Error>?
    private(set) var calls = 0
    private(set) var prompts: [Bool] = []
    var waiting: Bool { continuation != nil }
    func setFailure(_ value: PhotoExportFailure?) { failure = value }
    func setAuthorized(_ value: Bool) { authorized = value }
    func setHold(_ value: Bool) { hold = value }
    func setIdentifier(_ value: String) { identifier = value }
    func canSaveWithoutPrompt() async -> Bool { authorized }
    func saveCapture(_ capture: ImportedCapture, file: URL, allowAuthorizationPrompt: Bool) async throws -> PhotoExportReceipt {
        try Task.checkCancellation(); calls += 1; prompts.append(allowAuthorizationPrompt)
        if let failure { throw failure }
        if hold { return try await withCheckedThrowingContinuation { continuation = $0 } }
        return PhotoExportReceipt(localIdentifier: identifier)
    }
    func finish() { let waiting = continuation; continuation = nil; waiting?.resume(returning: PhotoExportReceipt(localIdentifier: identifier)) }
}
