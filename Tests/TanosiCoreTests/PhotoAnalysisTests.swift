import XCTest
@testable import TanosiCore

final class PhotoAnalysisPolicyTests: XCTestCase {
    func testPhotoOCRAnswerQuotesOnlyNormalizedRecognizedText() {
        let result = OnDevicePhotoQuestionPolicy.answer(question: "이게 무슨 제품이야?", recognizedText: " \n  안내문  \r\n\n 입장 9시 \n")
        XCTAssertEqual(result.text, "사진에서 읽은 텍스트입니다.\n안내문\n입장 9시")
        XCTAssertEqual(result.method, .recognizedText); XCTAssertFalse(result.offersTodayCalendar)
    }
    func testPhotoOCRMissingTextAsksForRetakeWithoutInventingObjects() {
        let result = OnDevicePhotoQuestionPolicy.answer(question: "설명해줘", recognizedText: " \r\n\t")
        XCTAssertEqual(result.text, "사진에서 읽을 수 있는 글자를 찾지 못했습니다. 글자가 크게 보이도록 다시 찍어 주세요.")
    }
    func testPhotoScheduleRequestRecognizesSpacedQuestionAndDeduplicatesFourLines() {
        let result = OnDevicePhotoQuestionPolicy.answer(question: "오 늘 스 케 줄", recognizedText: "제목\n9시 회의\n9시 회의\n10:30 검토\n13시 식사\n14시 개발\n15시 마무리")
        XCTAssertTrue(result.offersTodayCalendar)
        XCTAssertTrue(result.text.contains("- 9시 회의\n- 10:30 검토\n- 13시 식사\n- 14시 개발"))
        XCTAssertFalse(result.text.contains("15시")); XCTAssertTrue(result.text.contains("정확한 오늘 일정은 아래 버튼에서 기기 캘린더를 확인"))
    }
    func testPhotoScheduleWithoutTimeDoesNotClaimActualCalendarAccess() {
        let result = OnDevicePhotoQuestionPolicy.answer(question: "오늘 일정 알려줘", recognizedText: "회의 안내")
        XCTAssertTrue(result.offersTodayCalendar); XCTAssertTrue(result.text.contains("확실히 읽지 못했습니다"))
        XCTAssertFalse(OnDevicePhotoQuestionPolicy.answer(question: "내일 일정", recognizedText: "9시 회의").offersTodayCalendar)
    }
    func testPhotoOCRLimitsTwentyFourNonemptyLinesAndSixHundredUTF16Units() {
        let lines = (1...30).map { "줄\($0)" }.joined(separator: "\n\n")
        XCTAssertFalse(OnDevicePhotoQuestionPolicy.answer(question: "", recognizedText: lines).text.contains("줄25"))
        let result = OnDevicePhotoQuestionPolicy.answer(question: "", recognizedText: String(repeating: "가", count: 599) + "😀끝")
        XCTAssertEqual(result.text, "사진에서 읽은 텍스트입니다.\n" + String(repeating: "가", count: 599))
    }
    func testLegacyPhotoDecodesAndAnalysisRoundTripsWithoutSchemaLoss() throws {
        let json = "{\"id\":\"D8556C67-56B6-4FE3-943B-F190B633D911\",\"createdAt\":0,\"sha256\":\"abc\",\"byteCount\":7,\"recognizedText\":\"기존 글자\"}"
        var photo = try JSONDecoder().decode(LibraryPhoto.self, from: Data(json.utf8))
        XCTAssertNil(photo.analysis)
        photo.analysis = SavedPhotoAnalysis(question: "질문", answer: .init(text: "답변", method: .recognizedText), analyzedAt: Date(timeIntervalSince1970: 10), durationMillis: 150)
        XCTAssertEqual(try JSONDecoder().decode(LibraryPhoto.self, from: JSONEncoder().encode(photo)), photo)
    }
    func testPhotoAnalysisRejectsInvalidMetadataAndOversizedModelResponse() {
        for (question, answer, date, duration) in [(" ", "답", Date(), Int64(0)), ("질문", " ", Date(), 0), ("질문", String(repeating: "x", count: 32_769), Date(), 0), ("질문", "답", Date(timeIntervalSince1970: .infinity), 0), ("질문", "답", Date(), -1)] {
            XCTAssertFalse(SavedPhotoAnalysis(question: question, answer: .init(text: answer, method: .onDeviceImage), analyzedAt: date, durationMillis: duration).isValid)
        }
    }
}

