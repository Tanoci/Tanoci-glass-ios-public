import Foundation
import XCTest
@testable import GemmaControllerHarness

private actor Store: GemmaModelStoring {
    var installed: Set<GemmaModelKind> = [], partial: Int64 = 0
    var downloads: [GemmaModelKind] = [], imports: [URL] = [], deletes: [GemmaModelKind] = [], discards = 0
    var hold = false, waiting = false
    var holdFinalSnapshot = false, snapshotWaiting = false
    var snapshotWaiter: CheckedContinuation<Void, Never>?
    var waiter: CheckedContinuation<Void, Never>?
    var progress: (@Sendable (GemmaInstallProgress) -> Void)?
    func setup(installed: Set<GemmaModelKind> = [], hold: Bool = false) { self.installed = installed; self.hold = hold }
    func holdSnapshotAfterDownload() { holdFinalSnapshot = true }
    func installedFile(_ kind: GemmaModelKind) async throws -> URL? {
        if holdFinalSnapshot && !downloads.isEmpty {
            await withCheckedContinuation { snapshotWaiter = $0; snapshotWaiting = true }
        }
        return installed.contains(kind) ? file(kind) : nil
    }
    func releaseSnapshot() { holdFinalSnapshot = false; snapshotWaiting = false; let value = snapshotWaiter; snapshotWaiter = nil; value?.resume() }
    func partialBytes(_ kind: GemmaModelKind) throws -> Int64 { partial }
    func file(_ kind: GemmaModelKind) -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(GemmaModelArtifact.model(kind).filename) }
    func download(_ kind: GemmaModelKind, using transport: any GemmaModelFetching, progress: @escaping @Sendable (GemmaInstallProgress) -> Void) async throws -> URL {
        downloads.append(kind); self.progress = progress; partial = 3; progress(.copying(3))
        if hold { await withCheckedContinuation { waiter = $0; waiting = true } }
        try Task.checkCancellation(); progress(.verifying); installed.insert(kind); partial = 0; return file(kind)
    }
    func importFile(_ kind: GemmaModelKind, source: URL, progress: @escaping @Sendable (GemmaInstallProgress) -> Void) throws -> URL {
        imports.append(source); progress(.verifying); installed.insert(kind); return file(kind)
    }
    func discardPartial(_ kind: GemmaModelKind) throws { discards += 1; partial = 0 }
    func delete(_ kind: GemmaModelKind) throws { deletes.append(kind); installed.remove(kind); partial = 0 }
    func emitLateProgress() { progress?(.copying(4)) }
    func release() { waiting = false; let value = waiter; waiter = nil; value?.resume() }
}
private actor Runtime: GemmaModelRunning {
    var ready: Set<GemmaModelKind> = [], busy = false, failWarm = false
    var loaded: [GemmaModelKind] = [], warmed: [GemmaModelKind] = [], unloaded: [GemmaModelKind] = [], benchmarks = 0
    func setup(ready: Set<GemmaModelKind> = [], busy: Bool = false, failWarm: Bool = false) { self.ready = ready; self.busy = busy; self.failWarm = failWarm }
    func readyModels() -> Set<GemmaModelKind> { ready }
    func isBusy() -> Bool { busy }
    func load(_ kind: GemmaModelKind, file: URL) throws -> String { loaded.append(kind); ready.insert(kind); return "GPU" }
    func unload(_ kind: GemmaModelKind) throws {
        guard !busy else { throw GemmaModelFailure.busy }; unloaded.append(kind); ready.remove(kind)
    }
    func warmUp(_ kind: GemmaModelKind) throws -> Double { warmed.append(kind); if failWarm { throw GemmaModelFailure.generation }; return 1250 }
    func benchmark(_ kind: GemmaModelKind) throws -> [Double] { benchmarks += 1; return [1200, 300] }
}
private struct NoNetwork: GemmaModelFetching {
    func fetch(_ artifact: GemmaModelArtifact, offset: Int64,
               response: @escaping @Sendable (GemmaDownloadResponse) throws -> Void,
               chunk: @escaping @Sendable (Data) throws -> Void) throws { XCTFail("No real download expected") }
}

