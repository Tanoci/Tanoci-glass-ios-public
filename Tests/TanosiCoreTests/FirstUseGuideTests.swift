import Foundation
import XCTest
@testable import TanosiCore

final class FirstUseGuideTests: XCTestCase {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("guide-tests-" + UUID().uuidString)
    }
    func testGuideProgressRemainsWithinTwoPagesAndCanGoBack() {
        var progress = FirstUseGuideProgress()
        progress.previous(); XCTAssertEqual(progress.page, 0)
        for _ in 0..<20 { progress.next() }
        XCTAssertEqual(progress.page, 1); XCTAssertTrue(progress.isLast)
        progress.previous(); XCTAssertEqual(progress.page, 0); XCTAssertFalse(progress.isLast)
        for _ in 0..<20 { progress.previous() }
        XCTAssertEqual(progress.page, 0)
    }
    func testGuideReadDoesNotCreateAcknowledgementOrDirectory() async {
        let url = directory(); let store = FirstUseGuideStore(directory: url)
        let completed = await store.completed()
        XCTAssertFalse(completed); XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
    func testGuideAcknowledgementSurvivesReopeningStore() async {
        let url = directory(); defer { try? FileManager.default.removeItem(at: url) }
        let saved = await FirstUseGuideStore(directory: url).complete()
        let reopened = await FirstUseGuideStore(directory: url).completed()
        XCTAssertTrue(saved); XCTAssertTrue(reopened)
    }
    func testGuideCorruptOrExtendedMarkerDoesNotSkipGuide() async throws {
        let url = directory(); defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = FirstUseGuideStore(directory: url)
        for value in ["", "seen\n", "seen anything", "true"] {
            try Data(value.utf8).write(to: url.appendingPathComponent("first-use-guide-v1"))
            let completed = await store.completed(); XCTAssertFalse(completed)
        }
    }
    func testGuideSaveFailureIsReportedWithoutMarkingCompleted() async throws {
        let url = directory(); defer { try? FileManager.default.removeItem(at: url) }
        try Data([0]).write(to: url) // A file blocks directory creation.
        let store = FirstUseGuideStore(directory: url)
        let saved = await store.complete(); let completed = await store.completed()
        XCTAssertFalse(saved); XCTAssertFalse(completed)
    }
}
