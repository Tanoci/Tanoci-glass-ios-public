import Foundation
import Combine
import ActivityKit
import TanosiCore

enum MeetingPhase { case idle, preparing, recording, saving, recovering }

@MainActor final class MeetingRecorderModel: ObservableObject {
    @Published private(set) var phase: MeetingPhase = .idle
    @Published private(set) var elapsedSeconds = 0.0
    @Published private(set) var transcript = ""
    @Published private(set) var message = "폰 마이크로 회의를 기록합니다."
    @Published private(set) var pendingCount = 0
    var onSaved: (@MainActor (LibraryRecord) -> Void)?
    var isBusy: Bool { phase != .idle }
    let journal: MeetingJournalStore
    private let repository: any LibraryRepository
    private let activities: ActivityCoordinator
    private let audio = PhoneMeetingAudio()
    private let client: SilentMeetingClient
    private var lease: ActivityLease?
    private var generation = UUID()
    private var activeID: UUID?
    private var savedRecord: LibraryRecord?
    private var startup: Task<Void, Never>?
    private var capture: Task<Void, Never>?
    private var analysis: Task<Void, Never>?
    private var finishing: Task<Void, Never>?
    private var captureWatchdogTask: Task<Void, Never>?
    private var summary: Task<String, Error>?
    private var continuation: AsyncStream<Data>.Continuation?
    private var captureFinalized = false
    private var networkAllowed = false
    private var analysisFailed = false
    private var captureWarning: String?
    private var meetingActivity: Activity<MeetingActivityAttributes>?
    private var meetingActivityState: MeetingActivityAttributes.ContentState?
    private var activityMeterTask: Task<Void, Never>?
    private var stopRecordingObserver: NSObjectProtocol?
    private var waveformPhase = 0.0
    private var lastPCMAt = 0.0

