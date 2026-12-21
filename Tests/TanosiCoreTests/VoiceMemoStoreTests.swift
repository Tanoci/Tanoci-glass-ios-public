import XCTest
@testable import TanosiCore

final class VoiceMemoPolicyTests: XCTestCase {
    func testVoiceMemoBlankTitleUsesKoreanStartDateAndManualTitleIsTrimmed() throws {
        XCTAssertEqual(try VoiceMemoPolicy.title(" \n", startedAt: Date(timeIntervalSince1970: 0), timeZone: TimeZone(secondsFromGMT: 0)!), "음성 메모 1월 1일 00:00")
        XCTAssertEqual(try VoiceMemoPolicy.title("  현장 메모  ", startedAt: Date()), "현장 메모")
        XCTAssertThrowsError(try VoiceMemoPolicy.title(String(repeating: "가", count: 201), startedAt: Date()))
    }
    func testVoiceMemoDeterministicSummaryPreservesSourcePrefixAndDoesNotInventTasks() {
        XCTAssertEqual(VoiceMemoPolicy.fallbackSummary(" \n"), "임시 AI 요약을 만들지 못했습니다.")
        XCTAssertEqual(VoiceMemoPolicy.fallbackSummary("  안내문  "), "기록 내용을 요약하면 안내문입니다.")
        let text = String(repeating: "가", count: 119) + "😀끝"
        XCTAssertEqual(VoiceMemoPolicy.fallbackSummary(text), "기록 내용을 요약하면 " + String(repeating: "가", count: 119) + "입니다.")
    }
    func testVoiceMemoAttachmentRequiresCorrectKindPositiveDurationAndBoundedMetadata() {
        let audio = LibraryRecordAudio(sha256: String(repeating: "a", count: 64), byteCount: 20)
        for (kind, duration) in [(LibraryRecordKind.meeting, Int64(1)), (.voiceMemo, 0), (.photo, 1)] {
            XCTAssertFalse(LibraryRecord(kind: kind, title: "메모", transcript: "", summary: "요약", durationMillis: duration, audio: audio).isValidForStorage)
        }
        XCTAssertFalse(LibraryRecordAudio(sha256: "bad", byteCount: 1).valid)
        XCTAssertFalse(LibraryRecordAudio(sha256: audio.sha256, byteCount: LibraryRecordAudio.maximumBytes + 1).valid)
    }
}

private actor FailingMemoStore: VoiceMemoRecordStoring {
    func saveVoiceMemo(_ record: LibraryRecord, source: URL) throws { throw LibraryError.limitExceeded }
    func recordAudioURL(id: UUID) throws -> URL { throw LibraryError.invalidRecord }
}

private actor UnacknowledgedMemoStore: VoiceMemoRecordStoring {
    let library: LocalLibrary
    init(_ library: LocalLibrary) { self.library = library }
    func saveVoiceMemo(_ record: LibraryRecord, source: URL) async throws {
        try await library.saveVoiceMemo(record, source: source)
        throw LibraryError.invalidRecord
    }
    func recordAudioURL(id: UUID) async throws -> URL { try await library.recordAudioURL(id: id) }
}

