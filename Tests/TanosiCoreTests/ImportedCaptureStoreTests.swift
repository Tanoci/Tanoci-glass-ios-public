import XCTest
@testable import TanosiCore

final class ImportedCaptureStoreTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let folder: URL
        let store: ImportedCaptureStore
        init(digest: (@Sendable (URL) throws -> String)? = nil) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("tanoci-capture-tests-" + UUID().uuidString)
            folder = root.appendingPathComponent("Originals", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = ImportedCaptureStore(directory: folder, temporaryDirectory: root, digest: digest ?? { try Self.hash($0) })
        }
        static func hash(_ url: URL) throws -> String {
            // Deterministic fixture identity only, never the production digest.
            let bytes = try Data(contentsOf: url)
            let value = bytes.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
            return String(repeating: "0", count: 48) + String(format: "%016llx", value)
        }
        func source(_ data: Data = Data([1, 2, 3, 4])) throws -> URL {
            let path = root.appendingPathComponent("tanoci-glasses-" + UUID().uuidString + ".part")
            try data.write(to: path); return path
        }
        func add(name: String = "photo.jpg", data: Data = Data([1, 2, 3, 4]),
                 duration: Int64? = nil, playback: Bool = true) async throws -> ImportedCapture {
            try await store.accept(temporary: source(data), sourceName: name, format: CaptureFormat(name: name)!,
                                   byteCount: Int64(data.count), durationMillis: duration, playbackReady: playback)
        }
        func reopened() -> ImportedCaptureStore { ImportedCaptureStore(directory: folder, temporaryDirectory: root, digest: { try Self.hash($0) }) }
        func clean() { try? FileManager.default.removeItem(at: root) }
    }
    func testCaptureFormatsMatchAndroidGalleryAndKeepAudioOutOfPhotos() {
        for name in ["a.JPG", "a.jpeg", "a.png", "a.webp"] { XCTAssertTrue(CaptureFormat(name: name)!.isPhoto) }
        for name in ["a.mp4", "a.m4v", "a.mov", "a.3gp"] { XCTAssertTrue(CaptureFormat(name: name)!.isVideo) }
        XCTAssertFalse(CaptureFormat.opus.exportableToPhotos)
        XCTAssertNil(CaptureFormat(name: "a.exe"))
        XCTAssertEqual(CaptureFormat.jpeg.maximumBytes, 48 * 1_024 * 1_024)
    }
    func testCaptureStorePreservesOriginalBytesAndSurvivesRelaunch() async throws {
        let f = try Fixture(); defer { f.clean() }
        let bytes = Data((0..<200_000).map { UInt8($0 % 251) })
        let saved = try await f.add(name: "DCIM/untouched.JPEG", data: bytes)
        let reloaded = try await f.reopened().load()
        XCTAssertEqual(reloaded, [saved]); XCTAssertEqual(saved.sourceName, "DCIM/untouched.JPEG")
        let file = try await f.store.file(id: saved.id)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(file.lastPathComponent, saved.id.uuidString.lowercased() + ".jpg")
        XCTAssertEqual(file.deletingLastPathComponent(), f.folder)
    }
    func testDeleteRemovesAppOriginalButKeepsPendingExport() async throws {
        let f = try Fixture(); defer { f.clean() }
        let removed = try await f.add()
        let original = try await f.store.file(id: removed.id)
        try await f.store.delete(id: removed.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        let remaining = try await f.reopened().load()
        XCTAssertTrue(remaining.isEmpty)

        let pending = try await f.add(data: Data([5, 6, 7, 8]))
        _ = try await f.store.beginExport(id: pending.id)
        do { try await f.store.delete(id: pending.id); XCTFail("Pending export must remain") }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .exportUncertain) }
        let retained = try await f.store.file(id: pending.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path))
    }
    func testCaptureDuplicateContentReturnsSameItemAndExistingExportReceipt() async throws {
        let f = try Fixture(); defer { f.clean() }
        let first = try await f.add()
        let attempt = try await f.store.beginExport(id: first.id)!
        try await f.store.finishExport(id: first.id, attempt: attempt, outcome: .saved("asset-1"))
        let duplicate = try await f.add(name: "other.jpeg")
        XCTAssertEqual(duplicate.id, first.id); XCTAssertEqual(duplicate.photosIdentifier, "asset-1")
        let rows = try await f.store.load(); XCTAssertEqual(rows.count, 1)
    }
    func testCaptureDoesNotTreatSameNameWithDifferentBytesAsDuplicate() async throws {
        let f = try Fixture(); defer { f.clean() }
        let first = try await f.add(), second = try await f.add(data: Data([8, 9, 10]))
        XCTAssertNotEqual(first.id, second.id)
        let rows = try await f.store.load(); XCTAssertEqual(rows.count, 2)
    }
    func testCaptureRejectsTraversalAndContradictoryFormatMetadata() async throws {
        let f = try Fixture(); defer { f.clean() }
        let source = try f.source()
        for (name, format) in [("../photo.jpg", CaptureFormat.jpeg), ("photo.mp4", .jpeg)] {
            do { _ = try await f.store.accept(temporary: source, sourceName: name, format: format,
                    byteCount: 4, durationMillis: nil, playbackReady: true); XCTFail() }
            catch { XCTAssertEqual(error as? CaptureStoreFailure, .invalidMedia) }
        }
        let rows = try await f.store.load(); XCTAssertTrue(rows.isEmpty)
    }
    func testCaptureSourceMustBeOwnedTemporaryRegularFileWithExactByteCount() async throws {
        let f = try Fixture(); defer { f.clean() }
        let source = f.root.appendingPathComponent("foreign.part"); try Data([1, 2, 3, 4]).write(to: source)
        do { _ = try await f.store.accept(temporary: source, sourceName: "a.jpg", format: .jpeg,
                byteCount: 4, durationMillis: nil, playbackReady: true); XCTFail() }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .unsafePath) }
        do { _ = try await f.store.accept(temporary: f.source(), sourceName: "a.jpg", format: .jpeg,
                byteCount: 3, durationMillis: nil, playbackReady: true); XCTFail() }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .invalidMedia) }
        XCTAssertEqual(try Data(contentsOf: source), Data([1, 2, 3, 4]))
    }
    func testCaptureVideoNeedsPlaybackAndPositiveDurationWhileOpaqueAudioCanBePreserved() async throws {
        let f = try Fixture(); defer { f.clean() }
        for (duration, playback) in [(nil as Int64?, true), (0, true), (100, false)] {
            do { _ = try await f.add(name: "a.mp4", duration: duration, playback: playback); XCTFail() }
            catch { XCTAssertEqual(error as? CaptureStoreFailure, .invalidMedia) }
        }
        let video = try await f.add(name: "a.mp4", duration: 100)
        let audio = try await f.add(name: "b.opus", data: Data([2, 3, 4]), playback: false)
        XCTAssertTrue(video.playbackReady); XCTAssertFalse(audio.playbackReady)
        do { _ = try await f.store.beginExport(id: audio.id); XCTFail() }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .notExportable) }
    }
    func testCaptureCopiedHashMismatchRemovesUncommittedDestination() async throws {
        let f = try Fixture(digest: { url in String(repeating: url.pathExtension == "part" ? "a" : "b", count: 64) })
        defer { f.clean() }
        do { _ = try await f.add(); XCTFail() } catch { XCTAssertEqual(error as? CaptureStoreFailure, .invalidMedia) }
        let rows = try await f.store.load(); XCTAssertTrue(rows.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: f.folder.path).isEmpty)
    }
    func testCaptureMissingOrAlteredDuplicateFileIsNotAcceptedAgainSilently() async throws {
        let f = try Fixture(); defer { f.clean() }
        let saved = try await f.add(), file = try await f.store.file(id: saved.id)
        try Data([8, 8, 8, 8]).write(to: file)
        do { _ = try await f.add(); XCTFail() } catch { XCTAssertEqual(error as? CaptureStoreFailure, .invalidMedia) }
        try FileManager.default.removeItem(at: file)
        do { _ = try await f.add(); XCTFail() } catch {}
        let rows = try await f.store.load(); XCTAssertEqual(rows.count, 1)
    }
    func testCaptureCorruptAndUnsupportedIndexesArePreserved() async throws {
        let f = try Fixture(); defer { f.clean() }
        _ = try await f.store.load()
        let index = f.folder.appendingPathComponent("captures-v1.json")
        for bytes in [Data("not json".utf8), Data("{\"version\":99,\"captures\":[]}".utf8)] {
            try bytes.write(to: index)
            do { _ = try await f.store.load(); XCTFail() } catch {}
            XCTAssertEqual(try Data(contentsOf: index), bytes)
        }
    }
    func testCapturePendingPhotosCommitPersistsAndCannotAutoRetryAfterRelaunch() async throws {
        let f = try Fixture(); defer { f.clean() }
        let saved = try await f.add(), attempt = try await f.store.beginExport(id: saved.id)
        XCTAssertNotNil(attempt)
        let reopened = f.reopened(), rows = try await reopened.load()
        XCTAssertEqual(rows[0].exportState, .pending); XCTAssertEqual(rows[0].exportAttempt, attempt)
        do { _ = try await reopened.beginExport(id: saved.id); XCTFail() }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .exportUncertain) }
    }
    func testCaptureSuccessfulPhotosReceiptSuppressesRelaunchAndDuplicateImports() async throws {
        let f = try Fixture(); defer { f.clean() }
        let saved = try await f.add(), attempt = try await f.store.beginExport(id: saved.id)!
        try await f.store.finishExport(id: saved.id, attempt: attempt, outcome: .saved("photos/identifier"))
        let duplicate = try await f.reopened().beginExport(id: saved.id)
        XCTAssertNil(duplicate)
        let rows = try await f.store.load(); XCTAssertEqual(rows[0].exportState, .saved)
    }
    func testCaptureDefinitiveFailureAllowsNewAttemptButStaleReceiptCannotOverwriteIt() async throws {
        let f = try Fixture(); defer { f.clean() }
        let saved = try await f.add(), first = try await f.store.beginExport(id: saved.id)!
        try await f.store.finishExport(id: saved.id, attempt: first, outcome: .notSaved)
        let second = try await f.store.beginExport(id: saved.id)!
        XCTAssertNotEqual(first, second)
        do { try await f.store.finishExport(id: saved.id, attempt: first, outcome: .saved("old")); XCTFail() }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .staleExport) }
        try await f.store.finishExport(id: saved.id, attempt: second, outcome: .saved("new"))
        let rows = try await f.store.load(); XCTAssertEqual(rows[0].photosIdentifier, "new")
    }
    func testCaptureUnknownOrMalformedPhotosReceiptRemainsPending() async throws {
        let f = try Fixture(); defer { f.clean() }
        let saved = try await f.add(), attempt = try await f.store.beginExport(id: saved.id)!
        try await f.store.finishExport(id: saved.id, attempt: attempt, outcome: .unknown)
        do { try await f.store.finishExport(id: saved.id, attempt: attempt, outcome: .saved("bad\nvalue")); XCTFail() }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .exportUncertain) }
        let rows = try await f.store.load(); XCTAssertEqual(rows[0].exportState, .pending)
    }
    func testCaptureCancellationBeforeImportDoesNotCreateRowOrRemoveSource() async throws {
        let f = try Fixture(); defer { f.clean() }
        let source = try f.source()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await f.store.accept(temporary: source, sourceName: "a.jpg", format: .jpeg,
                byteCount: 4, durationMillis: nil, playbackReady: true)
        }
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        let rows = try await f.store.load(); XCTAssertTrue(rows.isEmpty)
    }
    func testCaptureActualPhotosReceiptPersistsEvenWhenCallerWasCancelled() async throws {
        let f = try Fixture(); defer { f.clean() }
        let saved = try await f.add(), attempt = try await f.store.beginExport(id: saved.id)!
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await f.store.finishExport(id: saved.id, attempt: attempt, outcome: .saved("committed"))
        }
        try await task.value
        let rows = try await f.store.load(); XCTAssertEqual(rows[0].photosIdentifier, "committed")
    }
    // #428: a photo or video deleted in the app is remembered so the next glasses import skips it.
    func testDeleteRemembersGlassesNameAcrossRelaunch() async throws {
        let f = try Fixture(); defer { f.clean() }
        let photo = try await f.add(name: "IMG_0001.jpg")
        let video = try await f.add(name: "VID_0002.avi.mp4", data: Data([9, 9, 9, 9]), duration: 1_000)
        try await f.store.delete(id: photo.id)
        try await f.store.delete(id: video.id)
        let reloaded = try await f.reopened().loadForImport()
        XCTAssertTrue(reloaded.captures.isEmpty)
        XCTAssertEqual(reloaded.dismissed, ["IMG_0001.jpg", "VID_0002.avi.mp4"])
    }
    func testOlderIndexWithoutDeletedNamesStillLoads() async throws {
        let f = try Fixture(); defer { f.clean() }
        try FileManager.default.createDirectory(at: f.folder, withIntermediateDirectories: true)
        try Data(#"{"version":1,"captures":[]}"#.utf8).write(to: f.folder.appendingPathComponent("captures-v1.json"))
        let loaded = try await f.store.loadForImport()
        XCTAssertTrue(loaded.captures.isEmpty)
        XCTAssertTrue(loaded.dismissed.isEmpty)
    }
    func testPruneKeepsOnlyNamesStillOnGlassesAndReimportClearsName() async throws {
        let f = try Fixture(); defer { f.clean() }
        let gone = try await f.add(name: "IMG_0001.jpg")
        let kept = try await f.add(name: "IMG_0002.jpg", data: Data([5, 6, 7, 8]))
        let converted = try await f.add(name: "VID_0003.avi.mp4", data: Data([9, 9, 9, 9]), duration: 1_000)
        for id in [gone.id, kept.id, converted.id] { try await f.store.delete(id: id) }
        try await f.store.pruneDismissed(keeping: ["IMG_0002.jpg", "VID_0003.avi"])
        var dismissed = try await f.store.loadForImport().dismissed
        XCTAssertEqual(dismissed, ["IMG_0002.jpg", "VID_0003.avi.mp4"])
        _ = try await f.add(name: "IMG_0002.jpg", data: Data([5, 6, 7, 8]))
        dismissed = try await f.store.loadForImport().dismissed
        XCTAssertEqual(dismissed, ["VID_0003.avi.mp4"])
    }
}
