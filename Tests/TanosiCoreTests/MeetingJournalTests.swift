import Foundation
import XCTest
@testable import TanosiCore

final class MeetingJournalTests: XCTestCase {
    private var root: URL!
    private let pcm = Data(repeating: 0x10, count: 3_200)
    private let result = "{\"transcript\":\"합성 회의 발언\",\"notes\":\"확정된 할 일 없음\"}"
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("meeting-tests-" + UUID().uuidString)
    }
    override func tearDownWithError() throws {
        if let root, FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }
    private func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString.lowercased()) }
    func testMeetingJournalKeepsRawBytesAndReopensWithoutStartingAnalysis() async throws {
        let store = MeetingJournalStore(root: root)
        let metadata = try await store.begin(keepAudio: true)
        _ = try await store.append(id: metadata.id, pcm: pcm)
        let stopped = try await store.finish(id: metadata.id, warning: "합성 녹음 중단")
        XCTAssertTrue(stopped.metadata.captureComplete); XCTAssertEqual(stopped.durationSeconds, 0.1)
        let reopened = MeetingJournalStore(root: root)
        let pending = try await reopened.pending(); XCTAssertEqual(pending.count, 1)
        XCTAssertTrue(pending[0].needsAnalysis)
        XCTAssertEqual(pending[0].metadata.captureWarning, "합성 녹음 중단")
        let bytes = try await reopened.readSegment(id: metadata.id, index: 0); XCTAssertEqual(bytes, pcm)
    }
    func testMeetingJournalRollsAtThirtySecondsAndDoesNotAnalyzeUnsealedTail() async throws {
        let store = MeetingJournalStore(root: root); let metadata = try await store.begin(keepAudio: true)
        for _ in 0..<300 { _ = try await store.append(id: metadata.id, pcm: pcm) }
        _ = try await store.append(id: metadata.id, pcm: pcm)
        let value = try await store.snapshot(id: metadata.id)
        XCTAssertEqual(value.segments.map(\.byteCount), [960_000, 3_200])
        XCTAssertEqual(value.segments.map(\.sealed), [true, false])
        do { _ = try await store.readSegment(id: metadata.id, index: 1); XCTFail("Tail is still being captured") }
        catch { XCTAssertEqual(error as? MeetingFailure, .busy) }
        _ = try await store.finish(id: metadata.id)
        let tail = try await store.readSegment(id: metadata.id, index: 1); XCTAssertEqual(tail, pcm)
    }
    func testMeetingJournalDeleteRawOnlyAfterValidatedDurableResult() async throws {
        let store = MeetingJournalStore(root: root); let metadata = try await store.begin(keepAudio: false)
        _ = try await store.append(id: metadata.id, pcm: pcm); _ = try await store.finish(id: metadata.id)
        let audio = directory(metadata.id).appendingPathComponent("0000.pcm")
        do { try await store.saveResult(id: metadata.id, index: 0, text: "not json", expectedBytes: pcm.count); XCTFail("Invalid result") }
        catch { XCTAssertTrue(FileManager.default.fileExists(atPath: audio.path)) }
        try await store.saveResult(id: metadata.id, index: 0, text: result, expectedBytes: pcm.count)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audio.path))
        let reopened = try await MeetingJournalStore(root: root).snapshot(id: metadata.id)
        XCTAssertEqual(reopened.segments.count, 1); XCTAssertEqual(reopened.totalBytes, pcm.count)
        XCTAssertEqual(reopened.segments[0].result?.transcript, "합성 회의 발언")
        XCTAssertTrue(reopened.transcriptPreview().hasPrefix("[0분] 합성 회의 발언"))
    }
    func testMeetingJournalKeepAudioAndPublishRequireCompletedSegments() async throws {
        let store = MeetingJournalStore(root: root); let metadata = try await store.begin(keepAudio: true)
        _ = try await store.append(id: metadata.id, pcm: pcm); _ = try await store.finish(id: metadata.id)
        do { try await store.publish(id: metadata.id); XCTFail("Unanalyzed audio must stay recoverable") }
        catch { XCTAssertEqual(error as? MeetingFailure, .invalidInput) }
        try await store.saveResult(id: metadata.id, index: 0, text: result, expectedBytes: pcm.count)
        try await store.publish(id: metadata.id)
        let pending = try await store.pending(); XCTAssertTrue(pending.isEmpty)
        let raw = try await store.readSegment(id: metadata.id, index: 0); XCTAssertEqual(raw, pcm)
    }
    func testMeetingJournalStaleCaptureAndWrongByteReceiptCannotMutateRecord() async throws {
        let store = MeetingJournalStore(root: root); let first = try await store.begin(keepAudio: false)
        _ = try await store.append(id: first.id, pcm: pcm); _ = try await store.finish(id: first.id)
        let next = try await store.begin(keepAudio: true)
        do { _ = try await store.append(id: first.id, pcm: pcm); XCTFail("Old capture") }
        catch { XCTAssertEqual(error as? MeetingFailure, .invalidInput) }
        do { try await store.saveResult(id: first.id, index: 0, text: result, expectedBytes: 2); XCTFail("Wrong receipt") }
        catch { XCTAssertEqual(error as? MeetingFailure, .invalidInput) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory(first.id).appendingPathComponent("0000.pcm").path))
        _ = try await store.finish(id: next.id)
    }
    func testMeetingJournalRejectsMalformedPCMAndConcurrentStart() async throws {
        let store = MeetingJournalStore(root: root); let metadata = try await store.begin(keepAudio: true)
        do { _ = try await store.begin(keepAudio: true); XCTFail("One capture only") }
        catch { XCTAssertEqual(error as? MeetingFailure, .busy) }
        for bytes in [Data(), Data([0]), Data(repeating: 0, count: 3_202)] {
            do { _ = try await store.append(id: metadata.id, pcm: bytes); XCTFail("Invalid PCM") }
            catch { XCTAssertEqual(error as? MeetingFailure, .invalidInput) }
        }
        let value = try await store.finish(id: metadata.id); XCTAssertTrue(value.segments.isEmpty)
    }
    func testMeetingJournalCorruptMetadataIsPreservedAndNotReportedEmpty() async throws {
        let store = MeetingJournalStore(root: root); let metadata = try await store.begin(keepAudio: true)
        _ = try await store.append(id: metadata.id, pcm: pcm); _ = try await store.finish(id: metadata.id)
        let index = directory(metadata.id).appendingPathComponent("meeting.json")
        let corrupt = Data("{broken".utf8); try corrupt.write(to: index)
        do { _ = try await store.pending(); XCTFail("Must not hide corrupt draft") }
        catch { XCTAssertEqual(error as? MeetingFailure, .storage) }
        XCTAssertEqual(try Data(contentsOf: index), corrupt)
    }
    func testMeetingJournalResultReceiptCannotHideModifiedAudioLength() async throws {
        let store = MeetingJournalStore(root: root); let metadata = try await store.begin(keepAudio: true)
        _ = try await store.append(id: metadata.id, pcm: pcm); _ = try await store.finish(id: metadata.id)
        try await store.saveResult(id: metadata.id, index: 0, text: result, expectedBytes: pcm.count)
        try Data([0, 0]).write(to: directory(metadata.id).appendingPathComponent("0000.pcm"))
        do { _ = try await store.snapshot(id: metadata.id); XCTFail("Modified audio size must not be trusted") }
        catch { XCTAssertEqual(error as? MeetingFailure, .storage) }
    }
    func testMeetingJournalWAVHasExactPCMHeaderAndPreservesSource() async throws {
        let store = MeetingJournalStore(root: root); let metadata = try await store.begin(keepAudio: true)
        _ = try await store.append(id: metadata.id, pcm: pcm); _ = try await store.finish(id: metadata.id)
        let url = try await store.audioWAV(id: metadata.id); let wave = try Data(contentsOf: url)
        XCTAssertEqual(wave.count, 44 + pcm.count); XCTAssertEqual(wave.prefix(4), Data("RIFF".utf8))
        XCTAssertEqual(wave.subdata(in: 8..<16), Data("WAVEfmt ".utf8))
        XCTAssertEqual(wave.subdata(in: 24..<28), Data([0x80, 0x3e, 0, 0])) // 16,000 Hz LE
        XCTAssertEqual(wave.subdata(in: 40..<44), Data([0x80, 0x0c, 0, 0])) // 3,200 bytes LE
        XCTAssertEqual(wave.dropFirst(44), pcm)
        let raw = try await store.readSegment(id: metadata.id, index: 0); XCTAssertEqual(raw, pcm)
    }
    func testMeetingJournalWAVRejectsActiveAndNonretainedAudio() async throws {
        let store = MeetingJournalStore(root: root); let metadata = try await store.begin(keepAudio: false)
        _ = try await store.append(id: metadata.id, pcm: pcm)
        do { _ = try await store.audioWAV(id: metadata.id); XCTFail("Active capture") }
        catch { XCTAssertEqual(error as? MeetingFailure, .invalidInput) }
        _ = try await store.finish(id: metadata.id)
        do { _ = try await store.audioWAV(id: metadata.id); XCTFail("Retention disabled") }
        catch { XCTAssertEqual(error as? MeetingFailure, .invalidInput) }
    }
    func testMeetingJournalDeleteIsScopedAndCannotRemoveActiveCapture() async throws {
        let store = MeetingJournalStore(root: root); let first = try await store.begin(keepAudio: true)
        _ = try await store.append(id: first.id, pcm: pcm); _ = try await store.finish(id: first.id)
        let next = try await store.begin(keepAudio: true)
        do { try await store.delete(id: next.id); XCTFail("Active capture") }
        catch { XCTAssertEqual(error as? MeetingFailure, .busy) }
        try await store.delete(id: first.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory(first.id).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory(next.id).path))
        _ = try await store.finish(id: next.id)
    }
}
