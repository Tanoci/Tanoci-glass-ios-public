import XCTest
import Foundation
import UIKit
import BackgroundTasks
import TanosiCore
@testable import CaptureBackgroundHarness

final class CaptureBackgroundHarnessTests: XCTestCase {
    @MainActor private struct Fixture {
        let root: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("tanoci-bg-harness-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            UIApplication.shared.reset(); BGTaskScheduler.shared.resetRequests(); PhonePhotoLibrary.reset()
            CaptureLibrary.store = ImportedCaptureStore(directory: root.appendingPathComponent("originals"), temporaryDirectory: root,
                digest: { _ in String(repeating: "a", count: 64) })
            CaptureLibrary.exporter = CaptureExportCoordinator(store: CaptureLibrary.store, writer: PhonePhotoLibrary())
            CaptureExportBackground.shared.register()
        }
        func add() async throws {
            let file = root.appendingPathComponent("tanoci-glasses-" + UUID().uuidString + ".part")
            try Data([1, 2, 3]).write(to: file)
            _ = try await CaptureLibrary.store.accept(temporary: file, sourceName: "a.jpg", format: .jpeg, byteCount: 3, durationMillis: nil, playbackReady: true)
        }
        func clean() { try? FileManager.default.removeItem(at: root) }
    }
    @MainActor private func wait(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Background owner transition missing"); throw PhotoExportFailure.failed
    }
    @MainActor private func settleSchedule() async throws {
        // Scheduling is asynchronous; observe its request reconciliation before
        // destroying fixtures. No simulated Photos transaction is left pending.
        let before = BGTaskScheduler.shared.cancellations.count
        CaptureExportBackground.shared.scheduleIfNeeded()
        try await wait { BGTaskScheduler.shared.cancellations.count > before }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    @MainActor func testBackgroundWindowEndsExactlyOnceOnNormalCompletion() async throws {
        UIApplication.shared.reset()
        var expired = false
        let window = CaptureBackgroundWindow { expired = true }
        XCTAssertTrue(window.isValid); window.end(); window.end()
        UIApplication.shared.handlers[0]()
        XCTAssertFalse(expired); XCTAssertEqual(UIApplication.shared.ended.count, 1)
    }
    @MainActor func testBackgroundWindowExpirationEndsBeforeCancellationCallback() async throws {
        UIApplication.shared.reset()
        var endsSeen = 0
        let window = CaptureBackgroundWindow { endsSeen = UIApplication.shared.ended.count }
        UIApplication.shared.handlers[0](); UIApplication.shared.handlers[0](); window.end()
        XCTAssertEqual(endsSeen, 1); XCTAssertEqual(UIApplication.shared.ended.count, 1); XCTAssertFalse(window.isValid)
    }
    @MainActor func testBackgroundWindowImmediateExpiryAndInvalidGrantNeverLeakAssertion() async throws {
        UIApplication.shared.reset(); UIApplication.shared.expireSynchronously = true
        var expired = 0
        let early = CaptureBackgroundWindow { expired += 1 }
        XCTAssertFalse(early.isValid); XCTAssertEqual(expired, 1); XCTAssertEqual(UIApplication.shared.ended.count, 1)
        UIApplication.shared.reset(); UIApplication.shared.grant = false
        let denied = CaptureBackgroundWindow { expired += 1 }; denied.end()
        XCTAssertFalse(denied.isValid); XCTAssertTrue(UIApplication.shared.ended.isEmpty)
    }
    @MainActor func testBackgroundSchedulingRequiresDurableWorkAndExistingPhotosPermission() async throws {
        let f = try Fixture(); defer { f.clean() }
        try await settleSchedule(); XCTAssertTrue(BGTaskScheduler.shared.requests.isEmpty)
        try await f.add(); PhonePhotoLibrary.permission = false
        try await settleSchedule(); XCTAssertTrue(BGTaskScheduler.shared.requests.isEmpty)
        PhonePhotoLibrary.permission = true
        try await settleSchedule()
        let request = try XCTUnwrap(BGTaskScheduler.shared.requests.first)
        XCTAssertEqual(BGTaskScheduler.shared.requests.count, 1)
        XCTAssertFalse(request.requiresNetworkConnectivity); XCTAssertFalse(request.requiresExternalPower)
        XCTAssertTrue(request.identifier.hasSuffix(".capture-export")); XCTAssertNotNil(request.earliestBeginDate)
        XCTAssertEqual(PhonePhotoLibrary.calls, 0)
        BGTaskScheduler.shared.resetRequests()
    }
    @MainActor func testBackgroundWorkerCompletesOnlyAfterRealReceiptAndRemovesObsoleteRequest() async throws {
        let f = try Fixture(); defer { f.clean() }; try await f.add()
        PhonePhotoLibrary.hold = true
        let system = BGProcessingTask(); BGTaskScheduler.shared.launch(system)
        try await wait { PhonePhotoLibrary.waiter != nil }
        XCTAssertTrue(system.completions.isEmpty)
        PhonePhotoLibrary.waiter?.resume(returning: PhotoExportReceipt(localIdentifier: "bg-actual")); PhonePhotoLibrary.waiter = nil
        try await wait { !system.completions.isEmpty }; try await settleSchedule()
        let rows = try await CaptureLibrary.store.load()
        XCTAssertEqual(rows.first?.photosIdentifier, "bg-actual"); XCTAssertEqual(system.completions, [true])
        XCTAssertEqual(PhonePhotoLibrary.prompts, [false]); XCTAssertTrue(BGTaskScheduler.shared.requests.isEmpty)
        XCTAssertNil(system.expirationHandler)
    }
    @MainActor func testBackgroundExpiryCompletesOnceAndLatePhotosSuccessRemainsDurable() async throws {
        let f = try Fixture(); defer { f.clean() }; try await f.add(); PhonePhotoLibrary.hold = true
        let system = BGProcessingTask(); BGTaskScheduler.shared.launch(system)
        try await wait { PhonePhotoLibrary.waiter != nil }
        let expire = try XCTUnwrap(system.expirationHandler); expire(); expire()
        try await wait { !system.completions.isEmpty }
        XCTAssertEqual(system.completions, [false])
        PhonePhotoLibrary.waiter?.resume(returning: PhotoExportReceipt(localIdentifier: "late-bg")); PhonePhotoLibrary.waiter = nil
        for _ in 0..<200 {
            if try await CaptureLibrary.store.load().first?.exportState == .saved { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await settleSchedule()
        let rows = try await CaptureLibrary.store.load()
        XCTAssertEqual(rows.first?.photosIdentifier, "late-bg"); XCTAssertEqual(system.completions, [false])
    }
    @MainActor func testBackgroundDuplicateLaunchCannotStartSecondPhotosCommit() async throws {
        let f = try Fixture(); defer { f.clean() }; try await f.add(); PhonePhotoLibrary.hold = true
        let first = BGProcessingTask(), second = BGProcessingTask()
        BGTaskScheduler.shared.launch(first); try await wait { PhonePhotoLibrary.waiter != nil }
        BGTaskScheduler.shared.launch(second); try await wait { !second.completions.isEmpty }
        XCTAssertEqual(second.completions, [false]); XCTAssertEqual(PhonePhotoLibrary.calls, 1)
        PhonePhotoLibrary.waiter?.resume(returning: PhotoExportReceipt(localIdentifier: "one-bg")); PhonePhotoLibrary.waiter = nil
        try await wait { !first.completions.isEmpty }; try await settleSchedule()
        XCTAssertEqual(first.completions, [true]); XCTAssertEqual(PhonePhotoLibrary.calls, 1)
    }
    @MainActor func testBackgroundScheduleDenialPreservesQueueForForeground() async throws {
        let f = try Fixture(); defer { f.clean() }; try await f.add(); BGTaskScheduler.shared.failSubmit = true
        try await settleSchedule()
        let rows = try await CaptureLibrary.store.load()
        XCTAssertTrue(rows[0].canAutomaticallyExport); XCTAssertEqual(rows[0].exportAttempts, 0)
        XCTAssertEqual(PhonePhotoLibrary.calls, 0); XCTAssertTrue(BGTaskScheduler.shared.requests.isEmpty)
        BGTaskScheduler.shared.failSubmit = false
    }
}