private actor PhotoRepositoryFixture: LibraryRepository {
    var saves = 0
    var saved: SavedPhotoAnalysis?
    var failSave = false
    var cleanupPending = false
    var missing = false
    func configure(failSave: Bool = false, missing: Bool = false) { self.failSave = failSave; self.missing = missing }
    func pendingCleanup() { cleanupPending = true }
    func load() -> LibrarySnapshot { LibrarySnapshot() }
    func photoData(id: UUID) throws -> Data { if missing { throw LibraryError.missingPhoto }; return Data([0xff, 0xd8, 0xff, 0xd9]) }
    func markPhotoAlreadySaved(id: UUID, identifier: String) async throws { throw LibraryError.missingPhoto }
    func beginPhotoExport(id: UUID) async throws -> UUID? { throw LibraryError.missingPhoto }
    func finishPhotoExport(id: UUID, attempt: UUID, outcome: CaptureExportOutcome) async throws { throw LibraryError.missingPhoto }
    func importJPEG(_ data: Data) throws -> LibraryPhoto { throw LibraryError.invalidPhoto }
    func saveRecognizedText(_ text: String, photoID: UUID) {}
    func savePhotoAnalysis(_ analysis: SavedPhotoAnalysis, recognizedText: String, photoID: UUID) throws {
        if failSave { throw LibraryError.corruptIndex }; saves += 1; saved = analysis
        if cleanupPending { throw LibraryError.cleanupPending }
    }
    func deletePhoto(id: UUID) {}
    func saveRecord(_ record: LibraryRecord) {}
    func deleteRecord(id: UUID) {}
}
private actor PhotoOCRFixture: TextRecognizing {
    let text: String
    let waits: Bool
    var calls = 0
    var continuation: CheckedContinuation<String, Never>?
    init(_ text: String = "안내문", waits: Bool = false) { self.text = text; self.waits = waits }
    func recognize(jpeg: Data) async -> String {
        calls += 1
        if waits { return await withCheckedContinuation { continuation = $0 } }
        return text
    }
    func release() { continuation?.resume(returning: text); continuation = nil }
}
private struct PhotoModelFixture: OnDevicePhotoAnalyzing {
    let fail: Bool
    func analyze(jpeg: Data, question: String, recognizedText: String) async throws -> PhotoAnswer {
        if fail { throw LibraryError.invalidRecord }
        return .init(text: "모델 결과", method: .onDeviceImage)
    }
}
@MainActor final class PhotoAnalysisSessionTests: XCTestCase {
    private func finish(_ session: PhotoAnalysisSession) async {
        for _ in 0..<200 where session.isBusy { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertFalse(session.isBusy)
    }
    func testPhotoAnalysisUsesLocalFallbackAndSavesDefaultQuestion() async {
        let repository = PhotoRepositoryFixture(), recognizer = PhotoOCRFixture()
        let session = PhotoAnalysisSession(repository: repository, recognizer: recognizer, activities: ActivityCoordinator())
        session.start(photoID: UUID(), question: " \n "); await finish(session)
        XCTAssertEqual(session.phase, .finished); XCTAssertEqual(session.result?.question, "이 사진의 내용을 요약해줘")
        XCTAssertEqual(session.result?.answer.method, .recognizedText)
        XCTAssertEqual(session.recognizedText, "안내문")
        let saved = await repository.saved; XCTAssertEqual(saved, session.result)
    }
    func testPhotoAnalysisConfiguredImageModelTakesPrecedence() async {
        let session = PhotoAnalysisSession(repository: PhotoRepositoryFixture(), recognizer: PhotoOCRFixture(), activities: ActivityCoordinator(), model: PhotoModelFixture(fail: false))
        session.start(photoID: UUID(), question: "설명"); await finish(session)
        XCTAssertEqual(session.result?.answer.text, "모델 결과"); XCTAssertEqual(session.result?.answer.method, .onDeviceImage)
    }
    func testPhotoImageModelFailureIsNotReportedAsOCRSuccess() async {
        let repository = PhotoRepositoryFixture()
        let session = PhotoAnalysisSession(repository: repository, recognizer: PhotoOCRFixture(), activities: ActivityCoordinator(), model: PhotoModelFixture(fail: true))
        session.start(photoID: UUID(), question: "설명"); await finish(session)
        XCTAssertEqual(session.phase, .failed); XCTAssertNil(session.result)
        let saves = await repository.saves; XCTAssertEqual(saves, 0)
    }
    func testPhotoPersistenceFailureKeepsAnswerButReportsUnsaved() async {
        let repository = PhotoRepositoryFixture(); await repository.configure(failSave: true)
        let session = PhotoAnalysisSession(repository: repository, recognizer: PhotoOCRFixture(), activities: ActivityCoordinator())
        var savedCallback = false; session.onSaved = { savedCallback = true }
        session.start(photoID: UUID(), question: "설명"); await finish(session)
        XCTAssertEqual(session.phase, .finished); XCTAssertNotNil(session.result)
        XCTAssertEqual(session.message, "분석은 완료했지만 사진 기록을 저장하지 못했습니다."); XCTAssertFalse(savedCallback)
    }
    func testPhotoCancelWaitsForOCRRetirementAndCannotPublishOrSaveLateResult() async throws {
        let repository = PhotoRepositoryFixture(), recognizer = PhotoOCRFixture(waits: true), activities = ActivityCoordinator()
        let session = PhotoAnalysisSession(repository: repository, recognizer: recognizer, activities: activities)
        session.start(photoID: UUID(), question: "설명")
        for _ in 0..<200 {
            let calls = await recognizer.calls
            if calls > 0 { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        session.stop()
        XCTAssertEqual(session.phase, .stopping)
        XCTAssertThrowsError(try activities.acquire(.camera, resources: [.textRecognition]))
        session.start(photoID: UUID(), question: "늦은 요청")
        await recognizer.release(); await finish(session)
        XCTAssertEqual(session.phase, .idle); XCTAssertNil(session.result)
        XCTAssertEqual(session.recognizedText, "")
        let saves = await repository.saves, calls = await recognizer.calls
        XCTAssertEqual(saves, 0); XCTAssertEqual(calls, 1)
        let lease = try activities.acquire(.camera, resources: [.textRecognition]); activities.release(lease)
    }
    func testPhotoAnalysisMissingPhotoNeverStartsOCR() async {
        let repository = PhotoRepositoryFixture(), recognizer = PhotoOCRFixture(); await repository.configure(missing: true)
        let session = PhotoAnalysisSession(repository: repository, recognizer: recognizer, activities: ActivityCoordinator())
        session.start(photoID: UUID(), question: "설명"); await finish(session)
        XCTAssertEqual(session.phase, .failed)
        let calls = await recognizer.calls; XCTAssertEqual(calls, 0)
    }
    func testPhotoAnalysisBusyResourceAndOversizedQuestionDoNotReadPhoto() async throws {
        let activities = ActivityCoordinator(), recognizer = PhotoOCRFixture()
        let lease = try activities.acquire(.camera, resources: [.textRecognition])
        let session = PhotoAnalysisSession(repository: PhotoRepositoryFixture(), recognizer: recognizer, activities: activities)
        session.start(photoID: UUID(), question: "설명"); XCTAssertEqual(session.phase, .failed)
        activities.release(lease)
        session.start(photoID: UUID(), question: String(repeating: "가", count: 2_001)); XCTAssertEqual(session.phase, .failed)
        let calls = await recognizer.calls; XCTAssertEqual(calls, 0)
    }
    func testPhotoAnswerCallbackFollowsSaveAndRunsExactlyOnce() async {
        let session = PhotoAnalysisSession(repository: PhotoRepositoryFixture(), recognizer: PhotoOCRFixture(), activities: ActivityCoordinator())
        var events: [String] = []
        session.onSaved = { events.append("saved") }
        session.onAnswer = { answer in
            XCTAssertEqual(session.phase, .finished); XCTAssertEqual(answer, session.result)
            events.append("answer")
        }
        session.start(photoID: UUID(), question: "질문"); await finish(session)
        XCTAssertEqual(events, ["saved", "answer"])
    }
    func testUnsavedAnswerStillEmitsSpeechCallback() async {
        let repository = PhotoRepositoryFixture(); await repository.configure(failSave: true)
        let session = PhotoAnalysisSession(repository: repository, recognizer: PhotoOCRFixture(), activities: ActivityCoordinator())
        var answers: [SavedPhotoAnalysis] = []
        session.onAnswer = { answers.append($0) }
        session.start(photoID: UUID(), question: "질문"); await finish(session)
        XCTAssertEqual(answers.count, 1); XCTAssertEqual(answers.first, session.result)
        XCTAssertNotNil(session.message)
    }
    func testCommittedPhotoAnalysisCleanupFailureIsNotReportedAsUnsaved() async {
        let repository = PhotoRepositoryFixture(); await repository.pendingCleanup()
        let session = PhotoAnalysisSession(repository: repository, recognizer: PhotoOCRFixture(), activities: ActivityCoordinator())
        var saved = 0, spoken = 0
        session.onSaved = { saved += 1 }; session.onAnswer = { _ in spoken += 1 }
        session.start(photoID: UUID(), question: "질문"); await finish(session)
        XCTAssertEqual(session.phase, .finished); XCTAssertEqual(saved, 1); XCTAssertEqual(spoken, 1)
        XCTAssertEqual(session.message, "사진 기록은 저장했지만 파일 정리를 마치지 못했습니다. 다시 열면 정리를 재시도합니다.")
        let stored = await repository.saved; XCTAssertEqual(stored, session.result)
    }
    func testReentrantStopDuringFinishedNotificationCannotStartAnswerSpeech() async {
        for failSave in [false, true] {
            let repository = PhotoRepositoryFixture(); await repository.configure(failSave: failSave)
            let session = PhotoAnalysisSession(repository: repository, recognizer: PhotoOCRFixture(), activities: ActivityCoordinator())
            var answers = 0
            session.onChange = { if session.phase == .finished { session.stop() } }
            session.onAnswer = { _ in answers += 1 }
            session.start(photoID: UUID(), question: "질문"); await finish(session)
            XCTAssertEqual(answers, 0); XCTAssertNil(session.result)
        }
    }
}