final class VoiceMemoStoreTests: XCTestCase {
    private var root: URL!
    private var library: URL { root.appendingPathComponent("library", isDirectory: true) }
    private var draftsRoot: URL { root.appendingPathComponent("drafts", isDirectory: true) }
    // Structural ISO fixture, deliberately not claimed to be decodable AAC.
    private let audio = Data([0,0,0,8,109,111,111,118, 0,0,0,9,109,100,97,116,1])
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TanosiVoiceMemoTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func draftStore() -> VoiceMemoDraftStore { VoiceMemoDraftStore(root: draftsRoot, digest: { LibraryTestSupport.digest(try Data(contentsOf: $0)) }) }
    private func record(id: UUID = UUID()) -> LibraryRecord {
        LibraryRecord(id: id, kind: .voiceMemo, title: "음성 메모", transcript: "내용", summary: "요약", durationMillis: 1_000,
            audio: LibraryRecordAudio(sha256: LibraryTestSupport.digest(audio), byteCount: audio.count))
    }
    private func source() throws -> URL {
        let url = root.appendingPathComponent("capture.m4a"); try audio.write(to: url); return url
    }
    private func ready() async throws -> (VoiceMemoDraftStore, VoiceMemoDraft, LibraryRecord, URL) {
        let store = draftStore(), draft = try await store.begin(now: Date(timeIntervalSince1970: 100))
        let file = try await store.captureURL(id: draft.id); try audio.write(to: file)
        let value = try await store.finish(id: draft.id, title: "현장 메모", transcript: "내용", durationMillis: 1_000)
        return (store, draft, value, file)
    }
    func testMemoSummaryUpdatePreservesAudioIdentityTranscriptAndReopens() async throws {
        let (store, draft, original, file) = try await ready()
        try await store.updateSummary(id: draft.id, summary: "  새 요약  ")
        let reopened = try await draftStore().readyRecord(id: draft.id)
        var expected = original; expected.summary = "새 요약"
        XCTAssertEqual(reopened, expected); XCTAssertEqual(try Data(contentsOf: file), audio)
    }
    func testInvalidMemoSummaryLeavesRecoverableOriginalUnchanged() async throws {
        let (store, draft, original, _) = try await ready()
        for summary in [" \n", String(repeating: "가", count: 50_001)] {
            do { try await store.updateSummary(id: draft.id, summary: summary); XCTFail("Invalid model answer") } catch { }
            let retained = try await store.readyRecord(id: draft.id); XCTAssertEqual(retained, original)
        }
    }
    func testMemoSummaryCannotAttachToChangedAudio() async throws {
        let (store, draft, _, file) = try await ready()
        var changed = audio; changed[16] = 9; try changed.write(to: file)
        do { try await store.updateSummary(id: draft.id, summary: "요약"); XCTFail("Audio integrity required") } catch { }
        XCTAssertEqual(try Data(contentsOf: file), changed)
    }
    func testMemoSummaryCannotFinalizeUnfinishedCapture() async throws {
        let store = draftStore(), draft = try await store.begin()
        let file = try await store.captureURL(id: draft.id); try audio.write(to: file)
        do { try await store.updateSummary(id: draft.id, summary: "요약"); XCTFail("Capture must be finalized first") } catch { }
        let ready = try await store.readyRecord(id: draft.id); XCTAssertNil(ready)
    }
    func testMemoSummaryLocksAfterFailedPublicationAcrossReopen() async throws {
        let (store, draft, original, _) = try await ready()
        do { _ = try await store.publish(id: draft.id, to: FailingMemoStore()); XCTFail() } catch { }
        let reopened = draftStore()
        do { try await reopened.updateSummary(id: draft.id, summary: "다른 결과"); XCTFail("Attempted publication freezes record") } catch { }
        let retained = try await reopened.readyRecord(id: draft.id); XCTAssertEqual(retained, original)
    }
    func testCommittedMemoWithoutReceiptRetriesSameSummaryAndIdentity() async throws {
        let (store, draft, _, _) = try await ready(), repository = LibraryTestSupport.store(library)
        try await store.updateSummary(id: draft.id, summary: "원래 AI 요약")
        do { _ = try await store.publish(id: draft.id, to: UnacknowledgedMemoStore(repository)); XCTFail() } catch { }
        let reopened = draftStore()
        do { try await reopened.updateSummary(id: draft.id, summary: "뒤늦은 다른 요약"); XCTFail() } catch { }
        _ = try await reopened.publish(id: draft.id, to: repository)
        let saved = try await repository.load(); XCTAssertEqual(saved.records.count, 1)
        XCTAssertEqual(saved.records.first?.id, draft.id); XCTAssertEqual(saved.records.first?.summary, "원래 AI 요약")
    }
    func testMemoEncodedRecordLimitRejectsLargeGraphemeWithoutDestroyingDraft() async throws {
        let huge = "a" + String(repeating: "\u{0301}", count: 600_000)
        let (store, draft, original, _) = try await ready()
        do { try await store.updateSummary(id: draft.id, summary: huge); XCTFail("Encoded file must be readable") } catch { }
        let retained = try await store.readyRecord(id: draft.id); XCTAssertEqual(retained, original)
        let fresh = try await store.begin(), file = try await store.captureURL(id: fresh.id); try audio.write(to: file)
        do { _ = try await store.finish(id: fresh.id, title: "메모", transcript: huge, durationMillis: 1000); XCTFail() } catch { }
        XCTAssertEqual(try Data(contentsOf: file), audio)
        let unfinished = try await store.readyRecord(id: fresh.id); XCTAssertNil(unfinished)
    }
    func testVoiceMemoLibraryCopiesReopensAndDeletesOnlyItsOwnAudio() async throws {
        let store = LibraryTestSupport.store(library), value = record(), original = try source()
        try await store.saveVoiceMemo(value, source: original)
        let reopened = LibraryTestSupport.store(library), saved = try await reopened.load()
        XCTAssertEqual(saved.records, [value])
        let storedURL = try await reopened.recordAudioURL(id: value.id)
        XCTAssertNotEqual(storedURL, original); XCTAssertEqual(try Data(contentsOf: storedURL), audio)
        try await reopened.deleteRecord(id: value.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storedURL.path)); XCTAssertEqual(try Data(contentsOf: original), audio)
    }
    func testVoiceMemoPublicationRetryIsIdempotentAndDifferentRecordCannotReuseID() async throws {
        let store = LibraryTestSupport.store(library), value = record(), original = try source()
        try await store.saveVoiceMemo(value, source: original); try await store.saveVoiceMemo(value, source: original)
        var changed = value; changed.title = "다른 메모"
        do { try await store.saveVoiceMemo(changed, source: original); XCTFail("Conflicting identity") } catch { }
        let saved = try await store.load(); XCTAssertEqual(saved.records, [value])
    }
    func testVoiceMemoChangedSourceOrIncompleteContainerCannotBecomeSavedRecord() async throws {
        let store = LibraryTestSupport.store(library), value = record(), original = try source()
        var changed = audio; changed[16] = 2; try changed.write(to: original)
        do { try await store.saveVoiceMemo(value, source: original); XCTFail("Different bytes") } catch { }
        let incomplete = Data(audio.dropLast()); try incomplete.write(to: original)
        let partial = LibraryRecord(kind: .voiceMemo, title: "메모", transcript: "", summary: "미인식", durationMillis: 1,
            audio: LibraryRecordAudio(sha256: LibraryTestSupport.digest(incomplete), byteCount: incomplete.count))
        do { try await store.saveVoiceMemo(partial, source: original); XCTFail("Truncated AAC container") } catch { }
        let saved = try await store.load(); XCTAssertTrue(saved.records.isEmpty)
    }
    func testGenericUpsertCannotDetachVoiceMemoFile() async throws {
        let store = LibraryTestSupport.store(library), value = record()
        try await store.saveVoiceMemo(value, source: source())
        let replacement = LibraryRecord(id: value.id, kind: .voiceMemo, title: "메모", transcript: "바뀜", summary: "요약")
        do { try await store.saveRecord(replacement); XCTFail("Owned media must not be orphaned") } catch { }
        let saved = try await store.load(); XCTAssertEqual(saved.records, [value])
    }
    func testFinalizedDraftPublishesStableIDAndCleansOnlyAfterVerifiedLibraryCopy() async throws {
        let (drafts, draft, value, file) = try await ready(), store = LibraryTestSupport.store(library)
        let published = try await drafts.publish(id: draft.id, to: store)
        XCTAssertEqual(published, value); XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let saved = try await store.load(); XCTAssertEqual(saved.records, [value])
        let pending = try await drafts.pending(); XCTAssertTrue(pending.isEmpty)
    }
    func testFailedDraftPublicationRetainsAudioAndTextForExplicitRetry() async throws {
        let (drafts, draft, value, file) = try await ready()
        do { _ = try await drafts.publish(id: draft.id, to: FailingMemoStore()); XCTFail("Persistence failure") } catch { }
        XCTAssertEqual(try Data(contentsOf: file), audio)
        let reopened = draftStore(), pending = try await reopened.pending(), saved = try await reopened.readyRecord(id: draft.id)
        XCTAssertEqual(pending, [draft]); XCTAssertEqual(saved, value)
        let result = try await reopened.publish(id: draft.id, to: LibraryTestSupport.store(library)); XCTAssertEqual(result, value)
    }
    func testUnfinishedCaptureIsListedWithoutInventingRecognizedTextOrPublishing() async throws {
        let drafts = draftStore(), draft = try await drafts.begin()
        let file = try await drafts.captureURL(id: draft.id); try Data(audio.prefix(10)).write(to: file)
        let pending = try await drafts.pending(), saved = try await drafts.readyRecord(id: draft.id)
        XCTAssertEqual(pending, [draft]); XCTAssertNil(saved)
        do { _ = try await drafts.publish(id: draft.id, to: LibraryTestSupport.store(library)); XCTFail("Unfinalized recording") } catch { }
        XCTAssertEqual(try Data(contentsOf: file), Data(audio.prefix(10)))
    }
    func testFinalizedDraftCannotBeOverwrittenOrReopenedForCapture() async throws {
        let (drafts, draft, value, _) = try await ready()
        do { _ = try await drafts.finish(id: draft.id, title: "변경", transcript: "덮어쓰기", durationMillis: 1); XCTFail("Immutable ready draft") } catch { }
        do { _ = try await drafts.captureURL(id: draft.id); XCTFail("New recorder must not overwrite completed file") } catch { }
        let saved = try await drafts.readyRecord(id: draft.id); XCTAssertEqual(saved, value)
    }
    func testChangedReadyDraftAudioIsPreservedAndCannotBePublished() async throws {
        let (drafts, draft, _, file) = try await ready()
        var changed = audio; changed[16] = 9; try changed.write(to: file)
        do { _ = try await drafts.publish(id: draft.id, to: LibraryTestSupport.store(library)); XCTFail("Changed draft") } catch { }
        XCTAssertEqual(try Data(contentsOf: file), changed)
    }
    func testPublishedMarkerResumesPartialDraftCleanupWithoutRecreatingRecord() async throws {
        let (_, draft, _, file) = try await ready()
        let metadata = file.deletingLastPathComponent().appendingPathComponent("draft.json")
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any]); value["published"] = true
        try JSONSerialization.data(withJSONObject: value).write(to: metadata)
        try FileManager.default.removeItem(at: file)
        let pending = try await draftStore().pending(); XCTAssertTrue(pending.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
    }
    func testDraftCleanupPreservesUnexpectedFilesAndConfirmedLibraryRecord() async throws {
        let (drafts, draft, value, file) = try await ready(), store = LibraryTestSupport.store(library)
        let unknown = file.deletingLastPathComponent().appendingPathComponent("unknown.txt"); try Data("keep".utf8).write(to: unknown)
        do { _ = try await drafts.publish(id: draft.id, to: store); XCTFail("Do not recursively delete unknown data") } catch { }
        XCTAssertEqual(try Data(contentsOf: unknown), Data("keep".utf8))
        let saved = try await store.load(); XCTAssertEqual(saved.records, [value])
    }
    func testEmptyDraftDirectoryFromInterruptedCleanupIsRemovedButUnknownFolderIsKept() async throws {
        _ = try await draftStore().pending()
        let empty = draftsRoot.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        let unknown = draftsRoot.appendingPathComponent("unowned", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: false)
        let pending = try await draftStore().pending(); XCTAssertTrue(pending.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: empty.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path))
    }
    func testVoiceMemoDeletionIntentRecoversAfterCommittedIndexBeforeFileRemoval() async throws {
        let store = LibraryTestSupport.store(library), value = record()
        try await store.saveVoiceMemo(value, source: source())
        let before = try await store.load(), after = LibrarySnapshot()
        let beforeData = try JSONEncoder().encode(before), afterData = try JSONEncoder().encode(after)
        let intent = LibraryMutation(beforeIndexSHA256: LibraryTestSupport.digest(beforeData), afterIndexSHA256: LibraryTestSupport.digest(afterData), created: [], removed: LibraryManagedFile.inventory(before))
        try afterData.write(to: library.appendingPathComponent("library-v1.json"))
        try JSONEncoder().encode(intent).write(to: library.appendingPathComponent("library-mutation-v1.json"))
        let recovered = try await LibraryTestSupport.store(library).load(); XCTAssertEqual(recovered, after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent(value.audioFilename!).path))
    }
    func testLegacyVoiceMemoWithoutAudioMetadataStillDecodes() throws {
        let legacy = LibraryRecord(kind: .voiceMemo, title: "기존 메모", transcript: "내용", summary: "요약")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        json.removeValue(forKey: "audio")
        let decoded = try JSONDecoder().decode(LibraryRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded, legacy); XCTAssertNil(decoded.audioFilename)
    }
}
