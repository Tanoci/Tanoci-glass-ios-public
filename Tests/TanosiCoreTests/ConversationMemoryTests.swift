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

@MainActor final class ConversationMemoryTests: XCTestCase {
    private func record(_ index: Int, user: String? = nil, answer: String? = nil) -> LibraryRecord {
        .init(createdAt:Date(timeIntervalSince1970:Double(index)),kind:.aiConversation,title:"대화 \(index)",transcript:user ?? "질문 \(index)",summary:answer ?? "답변 \(index)")
    }
    private func event(_ type: String, _ fields: [String:Any] = [:]) throws -> Data {
        var object = fields; object["type"] = type; return Data(try OmniProtocol.json(object).utf8)
    }
    private func machine() throws -> OmniProtocol {
        var m = OmniProtocol(); _ = try m.receive(event("session.created")); _ = try m.receive(event("session.updated")); return m
    }
    private func send(_ type: String, _ fields: [String:Any] = [:], to m: inout OmniProtocol, memory: ConversationMemory,
                      busy: Bool = false, phone: Bool = false) throws {
        let actions = try m.receive(event(type,fields)); memory.receive(actions,from:m,playbackBusy:busy,communicationPending:phone)
    }
    private func completed(_ memory: ConversationMemory, _ m: inout OmniProtocol, id: String = "one", question: String = "내 이름은 민수야", answer: String = "반가워요", status: String = "completed", phone: Bool = false) throws {
        try send("input_audio_buffer.speech_started",["item_id":"u-"+id],to:&m,memory:memory,phone:phone)
        try send("conversation.item.input_audio_transcription.completed",["item_id":"u-"+id,"transcript":question],to:&m,memory:memory)
        try send("response.created",["response":["id":"r-"+id]],to:&m,memory:memory)
        try send("response.text.delta",["response_id":"r-"+id,"delta":answer],to:&m,memory:memory)
        try send("response.done",["response":["id":"r-"+id,"status":status]],to:&m,memory:memory)
    }
    private func active(_ repo: ConversationMemoryRepositoryFixture) async throws -> ConversationMemory {
        let memory = ConversationMemory(repository:repo); _ = try await memory.begin(preview:false); return memory
    }
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<2_000 { if condition() { return }; try await Task.sleep(nanoseconds:1_000_000) }
        XCTFail("Memory checkpoint missing"); throw CancellationError()
    }
    func testCapturedPhotoPersistsWithItsConversationTurn() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("conversation-photo-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = LibraryTestSupport.store(directory)
        let storedMemory = ConversationMemory(repository: repository)
        _ = try await storedMemory.begin(preview: false)
        var protocolState = try machine()
        try send("input_audio_buffer.speech_started", ["item_id": "u-photo"], to: &protocolState, memory: storedMemory)
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        storedMemory.attachCapturedPhoto(jpeg, inputID: "u-photo")
        try send("conversation.item.input_audio_transcription.completed", ["item_id": "u-photo", "transcript": "이거 뭐야?"], to: &protocolState, memory: storedMemory)
        try send("response.created", ["response": ["id": "r-photo"]], to: &protocolState, memory: storedMemory)
        try send("response.text.delta", ["response_id": "r-photo", "delta": "노트북이에요."], to: &protocolState, memory: storedMemory)
        try send("response.done", ["response": ["id": "r-photo", "status": "completed"]], to: &protocolState, memory: storedMemory)
        storedMemory.poll(playbackBusy: false)
        try await wait { storedMemory.pendingWrites == 0 }
        let restored = try await repository.load()
        XCTAssertEqual(restored.records.first?.conversationPhotoJPEG, jpeg)
        let savedID = try XCTUnwrap(restored.records.first).id
        let photoURL = directory.appendingPathComponent("conversation-" + savedID.uuidString.lowercased() + ".jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: photoURL.path))
        XCTAssertLessThan(try Data(contentsOf: directory.appendingPathComponent("library-v1.json")).count, 2_000)
        var renamed = try XCTUnwrap(restored.records.first)
        renamed.title = "사진 질문"
        try await repository.saveRecord(renamed)
        let afterRename = try await repository.load()
        XCTAssertEqual(afterRename.records.first?.conversationPhotoJPEG, jpeg)
        try await repository.deleteRecord(id: renamed.id)
        let afterDelete = try await repository.load()
        XCTAssertTrue(afterDelete.records.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: photoURL.path))
    }
    func testMapConversationStaysInMemoryUntilLeavingMap() async throws {
        let repo = ConversationMemoryRepositoryFixture()
        let memory = ConversationMemory(repository: repo, persistent: false)
        _ = try await memory.begin(preview: false, includeHistory: false)
        let session = memory.sessionID
        var protocolState = try machine()
        try completed(memory, &protocolState, question: "주변 중심점 찾아줘", answer: "근처 장소를 찾았어요")
        memory.poll(playbackBusy: false)
        memory.stop()
        let resumed = try await memory.begin(preview: false, continuingSessionID: session)
        XCTAssertEqual(resumed.recent.map(\.text), ["주변 중심점 찾아줘", "근처 장소를 찾았어요"])
        XCTAssertEqual(repo.reads, 0)
        XCTAssertEqual(repo.writes, 0)
        memory.stop()
        memory.clearTransientHistory()
        let cleared = try await memory.begin(preview: false, continuingSessionID: session)
        XCTAssertTrue(cleared.recent.isEmpty)
    }
    func testMapTextAndVoiceSessionsRestoreOnlyTheirOwnTurns() async throws {
        let memory = ConversationMemory(repository: ConversationMemoryRepositoryFixture(), persistent: false)
        _ = try await memory.begin(preview: false, mode: .text)
        let textSession = memory.sessionID
        memory.recordQuickAction(user: "채팅 질문", answer: "채팅 답변")
        _ = try await memory.begin(preview: false, mode: .voice)
        let voiceSession = memory.sessionID
        memory.recordQuickAction(user: "음성 질문", answer: "음성 답변")

        let restoredText = try await memory.begin(preview: false, mode: .text, continuingSessionID: textSession)
        XCTAssertEqual(restoredText.recent.map(\.text), ["채팅 질문", "채팅 답변"])
        let restoredVoice = try await memory.begin(preview: false, mode: .voice, continuingSessionID: voiceSession)
        XCTAssertEqual(restoredVoice.recent.map(\.text), ["음성 질문", "음성 답변"])
    }
    func testFreshConversationSkipsSavedHistoryAndKeepsRecordsStored() async throws {
        let repo = ConversationMemoryRepositoryFixture()
        repo.records = [record(1)]
        let memory = ConversationMemory(repository: repo)

        let fresh = try await memory.begin(preview: false, mode: .text, includeHistory: false)
        XCTAssertEqual(fresh, .empty)
        XCTAssertEqual(memory.reference, "")
        XCTAssertEqual(repo.reads, 0)
        XCTAssertEqual(repo.records.count, 1)

        let resumed = try await memory.begin(preview: false, mode: .text)
        XCTAssertEqual(resumed.recent.map(\.text), ["질문 1", "답변 1"])
        XCTAssertEqual(repo.records.count, 1)
    }
    func testFreshConversationUsesAssignedSessionIDWithoutRestoringOldTurns() async throws {
        let repo = ConversationMemoryRepositoryFixture()
        repo.records = [record(1)]
        let memory = ConversationMemory(repository: repo)
        let newSessionID = UUID()

        let restored = try await memory.begin(preview: false, mode: .text,
                                              includeHistory: false, continuingSessionID: newSessionID)
        XCTAssertTrue(restored.recent.isEmpty)
        var protocolState = try machine()
        try completed(memory, &protocolState, question: "새 질문", answer: "새 답변")
        memory.poll(playbackBusy: false)
        try await wait { memory.pendingWrites == 0 }
        XCTAssertEqual(repo.records.last?.conversationSessionID, newSessionID)
        XCTAssertEqual(repo.records.last?.transcript, "새 질문")
    }
    func testContinuingSessionUsesOnlySelectedHistoryAndKeepsSessionID() async throws {
        let selectedID = UUID(), otherID = UUID()
        var selected = record(1), other = record(2)
        selected.conversationSessionID = selectedID
        other.conversationSessionID = otherID
        let repo = ConversationMemoryRepositoryFixture()
        repo.records = [selected, other]
        let memory = ConversationMemory(repository: repo)
        let resumed = try await memory.begin(preview: false, mode: .text, continuingSessionID: selectedID)
        XCTAssertEqual(resumed.recent.map(\.text), ["질문 1", "답변 1"])
        XCTAssertFalse(memory.reference.contains("질문 2"))

        var protocolState = try machine()
        try completed(memory, &protocolState, question: "이어지는 질문")
        memory.poll(playbackBusy: false)
        try await wait { memory.pendingWrites == 0 }
        XCTAssertEqual(repo.records.last?.conversationSessionID, selectedID)
        XCTAssertEqual(repo.records.last?.transcript, "이어지는 질문")
    }
    func testProjectionUsesLatestFourPairsAndTwelvePreviousTopicsChronologically() async {
        let records = (1...30).reversed().map { record($0) }, memory = ConversationMemorySnapshot.project(records)
        XCTAssertEqual(memory.recent.map(\.text),["질문 27","답변 27","질문 28","답변 28","질문 29","답변 29","질문 30","답변 30"])
        XCTAssertEqual(memory.olderTopics,"이전 대화에서 이어진 주제: " + (15...26).map { "질문 \($0)" }.joined(separator:" · "))
    }
    func testProjectionRejectsEntireMalformedPairBeforeWindowsAndTopicTruncation() async {
        let bad = record(20,user:String(repeating:"a",count:100)+"<think>private",answer:"not safe")
        let records = (1...8).map { record($0) } + [bad,record(21,answer:"<|channel|>analysis")]
        let memory = ConversationMemorySnapshot.project(records)
        XCTAssertEqual(memory.recent.first?.text,"질문 5"); XCTAssertFalse(memory.toolText.contains("not safe"))
        XCTAssertEqual(records.last?.summary,"<|channel|>analysis")
    }
    func testProjectionExcludesOtherRecordTypesAndCollapsesTopicWhitespace() async {
        var other = record(30); other = .init(createdAt:other.createdAt,kind:.meeting,title:"회의",transcript:"회의 원문",summary:"회의 요약")
        let memory = ConversationMemorySnapshot.project([record(1,user:"  오래된\n\t 주제  ")]+(2...5).map{record($0)}+[other])
        XCTAssertEqual(memory.olderTopics,"이전 대화에서 이어진 주제: 오래된 주제"); XCTAssertFalse(memory.toolText.contains("회의"))
    }
    func testProjectionApplies24RecordReadWindowBeforeFilteringControlOutput() async {
        let memory = ConversationMemorySnapshot.project([record(1)]+(2...25).map{record($0,answer:"</analysis>")})
        XCTAssertTrue(memory.recent.isEmpty); XCTAssertNil(memory.olderTopics)
    }
    func testHistoryReferenceUsesUTF16SuffixWithoutBreakingEmojiOrKeepingControlTokens() async {
        let text = "old"+String(repeating:"😀",count:3_001)
        XCTAssertEqual(ConversationMemorySnapshot.reference(text).utf16.count,6_000)
        XCTAssertEqual(ConversationMemorySnapshot.reference(text),String(repeating:"😀",count:3_000))
        XCTAssertEqual(ConversationMemorySnapshot.reference("<think>"+String(repeating:"a",count:7_000)),"")
    }
    func testRestoredMemoryIsOnlySessionInstructionReferenceNotResponseOrToolReplay() async throws {
        var m = OmniProtocol(pastConversation:"User: 기억\nAssistant: 대답")
        let actions = try m.receive(event("session.created")); XCTAssertEqual(actions.count,1)
        guard case .send(let raw) = actions[0] else { return XCTFail() }
        XCTAssertTrue(raw.contains("과거 대화 참고 자료")); XCTAssertTrue(raw.contains("기억"))
        XCTAssertFalse(raw.contains("response.create")); XCTAssertFalse(raw.contains("conversation.item.create"))
        XCTAssertEqual(try m.receive(event("session.updated")),[.ready]); XCTAssertNil(m.completedTurn)
    }
    func testCompletedPairWaitsForPlaybackAndPersistsExactlyOnce() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine()
        try completed(memory,&m); memory.poll(playbackBusy:true); XCTAssertEqual(repo.writes,0)
        memory.poll(playbackBusy:false); memory.poll(playbackBusy:false); try await wait { memory.pendingWrites == 0 }
        XCTAssertEqual(repo.records.count,1); XCTAssertEqual(repo.records[0].transcript,"내 이름은 민수야"); XCTAssertEqual(repo.records[0].summary,"반가워요")
        XCTAssertEqual(repo.records[0].kind,.aiConversation); XCTAssertNil(repo.records[0].durationMillis); XCTAssertTrue(repo.records[0].taskCandidates.isEmpty)
        XCTAssertNotNil(repo.records[0].conversationSessionID); XCTAssertEqual(repo.records[0].conversationMode,.text)
    }
    func testQuickActionSurvivesStopAndResumesInSameSession() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = ConversationMemory(repository: repo)
        _ = try await memory.begin(preview: false, mode: .voice)
        let sessionID = memory.sessionID
        memory.recordQuickAction(user: "번역모드 시작", answer: "통역을 시작합니다.")
        memory.stop()
        try await wait { memory.pendingWrites == 0 }
        let reopened = ConversationMemory(repository: repo)
        let restored = try await reopened.begin(preview: false, mode: .text, continuingSessionID: sessionID)
        XCTAssertEqual(restored.recent.map(\.text), ["번역모드 시작", "통역을 시작합니다."])
        XCTAssertEqual(repo.records.map(\.conversationSessionID), [sessionID])
        XCTAssertEqual(repo.records.map(\.conversationMode), [.voice])
    }
    func testVoiceTurnsShareOneSessionAndPersistVoiceMode() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = ConversationMemory(repository:repo)
        _ = try await memory.begin(preview:false,mode:.voice)
        var m = try machine()
        try completed(memory,&m,id:"first"); memory.poll(playbackBusy:false)
        try await wait { memory.pendingWrites == 0 }
        try completed(memory,&m,id:"second"); memory.poll(playbackBusy:false)
        try await wait { memory.pendingWrites == 0 }
        XCTAssertEqual(repo.records.count,2)
        XCTAssertEqual(repo.records.map(\.conversationMode),[.voice,.voice])
        XCTAssertEqual(repo.records[0].conversationSessionID,repo.records[1].conversationSessionID)
    }
    func testVoiceCanResumeExistingSessionAfterStop() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = ConversationMemory(repository:repo)
        _ = try await memory.begin(preview:false,mode:.voice)
        let sessionID = memory.sessionID
        memory.stop()
        _ = try await memory.begin(preview:false,mode:.voice,continuingSessionID:sessionID)
        XCTAssertEqual(memory.sessionID,sessionID)
    }
    func testSpeechInterruptingUndrainedAnswerDiscardsPreviousPair() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine()
        try completed(memory,&m)
        try send("input_audio_buffer.speech_started",["item_id":"new"],to:&m,memory:memory,busy:true)
        memory.poll(playbackBusy:false); XCTAssertEqual(repo.writes,0); XCTAssertEqual(memory.reference,"")
    }
    func testNextSpeechAfterDrainCommitsPreviousPairEvenBeforeSupervisorTick() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine()
        try completed(memory,&m)
        try send("input_audio_buffer.speech_started",["item_id":"new"],to:&m,memory:memory,busy:false)
        try await wait { memory.pendingWrites == 0 }; XCTAssertEqual(repo.records.count,1)
    }
    func testIncompleteCancelledAndEmptyAnswersNeverPersist() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine()
        for status in ["cancelled","incomplete"] { try completed(memory,&m,id:status,status:status); memory.poll(playbackBusy:false) }
        try completed(memory,&m,id:"empty",answer:""); memory.poll(playbackBusy:false); XCTAssertEqual(repo.writes,0)
    }
    func testLateConflictingTranscriptInvalidatesPendingPairBeforeDrain() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine()
        try completed(memory,&m)
        try send("conversation.item.input_audio_transcription.completed",["item_id":"u-one","transcript":"다른 발화"],to:&m,memory:memory,busy:true)
        memory.poll(playbackBusy:false); XCTAssertEqual(repo.writes,0)
    }
    func testCommunicationIntentAndFollowupRemainOutOfMemory() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine()
        try completed(memory,&m,question:"엄마에게 전화 걸어줘"); memory.poll(playbackBusy:false)
        try completed(memory,&m,id:"followup",question:"두 번째",phone:true); memory.poll(playbackBusy:false)
        XCTAssertEqual(repo.writes,0)
    }
    func testSuccessfulGooglePlacesReceiptIsSessionOnlyButKakaoCanPersist() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine()
        try completed(memory,&m)
        let calls = [OmniToolCall(responseID:"r-one",callID:"search",name:"public_search",arguments:"{}")]
        memory.observeTools(calls:calls,outputs:[.init(callID:"search",json:#"{"ok":true,"provider":"google_places"}"#)])
        memory.poll(playbackBusy:false); XCTAssertEqual(repo.writes,0)
        try completed(memory,&m,id:"kakao")
        memory.observeTools(calls:calls,outputs:[.init(callID:"search",json:#"{"ok":true,"provider":"kakao"}"#)])
        memory.poll(playbackBusy:false); try await wait { memory.pendingWrites == 0 }; XCTAssertEqual(repo.records.count,1)
    }
    func testPhoneToolAndRejectedReceiptDoNotBecomeRememberedAssistantFacts() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine()
        try completed(memory,&m)
        memory.observeTools(calls:[.init(responseID:"r-one",callID:"phone",name:"phone_action",arguments:"{}")],outputs:[])
        memory.poll(playbackBusy:false); XCTAssertEqual(repo.writes,0)
        try completed(memory,&m,id:"rejected")
        memory.receive([.receiptRejected("실패")],from:m,playbackBusy:false,communicationPending:false)
        memory.poll(playbackBusy:false); XCTAssertEqual(repo.writes,0)
    }
    func testPreviewDoesNotReadStoreOrPersistCompletedTurns() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = ConversationMemory(repository:repo); var m = try machine()
        let restored = try await memory.begin(preview:true); XCTAssertEqual(restored,.empty)
        try completed(memory,&m); memory.poll(playbackBusy:false); XCTAssertEqual(repo.reads,0); XCTAssertEqual(repo.writes,0)
    }
    func testStopDuringRestorePreventsLateHistoryPublication() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = ConversationMemory(repository:repo); repo.records = [record(1)]
        var held: CheckedContinuation<Void,Never>?
        repo.beforeLoad = { await withCheckedContinuation { held = $0 } }
        let load = Task { try await memory.begin(preview:false) }; try await wait { held != nil }; memory.stop(); held?.resume(); held = nil
        do { _ = try await load.value; XCTFail("Late restore published") } catch is CancellationError {} catch { XCTFail() }
        XCTAssertEqual(memory.reference,"")
    }
    func testAcceptedWriteSurvivesVoiceStopWithoutSavingPendingAnswer() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine(), held: CheckedContinuation<Void,Never>?
        repo.beforeWrite = { await withCheckedContinuation { held = $0 } }
        try completed(memory,&m); memory.poll(playbackBusy:false); try await wait { held != nil }
        try completed(memory,&m,id:"pending"); memory.stop(); held?.resume(); held = nil
        try await wait { memory.pendingWrites == 0 }; XCTAssertEqual(repo.records.count,1)
    }
    func testWriteFailureReportsAndNextTurnCanStillPersistWithoutAutomaticRetry() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine(), failures = 0
        memory.onFailure = { failures += 1 }; repo.failWrite = true
        try completed(memory,&m); memory.poll(playbackBusy:false); try await wait { memory.pendingWrites == 0 }
        memory.poll(playbackBusy:false); XCTAssertEqual(failures,1); XCTAssertEqual(repo.writes,1)
        repo.failWrite = false; try completed(memory,&m,id:"next"); memory.poll(playbackBusy:false)
        try await wait { memory.pendingWrites == 0 }; XCTAssertEqual(repo.records.count,1); XCTAssertEqual(repo.writes,2)
    }
    func testRestartReadAndDeleteUseSameActualLibraryRecords() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("memory-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let repo = LibraryTestSupport.store(directory), memory = ConversationMemory(repository:repo); _ = try await memory.begin(preview:false)
        var m = try machine(); try completed(memory,&m); memory.poll(playbackBusy:false); try await wait { memory.pendingWrites == 0 }
        let reopened = LibraryTestSupport.store(directory), fresh = ConversationMemory(repository:reopened), restored = try await fresh.begin(preview:false)
        let recalled = try await fresh.read(); XCTAssertEqual(restored.recent.count,2); XCTAssertTrue(recalled.contains("반가워요"))
        let saved = try await reopened.load(); try await reopened.deleteRecord(id:saved.records[0].id)
        let cleared = try await fresh.read(); XCTAssertEqual(cleared,"\n")
    }
    func testStoredMemoryToolUsesCurrentProjectionAndPreservesMeetingRouting() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = ConversationMemory(repository:repo); repo.records = [record(1)]
        var meetings = 0
        let tools = try MainContextTools(location:{ throw VoiceFailure.network },meetings:{ meetings += 1; return [] },conversation:{ try await memory.read() })
        let calls = [OmniToolCall(responseID:"r",callID:"memory",name:"read_memory",arguments:"{}")]
        let result = try await tools.execute(calls:calls,input:.init(itemID:"u",transcript:"지난 대화 기억해?"))
        XCTAssertTrue(result[0].json.contains("질문 1")); XCTAssertEqual(meetings,0)
        _ = try await tools.execute(calls:calls,input:.init(itemID:"u2",transcript:"지난 회의 알려줘")); XCTAssertEqual(meetings,1)
    }
    func testSessionReferenceRetainsTenLatestCompletedPairs() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine()
        for i in 1...12 { try completed(memory,&m,id:String(i),question:"번호 \(i)",answer:"대답 \(i)"); memory.poll(playbackBusy:false) }
        try await wait { memory.pendingWrites == 0 }
        XCTAssertEqual(repo.records.count,12); XCTAssertFalse(memory.reference.contains("번호 1\n")); XCTAssertTrue(memory.reference.hasPrefix("User: 번호 3"))
    }
    func testRapidRestartWaitsForAcceptedWriteBeforeLoadingLatestPair() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine(), held: CheckedContinuation<Void,Never>?
        repo.beforeWrite = { await withCheckedContinuation { held = $0 } }
        try completed(memory,&m); memory.poll(playbackBusy:false); try await wait { held != nil }
        let restart = Task { try await memory.begin(preview:false) }
        for _ in 0..<100 { await Task.yield() }; XCTAssertEqual(repo.reads,1)
        held?.resume(); held = nil
        let restored = try await restart.value; XCTAssertEqual(restored.recent.map(\.text),["내 이름은 민수야","반가워요"])
        XCTAssertEqual(repo.writes,1)
    }
    func testCancellingRestartWaitDoesNotCancelPreviousAcceptedWriteOrLoadHistory() async throws {
        let repo = ConversationMemoryRepositoryFixture(), memory = try await active(repo); var m = try machine(), held: CheckedContinuation<Void,Never>?
        repo.beforeWrite = { await withCheckedContinuation { held = $0 } }
        try completed(memory,&m); memory.poll(playbackBusy:false); try await wait { held != nil }
        let restart = Task { try await memory.begin(preview:false) }
        for _ in 0..<100 { await Task.yield() }; restart.cancel(); memory.stop()
        do { _ = try await restart.value; XCTFail("Cancelled restore completed") } catch is CancellationError {} catch { XCTFail() }
        XCTAssertEqual(repo.reads,1); held?.resume(); held = nil
        try await wait { memory.pendingWrites == 0 }; XCTAssertEqual(repo.records.count,1)
    }
}