    init(activities: ActivityCoordinator, repository: any LibraryRepository, configuration: VoiceConfiguration = .read(), root: URL = URL.applicationSupportDirectory.appendingPathComponent("Tanosi/Meetings", isDirectory: true)) {
        self.activities = activities; self.repository = repository
        client = SilentMeetingClient(configuration: configuration)
        journal = MeetingJournalStore(root: root)
        stopRecordingObserver = NotificationCenter.default.addObserver(forName: .stopMeetingRecording, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.stopAndSave() }
        }
    }
    func refreshPending() async {
        do { pendingCount = try await journal.pending().count }
        catch { message = "보존된 회의를 읽지 못했어요. 기존 자료는 그대로 남아 있습니다." }
    }
    func start(keepAudio: Bool) {
        guard phase == .idle else { return }
        guard configured else { message = VoiceFailure.configuration.message; return }
        // Reserve speaker too: changing AVAudioSession for another app feature
        // must not disrupt capture or feed playback into a quiet meeting.
        do { lease = try activities.acquire(.records, resources: [.microphone, .speaker]) }
        catch { message = MeetingFailure.busy.message; return }
        generation = UUID(); let ticket = generation
        waveformPhase = 0
        phase = .preparing; elapsedSeconds = 0; transcript = ""; message = "회의 기록을 준비하고 있어요."
        captureFinalized = false; analysisFailed = false; networkAllowed = true; captureWarning = nil
        startup = Task { [weak self] in
            guard let self else { return }
            do {
                guard await audio.requestPermission() else { throw VoiceFailure.microphoneDenied }
                try requireCurrent(ticket)
                let metadata = try await journal.begin(keepAudio: keepAudio)
                activeID = metadata.id
                try requireCurrent(ticket)
                let stream = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(64))
                continuation = stream.continuation
                capture = Task { [weak self] in
                    guard let self else { return }
                    do {
                        for await pcm in stream.stream {
                            let progress = try await journal.append(id: metadata.id, pcm: pcm)
                            guard generation == ticket else { return }
                            elapsedSeconds = Double(progress.totalBytes) / 32_000
                            if progress.reachedLimit {
                                captureWarning = "2시간 기록 한도에 도달해 종료했습니다."
                                message = captureWarning!; stopAndSave(); return
                            }
                        }
                    } catch {
                        captureWarning = "수음 또는 저장 공간 문제로 기록이 중단되었습니다. 마지막 일부 음성이 누락되었을 수 있습니다."
                        message = captureWarning!
                        stopAndSave()
                    }
                }
                try audio.start(onPCM: { [weak self] pcm in
                    guard let self, generation == ticket, phase == .recording else { return }
                    lastPCMAt = ProcessInfo.processInfo.systemUptime
                    if case .dropped = stream.continuation.yield(pcm) {
                        captureWarning = "저장 처리가 지연되어 종료했습니다. 마지막 일부 음성이 누락되었습니다."
                        message = captureWarning!
                        stopAndSave()
                    }
                }, onFailure: { [weak self] failure in
                    guard let self, generation == ticket, phase == .recording else { return }
                    captureWarning = failure == .overloaded ? "녹음 처리가 지연되어 종료했습니다. 마지막 일부 음성이 누락되었습니다." : "마이크 사용 환경이 바뀌어 녹음을 종료했습니다."
                    message = captureWarning!; stopAndSave()
                })
                phase = .recording; message = ""
                lastPCMAt = ProcessInfo.processInfo.systemUptime
                captureWatchdogTask = Task { [weak self] in
                    while let self, !Task.isCancelled, phase == .recording {
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        guard phase == .recording else { return }
                        if ProcessInfo.processInfo.systemUptime - lastPCMAt >= 3 {
                            captureWarning = "마이크 입력이 끊겨 회의 기록을 종료했습니다. 다시 시작해 주세요."
                            message = captureWarning!
                            stopAndSave()
                            return
                        }
                    }
                }
                Task { await startRecordingIndicators(startedAt: metadata.startedAt) }
                analysis = Task { [weak self] in await self?.analyzeAvailable(id: metadata.id, ticket: ticket) }
            } catch {
                audio.stop(); continuation?.finish(); continuation = nil
                await capture?.value; capture = nil
                if let id = activeID { _ = try? await journal.finish(id: id) }
                releaseMicrophone()
                await endRecordingIndicators()
                if generation == ticket {
                    phase = .idle; activeID = nil
                    message = (error as? VoiceFailure)?.message ?? "회의를 시작하지 못했어요. 마이크 권한과 저장 공간을 확인해 주세요."
                }
                await refreshPending()
            }
        }
    }
    func stopAndSave() {
        guard phase == .recording, let id = activeID else { return }
        audio.stop(); releaseMicrophone(); continuation?.finish(); continuation = nil
        phase = .saving
        captureWatchdogTask?.cancel(); captureWatchdogTask = nil
        activityMeterTask?.cancel(); activityMeterTask = nil
        let ticket = generation
        finishing = Task { [weak self] in
            guard let self else { return }
            await updateMeetingActivity(message: "회의를 저장하는 중", stoppedAt: .now, saveProgress: 0.04)
            await capture?.value; capture = nil
            await updateMeetingActivity(saveProgress: 0.16)
            var didSave = false
            do {
                _ = try await journal.finish(id: id, warning: captureWarning); captureFinalized = true
                await updateMeetingActivity(saveProgress: 0.25)
                let worker = analysis
                let deadline = Task { try? await Task.sleep(nanoseconds: 55_000_000_000); if !Task.isCancelled { worker?.cancel() } }
                await worker?.value; deadline.cancel(); analysis = nil
                // shortcut: AI summarization has no progress callback; advance at completed save stages until it does.
                await updateMeetingActivity(saveProgress: 0.72)
                try await persist(id: id, allowSummary: networkAllowed && !analysisFailed)
                await updateMeetingActivity(saveProgress: 0.94)
                didSave = savedRecord != nil
            } catch {
                captureFinalized = true; analysis?.cancel(); await analysis?.value; analysis = nil
                message = "저장을 완료하지 못했어요. 보존된 회의는 복구·재요약에서 이어갈 수 있습니다."
            }
            await endRecordingIndicators(showSaved: didSave)
            if generation == ticket { phase = .idle; activeID = nil; finishing = nil }
            await refreshPending()
            if let savedRecord { self.savedRecord = nil; onSaved?(savedRecord) }
        }
    }
    /// Retires microphone and speaker ownership before another audio feature starts.
    func stopForAudioHandoff() async {
        if phase == .recording { stopAndSave() }
        else if phase == .preparing {
            generation = UUID(); startup?.cancel(); audio.stop()
        }
        while lease != nil {
            do { try await Task.sleep(nanoseconds: 20_000_000) } catch { return }
        }
    }
    func recover() {
        guard phase == .idle else { return }
        guard configured else { message = VoiceFailure.configuration.message; return }
        generation = UUID(); let ticket = generation
        phase = .recovering; networkAllowed = true; captureFinalized = true; analysisFailed = false
        finishing = Task { [weak self] in
            guard let self else { return }
            do {
                guard let value = try await journal.pending().first else { phase = .idle; pendingCount = 0; return }
                let id = value.metadata.id; activeID = id
                if !value.metadata.captureComplete {
                    _ = try await journal.finish(id: id, warning: "이전 녹음이 정상 종료되지 않았습니다. 마지막 일부 음성이 누락되었을 수 있습니다.")
                }
                // Explicit action recovers at most one meeting. It never starts capture.
                analysis = Task { [weak self] in await self?.analyzeAvailable(id: id, ticket: ticket) }
                let worker = analysis
                let deadline = Task { try? await Task.sleep(nanoseconds: 300_000_000_000); if !Task.isCancelled { worker?.cancel() } }
                await worker?.value; deadline.cancel(); analysis = nil
                try await persist(id: id, allowSummary: networkAllowed && !analysisFailed)
            } catch { message = "회의 복구를 완료하지 못했어요. 원음과 완료된 분석은 보관되어 있습니다." }
            if generation == ticket { phase = .idle; activeID = nil; finishing = nil }
            await refreshPending()
            if let savedRecord { self.savedRecord = nil; onSaved?(savedRecord) }
        }
    }
    private func analyzeAvailable(id: UUID, ticket: UUID) async {
        do {
            while networkAllowed, generation == ticket, !Task.isCancelled {
                let value = try await journal.snapshot(id: id)
                guard let segment = value.segments.first(where: { $0.sealed && $0.result == nil }) else {
                    if captureFinalized { return }
                    try await Task.sleep(nanoseconds: 300_000_000); continue
                }
                let pcm = try await journal.readSegment(id: id, index: segment.index)
                let result: String
                if pcm.count < 3_200 {
                    result = "{\"transcript\":\"[0.1초 미만의 구간 · 전사하지 않음]\",\"notes\":\"[확인 가능한 발언 없음]\"}"
                } else { result = try await client.analyze(pcm: pcm, installationID: installationID()) }
                try requireCurrent(ticket); guard networkAllowed else { throw CancellationError() }
                try await journal.saveResult(id: id, index: segment.index, text: result, expectedBytes: pcm.count)
                transcript = try await journal.snapshot(id: id).transcriptPreview(maximumUTF16: 12_000)
            }
        } catch {
            analysisFailed = true
            message = "분석을 보류했습니다. 저장된 음성은 복구·재요약에서 이어갈 수 있습니다."
        }
    }
    private func persist(id: UUID, allowSummary: Bool) async throws {
        let value = try await journal.snapshot(id: id)
        guard !value.segments.isEmpty else { message = "저장할 회의 음성이 없습니다."; return }
        let warning = value.metadata.captureWarning.map { "[녹음 중단: \($0)]\n" } ?? ""
        let prefix = warning + (value.needsAnalysis ? "[미완료 구간 있음 · 회의 전체의 결론이 아닙니다]\n" : "")
        var text = value.notes.isEmpty ? "아직 AI 요약을 만들지 못했습니다. 저장된 음성은 복구·재요약에서 처리할 수 있습니다." : "[최종 통합 요약 대기 · 구간별 기록]\n" + value.notes
        var summaryCompleted = false
        if allowSummary, !value.notes.isEmpty {
            let client = client; let installation = installationID()
            let job = Task { try await client.summarize(notes: value.notes, installationID: installation) }; summary = job
            let deadline = Task { try? await Task.sleep(nanoseconds: 100_000_000_000); if !Task.isCancelled { job.cancel() } }
            do {
                let result = try await job.value
                guard result.utf16.count <= 6_000, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MeetingFailure.invalidResponse }
                text = result; summaryCompleted = true
            } catch { /* Durable segment notes remain the fallback. */ }
            deadline.cancel(); summary = nil
        }
        let meaningful = value.segments.filter { $0.byteCount >= 3_200 }.compactMap(\.result)
        let title = MeetingRecordPolicy.title(summary: summaryCompleted ? text : meaningful.map(\.notes).joined(separator: "\n"),
            transcript: meaningful.map(\.transcript).joined(separator: "\n"), createdAt: value.metadata.startedAt)
        let record = LibraryRecord(id: id, createdAt: value.metadata.startedAt, kind: .meeting,
            title: title,
            transcript: value.transcriptPreview(), summary: prefix + String(text.prefix(48_000)), durationMillis: Int64(value.totalBytes / 32),
            taskCandidates: MeetingRecordPolicy.taskCandidates(from: text))
        try await repository.saveRecord(record)
        if !value.needsAnalysis && summaryCompleted { try await journal.publish(id: id) }
        savedRecord = record
        message = value.needsAnalysis || !summaryCompleted ? "회의 자료와 완료된 기록을 저장했습니다. 미완료 분석·요약은 복구·재요약에서 이어갈 수 있습니다." : "회의 기록을 저장했어요."
    }
    private var configured: Bool { (client.configuration.approvedBrokerVersion ?? 0) >= 2_026_100_212 }
    private func startRecordingIndicators(startedAt: Date) async {
        guard phase == .recording else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            message = "회의 기록은 계속됩니다. 실시간 현황을 허용하면 잠금화면에서 시간을 볼 수 있습니다."
            return
        }
        let initialState = MeetingActivityAttributes.ContentState(message: "회의 기록 중")
        guard let activity = try? await Activity.request(
                attributes: MeetingActivityAttributes(startedAt: startedAt),
                content: ActivityContent(state: initialState, staleDate: nil),
                pushType: nil
              ) else {
            message = "회의 기록은 계속됩니다. 실시간 현황 표시를 시작하지 못했습니다."
            return
        }
        guard phase == .recording else {
            await activity.end(dismissalPolicy: .immediate)
            return
        }
        meetingActivity = activity
        meetingActivityState = initialState
        activityMeterTask = Task { [weak self] in
            var phaseValue = 0.0
            while let self, !Task.isCancelled, phase == .recording {
                // iOS throttles Live Activity updates: every 400 ms made the waveform stutter and then stop.
                // One update a second, animated over that same second on the widget, keeps it moving smoothly.
                // The phase keeps growing instead of wrapping, so the animation never runs backwards.
                phaseValue += 0.8
                waveformPhase = phaseValue
                await updateMeetingActivity(waveformPhase: phaseValue)
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
    private func updateMeetingActivity(message: String? = nil, stoppedAt: Date? = nil, waveformPhase: Double? = nil, saveProgress: Double? = nil) async {
        guard let meetingActivity, var state = meetingActivityState else { return }
        if let message { state.message = message }
        if let stoppedAt { state.stoppedAt = stoppedAt }
        if let waveformPhase { state.waveformPhase = waveformPhase }
        if let saveProgress { state.saveProgress = min(1, max(0, saveProgress)) }
        meetingActivityState = state
        await meetingActivity.update(ActivityContent(state: state, staleDate: nil))
    }
    private func endRecordingIndicators(showSaved: Bool = false) async {
        activityMeterTask?.cancel(); activityMeterTask = nil
        if let meetingActivity {
            var state = meetingActivityState ?? .init(message: "회의 기록 완료", stoppedAt: .now, waveformPhase: waveformPhase)
            if showSaved {
                state.message = "회의 기록 저장 완료"
                state.isSaved = true
                state.saveProgress = 1
                meetingActivityState = state
                await meetingActivity.update(ActivityContent(state: state, staleDate: nil))
                try? await Task.sleep(for: .seconds(3))
            }
            await meetingActivity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .immediate)
            self.meetingActivity = nil
        }
        meetingActivityState = nil
    }
    private func releaseMicrophone() { if let lease { activities.release(lease); self.lease = nil } }
    private func requireCurrent(_ ticket: UUID) throws { try Task.checkCancellation(); guard generation == ticket else { throw CancellationError() } }
    private func installationID() -> String {
        let key = "tanosi.ai-installation.v1"
        if let saved = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: saved), id.uuidString.lowercased() == saved { return saved }
        let id = UUID().uuidString.lowercased(); UserDefaults.standard.set(id, forKey: key); return id
    }
}
