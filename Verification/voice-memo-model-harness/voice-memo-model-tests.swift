import Foundation
import XCTest
import TanosiCore
import UIKit
@testable import VoiceMemoModelHarness

private func memoDigest(_ data: Data) -> String {
    (0..<4).map { lane in
        var value = UInt64(14_695_981_039_346_656_037) &+ UInt64(lane)
        for byte in data { value = (value ^ UInt64(byte)) &* 1_099_511_628_211 }
        return String(format: "%016llx", value)
    }.joined()
}
private actor MemoPublicationSwitch: VoiceMemoRecordStoring {
    let library: LocalLibrary
    var fails = true
    init(_ library: LocalLibrary) { self.library = library }
    func allow() { fails = false }
    func saveVoiceMemo(_ record: LibraryRecord, source: URL) async throws {
        if fails { throw LibraryError.limitExceeded }; try await library.saveVoiceMemo(record, source: source)
    }
    func recordAudioURL(id: UUID) async throws -> URL { try await library.recordAudioURL(id: id) }
}
private actor MemoSummaryMock: VoiceMemoSummarizing {
    let answer: String, fails: Bool, hold: Bool
    var requests: [String] = []
    var waiter: CheckedContinuation<Void, Never>?
    var waiting: Bool { waiter != nil }
    init(answer: String = "엔진 요약", fails: Bool = false, hold: Bool = false) { self.answer = answer; self.fails = fails; self.hold = hold }
    func summarizeVoiceMemo(transcript: String) async throws -> String {
        requests.append(transcript)
        if hold { await withCheckedContinuation { waiter = $0 } }
        if fails { throw LibraryError.invalidRecord }
        return answer
    }
    func release() { let pending = waiter; waiter = nil; pending?.resume() }
}
@MainActor final class VoiceMemoModelHarnessTests: XCTestCase {
    private struct Fixture {
        let root: URL, library: LocalLibrary, drafts: VoiceMemoDraftStore, audio: PhoneVoiceMemoAudio, owner: ActivityCoordinator
        let model: VoiceMemoRecorderModel
    }
    private func fixture(missingRepository: Bool = false, summary: any VoiceMemoSummarizing = ExtractiveVoiceMemoSummarizer()) throws -> Fixture {
        UIApplication.shared.reset()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MemoModel-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LocalLibrary(directory: root.appendingPathComponent("library", isDirectory: true), digest: { memoDigest($0) })
        let drafts = VoiceMemoDraftStore(root: root.appendingPathComponent("drafts", isDirectory: true), digest: { memoDigest(try Data(contentsOf: $0)) })
        let audio = PhoneVoiceMemoAudio(), owner = ActivityCoordinator()
        return Fixture(root: root, library: library, drafts: drafts, audio: audio, owner: owner,
            model: VoiceMemoRecorderModel(activities: owner, drafts: drafts, repository: missingRepository ? nil : library, audio: audio, summarizer: summary))
    }
    private func until(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<1_000 {
            if condition() { return }; try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(condition())
    }
    private func idle(_ model: VoiceMemoRecorderModel) async { await until { !model.isBusy }; await model.refreshPending() }
    private func awaitSummary(_ summary: MemoSummaryMock) async throws {
        for _ in 0..<1000 { let waiting = await summary.waiting; if waiting { return }; try await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("Summary did not start")
    }
    func testEmptyTitleUsesTimestampWhenNoLocationIsAvailable() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let expectedTitle = "음성 메모 \(MeetingRecordPolicy.savedDate(.now))"
        f.model.start(title: "")
        await until { f.model.phase == .recording }
        f.model.stopAndSave()
        await idle(f.model)
        let saved = try await f.library.load()
        XCTAssertEqual(saved.records.first?.title, expectedTitle)
    }
    func testBackgroundKeepsActiveMemoAudioLeaseAndLatestTitleUntilExplicitStop() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "처음"); await until { f.model.phase == .recording }
        f.model.suspend(title: "편집한 제목"); await Task.yield()
        XCTAssertEqual(f.model.phase, .recording); XCTAssertEqual(f.audio.finishes, 0)
        XCTAssertThrowsError(try f.owner.acquire(.conversation, resources: [.microphone]))
        f.audio.transcripts[0]("잠금 중 인식"); f.model.resume(); f.model.stopAndSave(); await idle(f.model)
        let saved = try await f.library.load(); XCTAssertEqual(saved.records.first?.title, "편집한 제목")
        XCTAssertEqual(saved.records.first?.transcript, "잠금 중 인식")
    }
    func testBackgroundIdleCannotStartNewMicrophoneUntilForeground() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.suspend(); f.model.start(title: "메모"); XCTAssertEqual(f.audio.starts, 0)
        f.model.resume(); f.model.start(title: "메모"); await until { f.model.phase == .recording }
        f.model.stopAndSave(); await idle(f.model)
    }
    func testSavingAssertionBeginsBeforePhysicalAudioFinishAndEndsOnce() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        f.audio.holdFinish = true; f.model.start(title: "메모"); await until { f.model.phase == .recording }
        f.model.stopAndSave(); await until { f.audio.retirement != nil }
        XCTAssertEqual(UIApplication.shared.starts, 1); XCTAssertTrue(UIApplication.shared.ended.isEmpty)
        f.audio.releaseFinish(); await idle(f.model)
        XCTAssertEqual(UIApplication.shared.ended, [1]); UIApplication.shared.expire(1)
        XCTAssertEqual(UIApplication.shared.ended, [1])
    }
    func testBackgroundSaveExpirationRetainsReadyOriginalUntilForegroundRecovery() async throws {
        let summary = MemoSummaryMock(hold: true), f = try fixture(summary: summary)
        defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "메모"); await until { f.model.phase == .recording }
        f.audio.transcripts[0]("만료 전 원문"); f.model.suspend(); f.model.stopAndSave()
        try await awaitSummary(summary); UIApplication.shared.expire(1)
        XCTAssertEqual(UIApplication.shared.ended, [1]); XCTAssertEqual(f.model.phase, .saving)
        await summary.release(); await idle(f.model)
        let before = try await f.library.load(); XCTAssertTrue(before.records.isEmpty); XCTAssertEqual(f.model.pendingCount, 1)
        f.model.resume(); f.model.recover(); await idle(f.model)
        let saved = try await f.library.load(); XCTAssertEqual(saved.records.first?.summary, VoiceMemoPolicy.fallbackSummary("만료 전 원문"))
        let requests = await summary.requests; XCTAssertEqual(requests.count, 1)
    }
    func testDeniedBackgroundSaveWindowSkipsInferenceAndPreservesReadyDraft() async throws {
        let summary = MemoSummaryMock(), f = try fixture(summary: summary)
        defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "메모"); await until { f.model.phase == .recording }
        f.audio.transcripts[0]("원문"); UIApplication.shared.grant = false
        f.model.suspend(); f.model.stopAndSave(); await idle(f.model)
        let requests = await summary.requests; XCTAssertTrue(requests.isEmpty); XCTAssertEqual(f.model.pendingCount, 1)
        XCTAssertTrue(UIApplication.shared.ended.isEmpty)
        UIApplication.shared.grant = true; f.model.resume(); f.model.recover(); await idle(f.model)
        let saved = try await f.library.load(); XCTAssertEqual(saved.records.count, 1)
    }
    func testOldSaveExpirationCannotSuppressNextRecordingSummary() async throws {
        let summary = MemoSummaryMock(hold: true), f = try fixture(summary: summary)
        defer { try? FileManager.default.removeItem(at: f.root) }
        for index in 1...2 {
            f.model.start(title: "메모 \(index)"); await until { f.model.phase == .recording }
            f.audio.transcripts[index-1]("원문 \(index)"); f.model.stopAndSave(); try await awaitSummary(summary)
            if index == 2 { UIApplication.shared.expire(1) }
            await summary.release(); await idle(f.model)
        }
        let saved = try await f.library.load(); XCTAssertEqual(saved.records.count, 2)
        XCTAssertTrue(saved.records.allSatisfy { $0.summary == "엔진 요약" }); XCTAssertEqual(UIApplication.shared.ended, [1,2])
    }
    func testSynchronousSaveExpirationEndsLateAssignedSystemIdentifierOnce() async {
        UIApplication.shared.reset(); UIApplication.shared.expireImmediately = true
        var expirations = 0
        let window = VoiceMemoSaveWindow { expirations += 1 }
        XCTAssertFalse(window.isValid); XCTAssertEqual(expirations, 1); XCTAssertEqual(UIApplication.shared.ended, [1])
        window.end(); UIApplication.shared.expire(1)
        XCTAssertEqual(expirations, 1); XCTAssertEqual(UIApplication.shared.ended, [1])
    }
    func testRejectedNativeSaveWindowNeverEndsInvalidIdentifier() async {
        UIApplication.shared.reset(); UIApplication.shared.grant = false
        let window = VoiceMemoSaveWindow { XCTFail("No system assertion was granted") }
        XCTAssertFalse(window.isValid); window.end(); XCTAssertTrue(UIApplication.shared.ended.isEmpty)
    }
    func testForegroundRecoveryDoesNotRequireBackgroundAssertionGrant() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let repository = MemoPublicationSwitch(f.library)
        let model = VoiceMemoRecorderModel(activities: f.owner, drafts: f.drafts, repository: repository, audio: f.audio)
        model.start(title: "보존 메모"); await until { model.phase == .recording }
        model.stopAndSave(); await idle(model); XCTAssertEqual(model.pendingCount, 1)
        await repository.allow(); UIApplication.shared.grant = false
        model.recover(); await idle(model)
        let saved = try await f.library.load(); XCTAssertEqual(saved.records.count, 1); XCTAssertEqual(model.pendingCount, 0)
    }
    func testMemoEngineSummaryIsStoredAlongsideOriginalTranscriptAndAudio() async throws {
        let summary = MemoSummaryMock(), f = try fixture(summary: summary)
        defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "메모"); await until { f.model.phase == .recording }
        f.audio.transcripts[0]("원본 인식 내용"); f.model.stopAndSave(); await idle(f.model)
        let saved = try await f.library.load(), record = try XCTUnwrap(saved.records.first)
        XCTAssertEqual(record.summary, "엔진 요약"); XCTAssertEqual(record.transcript, "원본 인식 내용"); XCTAssertNotNil(record.audio)
        XCTAssertTrue(record.taskCandidates.isEmpty)
    }
    func testMemoOriginalIsRecoverableAndAudioReleasedWhileNativeSummaryIsHeld() async throws {
        let summary = MemoSummaryMock(hold: true), f = try fixture(summary: summary)
        defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "보존 메모"); await until { f.model.phase == .recording }
        f.audio.transcripts[0]("보존할 텍스트"); f.model.stopAndSave()
        for _ in 0..<1_000 { let waiting = await summary.waiting; if waiting { break }; try await Task.sleep(nanoseconds: 1_000_000) }
        let drafts = try await f.drafts.pending(), draft = try XCTUnwrap(drafts.first)
        let record = try await f.drafts.readyRecord(id: draft.id)
        XCTAssertEqual(record?.transcript, "보존할 텍스트"); XCTAssertEqual(record?.summary, VoiceMemoPolicy.fallbackSummary("보존할 텍스트"))
        let lease = try f.owner.acquire(.conversation, resources: [.microphone, .speaker]); f.owner.release(lease)
        f.audio.transcripts[0]("요약 중 늦은 인식"); await summary.release(); await idle(f.model)
        let saved = try await f.library.load(); XCTAssertEqual(saved.records.first?.transcript, "보존할 텍스트")
    }
    func testMemoSummaryFailureStillPublishesOriginalAudioAndExcerpt() async throws {
        let summary = MemoSummaryMock(fails: true), f = try fixture(summary: summary)
        defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "메모"); await until { f.model.phase == .recording }
        f.audio.transcripts[0]("그대로 보관"); f.model.stopAndSave(); await idle(f.model)
        let saved = try await f.library.load()
        XCTAssertEqual(saved.records.first?.summary, VoiceMemoPolicy.fallbackSummary("그대로 보관")); XCTAssertNotNil(saved.records.first?.audio)
    }
    func testMemoInvalidGeneratedSummaryCannotPreventAudioPublication() async throws {
        let summary = MemoSummaryMock(answer: String(repeating: "가", count: 50_001)), f = try fixture(summary: summary)
        defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "메모"); await until { f.model.phase == .recording }
        f.audio.transcripts[0]("원문"); f.model.stopAndSave(); await idle(f.model)
        let saved = try await f.library.load(); XCTAssertEqual(saved.records.first?.summary, VoiceMemoPolicy.fallbackSummary("원문"))
    }
    func testMemoBlankTranscriptNeverCallsSummaryEngine() async throws {
        let summary = MemoSummaryMock(), f = try fixture(summary: summary)
        defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "메모"); await until { f.model.phase == .recording }
        f.model.stopAndSave(); await idle(f.model)
        let requests = await summary.requests; XCTAssertTrue(requests.isEmpty)
    }
    func testMemoPublicationRecoveryKeepsGeneratedSummaryWithoutRepeatingInference() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let summary = MemoSummaryMock(), repository = MemoPublicationSwitch(f.library)
        let model = VoiceMemoRecorderModel(activities: f.owner, drafts: f.drafts, repository: repository, audio: f.audio, summarizer: summary)
        model.start(title: "메모"); await until { model.phase == .recording }
        f.audio.transcripts[0]("원문"); model.stopAndSave(); await idle(model)
        XCTAssertEqual(model.pendingCount, 1); await repository.allow(); model.recover(); await idle(model)
        let requests = await summary.requests, saved = try await f.library.load()
        XCTAssertEqual(requests.count, 1); XCTAssertEqual(saved.records.first?.summary, "엔진 요약")
    }
    func testMemoExactModelRecordsSavesAndKeepsAudioWhenRecognitionUnavailable() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        var saved = 0; f.model.onSaved = { saved += 1 }
        f.model.start(title: "제목"); await until { f.model.phase == .recording }
        f.audio.warnings[0]("인식 불가"); f.model.stopAndSave(); await idle(f.model)
        let snapshot = try await f.library.load(), record = try XCTUnwrap(snapshot.records.first)
        XCTAssertEqual(saved, 1); XCTAssertEqual(record.title, "제목"); XCTAssertEqual(record.transcript, "")
        XCTAssertEqual(record.summary, "임시 AI 요약을 만들지 못했습니다."); XCTAssertNotNil(record.audio)
        XCTAssertEqual(f.audio.closes, 1); XCTAssertEqual(f.model.pendingCount, 0)
    }
    func testMemoExactModelRepeatedStartDoesNotDuplicateCapture() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "제목"); f.model.start(title: "중복")
        await until { f.model.phase == .recording }; f.model.start(title: "다시")
        XCTAssertEqual(f.audio.starts, 1); f.model.stopAndSave(); await idle(f.model)
    }
    func testMemoExactModelCannotStealOtherAudioLease() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let lease = try f.owner.acquire(.translation, resources: [.speaker])
        f.model.start(title: "제목")
        XCTAssertFalse(f.model.isBusy); XCTAssertEqual(f.audio.starts, 0); XCTAssertTrue(f.owner.owns(lease))
        f.owner.release(lease)
    }
    func testMemoExactModelPermissionDenialReleasesReservedResources() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        f.audio.permission = false; f.model.start(title: "제목"); await idle(f.model)
        XCTAssertEqual(f.audio.starts, 0)
        let lease = try f.owner.acquire(.conversation, resources: [.microphone, .speaker]); f.owner.release(lease)
    }
    func testMemoExactModelRetainsLeaseUntilCaptureFinishPhysicallyRetires() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        f.audio.holdFinish = true; f.model.start(title: "제목"); await until { f.model.phase == .recording }
        f.model.stopAndSave(); await until { f.audio.retirement != nil }
        XCTAssertThrowsError(try f.owner.acquire(.conversation, resources: [.microphone]))
        XCTAssertEqual(f.model.phase, .saving)
        f.audio.releaseFinish(); await idle(f.model)
        let lease = try f.owner.acquire(.conversation, resources: [.microphone]); f.owner.release(lease)
    }
    func testMemoExactModelSuspendWhilePreparingRejectsUncooperativeLateCapture() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        f.audio.holdStart = true; f.model.start(title: "제목"); await until { f.audio.startup != nil }
        f.model.suspend(); XCTAssertThrowsError(try f.owner.acquire(.conversation, resources: [.speaker]))
        f.audio.releaseStart(); await idle(f.model)
        f.audio.transcripts[0]("늦은 인식"); XCTAssertEqual(f.model.transcript, "")
        XCTAssertEqual(f.audio.closes, 1); let snapshot = try await f.library.load(); XCTAssertTrue(snapshot.records.isEmpty)
    }
    func testMemoExactModelFailedPublicationCanRecoverWithoutRecapturingAudio() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let repository = MemoPublicationSwitch(f.library)
        let model = VoiceMemoRecorderModel(activities: f.owner, drafts: f.drafts, repository: repository, audio: f.audio)
        model.start(title: "메모"); await until { model.phase == .recording }
        f.audio.transcripts[0]("인식 내용"); model.stopAndSave(); await idle(model)
        XCTAssertEqual(model.pendingCount, 1)
        await repository.allow(); model.recover(); await idle(model)
        let snapshot = try await f.library.load(); XCTAssertEqual(snapshot.records.first?.transcript, "인식 내용")
        XCTAssertEqual(model.pendingCount, 0); XCTAssertEqual(f.audio.starts, 1)
    }
    func testMemoExactModelMissingStorageCannotStartMicrophone() async throws {
        let f = try fixture(missingRepository: true); defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "메모"); XCTAssertEqual(f.audio.starts, 0); XCTAssertFalse(f.model.isBusy)
    }
    func testMemoExactModelLateRecognitionCannotChangeSavedTextOrNewSession() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        f.model.start(title: "메모"); await until { f.model.phase == .recording }
        f.audio.transcripts[0]("첫 결과"); f.model.stopAndSave(); await idle(f.model)
        f.audio.transcripts[0]("늦은 결과"); XCTAssertEqual(f.model.transcript, "")
        let first = try await f.library.load(); XCTAssertEqual(first.records.first?.transcript, "첫 결과")
        f.model.start(title: "다음"); await until { f.model.phase == .recording }
        f.audio.transcripts[0]("이전 결과"); XCTAssertEqual(f.model.transcript, "")
        f.model.stopAndSave(); await idle(f.model)
    }
    func testMemoExactModelFailureDuringStartupSavesRetiredPartialCapture() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        f.audio.failDuringStart = true; f.model.start(title: "중단 메모"); await idle(f.model)
        XCTAssertEqual(f.audio.finishes, 1); let snapshot = try await f.library.load(); XCTAssertEqual(snapshot.records.count, 1)
        XCTAssertTrue(f.model.message.contains("중단"))
    }
}
