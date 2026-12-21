import XCTest
@testable import TanosiCore

final class GalleryPhotoStateTests: XCTestCase {
    private let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 1, 0xff, 0xd9])

    func testPhotoReceiptSurvivesRelaunchAndPreventsDuplicateSave() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        let started = try await store.beginPhotoExport(id: photo.id)
        let attempt = try XCTUnwrap(started)
        try await store.finishPhotoExport(id: photo.id, attempt: attempt, outcome: .saved("asset-1"))
        let reopened = LibraryTestSupport.store(directory)
        let snapshot = try await reopened.load()
        let saved = try XCTUnwrap(snapshot.photos.first)
        XCTAssertEqual(saved.exportState, .saved)
        XCTAssertEqual(saved.photosIdentifier, "asset-1")
        let duplicateAttempt = try await reopened.beginPhotoExport(id: photo.id)
        XCTAssertNil(duplicateAttempt)
    }

    func testPendingPhotoIsNotBlindlyResubmittedAfterRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        _ = try await store.beginPhotoExport(id: photo.id)
        let reopened = LibraryTestSupport.store(directory)
        do {
            _ = try await reopened.beginPhotoExport(id: photo.id)
            XCTFail("Pending Photos transaction must block a duplicate write")
        } catch PhotoExportFailure.unknownOutcome {
            let snapshot = try await reopened.load()
            XCTAssertEqual(snapshot.photos.first?.exportState, .pending)
        }
    }

    func testLegacyPhotoDefaultsToNotSaved() throws {
        let photo = LibraryPhoto(id: UUID(), createdAt: Date(), sha256: String(repeating: "a", count: 64), byteCount: 7, recognizedText: "")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(photo)) as? [String: Any])
        json.removeValue(forKey: "exportState")
        let decoded = try JSONDecoder().decode(LibraryPhoto.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.exportState, .notRequested)
    }

    func testPhotosPickerSourceIsMarkedSavedWithoutWritingDuplicateAsset() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryTestSupport.store(directory)
        let photo = try await store.importJPEG(jpeg)
        try await store.markPhotoAlreadySaved(id: photo.id, identifier: "picked-asset")
        let snapshot = try await LibraryTestSupport.store(directory).load()
        XCTAssertEqual(snapshot.photos.first?.exportState, .saved)
        let duplicateAttempt = try await store.beginPhotoExport(id: photo.id)
        XCTAssertNil(duplicateAttempt)
    }
}
