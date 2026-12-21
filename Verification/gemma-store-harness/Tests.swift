import Foundation
import XCTest
@testable import GemmaStoreHarness

private let modelBytes = Data([1, 2, 3, 4, 5, 6, 7, 8])
private func artifact(_ kind: GemmaModelKind) -> GemmaModelArtifact {
    GemmaModelArtifact(kind: kind, id: kind.rawValue, displayName: kind.rawValue, version: "fixture",
        filename: "\(kind.rawValue).litertlm", downloadURL: URL(string: "https://example.invalid/model")!,
        expectedBytes: 8, sha256: "injected-byte-comparison-not-a-hash")
}
private func verify(_ artifact: GemmaModelArtifact, _ url: URL) throws {
    guard url.lastPathComponent == artifact.filename, try Data(contentsOf: url) == modelBytes else { throw GemmaModelFailure.integrity }
}
private struct Fetch: GemmaModelFetching {
    let body: @Sendable (Int64, @Sendable (GemmaDownloadResponse) throws -> Void, @Sendable (Data) throws -> Void) async throws -> Void
    func fetch(_ artifact: GemmaModelArtifact, offset: Int64,
               response: @escaping @Sendable (GemmaDownloadResponse) throws -> Void,
               chunk: @escaping @Sendable (Data) throws -> Void) async throws { try await body(offset, response, chunk) }
}
private func ok(_ status: Int = 200, length: Int64? = 8, range: String? = nil, encoding: String? = nil) -> GemmaDownloadResponse {
    GemmaDownloadResponse(status: status, contentLength: length, contentRange: range, contentEncoding: encoding)
}
private actor Latch {
    var started = false
    var continuation: CheckedContinuation<Void, Never>?
    func wait() async { started = true; await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}

final class GemmaStoreTests: XCTestCase {
    private func fixture() throws -> (URL, GemmaModelStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gemma-store-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (root, GemmaModelStore(root: root, catalog: artifact, verify: verify))
    }
    private func seedPartial(_ root: URL, _ data: Data) throws {
        let folder = root.appendingPathComponent(".partial-e4b")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent("e4b.litertlm"))
    }
    private func waitFor(_ latch: Latch) async throws {
        for _ in 0..<1000 { if await latch.started { return }; try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("transport did not start")
    }
    func testInitialDownloadPublishesVerifiedFile() async throws {
        let (root, store) = try fixture()
        let file = try await store.download(.e4b, using: Fetch { offset, response, chunk in
            XCTAssertEqual(offset, 0); try response(ok()); try chunk(modelBytes.prefix(3)); try chunk(modelBytes.suffix(5))
        })
        XCTAssertEqual(file, root.appendingPathComponent("e4b.litertlm")); XCTAssertEqual(try Data(contentsOf: file), modelBytes)
        let partial = try await store.partialBytes(.e4b); XCTAssertEqual(partial, 0)
    }
    func testResumeRequiresExactResponseRange() async throws {
        let (root, store) = try fixture(); try seedPartial(root, modelBytes.prefix(3))
        let file = try await store.download(.e4b, using: Fetch { offset, response, chunk in
            XCTAssertEqual(offset, 3); try response(ok(206, length: 5, range: "bytes 3-7/8")); try chunk(modelBytes.suffix(5))
        })
        XCTAssertEqual(try Data(contentsOf: file), modelBytes)
    }
    func testIgnoredRangeRestartsInsteadOfAppending() async throws {
        let (root, store) = try fixture(); try seedPartial(root, modelBytes.prefix(3))
        let file = try await store.download(.e4b, using: Fetch { offset, response, chunk in
            XCTAssertEqual(offset, 3); try response(ok()); try chunk(modelBytes)
        })
        XCTAssertEqual(try Data(contentsOf: file), modelBytes)
    }
    func testWrongRangePreservesOriginalPartial() async throws {
        let (root, store) = try fixture(); try seedPartial(root, modelBytes.prefix(3))
        do { _ = try await store.download(.e4b, using: Fetch { _, response, _ in try response(ok(206, length: 5, range: "bytes 2-6/8")) }); XCTFail() }
        catch { XCTAssertEqual(error as? GemmaInstallFailure, .invalidResponse) }
        let bytes = try await store.partialBytes(.e4b); XCTAssertEqual(bytes, 3)
    }
    func testBadStatusLengthEncodingAndRangeRejected() throws {
        for reply in [ok(403), ok(length: 7), ok(encoding: "gzip"), ok(range: "bytes 0-7/8"), ok(206, range: "bytes 0-7/*")] {
            XCTAssertThrowsError(try reply.writeOffset(requested: 0, expected: 8))
        }
        XCTAssertThrowsError(try ok().writeOffset(requested: 8, expected: 8))
        XCTAssertThrowsError(try ok().writeOffset(requested: -1, expected: 8))
    }
    func testOversizedChunkIsRejectedBeforeWriting() async throws {
        let (_, store) = try fixture()
        do { _ = try await store.download(.e4b, using: Fetch { _, response, chunk in try response(ok()); try chunk(Data(repeating: 1, count: 9)) }); XCTFail() }
        catch { XCTAssertEqual(error as? GemmaInstallFailure, .oversized) }
        let bytes = try await store.partialBytes(.e4b); XCTAssertEqual(bytes, 0)
        let file = try await store.installedFile(.e4b); XCTAssertNil(file)
    }
    func testShortEOFLeavesResumablePartial() async throws {
        let (_, store) = try fixture()
        do { _ = try await store.download(.e4b, using: Fetch { _, response, chunk in try response(ok()); try chunk(modelBytes.prefix(4)) }); XCTFail() }
        catch { XCTAssertEqual(error as? GemmaInstallFailure, .incomplete) }
        let bytes = try await store.partialBytes(.e4b); XCTAssertEqual(bytes, 4)
    }
    func testMissingOrDuplicateResponseCannotPublish() async throws {
        let (_, store) = try fixture()
        for duplicate in [false, true] {
            do { _ = try await store.download(.e4b, using: Fetch { _, response, chunk in
                if duplicate { try response(ok()); try response(ok()) }
                try chunk(modelBytes)
            }); XCTFail() } catch { XCTAssertEqual(error as? GemmaInstallFailure, .invalidResponse) }
        }
    }
    func testCorruptCompleteDownloadIsDiscardedAndNotInstalled() async throws {
        let (_, store) = try fixture()
        do { _ = try await store.download(.e4b, using: Fetch { _, response, chunk in try response(ok()); try chunk(Data(repeating: 9, count: 8)) }); XCTFail() }
        catch { XCTAssertEqual(error as? GemmaInstallFailure, .corrupt) }
        let bytes = try await store.partialBytes(.e4b); XCTAssertEqual(bytes, 0)
        let file = try await store.installedFile(.e4b); XCTAssertNil(file)
    }
    func testCompletePartialVerifiesWithoutNetwork() async throws {
        let (root, store) = try fixture(); try seedPartial(root, modelBytes)
        let file = try await store.download(.e4b, using: Fetch { _, _, _ in XCTFail("network should not run") })
        XCTAssertEqual(try Data(contentsOf: file), modelBytes)
    }
    func testOversizedPartialRestartsAtZero() async throws {
        let (root, store) = try fixture(); try seedPartial(root, Data(repeating: 9, count: 10))
        let file = try await store.download(.e4b, using: Fetch { offset, response, chunk in
            XCTAssertEqual(offset, 0); try response(ok()); try chunk(modelBytes)
        })
        XCTAssertEqual(try Data(contentsOf: file), modelBytes)
    }
    func testImportCopiesAndPreservesUserFile() async throws {
        let (root, store) = try fixture(); let source = root.appendingPathComponent("user-selected.bin"); try modelBytes.write(to: source)
        let file = try await store.importFile(.e4b, source: source)
        XCTAssertNotEqual(file, source); XCTAssertEqual(try Data(contentsOf: source), modelBytes); XCTAssertEqual(try Data(contentsOf: file), modelBytes)
    }
    func testImportWrongSizeDoesNotErasePartial() async throws {
        let (root, store) = try fixture(); try seedPartial(root, modelBytes.prefix(3))
        let source = root.appendingPathComponent("short.bin"); try Data([1]).write(to: source)
        do { _ = try await store.importFile(.e4b, source: source); XCTFail() }
        catch { XCTAssertEqual(error as? GemmaInstallFailure, .invalidFile) }
        let bytes = try await store.partialBytes(.e4b); XCTAssertEqual(bytes, 3)
    }
    func testExistingValidModelDoesNotFetchAgain() async throws {
        let (root, store) = try fixture(); try modelBytes.write(to: root.appendingPathComponent("e4b.litertlm"))
        _ = try await store.download(.e4b, using: Fetch { _, _, _ in XCTFail("network should not run") })
    }
    func testExistingInvalidModelIsPreservedUntilExplicitDelete() async throws {
        let (root, store) = try fixture(); let file = root.appendingPathComponent("e4b.litertlm"); try Data(repeating: 9, count: 8).write(to: file)
        do { _ = try await store.download(.e4b, using: Fetch { _, _, _ in XCTFail() }); XCTFail() }
        catch { XCTAssertEqual(error as? GemmaInstallFailure, .existingInvalidModel) }
        XCTAssertEqual(try Data(contentsOf: file), Data(repeating: 9, count: 8))
        try await store.delete(.e4b); XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
    func testCancelledHeldDownloadKeepsOwnerUntilTransportReallyReturns() async throws {
        let (_, store) = try fixture(); let latch = Latch()
        let task = Task { try await store.download(.e4b, using: Fetch { _, response, chunk in
            try response(ok()); try chunk(modelBytes.prefix(3)); await latch.wait()
        }) }
        try await waitFor(latch); task.cancel()
        do { try await store.discardPartial(.e4b); XCTFail() } catch { XCTAssertEqual(error as? GemmaInstallFailure, .busy) }
        do { try await store.delete(.e4b); XCTFail() } catch { XCTAssertEqual(error as? GemmaInstallFailure, .busy) }
        do { _ = try await store.download(.e2b, using: Fetch { _, _, _ in XCTFail() }); XCTFail() } catch { XCTAssertEqual(error as? GemmaInstallFailure, .busy) }
        await latch.release()
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        let bytes = try await store.partialBytes(.e4b); XCTAssertEqual(bytes, 3)
        try await store.discardPartial(.e4b)
        let remaining = try await store.partialBytes(.e4b); XCTAssertEqual(remaining, 0)
    }
    func testCancelAtVerificationLeavesCompletePartialUnpublished() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gemma-cancel-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GemmaModelStore(root: root, catalog: artifact, verify: { _, _ in throw CancellationError() })
        do { _ = try await store.download(.e4b, using: Fetch { _, response, chunk in try response(ok()); try chunk(modelBytes) }); XCTFail() }
        catch { XCTAssertTrue(error is CancellationError) }
        let bytes = try await store.partialBytes(.e4b); XCTAssertEqual(bytes, 8)
        let file = try await store.installedFile(.e4b); XCTAssertNil(file)
    }
    func testDirectoryCannotBeTreatedAsPartialOrDeleted() async throws {
        let (root, store) = try fixture(); let folder = root.appendingPathComponent(".partial-e4b/e4b.litertlm")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try await store.discardPartial(.e4b); XCTFail() } catch { XCTAssertEqual(error as? GemmaInstallFailure, .invalidFile) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }
}