@MainActor final class GemmaControllerTests: XCTestCase {
    private func fixture(warm: Bool = false, automatic: Bool = false) -> (GemmaModelController, Store, Runtime, UserDefaults) {
        let name = "tanoci.gemma.test.\(UUID())", defaults = UserDefaults(suiteName: name)!
        defaults.set(warm, forKey: "tanoci.gemma.warm-on-start")
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let store = Store(), runtime = Runtime()
        let controller = GemmaModelController(store: store, runtime: runtime, transport: NoNetwork(), defaults: defaults, startAutomatically: automatic)
        return (controller, store, runtime, defaults)
    }
    private func settle(_ controller: GemmaModelController) async throws {
        for _ in 0..<1000 { if !controller.isBusy { return }; try await Task.sleep(nanoseconds: 2_000_000) }
        XCTFail("controller did not retire operation")
    }
    private func waitFor(_ store: Store) async throws {
        for _ in 0..<1000 { if await store.waiting { return }; try await Task.sleep(nanoseconds: 2_000_000) }
        XCTFail("store did not begin")
    }
    func testDefaultNeverDownloadsOrLoads() async throws {
        let (controller, store, runtime, _) = fixture(automatic: true)
        await controller.refresh(); XCTAssertEqual(controller.phase, .uninstalled); XCTAssertFalse(controller.warmOnStart)
        let downloads = await store.downloads, loaded = await runtime.loaded
        XCTAssertTrue(downloads.isEmpty); XCTAssertTrue(loaded.isEmpty)
    }
    func testCompletedDownloadSealsPauseAndLateProgressBeforeMetadataRefresh() async throws {
        let (controller, store, _, _) = fixture(); await store.holdSnapshotAfterDownload()
        controller.download()
        for _ in 0..<1000 { if await store.snapshotWaiting { break }; try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(controller.isBusy); XCTAssertFalse(controller.canStopDownload)
        controller.pause(discardPartial: true); await store.emitLateProgress()
        await store.releaseSnapshot(); try await settle(controller)
        XCTAssertEqual(controller.phase, .installed)
        let discards = await store.discards; XCTAssertEqual(discards, 0)
        XCTAssertEqual(controller.downloadedBytes, controller.artifact.expectedBytes)
    }
    func testSelectedModelPersistsAndDownloadTargetsIt() async throws {
        let (controller, store, _, defaults) = fixture()
        controller.select(.e4b); controller.download(); try await settle(controller)
        XCTAssertEqual(defaults.string(forKey: "tanoci.gemma.selected"), "e4b")
        let downloads = await store.downloads; XCTAssertEqual(downloads, [.e4b]); XCTAssertEqual(controller.phase, .installed)
    }
    func testDownloadCannotChangeSelectionOrOverlapWhileHeld() async throws {
        let (controller, store, _, _) = fixture(); await store.setup(hold: true)
        controller.download(); try await waitFor(store); controller.select(.e4b); controller.download()
        XCTAssertEqual(controller.selected, .e2b)
        let downloads = await store.downloads; XCTAssertEqual(downloads, [.e2b])
        await store.release(); try await settle(controller)
    }
    func testPauseRetainsOwnershipAndKeepsPartial() async throws {
        let (controller, store, _, _) = fixture(); await store.setup(hold: true)
        controller.download(); try await waitFor(store); controller.pause()
        await store.emitLateProgress(); try await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertTrue(controller.isBusy); XCTAssertEqual(controller.phase, .stopping)
        controller.delete(); let deleted = await store.deletes; XCTAssertTrue(deleted.isEmpty)
        await store.release(); try await settle(controller)
        XCTAssertEqual(controller.phase, .uninstalled); XCTAssertEqual(controller.downloadedBytes, 3)
        XCTAssertTrue(controller.message?.contains("이어받습니다") == true)
    }
    func testCancelDeleteWaitsForRealStoreRetirement() async throws {
        let (controller, store, _, _) = fixture(); await store.setup(hold: true)
        controller.download(); try await waitFor(store); controller.pause(discardPartial: true)
        let before = await store.discards; XCTAssertEqual(before, 0); XCTAssertTrue(controller.isBusy)
        await store.release(); try await settle(controller)
        let after = await store.discards; XCTAssertEqual(after, 1); XCTAssertEqual(controller.downloadedBytes, 0)
    }
    func testLoadWarmsBeforePersistingAutomaticReadiness() async throws {
        let (controller, store, runtime, defaults) = fixture(); await store.setup(installed: [.e2b])
        controller.load(); try await settle(controller)
        let loaded = await runtime.loaded, warmed = await runtime.warmed
        XCTAssertEqual(loaded, [.e2b]); XCTAssertEqual(warmed, [.e2b]); XCTAssertEqual(controller.phase, .ready)
        XCTAssertTrue(defaults.bool(forKey: "tanoci.gemma.warm-on-start")); XCTAssertTrue(controller.message?.contains("1.2초") == true)
    }
    func testWarmFailureDoesNotEnableAutomaticStart() async throws {
        let (controller, store, runtime, defaults) = fixture(); await store.setup(installed: [.e2b]); await runtime.setup(failWarm: true)
        controller.load(); try await settle(controller)
        XCTAssertFalse(defaults.bool(forKey: "tanoci.gemma.warm-on-start")); XCTAssertFalse(controller.message?.contains("준비 완료") == true)
    }
    func testUninstalledLoadCannotCreateRuntime() async throws {
        let (controller, _, runtime, _) = fixture(); controller.load(); try await settle(controller)
        let loaded = await runtime.loaded; XCTAssertTrue(loaded.isEmpty); XCTAssertEqual(controller.phase, .uninstalled)
    }
    func testAlreadyLoadedModelWarmsWithoutReinitialization() async throws {
        let (controller, store, runtime, _) = fixture(); await store.setup(installed: [.e2b]); await runtime.setup(ready: [.e2b])
        controller.load(); try await settle(controller)
        let loaded = await runtime.loaded, warmed = await runtime.warmed; XCTAssertTrue(loaded.isEmpty); XCTAssertEqual(warmed, [.e2b])
    }
    func testUnloadKeepsInstalledFile() async throws {
        let (controller, store, runtime, _) = fixture(); await store.setup(installed: [.e2b]); await runtime.setup(ready: [.e2b])
        controller.unload(); try await settle(controller)
        let deletes = await store.deletes; XCTAssertTrue(deletes.isEmpty); XCTAssertEqual(controller.phase, .installed)
    }
    func testDeleteCannotRemoveFileFromBusyRuntime() async throws {
        let (controller, store, runtime, _) = fixture(); await store.setup(installed: [.e2b]); await runtime.setup(ready: [.e2b], busy: true)
        controller.delete(); try await settle(controller)
        let deletes = await store.deletes; XCTAssertTrue(deletes.isEmpty); XCTAssertEqual(controller.phase, .ready)
    }
    func testDeleteUnloadsBeforeRemovingSelectedFile() async throws {
        let (controller, store, runtime, _) = fixture(); await store.setup(installed: [.e2b]); await runtime.setup(ready: [.e2b])
        controller.delete(); try await settle(controller)
        let unloaded = await runtime.unloaded, deleted = await store.deletes
        XCTAssertEqual(unloaded, [.e2b]); XCTAssertEqual(deleted, [.e2b]); XCTAssertEqual(controller.phase, .uninstalled)
    }
    func testImportPassesChosenURLAndPublishesInstalledStatus() async throws {
        let (controller, store, _, _) = fixture(); let url = FileManager.default.temporaryDirectory.appendingPathComponent("chosen.litertlm")
        controller.importFile(url); try await settle(controller)
        let imports = await store.imports; XCTAssertEqual(imports, [url]); XCTAssertEqual(controller.phase, .installed)
    }
    func testBenchmarkPublishesBothMeasuredDurations() async throws {
        let (controller, store, runtime, _) = fixture(); await store.setup(installed: [.e2b]); await runtime.setup(ready: [.e2b])
        controller.benchmark(); try await settle(controller)
        XCTAssertTrue(controller.message?.contains("첫 1.2초 / 연속 300ms") == true)
    }
    func testEnablingWarmStartWithoutInstalledFileNeverDownloads() async throws {
        let (controller, store, runtime, _) = fixture(); controller.setWarmOnStart(true)
        try await Task.sleep(nanoseconds: 30_000_000)
        let loaded = await runtime.loaded, downloads = await store.downloads
        XCTAssertTrue(loaded.isEmpty); XCTAssertTrue(downloads.isEmpty)
    }
    func testPersistedWarmStartLoadsOnlyInstalledModelAfterDelay() async throws {
        let (controller, store, runtime, _) = fixture(warm: true, automatic: true); await store.setup(installed: [.e2b])
        try await Task.sleep(nanoseconds: 850_000_000); try await settle(controller)
        let loaded = await runtime.loaded, downloads = await store.downloads
        XCTAssertEqual(loaded, [.e2b]); XCTAssertTrue(downloads.isEmpty)
    }
    func testDisablingWarmStartCancelsPendingAutomaticLoad() async throws {
        let (controller, store, runtime, defaults) = fixture(warm: true, automatic: true); await store.setup(installed: [.e2b])
        controller.setWarmOnStart(false); try await Task.sleep(nanoseconds: 750_000_000)
        let loaded = await runtime.loaded; XCTAssertTrue(loaded.isEmpty); XCTAssertFalse(defaults.bool(forKey: "tanoci.gemma.warm-on-start"))
    }
    func testPausedPartialCanBeDiscardedWithoutUnloadingRuntime() async throws {
        let (controller, store, runtime, _) = fixture(); controller.discardPartial(); try await settle(controller)
        let discards = await store.discards, unloaded = await runtime.unloaded
        XCTAssertEqual(discards, 1); XCTAssertTrue(unloaded.isEmpty)
    }
}
