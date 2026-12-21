import XCTest
@testable import TanosiCore

final class LocalLibraryTests: XCTestCase {
    private var root: URL!
    // Container-only fixture. Image decoding is the separate platform adapter's job.
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9])
    private var directory: URL { root.appendingPathComponent("library", isDirectory: true) }
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TanosiLibraryTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }
    func testLibraryStartsEmptyWithoutSyntheticRecords() async throws {
        let store = LibraryTestSupport.store(directory)
        let value = try await store.load()
        XCTAssertTrue(value.photos.isEmpty); XCTAssertTrue(value.records.isEmpty)
        XCTAssertEqual(value.schemaVersion, 1)
    }
    func testLibraryDeduplicatesAndReopensImportedPhoto() async throws {
        let store = LibraryTestSupport.store(directory)
        let first = try await store.importJPEG(jpeg)
        let second = try await store.importJPEG(jpeg)
        XCTAssertEqual(first.id, second.id)
        let analysis = SavedPhotoAnalysis(question: "사진 질문", answer: .init(text: "읽은 글자", method: .recognizedText), analyzedAt: Date(timeIntervalSince1970: 100), durationMillis: 25)
        try await store.savePhotoAnalysis(analysis, recognizedText: "안내문", photoID: first.id)
        let reopened = LibraryTestSupport.store(directory)
        let snapshot = try await reopened.load()
        let data = try await reopened.photoData(id: first.id)
        XCTAssertEqual(snapshot.photos.count, 1); XCTAssertEqual(data, jpeg)
        XCTAssertEqual(snapshot.photos.first?.analysis, analysis)
        XCTAssertEqual(snapshot.photos.first?.recognizedText, "안내문")
    }
    func testLibraryCorruptIndexIsNotReplacedByImport() async throws {
        let store = LibraryTestSupport.store(directory)
        _ = try await store.load()
        let index = directory.appendingPathComponent("library-v1.json")
        let damaged = Data("{unfinished".utf8)
        try damaged.write(to: index)
        do { _ = try await store.importJPEG(jpeg); XCTFail("Must preserve corrupt index") }
        catch { XCTAssertEqual(error as? LibraryError, .corruptIndex) }
        XCTAssertEqual(try Data(contentsOf: index), damaged)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
    }
    func testLibraryUnknownSchemaIsNotDowngraded() async throws {
        let store = LibraryTestSupport.store(directory)
        _ = try await store.load()
        var document = LibrarySnapshot(); document.schemaVersion = 99
        let data = try JSONEncoder().encode(document)
        let index = directory.appendingPathComponent("library-v1.json")
        try data.write(to: index)
        do { _ = try await store.importJPEG(jpeg); XCTFail("Unknown schema must be preserved") }
        catch { XCTAssertEqual(error as? LibraryError, .unsupportedSchema) }
        XCTAssertEqual(try Data(contentsOf: index), data)
    }
    func testLibraryDetectsModifiedPhotoBytes() async throws {
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        var changed = jpeg; changed[4] = 0x02
        try changed.write(to: directory.appendingPathComponent(photo.filename))
        do { _ = try await store.photoData(id: photo.id); XCTFail("Hash mismatch must fail") }
        catch { XCTAssertEqual(error as? LibraryError, .invalidPhoto) }
    }
    func testLibraryDeletionLeavesExternalOriginalUntouched() async throws {
        let original = root.appendingPathComponent("user-original.jpg")
        try jpeg.write(to: original)
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        try await store.deletePhoto(id: photo.id)
        let value = try await store.load()
        XCTAssertTrue(value.photos.isEmpty)
        XCTAssertEqual(try Data(contentsOf: original), jpeg)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(photo.filename).path))
    }
    func testLibraryLateOCRCannotRecreateDeletedPhoto() async throws {
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        try await store.deletePhoto(id: photo.id)
        do { try await store.saveRecognizedText("late result", photoID: photo.id); XCTFail("Deleted photo must stay deleted") }
        catch { XCTAssertEqual(error as? LibraryError, .missingPhoto) }
        let value = try await store.load()
        XCTAssertTrue(value.photos.isEmpty)
    }
    func testLibraryRecordUpsertKeepsOneIdentityAcrossReopen() async throws {
        let store = LibraryTestSupport.store(directory)
        var record = LibraryRecord(kind: .meeting, title: "Synthetic meeting", transcript: "Synthetic text", summary: "First")
        try await store.saveRecord(record)
        record.summary = "Revised"
        try await store.saveRecord(record)
        let value = try await LibraryTestSupport.store(directory).load()
        XCTAssertEqual(value.records, [record])
    }
    func testLibraryRejectsEmptyRecordWithoutLosingExistingRecord() async throws {
        let store = LibraryTestSupport.store(directory)
        let valid = LibraryRecord(kind: .voiceMemo, title: "Synthetic note", transcript: "Synthetic text", summary: "")
        try await store.saveRecord(valid)
        do {
            try await store.saveRecord(LibraryRecord(kind: .meeting, title: "", transcript: "", summary: ""))
            XCTFail("An empty record is not a completed recording")
        } catch { XCTAssertEqual(error as? LibraryError, .invalidRecord) }
        let value = try await store.load()
        XCTAssertEqual(value.records, [valid])
    }
    func testLibraryRejectsPhotoSymlink() async throws {
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        let external = root.appendingPathComponent("external.jpg")
        try jpeg.write(to: external)
        let managed = directory.appendingPathComponent(photo.filename)
        try FileManager.default.removeItem(at: managed)
        try FileManager.default.createSymbolicLink(at: managed, withDestinationURL: external)
        do { _ = try await store.photoData(id: photo.id); XCTFail("Symbolic links must not escape managed storage") }
        catch { XCTAssertEqual(error as? LibraryError, .unsafePath) }
    }
    func testLibraryRejectsOversizedTextWithoutOverwritingExistingText() async throws {
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        try await store.saveRecognizedText("kept", photoID: photo.id)
        do {
            try await store.saveRecognizedText(String(repeating: "x", count: 50_001), photoID: photo.id)
            XCTFail("Size limit must be enforced")
        } catch { XCTAssertEqual(error as? LibraryError, .limitExceeded) }
        let value = try await store.load()
        XCTAssertEqual(value.photos.first?.recognizedText, "kept")
    }
}
