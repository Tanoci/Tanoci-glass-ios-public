import XCTest
@testable import TanosiCore
#if os(Windows)
import WinSDK
#endif

/// Swift 6.0.2 Foundation on Windows was observed to create a symbolic link for
/// linkItem. Use a real NTFS hard link to exercise the iOS adapter's contract.
private func makeScratchHardLink(_ source: URL, _ target: URL) throws {
    #if os(Windows)
    let from = Array(source.path.replacingOccurrences(of: "/", with: "\\").utf16) + [0]
    let to = Array(target.path.replacingOccurrences(of: "/", with: "\\").utf16) + [0]
    let made = from.withUnsafeBufferPointer { a in to.withUnsafeBufferPointer { b in CreateHardLinkW(b.baseAddress, a.baseAddress, nil) } }
    guard made else { throw NSError(domain: "NSWin32ErrorDomain", code: Int(GetLastError())) }
    #else
    try FileManager.default.linkItem(at: source, to: target)
    #endif
}

final class CaptureScratchSpaceTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let scratch: CaptureScratchSpace
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("tanoci-scratch-fixture-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            scratch = CaptureScratchSpace(temporaryDirectory: root, createHardLink: { try makeScratchHardLink($0, $1) })
        }
        func file(_ name: String, bytes: [UInt8] = [1, 2, 3]) throws -> URL {
            let url = root.appendingPathComponent(name); try Data(bytes).write(to: url); return url
        }
        func clean() { try? FileManager.default.removeItem(at: root) }
    }
    func testCaptureScratchRecognizesOnlyExactGeneratedNames() {
        let id = UUID().uuidString
        for ext in ["jpg", "png", "webp", "mp4", "m4v", "mov", "3gp", "opus"] {
            XCTAssertTrue(CaptureScratchSpace.isGeneratedName("tanoci-media-inspection-" + id + "." + ext))
        }
        XCTAssertTrue(CaptureScratchSpace.isGeneratedName("tanoci-glasses-" + id.lowercased() + ".part"))
        for name in ["tanoci-glasses-foo.part", "tanoci-glasses-" + id + ".jpg", "tanoci-glasses-" + id + ".part.bak",
                     "../tanoci-glasses-" + id + ".part", "tanoci-media-inspection-" + id + ".txt", "TANOCI-" + id + ".part"] {
            XCTAssertFalse(CaptureScratchSpace.isGeneratedName(name))
        }
    }
    func testCaptureScratchRecoveryRemovesOnlyPriorGeneratedRegularFiles() async throws {
        let f = try Fixture(); defer { f.clean() }
        let old = try f.file("tanoci-glasses-" + UUID().uuidString + ".part")
        let typed = try f.file("tanoci-media-inspection-" + UUID().uuidString + ".mp4", bytes: [4, 5])
        let original = try f.file(UUID().uuidString.lowercased() + ".jpg")
        let unrelated = try f.file("tanoci-glasses-my-photo.part")
        let receipt = try await f.scratch.prepare()
        XCTAssertEqual(receipt.removedFiles, 2); XCTAssertEqual(receipt.removedLogicalBytes, 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path)); XCTAssertFalse(FileManager.default.fileExists(atPath: typed.path))
        XCTAssertEqual(try Data(contentsOf: original), Data([1, 2, 3])); XCTAssertEqual(try Data(contentsOf: unrelated), Data([1, 2, 3]))
    }
    func testCaptureScratchNeverRecursesIntoMatchingOrUnrelatedDirectories() async throws {
        let f = try Fixture(); defer { f.clean() }
        let directory = f.root.appendingPathComponent("tanoci-glasses-" + UUID().uuidString + ".part")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let nested = directory.appendingPathComponent("tanoci-glasses-" + UUID().uuidString + ".part")
        try Data([7]).write(to: nested)
        let receipt = try await f.scratch.prepare()
        XCTAssertEqual(receipt.retainedUnsafeEntries, 1); XCTAssertEqual(receipt.removedFiles, 0)
        XCTAssertEqual(try Data(contentsOf: nested), Data([7]))
    }
    func testCaptureScratchRepeatedPreparationPreservesThisProcessActiveFilesAndLinks() async throws {
        let f = try Fixture(); defer { f.clean() }
        let file = try await f.scratch.downloadURL(); try Data([5, 6]).write(to: file)
        let link = try await f.scratch.inspectionLink(source: file, format: .mp4)
        let receipt = try await f.scratch.prepare()
        XCTAssertEqual(receipt.removedFiles, 0)
        XCTAssertEqual(try Data(contentsOf: file), Data([5, 6])); XCTAssertEqual(try Data(contentsOf: link), Data([5, 6]))
        XCTAssertEqual(link.pathExtension, "mp4")
    }
    func testCaptureScratchReplacementOwnerRecoversAbandonedDownloadAndInspectionLink() async throws {
        let f = try Fixture(); defer { f.clean() }
        let file = try await f.scratch.downloadURL(); try Data([9]).write(to: file)
        let link = try await f.scratch.inspectionLink(source: file, format: .opus)
        let replacement = CaptureScratchSpace(temporaryDirectory: f.root)
        let receipt = try await replacement.prepare()
        XCTAssertEqual(receipt.removedFiles, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)); XCTAssertFalse(FileManager.default.fileExists(atPath: link.path))
    }
    func testCaptureScratchRemovingGeneratedHardLinkDoesNotModifyRetainedOriginal() async throws {
        let f = try Fixture(); defer { f.clean() }
        let original = try f.file("permanent.mp4", bytes: [8, 9])
        let link = f.root.appendingPathComponent("tanoci-media-inspection-" + UUID().uuidString + ".mp4")
        try makeScratchHardLink(original, link)
        let receipt = try await f.scratch.prepare()
        XCTAssertEqual(receipt.removedFiles, 1); XCTAssertEqual(try Data(contentsOf: original), Data([8, 9]))
    }
    func testCaptureScratchRejectsOutsideInspectionSourceWithoutChangingIt() async throws {
        let f = try Fixture(), other = try Fixture(); defer { f.clean(); other.clean() }
        let outside = try other.file("tanoci-glasses-" + UUID().uuidString + ".part", bytes: [4])
        do { _ = try await f.scratch.inspectionLink(source: outside, format: .mp4); XCTFail("Accepted external source") }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .unsafePath) }
        XCTAssertEqual(try Data(contentsOf: outside), Data([4]))
    }
    func testCaptureScratchRejectsRootReplacedByFileWithoutDeletingIt() async throws {
        let f = try Fixture(); defer { f.clean() }
        _ = try await f.scratch.prepare()
        try FileManager.default.removeItem(at: f.root); try Data([6]).write(to: f.root)
        do { _ = try await f.scratch.downloadURL(); XCTFail("Accepted non-directory root") }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .unsafePath) }
        XCTAssertEqual(try Data(contentsOf: f.root), Data([6]))
    }
    func testCaptureScratchPreservesSymbolicEntryAndItsOutsideTarget() async throws {
        let f = try Fixture(), other = try Fixture(); defer { f.clean(); other.clean() }
        let original = try other.file("private.mp4", bytes: [8])
        let link = f.root.appendingPathComponent("tanoci-glasses-" + UUID().uuidString + ".part")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        let receipt = try await f.scratch.prepare()
        XCTAssertEqual(receipt.removedFiles, 0); XCTAssertEqual(receipt.retainedUnsafeEntries, 1)
        do { _ = try await f.scratch.inspectionLink(source: link, format: .mp4); XCTFail("Accepted symbolic source") }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .unsafePath) }
        XCTAssertEqual(try Data(contentsOf: original), Data([8]))
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }
    func testCaptureScratchRejectsSymbolicInspectionAdapterAndRemovesOnlyCreatedLink() async throws {
        let f = try Fixture(); defer { f.clean() }
        let scratch = CaptureScratchSpace(temporaryDirectory: f.root, createHardLink: { try FileManager.default.createSymbolicLink(at: $1, withDestinationURL: $0) })
        let source = try await scratch.downloadURL(); try Data([7]).write(to: source)
        do { _ = try await scratch.inspectionLink(source: source, format: .mp4); XCTFail("Accepted symbolic inspection") }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .unsafePath) }
        XCTAssertEqual(try Data(contentsOf: source), Data([7]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.root.path).count, 1)
    }
    func testCaptureScratchRejectsCopyMasqueradingAsHardLink() async throws {
        let f = try Fixture(); defer { f.clean() }
        let scratch = CaptureScratchSpace(temporaryDirectory: f.root, createHardLink: { try FileManager.default.copyItem(at: $0, to: $1) })
        let source = try await scratch.downloadURL(); try Data([6]).write(to: source)
        do { _ = try await scratch.inspectionLink(source: source, format: .mp4); XCTFail("Accepted unrelated inode") }
        catch { XCTAssertEqual(error as? CaptureStoreFailure, .unsafePath) }
        XCTAssertEqual(try Data(contentsOf: source), Data([6]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.root.path).count, 1)
    }
}
