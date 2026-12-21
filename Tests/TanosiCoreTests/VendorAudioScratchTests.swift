import XCTest
@testable import TanosiCore

final class VendorAudioScratchTests: XCTestCase {
    private func withStore(_ body: (VendorAudioScratch, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tanoci-sdk-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(VendorAudioScratch(documentsDirectory: root), root)
    }
    func testScratchPrepareCreatesOnlySDKDirectoryAndIsIdempotent() throws {
        try withStore { store, root in
            try store.prepare(); try store.prepare()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["Audio"])
            XCTAssertEqual(try store.purge(), 0)
        }
    }
    func testScratchCrashRecoveryRemovesBothExactSDKFilesOnly() throws {
        try withStore { store, _ in
            try store.prepare()
            for name in VendorAudioScratch.fileNames { try Data([1, 2, 3]).write(to: store.directory.appendingPathComponent(name)) }
            let unrelated = store.directory.appendingPathComponent("meeting-user.wav")
            try Data([9]).write(to: unrelated)
            try store.prepare()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.path), ["meeting-user.wav"])
            XCTAssertEqual(try Data(contentsOf: unrelated), Data([9]))
        }
    }
    func testScratchProtectReportsSizeWithoutCopyingOrChangingAudio() throws {
        try withStore { store, _ in
            try store.prepare()
            let opus = store.directory.appendingPathComponent("Audio.opus")
            let pcm = store.directory.appendingPathComponent("Audio.pcm")
            try Data([1, 2, 3]).write(to: opus); try Data([4, 5]).write(to: pcm)
            XCTAssertEqual(try store.protectExisting(), 5)
            XCTAssertEqual(try Data(contentsOf: opus), Data([1, 2, 3])); XCTAssertEqual(try Data(contentsOf: pcm), Data([4, 5]))
        }
    }
    func testScratchPurgeHandlesSDKRecreationAndEmptyFiles() throws {
        try withStore { store, _ in
            try store.prepare(); let url = store.directory.appendingPathComponent("Audio.opus")
            try Data().write(to: url); XCTAssertEqual(try store.purge(), 1)
            try Data([1]).write(to: url); XCTAssertEqual(try store.protectExisting(), 1)
            XCTAssertEqual(try store.purge(), 1); XCTAssertEqual(try store.purge(), 0)
        }
    }
    func testScratchUnknownNestedDirectoryIsNeverRecursivelyDeleted() throws {
        try withStore { store, _ in
            try store.prepare(); let nested = store.directory.appendingPathComponent("user-records", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
            let file = nested.appendingPathComponent("Audio.opus"); try Data([7]).write(to: file)
            XCTAssertEqual(try store.purge(), 0); XCTAssertEqual(try Data(contentsOf: file), Data([7]))
        }
    }
    func testScratchKnownNameDirectoryFailsBeforeDeletingOtherFile() throws {
        try withStore { store, _ in
            try store.prepare(); let good = store.directory.appendingPathComponent("Audio.opus")
            try Data([1]).write(to: good)
            try FileManager.default.createDirectory(at: store.directory.appendingPathComponent("Audio.pcm"), withIntermediateDirectories: false)
            XCTAssertThrowsError(try store.purge()) { XCTAssertEqual($0 as? VendorAudioScratchFailure, .unsafeEntry) }
            XCTAssertEqual(try Data(contentsOf: good), Data([1]))
        }
    }
    func testScratchFileInPlaceOfAudioDirectoryIsPreserved() throws {
        try withStore { store, _ in
            try Data([8]).write(to: store.directory)
            XCTAssertThrowsError(try store.prepare()); XCTAssertEqual(try Data(contentsOf: store.directory), Data([8]))
        }
    }
    func testScratchMissingOrNonFileRootIsRejected() throws {
        XCTAssertThrowsError(try VendorAudioScratch(documentsDirectory: URL(string: "https://example.invalid/Audio")!))
        let absent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try VendorAudioScratch(documentsDirectory: absent))
    }
    func testScratchRootReplacedWithFileDoesNotDeleteThatFile() throws {
        try withStore { store, root in
            try FileManager.default.removeItem(at: root); try Data([6]).write(to: root)
            XCTAssertThrowsError(try store.prepare()); XCTAssertEqual(try Data(contentsOf: root), Data([6]))
        }
    }
    func testScratchHardLinkedSDKNameIsRejectedWithoutChangingOtherLink() throws {
        try withStore { store, root in
            try store.prepare(); let original = root.appendingPathComponent("retained.wav")
            try Data([5]).write(to: original)
            let link = store.directory.appendingPathComponent("Audio.pcm")
            try FileManager.default.linkItem(at: original, to: link)
            XCTAssertThrowsError(try store.purge()) { XCTAssertEqual($0 as? VendorAudioScratchFailure, .unsafeEntry) }
            XCTAssertEqual(try Data(contentsOf: original), Data([5])); XCTAssertEqual(try Data(contentsOf: link), Data([5]))
        }
    }
}
