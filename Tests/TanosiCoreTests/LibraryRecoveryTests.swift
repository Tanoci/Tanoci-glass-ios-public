import XCTest
@testable import TanosiCore

/// Real file/index recovery from reconstructed process-interruption boundaries.
/// These do not claim iOS power-loss, file-protection or physical kill coverage.
final class LibraryRecoveryTests: XCTestCase {
    private var directory: URL!
    private let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 1, 0xff, 0xd9])
    private var index: URL { directory.appendingPathComponent("library-v1.json") }
    private var journal: URL { directory.appendingPathComponent("library-mutation-v1.json") }
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("TanosiLibraryRecovery-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }
    private func bytes(_ value: LibrarySnapshot) throws -> Data { try JSONEncoder().encode(value) }
    private func path(_ file: LibraryManagedFile) -> URL { directory.appendingPathComponent(file.filename) }
    private func analysis(_ n: Int = 0) -> SavedPhotoAnalysis {
        .init(question: "질문", answer: .init(text: "답변 \(n)", method: .recognizedText), analyzedAt: Date(timeIntervalSince1970: Double(n)), durationMillis: 10)
    }
    private func fixture() async throws -> (LibrarySnapshot, LibrarySnapshot) {
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg), before = try await store.load()
        try await store.savePhotoAnalysis(analysis(), recognizedText: "글자", photoID: photo.id)
        return (before, try await store.load())
    }
    @discardableResult private func stage(_ before: LibrarySnapshot?, _ after: LibrarySnapshot, committed: Bool) throws -> LibraryMutation {
        let beforeData = try before.map(bytes), afterData = try bytes(after)
        let beforeFiles = Set(before.map(LibraryManagedFile.inventory) ?? []), afterFiles = Set(LibraryManagedFile.inventory(after))
        let value = LibraryMutation(beforeIndexSHA256: beforeData.map(LibraryTestSupport.digest), afterIndexSHA256: LibraryTestSupport.digest(afterData),
            created: Array(afterFiles.subtracting(beforeFiles)), removed: Array(beforeFiles.subtracting(afterFiles)))
        XCTAssertTrue(value.valid)
        if let data = committed ? afterData : beforeData { try data.write(to: index) }
        else if FileManager.default.fileExists(atPath: index.path) { try FileManager.default.removeItem(at: index) }
        try JSONEncoder().encode(value).write(to: journal)
        return value
    }
    private func reopen() async throws -> LibrarySnapshot { try await LibraryTestSupport.store(directory).load() }
    private func assertRecoveryFailsPreserving(_ files: [URL]) async throws {
        let previous = try files.map { try Data(contentsOf: $0) }
        do { _ = try await reopen(); XCTFail("Conflicting recovery state must remain untouched") } catch { }
        for (file, data) in zip(files, previous) { XCTAssertEqual(try Data(contentsOf: file), data) }
    }

    func testLibraryUncommittedRecordCopyRollsBackWithoutLosingCameraPhoto() async throws {
        let (before, after) = try await fixture()
        let intent = try stage(before, after, committed: false), newFile = try XCTUnwrap(intent.created.first)
        let recovered = try await reopen()
        XCTAssertEqual(recovered, before); XCTAssertFalse(FileManager.default.fileExists(atPath: path(newFile).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(before.photos[0].filename)), jpeg)
    }
    func testLibraryIntentBeforeCopyHasNoPhantomRecordAndCanRetry() async throws {
        let (before, after) = try await fixture()
        let intent = try stage(before, after, committed: false)
        try FileManager.default.removeItem(at: path(intent.created[0]))
        let recovered = try await reopen(); XCTAssertEqual(recovered, before)
        let store = LibraryTestSupport.store(directory)
        try await store.savePhotoAnalysis(analysis(1), recognizedText: "재시도", photoID: before.photos[0].id)
        let retried = try await store.load(); XCTAssertEqual(retried.records.count, 1)
    }
    func testLibraryCommittedRecordCopySurvivesRepeatedRecoveryWithoutDuplicate() async throws {
        let (before, after) = try await fixture(); try stage(before, after, committed: true)
        let first = try await reopen(), second = try await reopen()
        XCTAssertEqual(first, after); XCTAssertEqual(second, after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(after.records[0].photoFilename!)), jpeg)
    }
    func testLibraryInterruptedFirstImportBeforeIndexRollsBackManagedCopyOnly() async throws {
        let store = LibraryTestSupport.store(directory); _ = try await store.importJPEG(jpeg)
        let after = try await store.load(); try stage(nil, after, committed: false)
        let unrelated = directory.appendingPathComponent("unowned.jpg"); try jpeg.write(to: unrelated)
        let recovered = try await reopen(); XCTAssertTrue(recovered.photos.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(after.photos[0].filename).path))
        XCTAssertEqual(try Data(contentsOf: unrelated), jpeg)
    }
    func testLibraryFirstImportAfterIndexCommitKeepsPhoto() async throws {
        let store = LibraryTestSupport.store(directory); _ = try await store.importJPEG(jpeg)
        let after = try await store.load(); try stage(nil, after, committed: true)
        let recovered = try await reopen(); XCTAssertEqual(recovered, after)
    }
    func testLibraryDeletionBeforeIndexCommitPreservesOriginalAndIndependentRecord() async throws {
        let (_, before) = try await fixture(); var after = before; after.photos = []
        try stage(before, after, committed: false)
        let recovered = try await reopen(); XCTAssertEqual(recovered, before)
        for file in LibraryManagedFile.inventory(before) { XCTAssertEqual(try Data(contentsOf: path(file)), jpeg) }
    }
    func testLibraryDeletionAfterIndexCommitFinishesPhysicalRemovalOnlyForDeletedPhoto() async throws {
        let (_, before) = try await fixture(); var after = before; after.photos = []
        try stage(before, after, committed: true)
        let recovered = try await reopen(); XCTAssertEqual(recovered, after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(before.photos[0].filename).path))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(before.records[0].photoFilename!)), jpeg)
    }
    func testLibraryRecordDeletionAfterCommitDoesNotResurrectLegacyAnalysis() async throws {
        let (_, before) = try await fixture(); var after = before
        after.records = []; after.photos[0].analysis = nil; after.photos[0].analysisRecordID = nil; after.photos[0].recognizedText = ""
        try stage(before, after, committed: true)
        let first = try await reopen(), second = try await reopen()
        XCTAssertEqual(first, after); XCTAssertEqual(second, after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(before.records[0].photoFilename!).path))
    }
    func testLibraryAlreadyRemovedCommittedFileRecoversIdempotently() async throws {
        let (before, _) = try await fixture(); let after = LibrarySnapshot()
        let intent = try stage(before, after, committed: true)
        try FileManager.default.removeItem(at: path(intent.removed[0]))
        let recovered = try await reopen(); XCTAssertEqual(recovered, after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }
    func testLibraryPartialLegacyMigrationRollsBackThenMigratesExactlyOnce() async throws {
        let store = LibraryTestSupport.store(directory); _ = try await store.importJPEG(jpeg)
        var secondJPEG = jpeg; secondJPEG[4] = 2; _ = try await store.importJPEG(secondJPEG)
        var before = try await store.load()
        for i in before.photos.indices { before.photos[i].analysis = analysis(i) }
        try bytes(before).write(to: index)
        let after = try await store.load(), intent = try stage(before, after, committed: false)
        // Model interruption halfway through the batch of independently named copies.
        try FileManager.default.removeItem(at: path(intent.created[0]))
        let recovered = try await reopen(), repeated = try await reopen()
        XCTAssertEqual(recovered.records.count, 2); XCTAssertEqual(recovered, repeated)
        XCTAssertTrue(Set(recovered.records.map(\.id)).isDisjoint(with: Set(after.records.map(\.id))))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("record-") }.count, 2)
    }
    func testLibraryUnknownIndexDigestPreservesPendingCopyAndIntent() async throws {
        let (before, after) = try await fixture(); let intent = try stage(before, after, committed: false)
        var conflicting = before; conflicting.photos[0].recognizedText = "별도 변경"
        try bytes(conflicting).write(to: index)
        try await assertRecoveryFailsPreserving([index, journal, path(intent.created[0])])
    }
    func testLibraryChangedUncommittedCopyIsPreservedRatherThanBlindlyDeleted() async throws {
        let (before, after) = try await fixture(); let intent = try stage(before, after, committed: false)
        var changed = jpeg; changed[4] = 99; try changed.write(to: path(intent.created[0]))
        try await assertRecoveryFailsPreserving([index, journal, path(intent.created[0])])
    }
    func testLibraryCommittedMissingCopyKeepsIntentForDiagnosis() async throws {
        let (before, after) = try await fixture(); let intent = try stage(before, after, committed: true)
        try FileManager.default.removeItem(at: path(intent.created[0]))
        try await assertRecoveryFailsPreserving([index, journal])
    }
    func testLibraryCorruptOrOversizedIntentCannotTriggerAnyDeletion() async throws {
        let (before, after) = try await fixture(); let intent = try stage(before, after, committed: false)
        for data in [Data("{broken".utf8), Data(repeating: 32, count: 512 * 1_024 + 1)] {
            try data.write(to: journal)
            try await assertRecoveryFailsPreserving([index, journal, path(intent.created[0])])
        }
    }
    func testLibraryRecoveryCannotDeleteFileReferencedByAuthoritativeIndex() async throws {
        let (before, after) = try await fixture(); let original = try stage(before, after, committed: false)
        let forged = LibraryMutation(beforeIndexSHA256: original.beforeIndexSHA256, afterIndexSHA256: original.afterIndexSHA256,
            created: [LibraryManagedFile(before.photos[0])], removed: [])
        try JSONEncoder().encode(forged).write(to: journal)
        try await assertRecoveryFailsPreserving([index, journal, directory.appendingPathComponent(before.photos[0].filename)])
    }
    func testLibraryRecoveryRejectsDirectoryInPlaceOfManagedCopy() async throws {
        let (before, after) = try await fixture(); let intent = try stage(before, after, committed: false)
        let replaced = path(intent.created[0]); try FileManager.default.removeItem(at: replaced)
        try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: false)
        let child = replaced.appendingPathComponent("keep.txt"); try Data("keep".utf8).write(to: child)
        try await assertRecoveryFailsPreserving([index, journal, child])
    }
}
