import Foundation
import Combine
import TanosiCore

@MainActor protocol VoiceMemoCapturing: AnyObject {
    func requestMicrophonePermission() async -> Bool
    func start(to file: URL, onTranscript: @escaping @MainActor (String) -> Void,
               onWarning: @escaping @MainActor (String) -> Void, onFailure: @escaping @MainActor () -> Void) async throws
    func finish() async throws -> Int64
    func close(waitForRecognition: Bool) async
}

@MainActor protocol VoiceMemoSaveOwning: AnyObject {
    var isValid: Bool { get }
    func end()
}

@MainActor final class VoiceMemoRecorderModel: ObservableObject {
    enum Phase { case idle, preparing, recording, saving, recovering }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsedSeconds = 0.0
    @Published private(set) var transcript = ""
    @Published private(set) var message = ""
    @Published private(set) var recognitionWarning: String?
    @Published private(set) var pendingCount = 0
    @Published private(set) var unfinishedCount = 0
    var onSaved: (@MainActor () -> Void)?
    var isBusy: Bool { phase != .idle }
    private let activities: ActivityCoordinator
    private let drafts: VoiceMemoDraftStore
    private let repository: (any VoiceMemoRecordStoring)?
    private let audio: any VoiceMemoCapturing
    private let summarizer: any VoiceMemoSummarizing
    private let makeSaveWindow: @MainActor (@escaping @MainActor () -> Void) -> any VoiceMemoSaveOwning
    private var saveWindow: (any VoiceMemoSaveOwning)?
    private var saveID: UUID?
    private var saveExpired = false
    private var background = false
    private var summaryWork: Task<String, Error>?
    private var lease: ActivityLease?
    private var generation = UUID()
    private var work: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var active: VoiceMemoDraft?
    private var title = ""
    private var captureFailed = false
    init(activities: ActivityCoordinator, drafts: VoiceMemoDraftStore, repository: (any VoiceMemoRecordStoring)?,
         audio: (any VoiceMemoCapturing)? = nil, summarizer: any VoiceMemoSummarizing = ExtractiveVoiceMemoSummarizer(),
         makeSaveWindow: @escaping @MainActor (@escaping @MainActor () -> Void) -> any VoiceMemoSaveOwning = { VoiceMemoSaveWindow(expiration: $0) }) {
        self.activities = activities; self.drafts = drafts; self.repository = repository
        self.audio = audio ?? PhoneVoiceMemoAudio()
        self.summarizer = summarizer
        self.makeSaveWindow = makeSaveWindow
    }
    func refreshPending() async {
        let ticket = generation
        do {
            let values = try await drafts.pending()
            var ready = 0, unfinished = 0
            for draft in values {
                if try await drafts.readyRecord(id: draft.id) != nil { ready += 1 } else { unfinished += 1 }
            }
            guard generation == ticket else { return }
            pendingCount = ready; unfinishedCount = unfinished
        } catch { if generation == ticket { message = "보존된 음성 메모를 읽지 못했어요. 기존 파일은 그대로 남아 있습니다." } }
    }
    func start(title: String) {
        guard !background, phase == .idle, work == nil else { return }
        guard repository != nil else { message = "음성 메모 저장소를 사용할 수 없습니다."; return }
        guard title.trimmingCharacters(in: .whitespacesAndNewlines).count <= 200 else { message = "메모 제목은 200자 이하로 입력해 주세요."; return }
        let automaticTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "M월 d일"
        let timestamp = formatter.string(from: .now)
        do { lease = try activities.acquire(.records, resources: [.microphone, .speaker]) }
        catch { message = "다른 기능에서 오디오를 사용 중입니다."; return }
        generation = UUID(); let ticket = generation
        self.title = automaticTitle ? "\(timestamp) 음성메모" : title; transcript = ""; recognitionWarning = nil; message = "녹음 준비 중"
        elapsedSeconds = 0; captureFailed = false; phase = .preparing
        work = Task { [self] in
            do {
                guard await audio.requestMicrophonePermission() else { throw VoiceFailure.microphoneDenied }
                try current(ticket)
                let draft = try await drafts.begin(); active = draft
                let file = try await drafts.captureURL(id: draft.id)
                try current(ticket)
                try await audio.start(to: file, onTranscript: { [weak self] text in
                    guard let self, self.generation == ticket, self.isBusy else { return }
                    self.transcript = text
                }, onWarning: { [weak self] warning in
                    guard let self, self.generation == ticket, self.isBusy else { return }
                    self.recognitionWarning = warning
                }, onFailure: { [weak self] in
                    guard let self, self.generation == ticket else { return }
                    self.captureFailed = true
                    if self.phase == .recording { self.stopAndSave() }
                })
                try current(ticket)
                phase = .recording; message = "음성 메모 녹음 중"; work = nil
                let began = ProcessInfo.processInfo.systemUptime
                ticker = Task { [weak self] in
                    while !Task.isCancelled {
                        guard let self, self.generation == ticket, self.phase == .recording else { return }
                        self.elapsedSeconds = ProcessInfo.processInfo.systemUptime - began
                        do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
                    }
                }
                if captureFailed { stopAndSave() }
            } catch {
                await audio.close(waitForRecognition: false)
                releaseAudio(); active = nil; phase = .idle; work = nil
                message = error is CancellationError ? "녹음 준비를 중지했습니다." : (error as? VoiceFailure)?.message ?? "녹음을 시작하지 못했습니다. 권한과 저장 공간을 확인해 주세요."
                await refreshPending()
            }
        }
    }
    func stopAndSave(title: String? = nil) {
        guard phase == .recording, let draft = active, let repository else { return }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.title = title }
        let savedTitle = self.title.count <= 200 ? self.title : ""
        phase = .saving; ticker?.cancel(); ticker = nil; message = "기록을 저장하는 중"
        beginSaveWindow()
        work = Task { [self] in
            do {
                let duration = try await audio.finish()
                releaseAudio()
                // Reject later recognizer events before freezing the saved text.
                generation = UUID()
                let savedTranscript = transcript
                _ = try await drafts.finish(id: draft.id, title: savedTitle, transcript: savedTranscript, durationMillis: duration)
                // The original is recoverable before a potentially long native
                // inference. Summary failure never prevents publishing audio.
                if !saveExpired, !savedTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    do {
                        let job = Task { [summarizer] in try await summarizer.summarizeVoiceMemo(transcript: savedTranscript) }
                        summaryWork = job
                        let summary = try await job.value
                        if !saveExpired { try await drafts.updateSummary(id: draft.id, summary: summary) }
                    } catch {
                        // Cancelling optional inference does not cancel the
                        // durable original. It can be published or recovered.
                    }
                    summaryWork = nil
                }
                if saveExpired && background {
                    message = "음성 메모 원본을 보관했습니다. 앱으로 돌아와 저장을 마칠 수 있습니다."
                } else {
                    _ = try await drafts.publish(id: draft.id, to: repository)
                    message = captureFailed ? "녹음이 중단되어 저장된 부분을 보관했습니다." : "기록을 저장했습니다."
                    transcript = ""; recognitionWarning = nil; elapsedSeconds = 0
                    onSaved?()
                }
            } catch {
                await audio.close(waitForRecognition: false); releaseAudio(); generation = UUID()
                if (try? await repository.recordAudioURL(id: draft.id)) != nil {
                    message = "기록은 저장했지만 임시 파일 정리를 마치지 못했습니다."; onSaved?()
                } else { message = "저장을 마치지 못했습니다. 녹음 파일은 기기에 보관했습니다." }
            }
            endSaveWindow(); active = nil; phase = .idle; work = nil; await refreshPending()
        }
    }
    /// Ends capture before another feature takes the shared microphone/speaker.
    /// Preparing work is cancelled and allowed to run its existing cleanup path.
    func stopForAudioHandoff() async {
        if phase == .recording { stopAndSave() }
        else if phase == .preparing { generation = UUID(); work?.cancel() }
        while lease != nil {
            do { try await Task.sleep(nanoseconds: 20_000_000) } catch { return }
        }
    }
    func recover() {
        guard phase == .idle, work == nil, let repository else { return }
        phase = .recovering
        beginSaveWindow()
        work = Task { [self] in
            do {
                for draft in try await drafts.pending() {
                    if saveExpired && background { break }
                    guard try await drafts.readyRecord(id: draft.id) != nil else { continue }
                    _ = try await drafts.publish(id: draft.id, to: repository)
                }
                message = saveExpired && background ? "저장 시간을 마쳤습니다. 남은 음성 메모는 기기에 보관했습니다." : "보존된 음성 메모를 저장했습니다."; onSaved?()
            } catch { message = "음성 메모 복구를 마치지 못했습니다. 보존 파일은 삭제하지 않았습니다." }
            endSaveWindow(); phase = .idle; work = nil; await refreshPending()
        }
    }
    func suspend(title: String? = nil) {
        background = true
        // Do not start a microphone after leaving foreground, but an already
        // active recording remains owned until explicit stop or audio failure.
        if phase == .recording, let title { self.title = title }
        if phase == .preparing { generation = UUID(); work?.cancel() }
        if phase == .saving, saveExpired { summaryWork?.cancel() }
    }
    func resume() { background = false }
    private func beginSaveWindow() {
        let ticket = UUID(); saveID = ticket; saveExpired = false
        let window = makeSaveWindow { [weak self] in
            guard let self, self.saveID == ticket else { return }
            self.saveExpired = true; self.summaryWork?.cancel()
        }
        saveWindow = window
        if !window.isValid { saveExpired = true }
    }
    private func endSaveWindow() {
        saveID = nil; saveWindow?.end(); saveWindow = nil; summaryWork = nil
    }
    private func current(_ ticket: UUID) throws { try Task.checkCancellation(); guard generation == ticket else { throw CancellationError() } }
    private func releaseAudio() { if let lease { activities.release(lease); self.lease = nil } }
}
