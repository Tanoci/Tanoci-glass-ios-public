import XCTest
@testable import TanosiCore

final class PhotoRecordTests: XCTestCase {
    private var root: URL!
    private let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 1, 0xff, 0xd9])
    private var directory: URL { root.appendingPathComponent("library", isDirectory: true) }
    private var index: URL { directory.appendingPathComponent("library-v1.json") }
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TanosiPhotoRecordTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func analysis(_ second: Int = 1) -> SavedPhotoAnalysis {
        .init(question: "질문 \(second)", answer: .init(text: "답변 \(second)", method: .recognizedText), analyzedAt: Date(timeIntervalSince1970: Double(second)), durationMillis: 30)
    }
    func testRepeatedPhotoAnalysisKeepsTwoIndependentRecordsAndCopies() async throws {
        let store = LibraryTestSupport.store(directory), first = analysis(), second = analysis(2)
        let photo = try await store.importJPEG(jpeg)
        try await store.savePhotoAnalysis(first, recognizedText: "첫 글자", photoID: photo.id)
        try await store.savePhotoAnalysis(second, recognizedText: "둘째 글자", photoID: photo.id)
        let snapshot = try await LibraryTestSupport.store(directory).load()
        XCTAssertEqual(snapshot.records.map(\.summary), ["답변 2", "답변 1"])
        XCTAssertEqual(snapshot.records.map(\.transcript), ["둘째 글자", "첫 글자"])
        XCTAssertEqual(Set(snapshot.records.map(\.id)).count, 2)
        XCTAssertEqual(snapshot.photos.first?.analysisRecordID, snapshot.records.first?.id)
        for record in snapshot.records {
            let bytes = try await store.recordPhotoData(id: record.id)
            XCTAssertEqual(bytes, jpeg); XCTAssertEqual(record.kind, .photo)
            XCTAssertTrue(record.title.hasPrefix("사진 기록 ")); XCTAssertNil(record.durationMillis)
            XCTAssertNotEqual(record.photoFilename, photo.filename)
        }
    }
    func testDeletingCameraPhotoLeavesIndependentAnalysisMediaReadable() async throws {
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        try await store.savePhotoAnalysis(analysis(), recognizedText: "글자", photoID: photo.id)
        let saved = try await store.load()
        let record = try XCTUnwrap(saved.records.first)
        try await store.deletePhoto(id: photo.id)
        let snapshot = try await store.load(), data = try await store.recordPhotoData(id: record.id)
        XCTAssertTrue(snapshot.photos.isEmpty); XCTAssertEqual(snapshot.records, [record]); XCTAssertEqual(data, jpeg)
    }
    func testDeletingLatestRecordRestoresPriorCacheThenClearsWithoutRemigration() async throws {
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        try await store.savePhotoAnalysis(analysis(), recognizedText: "첫 글자", photoID: photo.id)
        try await store.savePhotoAnalysis(analysis(2), recognizedText: "다음 글자", photoID: photo.id)
        let records = try await store.load().records
        try await store.deleteRecord(id: records[0].id)
        var snapshot = try await store.load()
        XCTAssertEqual(snapshot.records, [records[1]])
        XCTAssertEqual(snapshot.photos.first?.analysis, analysis()); XCTAssertEqual(snapshot.photos.first?.recognizedText, "첫 글자")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(records[0].photoFilename!).path))
        let original = try await store.photoData(id: photo.id); XCTAssertEqual(original, jpeg)
        try await store.deleteRecord(id: records[1].id)
        snapshot = try await LibraryTestSupport.store(directory).load()
        XCTAssertNil(snapshot.photos.first?.analysis); XCTAssertNil(snapshot.photos.first?.analysisRecordID)
        XCTAssertTrue(snapshot.records.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(photo.filename).path))
    }
    func testLegacyLatestResultMigratesOnceBeforeSourceDeletion() async throws {
        let store = LibraryTestSupport.store(directory), value = analysis()
        let photo = try await store.importJPEG(jpeg)
        var old = try await store.load(); old.photos[0].analysis = value; old.photos[0].recognizedText = "기존 글자"
        try JSONEncoder().encode(old).write(to: index)
        let first = try await store.load(), second = try await LibraryTestSupport.store(directory).load()
        XCTAssertEqual(first, second); XCTAssertEqual(first.records.count, 1)
        XCTAssertEqual(first.records.first?.photo?.analysis, value)
        try await store.deletePhoto(id: photo.id)
        let bytes = try await store.recordPhotoData(id: first.records[0].id); XCTAssertEqual(bytes, jpeg)
    }
    func testLegacyMigrationFailureRollsBackCopiesAndPreservesOldIndex() async throws {
        let store = LibraryTestSupport.store(directory)
        _ = try await store.importJPEG(jpeg)
        var other = jpeg; other[4] = 2
        _ = try await store.importJPEG(other)
        var old = try await store.load()
        for i in old.photos.indices { old.photos[i].analysis = analysis(i + 1) }
        let bytes = try JSONEncoder().encode(old); try bytes.write(to: index)
        try FileManager.default.removeItem(at: directory.appendingPathComponent(old.photos[1].filename))
        do { _ = try await store.load(); XCTFail("Missing legacy media must not become a completed record") } catch { }
        XCTAssertEqual(try Data(contentsOf: index), bytes)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix("record-") })
    }
    func testRecordMediaTamperingDoesNotAffectOriginalOrOtherRecord() async throws {
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        try await store.savePhotoAnalysis(analysis(), recognizedText: "첫째", photoID: photo.id)
        try await store.savePhotoAnalysis(analysis(2), recognizedText: "둘째", photoID: photo.id)
        let records = try await store.load().records
        var altered = jpeg; altered[4] = 9
        try altered.write(to: directory.appendingPathComponent(records[0].photoFilename!))
        do { _ = try await store.recordPhotoData(id: records[0].id); XCTFail("Changed bytes") }
        catch { XCTAssertEqual(error as? LibraryError, .invalidPhoto) }
        let original = try await store.photoData(id: photo.id), other = try await store.recordPhotoData(id: records[1].id)
        XCTAssertEqual(original, jpeg); XCTAssertEqual(other, jpeg)
    }
    func testGenericRecordUpsertCannotReplacePhotoAttachmentIdentity() async throws {
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        try await store.savePhotoAnalysis(analysis(), recognizedText: "글자", photoID: photo.id)
        let before = try await store.load(), record = try XCTUnwrap(before.records.first)
        let replacement = LibraryRecord(id: record.id, kind: .meeting, title: "회의", transcript: "내용", summary: "요약")
        do { try await store.saveRecord(replacement); XCTFail("Attachment cannot be orphaned by an upsert") }
        catch { XCTAssertEqual(error as? LibraryError, .invalidRecord) }
        let after = try await store.load(); XCTAssertEqual(after, before)
    }
    func testFailedIndexSizeCommitRemovesOnlyNewCopyAndPreservesOriginalIndex() async throws {
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        var snapshot = try await store.load()
        for _ in 0..<56 {
            snapshot.records.append(LibraryRecord(kind: .voiceMemo, title: "기록", transcript: String(repeating: "x", count: 100_000), summary: String(repeating: "y", count: 50_000)))
        }
        let maximum = 8 * 1_024 * 1_024
        let excess = try JSONEncoder().encode(snapshot).count - (maximum - 32)
        XCTAssertGreaterThan(excess, 0); XCTAssertLessThan(excess, 100_000)
        snapshot.records[55].transcript = String(snapshot.records[55].transcript.dropLast(excess))
        let before = try JSONEncoder().encode(snapshot); XCTAssertEqual(before.count, maximum - 32)
        try before.write(to: index)
        do { try await store.savePhotoAnalysis(analysis(), recognizedText: "글자", photoID: photo.id); XCTFail("Index budget") }
        catch { XCTAssertEqual(error as? LibraryError, .limitExceeded) }
        XCTAssertEqual(try Data(contentsOf: index), before)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix("record-") })
        let original = try await store.photoData(id: photo.id); XCTAssertEqual(original, jpeg)
    }
    func testDanglingAnalysisPointerFailsWithoutOverwritingIndex() async throws {
        let store = LibraryTestSupport.store(directory)
        _ = try await store.importJPEG(jpeg)
        var snapshot = try await store.load(); snapshot.photos[0].analysis = analysis(); snapshot.photos[0].analysisRecordID = UUID()
        let bytes = try JSONEncoder().encode(snapshot); try bytes.write(to: index)
        do { _ = try await store.load(); XCTFail("Dangling pointer") } catch { XCTAssertEqual(error as? LibraryError, .corruptIndex) }
        XCTAssertEqual(try Data(contentsOf: index), bytes)
    }
    func testPhotoRecordMetadataRequiresOwnedAttachmentAndMatchingAnswer() {
        let missing = LibraryRecord(kind: .photo, title: "사진", transcript: "글자", summary: "답변")
        XCTAssertFalse(missing.isValidForStorage)
        let attachment = LibraryRecordPhoto(sourcePhotoID: UUID(), sha256: String(repeating: "a", count: 64), byteCount: 7, analysis: analysis())
        let mismatch = LibraryRecord(createdAt: analysis().analyzedAt, kind: .photo, title: "사진", transcript: "글자", summary: "다른 답변", photo: attachment)
        XCTAssertFalse(mismatch.isValidForStorage)
        let old = LibraryRecord(kind: .meeting, title: "회의", transcript: "원문", summary: "요약", photo: attachment)
        XCTAssertFalse(old.isValidForStorage)
    }
}
