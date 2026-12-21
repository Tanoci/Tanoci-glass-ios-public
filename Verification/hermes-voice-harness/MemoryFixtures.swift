import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class ConversationMemoryRepositoryFixture: LibraryRepository {
    var records: [LibraryRecord] = [], reads = 0, writes = 0, failWrite = false
    var beforeLoad: (() async -> Void)?, beforeWrite: (() async -> Void)?
    func load() async throws -> LibrarySnapshot { reads += 1; await beforeLoad?(); var value = LibrarySnapshot(); value.records = records; return value }
    func saveRecord(_ record: LibraryRecord) async throws {
        writes += 1; await beforeWrite?(); if failWrite { throw LibraryError.corruptIndex }; records.append(record)
    }
    func deleteRecord(id: UUID) async throws { records.removeAll { $0.id == id } }
    func importJPEG(_ data: Data) async throws -> LibraryPhoto { throw LibraryError.invalidPhoto }
    func photoData(id: UUID) async throws -> Data { throw LibraryError.missingPhoto }
    func markPhotoAlreadySaved(id: UUID, identifier: String) async throws { throw LibraryError.missingPhoto }
    func beginPhotoExport(id: UUID) async throws -> UUID? { throw LibraryError.missingPhoto }
    func finishPhotoExport(id: UUID, attempt: UUID, outcome: CaptureExportOutcome) async throws { throw LibraryError.missingPhoto }
    func saveRecognizedText(_ text: String, photoID: UUID) async throws { throw LibraryError.missingPhoto }
    func savePhotoAnalysis(_ analysis: SavedPhotoAnalysis, recognizedText: String, photoID: UUID) async throws { throw LibraryError.missingPhoto }
    func deletePhoto(id: UUID) async throws { throw LibraryError.missingPhoto }
}

