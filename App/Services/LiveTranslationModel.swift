import ActivityKit
import AVFoundation
import Combine
import CryptoKit
import Foundation
import UIKit
import FirebaseAuth
import FirebaseFirestore
import TanosiCore

private extension PartnerLanguage {
    var partnerGuide: String {
        switch self {
        case .english: return "For a smooth conversation, please take turns speaking."
        case .japanese: return "スムーズに会話するために、一人ずつ交代で話してください。"
        case .chinese: return "为了让对话更顺畅，请轮流说话。"
        case .taiwaneseMandarin: return "為了讓對話更順暢，請輪流說話。"
        case .spanish: return "Para que la conversación sea fluida, hablen por turnos."
        case .german: return "Für ein flüssiges Gespräch sprechen Sie bitte abwechselnd."
        case .french: return "Pour faciliter la conversation, parlez chacun votre tour."
        case .italian: return "Per una conversazione fluida, parlate uno alla volta."
        case .portuguese: return "Para uma conversa mais fluida, falem um de cada vez."
        case .russian: return "Чтобы разговор был удобнее, говорите по очереди."
        case .polish: return "Aby rozmowa przebiegała płynnie, mówcie na zmianę."
        case .vietnamese: return "Để cuộc trò chuyện diễn ra suôn sẻ, vui lòng lần lượt nói."
        case .thai: return "เพื่อให้การสนทนาราบรื่น กรุณาพูดทีละคน"
        case .indonesian: return "Agar percakapan lancar, harap berbicara secara bergantian."
        case .arabic: return "لمحادثة سلسة، يُرجى التحدث بالتناوب."
        case .turkish: return "Akıcı bir konuşma için lütfen sırayla konuşun."
        case .hindi: return "बातचीत आसानी से हो, इसके लिए कृपया बारी-बारी से बोलें।"
        case .malay: return "Untuk perbualan yang lancar, sila bercakap secara bergilir-gilir."
        case .dutch: return "Spreek om de beurt voor een vlot gesprek."
        case .urdu: return "آسان گفتگو کے لیے، براہ کرم باری باری بات کریں۔"
        case .norwegian: return "For en god samtale, vennligst snakk etter tur."
        case .swedish: return "För ett smidigt samtal, turas om att prata."
        case .danish: return "Tal venligst på skift, så samtalet glider let."
        case .hebrew: return "לשיחה נוחה, אנא דברו לסירוגין."
        case .finnish: return "Sujuvan keskustelun vuoksi puhukaa vuorotellen."
        case .icelandic: return "Til að samtalið gangi vel, vinsamlegast talið til skiptis."
        case .czech: return "Pro plynulý rozhovor prosím mluvte postupně."
        case .filipino: return "Para maayos ang usapan, magsalita po nang salitan."
        }
    }
    var partnerStart: String {
        switch self {
        case .english: return "Let's begin."
        case .japanese: return "それでは始めます。"
        case .chinese: return "那么我们开始吧。"
        case .taiwaneseMandarin: return "那我們開始吧。"
        case .spanish: return "Empecemos."
        case .german: return "Fangen wir an."
        case .french: return "Commençons."
        case .italian: return "Cominciamo."
        case .portuguese: return "Vamos começar."
        case .russian: return "Давайте начнём."
        case .polish: return "Zaczynajmy."
        case .vietnamese: return "Bắt đầu nhé."
        case .thai: return "มาเริ่มกันเลย"
        case .indonesian: return "Mari kita mulai."
        case .arabic: return "لنبدأ."
        case .turkish: return "Başlayalım."
        case .hindi: return "चलिए शुरू करते हैं।"
        case .malay: return "Mari kita mulakan."
        case .dutch: return "Laten we beginnen."
        case .urdu: return "آئیے شروع کرتے ہیں۔"
        case .norwegian: return "La oss begynne."
        case .swedish: return "Nu börjar vi."
        case .danish: return "Lad os begynde."
        case .hebrew: return "בואו נתחיל."
        case .finnish: return "Aloitetaan."
        case .icelandic: return "Byrjum."
        case .czech: return "Začněme."
        case .filipino: return "Magsimula na tayo."
        }
    }
}

/// Startup notice speech kept per wording, language and voice, so a later run
/// plays it without waiting for TTS. Only the fixed notice wording is stored.
@MainActor private enum TranslationNoticeSpeechCache {
    private static var memory: [String: Data] = [:]
    static func speech(_ text: String, language: String = "ko") async throws -> Data {
        let voice = ChirpVoiceStyle.selected()
        let key = SHA256.hash(data: Data("v1|\(voice.rawValue)|\(language)|\(text)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        if let cached = memory[key] { return cached }
        let file = directory?.appendingPathComponent(key + ".pcm")
        if let file, let stored = try? Data(contentsOf: file) {
            if !stored.isEmpty, stored.count.isMultiple(of: 2) { memory[key] = stored; return stored }
            try? FileManager.default.removeItem(at: file)
        }
        let pcm = try await ChirpSpeech.synthesize(text, language: language, voiceStyle: voice)
        memory[key] = pcm
        if let file, let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? pcm.write(to: file, options: .atomic)
        }
        return pcm
    }
    private static var directory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TranslationNotices", isDirectory: true)
    }
}

enum TranslationViewPhase { case idle, choosingOutput, preparing, active, reconnecting, stopping, failed }

struct TranslationHistoryRecord: Codable, Identifiable {
    let id: UUID
    let startedAt: Date?
    let endedAt: Date?
    let turns: [TranslationHistoryTurn]
    let partnerLanguage: String?
}

struct TranslationHistoryTurn: Codable, Identifiable {
    let id: String
    let fromWearer: Bool
    let sourceText: String
    let translatedText: String
    let audioPCM: Data?
    init(id: String, fromWearer: Bool, sourceText: String, translatedText: String, audioPCM: Data?) {
        self.id = id; self.fromWearer = fromWearer; self.sourceText = sourceText
        self.translatedText = translatedText; self.audioPCM = audioPCM
    }

    init(_ turn: RoutedTranslationTurn, previousAudio: Data? = nil) {
        id = turn.id
        fromWearer = turn.fromWearer
        sourceText = turn.sourceText
        translatedText = turn.translatedText
        audioPCM = turn.audioPCM ?? previousAudio
    }
}

@MainActor final class LiveTranslationModel: ObservableObject {
    @Published private(set) var phase: TranslationViewPhase = .idle {
        didSet {
            guard oldValue != phase else {return}
            let codes:[TranslationViewPhase] = [.idle,.choosingOutput,.preparing,.active,.reconnecting,.stopping,.failed]
            SupportRing.shared.record(.translation,"event=4 code=\((codes.firstIndex(of:phase) ?? 0)+1) ok=\(phase != .failed)")
            // #408: the "한국어" panel follows interpretation on the Lock Screen and in the Dynamic Island.
            switch phase {
            case .preparing where oldValue == .idle || oldValue == .failed || oldValue == .stopping:
                TranslationLiveActivity.shared.begin(language: language.label)
            case .idle, .failed: TranslationLiveActivity.shared.finish()
            default: refreshLiveActivity()
            }
        }
    }
    @Published private(set) var turns: [RoutedTranslationTurn] = []
    @Published private(set) var wearerHeard = ""
    @Published private(set) var partnerHeard = ""
    @Published private(set) var wearerDraft = ""
    @Published private(set) var partnerDraft = ""
    @Published private(set) var activeDirection: Bool?
    @Published private(set) var history: [TranslationHistoryRecord] = []
    var visibleHistory: [TranslationHistoryRecord] {
        Auth.auth().currentUser?.uid == historyUserID ? history : []
    }
    @Published private(set) var historyError: String?
    @Published private(set) var historyLoading = false
    @Published private(set) var wearerEnabled = true
    @Published private(set) var wearerConnecting = false
    @Published private(set) var partnerConnecting = false
    @Published private(set) var audioRecovering = false
    @Published private(set) var message: String?
    @Published private(set) var candidate: TranslationOutputCandidate?
    @Published private(set) var currentOutputName: String?
    @Published var facingEachOther = true
    private let activities: ActivityCoordinator
    private let configuration: VoiceConfiguration
    private let currentGlasses: @MainActor () -> NearbyGlasses?
    private let makeCapture: @MainActor () -> GlassesTranslationCapture
    private let waitForConversationAudio: @MainActor () async -> Void
    private var session: LiveTranslationRun?
    private var endingInBackground = false
    /// #408: waits out a short glasses Bluetooth drop before ending interpretation, like the AI conversation (#393).
    private var glassesGraceTask: Task<Void, Never>?
    /// Counts started runs, so a late background stop never relabels a run started after it.
    private var runCount = 0
    #if DEBUG
    /// When the current start was requested, for the `[TranslationTiming]` console log.
    private var timingStartedAt: TimeInterval = 0
    #endif
    private var confirmation = TranslationOutputConfirmation()
    private var routeLease: ActivityLease?
    private var routeActive = false
    private var routeObserver: NSObjectProtocol?
    private var starting: Task<Void, Never>?
    private var generation = UUID()
    var displaySessionID: UUID { generation }
    private let historyWriter = TranslationHistoryWriter()
    private var historyUserID: String?
    private var historyAuthListener: AuthStateDidChangeListenerHandle?
    private var activityStopObserver: NSObjectProtocol?
    private var historyGeneration = UUID()
    private var pendingHistoryTurns: [TranslationHistoryTurn] = []
    private var pendingHistoryStartedAt: Date?
    private var pendingHistoryUserID: String?
    private var stopping: Task<Void, Never>?
    private var language: PartnerLanguage = .english
    private var audible = true
    private var glassesID: UUID?
    var isRunning: Bool { phase == .choosingOutput || phase == .preparing || phase == .active || phase == .reconnecting || phase == .stopping }
    /// True once the run has opened the microphones and glasses capture. iOS keeps that audio
    /// going in the background but does not let the app start recording there, so a run that is
    /// still preparing, choosing its output or rebuilding ends when TANOCI leaves the screen.
    var maintainsBackground: Bool {
        guard let session, phase != .stopping else { return false }
        // #408: leaving the app while the start notices play used to end interpretation. Once the phone audio is
        // running, the rest of the start (AI connection, glasses microphone, notices) carries on in the background.
        return session.phase == .active || (session.phase == .preparing && session.audioStarted)
    }
    var hasPendingConversation: Bool { !pendingHistoryTurns.isEmpty }

    init(activities: ActivityCoordinator, configuration: VoiceConfiguration = .read(),
         currentGlasses: @escaping @MainActor () -> NearbyGlasses?,
         makeCapture: @escaping @MainActor () -> GlassesTranslationCapture,
         waitForConversationAudio: @escaping @MainActor () async -> Void = {}) {
        self.activities = activities; self.configuration = configuration
        self.currentGlasses = currentGlasses; self.makeCapture = makeCapture
        self.waitForConversationAudio = waitForConversationAudio
        selectHistoryAccount(Auth.auth().currentUser?.uid)
        historyAuthListener = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            Task { @MainActor [weak self] in self?.selectHistoryAccount(user?.uid) }
        }
        // "종료" on the Live Activity (#408).
        activityStopObserver = NotificationCenter.default.addObserver(forName: .stopTranslation, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.endFromLiveActivity() }
        }
    }
    /// The same end as the app's 통역 종료 button: finish the last sentence when the run is healthy, then save it.
    private func endFromLiveActivity() {
        guard isRunning, phase != .stopping, stopping == nil else { return }
        let drain = phase == .active && !audioRecovering
        // Finishing the last sentence can take several seconds; close the activity now so the tap shows its effect.
        TranslationLiveActivity.shared.finish()
        Task {
            await stop(drain: drain)
            if hasPendingConversation { await saveEndedConversation() }
        }
    }
    private func selectHistoryAccount(_ userID: String?) {
        guard historyUserID != userID else { return }
        historyGeneration = UUID()
        historyUserID = userID
        history = TranslationHistoryStore.load(userID: userID)
        historyError = nil
        historyLoading = userID != nil
        pendingHistoryTurns = []
        pendingHistoryStartedAt = nil
        pendingHistoryUserID = nil
        guard let userID else { return }
        let generation = historyGeneration
        Task {
            do {
                let remote = try await TranslationHistoryCloud.load(userID: userID)
                guard Auth.auth().currentUser?.uid == userID,
                      historyUserID == userID, historyGeneration == generation else {
                    if historyUserID == userID { historyLoading = false }
                    return
                }
                let legacyIDs = TranslationHistoryStore.legacyRecordIDs()
                let createdAt = Auth.auth().currentUser?.metadata.creationDate
                let misplaced = remote.filter { record in
                    legacyIDs.contains(record.id) &&
                    (record.startedAt.map { started in createdAt.map { started < $0 } ?? false } ?? false)
                }
                for record in misplaced {
                    guard historyUserID == userID, historyGeneration == generation else { return }
                    try await TranslationHistoryCloud.delete(record.id, userID: userID)
                }
                let misplacedIDs = Set(misplaced.map(\.id))
                let ownedRemote = remote.filter { !misplacedIDs.contains($0.id) }
                historyLoading = false
                let local = Dictionary(uniqueKeysWithValues: history.map { ($0.id, $0) })
                let remoteIDs = Set(ownedRemote.map(\.id))
                let missing = history.filter { !remoteIDs.contains($0.id) }
                history = (ownedRemote.map { local[$0.id] ?? $0 } + missing)
                    .sorted { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
            try await historyWriter.save(history, userID: userID)
            for record in missing {
                guard historyUserID == userID, historyGeneration == generation else { return }
                try await TranslationHistoryCloud.save(record, userID: userID)
            }
            } catch {
                if historyUserID == userID {
                    historyLoading = false
                    historyError = "통역 기록을 불러오지 못했어요. 네트워크를 확인해 주세요."
                }
            }
        }
    }
    /// #377: the AI conversation may still be letting go of the audio (or its standby took it back) when
    /// interpretation starts from a notification: ask it to step aside again and retry for about 6 seconds
    /// instead of failing with "AI 대화에서 오디오를 사용 중이에요".
    private func acquireRoute(ticket: UUID) async throws -> ActivityLease {
        for attempt in 0..<20 {
            do { return try activities.acquire(.translation, resources: [.microphone, .speaker, .glassesMedia]) }
            catch ActivityFailure.busy(.conversation) where attempt < 19 {
                #if DEBUG
                NSLog("[Translation] audio still held by the AI conversation, retry %ld", attempt + 1)
                #endif
                await waitForConversationAudio()
                try await Task.sleep(nanoseconds: 300_000_000)
                guard generation == ticket, phase == .preparing else { throw CancellationError() }
            }
        }
        throw ActivityFailure.busy(.conversation)
    }
    func begin(language: PartnerLanguage, audible: Bool) {
        guard !isRunning, stopping == nil else { return }
        if session != nil || routeLease != nil || routeActive || routeObserver != nil || starting != nil {
            // A previous failed run may have reached its terminal UI state
            // before its audio reservation was retired. Clean it before retrying.
            phase = .stopping
            Task { [weak self] in
                guard let self else { return }
                await self.stop(drain: false)
                self.begin(language: language, audible: audible)
            }
            return
        }
        guard let version = configuration.approvedBrokerVersion, version >= 2_026_100_212 else { failBeforeStart(VoiceFailure.configuration.message); return }
        guard let glasses = currentGlasses() else { failBeforeStart("먼저 안경을 연결해 주세요."); return }
        glassesID = glasses.id
        self.language = language; self.audible = audible; message = nil
        pendingHistoryTurns = []; pendingHistoryStartedAt = Date()
        pendingHistoryUserID = historyUserID
        generation = UUID(); session = nil; turns = []; wearerHeard = ""; partnerHeard = ""
        wearerDraft = ""; partnerDraft = ""; activeDirection = nil
        wearerConnecting = false; partnerConnecting = false; audioRecovering = false
        phase = .preparing
        runCount += 1
        message = "이전 오디오 연결을 정리하고 있어요."
        #if DEBUG
        timingStartedAt = ProcessInfo.processInfo.systemUptime
        NSLog("[TranslationTiming] interpretation start requested: %@", language.providerCode)
        #endif
        let ticket = generation
        // On-device Korean recognition keeps nearby Korean out of the partner translation.
        // Interpretation starts without waiting; the listener begins once permission is granted.
        Task { await TranslationPhoneKoreanListener.requestAuthorizationIfNeeded() }
        starting = Task { @MainActor [weak self] in
            guard let self else { return }
            // A conversation can still own the shared lease while its audio
            // adapter completes asynchronous teardown after leaving the tab.
            await self.waitForConversationAudio()
            guard self.generation == ticket, self.phase == .preparing else { return }
            do {
                self.routeLease = try await self.acquireRoute(ticket: ticket)
                let audio = AVAudioSession.sharedInstance()
                // Output selection has no microphone tap, recording, broker or socket.
                try audio.setCategory(.playback, mode: .default)
                try audio.setActive(true); self.routeActive = true
                self.installRouteObserver(audio: audio, ticket: ticket)
                let saved = self.preferredOutputUID(for: glasses.id)
                let savedReady: Bool
                if let saved { savedReady = await self.waitForSavedOutput(saved, ticket: ticket) }
                else { savedReady = false }
                guard self.generation == ticket, self.phase == .preparing else { return }
                if let saved, savedReady {
                    self.currentOutputName = audio.currentRoute.outputs.first?.portName
                    #if DEBUG
                    NSLog("[TranslationTiming] saved glasses output ready (+%lldms)", Int64((ProcessInfo.processInfo.systemUptime - self.timingStartedAt) * 1_000))
                    #endif
                    await self.startTranslation(outputUID: saved, ticket: ticket)
                } else {
                    self.phase = .choosingOutput
                    #if DEBUG
                    NSLog("[TranslationTiming] waiting for the user to pick the glasses output")
                    #endif
                    self.message = nil
                    self.refreshOutput()
                }
            } catch {
                await self.releaseOutputSelection()
                guard self.generation == ticket else { return }
                if let failure = error as? ActivityFailure, case .busy(let owner) = failure {
                    self.failBeforeStart("\(owner.title)에서 오디오를 사용 중이에요. 먼저 종료해 주세요.")
                } else {
                    self.failBeforeStart("안경 소리 출력을 준비하지 못했어요.")
                }
            }
            self.starting = nil
        }
    }
    func refreshOutput() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let port = outputs.count == 1 ? outputs.first : nil
        currentOutputName = port?.portName
        guard phase == .choosingOutput else { return }
        confirmation.observe(glassesID: currentGlasses()?.id, outputUID: port?.uid,
            name: port?.portName ?? "", a2dp: port?.portType == .bluetoothA2DP)
        candidate = confirmation.candidate
        // The only Bluetooth output carries the connected glasses' own name: start without
        // asking. A different name still waits for the user to confirm it.
        // #432 이어폰 모드: 안경(M08)이 아닌 블루투스 출력(에어팟 등)이면 확인 없이 시작한다.
        let earphone = EarphoneOutputPreference.isEnabled()
        if let candidate, let glasses = currentGlasses(), candidate.glassesID == glasses.id,
           earphone ? EarphoneOutputPreference.isEarphoneName(candidate.name) : Self.sameDeviceName(candidate.name, glasses.name) {
            let id = candidate.id
            Task { @MainActor [weak self] in self?.confirmOutput(id) }
        }
    }
    nonisolated static func sameDeviceName(_ output: String, _ glasses: String) -> Bool {
        let a = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let b = glasses.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !a.isEmpty && a == b
    }
    func confirmOutput(_ displayed: UUID) {
        guard phase == .choosingOutput else { return }
        guard currentGlasses()?.id == glassesID else {
            message = "안경 연결이 바뀌었어요. 안경을 다시 연결한 뒤 통역을 시작해 주세요."
            Task { await stop(drain: false) }
            return
        }
        refreshOutput()
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard outputs.count == 1, outputs.first?.portType == .bluetoothA2DP else {
            confirmation.clear(); candidate = nil; return
        }
        guard confirmation.confirm(displayed),
              let uid = confirmation.consume(glassesID: currentGlasses()?.id,
                  currentOutputUID: AVAudioSession.sharedInstance().currentRoute.outputs.first?.uid) else {
            message = "소리 출력이 바뀌었어요. 현재 기기를 다시 확인해 주세요."; return
        }
        UserDefaults.standard.set(uid, forKey: outputPreferenceKey(for: glassesID))
        currentOutputName = candidate?.name
        phase = .preparing; message = nil
        let ticket = generation
        starting = Task { @MainActor [weak self] in
            await self?.startTranslation(outputUID: uid, ticket: ticket)
        }
    }
    func setWearer(_ enabled: Bool) {
        guard phase != .preparing, phase != .stopping else { return }
        wearerEnabled = enabled; session?.setWearerEnabled(enabled)
    }
    func setAudible(_ value: Bool) { audible = value; session?.setAudible(value) }
    func clear() { session?.clearHistory(); turns = []; wearerHeard = ""; partnerHeard = ""; wearerDraft = ""; partnerDraft = ""; activeDirection = nil }
    func connectionChanged() {
        if phase == .choosingOutput { refreshOutput() }
        if phase == .choosingOutput, currentGlasses()?.id != glassesID {
            message = "안경 연결이 바뀌었어요. 안경을 다시 연결한 뒤 통역을 시작해 주세요."
            Task { await stop(drain: false) }
            return
        }
        if isRunning, currentGlasses()?.id == glassesID { glassesGraceTask?.cancel(); glassesGraceTask = nil }
        // #408: while the phone is locked the glasses link often drops for a moment and comes back. The session reopens
        // the glasses microphone on its own; only end interpretation if the same glasses are not back within the grace.
        if isRunning, currentGlasses() == nil {
            guard glassesGraceTask == nil else { return }
            let run = runCount
            glassesGraceTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(AppModel.glassesReconnectGrace * 1_000_000_000)) } catch { return }
                guard let self else { return }
                self.glassesGraceTask = nil
                guard self.runCount == run, self.isRunning, self.currentGlasses()?.id != self.glassesID else { return }
                SupportRing.shared.record(.translation, "event=45 ok=false")
                self.endForGlassesChange()
            }
            return
        }
        if isRunning, currentGlasses()?.id != glassesID { endForGlassesChange() }
    }
    private func endForGlassesChange() {
        glassesGraceTask?.cancel(); glassesGraceTask = nil
        // In the background nobody sees this screen, so end it like any other background stop: with a notice.
        if UIApplication.shared.applicationState == .background { endInBackground("안경 연결이 바뀌어 통역을 멈췄어요."); return }
        message = "안경 연결이 바뀌어 통역을 멈췄어요."; Task { await stop(drain: false) }
    }
    func stop(drain: Bool) async {
        if let stopping {
            if !drain { await session?.stop(drain: false) }
            await stopping.value
            return
        }
        guard isRunning || session != nil || routeLease != nil || routeActive || routeObserver != nil || starting != nil else { return }
        generation = UUID() // Retire every callback from the previous attempt before cleanup.
        let cancelingHandoff = session == nil && routeLease == nil && !routeActive && routeObserver == nil && starting != nil
        phase = .stopping
        // Publish the single cleanup barrier before the first suspension so a
        // second tap cannot start a competing teardown or a new audio session.
        let task = Task<Void, Never> { @MainActor [self] in
            await releaseOutputSelection(releaseLease: false)
            if cancelingHandoff { starting?.cancel() }
            await starting?.value; starting = nil
            let current = session
            if let current { await current.stop(drain: drain && !cancelingHandoff) }
            // Stop retires callbacks before draining. Read the final snapshot directly.
            if let current { captureHistoryTurns(current.turns, discarded: current.discardedTurnIDs) }
            if let routeLease { activities.release(routeLease); self.routeLease = nil }
            if session === current { session = nil }
            wearerConnecting = false; partnerConnecting = false; audioRecovering = false
            wearerDraft = ""; partnerDraft = ""; wearerHeard = ""; partnerHeard = ""
            refreshOutput()
            if phase == .stopping { phase = .idle }
            if cancelingHandoff { message = nil }
        }
        stopping = task
        await task.value
        stopping = nil
    }
    /// #409: waits until a stop already under way (leaving the screen) has handed the glasses microphone back,
    /// at most about five seconds, so the glasses video can start right after interpretation.
    func awaitStopped() async {
        for _ in 0..<25 {
            guard stopping != nil || phase == .stopping else { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
    func finishForExit() async {
        await stop(drain: false)
        clear()
        message = nil
        phase = .idle
        await saveEndedConversation()
    }
    /// Called after a run has ended.
    func saveEndedConversation() async {
        guard let startedAt = pendingHistoryStartedAt else { return }
        pendingHistoryStartedAt = nil
        let ownerID = pendingHistoryUserID
        pendingHistoryUserID = nil
        guard let ownerID, ownerID == historyUserID else { pendingHistoryTurns = []; return }
        guard !pendingHistoryTurns.isEmpty else { return }
        let record = TranslationHistoryRecord(id: UUID(), startedAt: startedAt, endedAt: Date(),
            turns: pendingHistoryTurns, partnerLanguage: language.providerCode)
        history.append(record)
        pendingHistoryTurns = []
        do {
            try await historyWriter.save(history, userID: ownerID)
            try await TranslationHistoryCloud.save(record, userID: ownerID)
        } catch {
            if historyUserID == ownerID {
                historyError = "통역 기록을 저장하지 못했어요. 네트워크와 저장 공간을 확인해 주세요."
            }
        }
    }
    func deleteHistory(_ record: TranslationHistoryRecord) async -> Bool {
        guard let userID = historyUserID, Auth.auth().currentUser?.uid == userID else { return false }
        historyGeneration = UUID()
        let previous = history
        history.removeAll { $0.id == record.id }
        do {
            try await historyWriter.save(history, userID: userID)
            try await TranslationHistoryCloud.delete(record.id, userID: userID)
            guard historyUserID == userID else { return false }
            historyGeneration = UUID()
            return true
        } catch {
            if historyUserID == userID {
                history = previous
                try? await historyWriter.save(previous, userID: userID)
                historyError = "대화를 삭제하지 못했어요. 다시 시도해 주세요."
            }
            return false
        }
    }
    func clearHistoryError() { historyError = nil }
    private func update(_ current: LiveTranslationRun) {
        turns = current.turns; wearerHeard = current.wearerHeard; partnerHeard = current.partnerHeard
        wearerDraft = current.wearerDraft; partnerDraft = current.partnerDraft; activeDirection = current.activeDirection
        captureHistoryTurns(current.turns, discarded: current.discardedTurnIDs)
        wearerEnabled = current.wearerEnabled; wearerConnecting = current.wearerConnecting
        partnerConnecting = current.partnerConnecting
        audioRecovering = current.audioRecovering
        refreshLiveActivity()
        if let failure = current.failure {
            if failure == .timeout {
                switch current.failureOrigin {
                case .connection:
                    message = "AI 번역 서버 연결 응답이 늦어요. 네트워크를 확인한 뒤 다시 시작해 주세요."
                case .glassesCapture:
                    message = "안경 마이크가 제한 시간 안에 응답하지 않았어요. 안경 연결을 확인해 주세요."
                case .glassesCaptureControl:
                    message = "안경 오디오 종료 응답을 받지 못했어요. 안경 연결을 다시 확인한 뒤 시도해 주세요."
                case .glassesCaptureStopQuiet:
                    message = "안경 오디오 종료 후에도 입력이 계속 들어와 통역을 시작하지 못했어요. 다른 안경 오디오 기능을 종료한 뒤 다시 시도해 주세요."
                case .glassesCaptureStart:
                    message = "안경 마이크 시작 응답을 받지 못했어요. 안경 연결을 다시 확인한 뒤 시도해 주세요."
                case .glassesCaptureInput:
                    message = "안경 마이크 시작은 확인했지만 음성 데이터가 도착하지 않았어요. 안경 연결과 마이크 상태를 확인해 주세요."
                case .audioRoute:
                    message = "안경 오디오 경로 준비 시간이 초과됐어요. 출력 기기를 다시 확인해 주세요."
                case .inputClock:
                    message = "마이크 입력이 들어오지 않아 통역을 멈췄어요. 마이크 연결을 확인해 주세요."
                case .output:
                    message = "안경 스피커 출력 응답이 늦어요. 오디오 연결을 확인해 주세요."
                case nil:
                    message = failure.message
                }
            } else {
                message = failure.message
            }
        }
        switch current.phase {
        case .idle: break
        case .preparing: if phase != .stopping { phase = .preparing }
        case .active:
            if phase != .stopping {
                if phase == .reconnecting || phase == .preparing { message = nil }
                phase = current.startupAnnouncementFinished ? .active : .preparing
            }
        case .reconnecting:
            if phase != .stopping {
                phase = .reconnecting; message = "오디오 연결을 다시 준비하고 있어요. 연결되면 통역을 계속합니다."
                if UIApplication.shared.applicationState == .background { endInBackground("백그라운드에서 오디오 연결이 끊겨 통역을 멈췄어요.") }
            }
        case .stopping: phase = .stopping
        case .closed: phase = current.failure == nil ? .idle : .failed
        }
    }
    private func captureHistoryTurns(_ latestTurns: [RoutedTranslationTurn], discarded: Set<String> = []) {
        guard pendingHistoryStartedAt != nil else { return }
        // A partner translation shown in part and then judged nearby Korean is not saved either.
        if !discarded.isEmpty { pendingHistoryTurns.removeAll { discarded.contains($0.id) } }
        for turn in latestTurns {
            guard !turn.translatedText.isEmpty else { continue }
            if let index = pendingHistoryTurns.firstIndex(where: { $0.id == turn.id }) {
                pendingHistoryTurns[index] = TranslationHistoryTurn(turn, previousAudio: pendingHistoryTurns[index].audioPCM)
            } else {
                pendingHistoryTurns.append(TranslationHistoryTurn(turn))
            }
        }
    }
    private func startTranslation(outputUID: String, ticket: UUID) async {
        guard generation == ticket, let glassesID else { return }
        let code = language.providerCode; let guide = language.partnerGuide; let start = language.partnerStart; let installation = installationID()
        let selectionLease = routeLease
        // One per run, shared by rebuilt sessions: Korean heard nearby by the phone microphone.
        let ambient = TranslationAmbientSpeechFilter()
        let next = LiveTranslationRun(initialTurns: [], initiallyWearerEnabled: wearerEnabled, reservedLease: selectionLease,
            factory: { [makeCapture, activities, configuration, weak self] wearer, consumption, reservedLease in
                let audio = TranslationAudioSession()
                audio.phoneKoreanListener = TranslationPhoneKoreanListener(filter: ambient)
                let notices = TranslationStartupNotices(load: { notice in
                    switch notice {
                    case .preparing: return try await TranslationNoticeSpeechCache.speech("휴대폰 안내가 끝나면 통역이 시작돼요.")
                    case .partnerGuide: return try await TranslationNoticeSpeechCache.speech(guide, language: code)
                    case .ready: return try await TranslationNoticeSpeechCache.speech("통역을 시작합니다.")
                    case .partnerStart: return try await TranslationNoticeSpeechCache.speech(start, language: code)
                    }
                },
                    makeSpeaker: { try audio.makeSpeaker(route: .glasses) },
                    makePhoneSpeaker: { try audio.makeSpeaker(route: .phone) }, consumption: consumption)
                return try LiveTranslationSession(partnerLanguage: code, installationID: installation,
                    initiallyWearerEnabled: wearer, audio: audio, glasses: makeCapture(), makeGlasses: { makeCapture() },
                    activities: activities,
                    reservedLease: reservedLease,
                    connectionFactory: { [configuration, weak self] in
                        let socket = LiveTranslationSocket(configuration: configuration, ambient: ambient)
                        socket.onSpeechTrouble = { [weak self] trouble in self?.speechTrouble(trouble) }
                        return socket
                    },
                    startupNotices: notices, ambient: ambient)
            })
        session = next
        next.onChange = { [weak self, weak next] in
            guard let self, let next, generation == ticket, session === next else { return }; update(next)
        }
        next.onWarning = { [weak self] warning in
            guard let self, generation == ticket else { return }
            message = TranslationWarningPresentation.applying(warning, to: message)
        }
        await releaseOutputSelection(releaseLease: false, keepRouteObserver: true)
        guard generation == ticket, session === next, phase == .preparing else {
            await next.stop(drain: false)
            return
        }
        #if DEBUG
        NSLog("[TranslationTiming] starting interpretation run (+%lldms since request)", Int64((ProcessInfo.processInfo.systemUptime - timingStartedAt) * 1_000))
        #endif
        next.begin(glassesOutputUID: outputUID, audible: audible)
    }
    private func installRouteObserver(audio: AVAudioSession, ticket: UUID) {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: audio, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == ticket else { return }
                self.refreshOutput()
            }
        }
    }
    private func outputPreferenceKey(for glassesID: UUID?) -> String {
        // #432: 이어폰 모드에서 고른 출력은 따로 저장해 안경 스피커 저장 값을 덮어쓰지 않는다.
        "tanosi.translation.output.\(EarphoneOutputPreference.isEnabled() ? "earphone." : "")\(glassesID?.uuidString.lowercased() ?? "default")"
    }
    private func preferredOutputUID(for glassesID: UUID) -> String? {
        guard let value = UserDefaults.standard.string(forKey: outputPreferenceKey(for: glassesID)),
              !value.isEmpty, value.utf8.count <= 1_024 else { return nil }
        return value
    }
    private func currentRouteMatches(_ uid: String) -> Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return outputs.count == 1 && outputs[0].portType == .bluetoothA2DP && outputs[0].uid == uid
    }
    private func waitForSavedOutput(_ uid: String, ticket: UUID) async -> Bool {
        for _ in 0..<20 {
            guard generation == ticket, !Task.isCancelled else { return false }
            if currentRouteMatches(uid) { return true }
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return false }
        }
        return currentRouteMatches(uid)
    }
    private func releaseOutputSelection(releaseLease: Bool = true, keepRouteObserver: Bool = false) async {
        if !keepRouteObserver {
            if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
            routeObserver = nil
        }
        confirmation.clear(); candidate = nil
        var deactivationError: Error?
        for attempt in 0..<30 where routeActive {
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                routeActive = false
            } catch {
                deactivationError = error
                if attempt == 29 { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        if let deactivationError, routeActive {
            // Selection owns no microphone or player. The translation start
            // reconfigures the same shared session before opening either input.
            NSLog("Translation output selection deactivation failed: %@", String(describing: deactivationError))
            routeActive = false
        }
        refreshOutput()
        if releaseLease, let routeLease { activities.release(routeLease); self.routeLease = nil }
    }
    private func failBeforeStart(_ text: String) { phase = .failed; message = text }
    private func refreshLiveActivity() {
        guard isRunning, phase != .stopping else { return }
        let reconnecting = phase == .reconnecting || audioRecovering || partnerConnecting
        let status = phase == .preparing ? "통역 준비 중" : reconnecting ? "다시 연결하는 중" : "통역 중"
        TranslationLiveActivity.shared.show(.init(
            lines: TranslationLiveActivity.koreanLines(turns: turns, wearerHeard: wearerHeard, partnerDraft: partnerDraft,
                                                       activeDirection: activeDirection),
            status: status, reconnecting: reconnecting))
    }
    private static let speechTroubleText = "번역 음성을 만들지 못하고 있어요. 자막은 계속 표시돼요."
    /// #408: sentence speech keeps failing while captions go on, which looked like the glasses had stopped.
    private func speechTrouble(_ trouble: Bool) {
        if trouble {
            if isRunning, message == nil { message = Self.speechTroubleText }
        } else if message == Self.speechTroubleText { message = nil }
    }
    /// iOS does not let the app start recording in the background, so a run that has to rebuild its
    /// session there cannot recover. End it instead of retrying, hand the audio back and tell the user.
    private func endInBackground(_ text: String) {
        guard !endingInBackground else { return }
        endingInBackground = true
        let run = runCount
        let minutes = session?.runMilliseconds ?? 0
        NSLog("[Translation] ending interpretation in the background after %.1f min: %@", Double(minutes) / 60_000, text)
        SupportRing.shared.record(.translation, "event=43 foreground=false sinceStartMs=\(minutes)")
        Task { [weak self] in
            guard let self else { return }
            // A run started after this was scheduled is not the one that failed.
            guard self.runCount == run else { self.endingInBackground = false; return }
            await self.stop(drain: false)
            self.endingInBackground = false
            guard self.runCount == run, !self.isRunning else { return }
            self.phase = .failed; self.message = text
            TranslationBackgroundNotice.postEnded(text)
        }
    }
    private func installationID() -> String {
        let key = "tanosi.ai-installation.v1"
        if let value = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: value), id.uuidString.lowercased() == value { return value }
        let value = UUID().uuidString.lowercased(); UserDefaults.standard.set(value, forKey: key); return value
    }
}


private enum TranslationHistoryStore {
    private static var root: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }
    private static func url(userID: String?) -> URL? {
        guard let userID, let root else { return nil }
        return AccountDataDirectory.isolatedURL(for: userID, root: root)
            .appendingPathComponent("translation-session-history.plist")
    }
    static func legacyRecordIDs() -> Set<UUID> {
        guard let root,
              let data = try? Data(contentsOf: root.appendingPathComponent("translation-session-history.plist")),
              let records = try? PropertyListDecoder().decode([TranslationHistoryRecord].self, from: data)
        else { return [] }
        return Set(records.map(\.id))
    }
    @MainActor static func load(userID: String?) -> [TranslationHistoryRecord] {
        guard let url = url(userID: userID) else { return [] }
        if let data = try? Data(contentsOf: url),
           let records = try? PropertyListDecoder().decode([TranslationHistoryRecord].self, from: data) {
            return records
        }
        return []
    }
    static func save(_ records: [TranslationHistoryRecord], userID: String) throws {
        guard let url = url(userID: userID) else { throw CocoaError(.fileNoSuchFile) }
        let data = try PropertyListEncoder().encode(records)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
private actor TranslationHistoryWriter {
    func save(_ records: [TranslationHistoryRecord], userID: String) throws {
        try TranslationHistoryStore.save(records, userID: userID)
    }
}

@MainActor private enum TranslationHistoryCloud {
    private static func context(userID: String, id: String) -> Data {
        Data("TANOSI-FIREBASE-LIBRARY-V1|\(userID)|translationHistory|\(id)".utf8)
    }
    private static func collection(_ userID: String) -> CollectionReference {
        Firestore.firestore().collection("users").document(userID).collection("translationHistory")
    }
    static func load(userID: String) async throws -> [TranslationHistoryRecord] {
        guard Auth.auth().currentUser?.uid == userID else { throw TranslationHistoryCloudError.unauthenticated }
        let userDocument = Firestore.firestore().collection("users").document(userID)
        let key = try await FirebaseLibrarySync.encryptionKey(uid: userID, userDocument: userDocument)
        let query = collection(userID).order(by: FieldPath.documentID()).limit(to: 100)
        var cursor: DocumentSnapshot?
        var records: [TranslationHistoryRecord] = []
        while true {
            let page = try await (cursor.map { query.start(afterDocument: $0) } ?? query).getDocuments()
            for document in page.documents {
                guard let payload = document.data()["payload"] as? Data else { throw TranslationHistoryCloudError.invalidRecord }
                let data = try FirebasePayloadCipher.open(payload, key: key,
                    authenticating: context(userID: userID, id: document.documentID))
                records.append(try PropertyListDecoder().decode(TranslationHistoryRecord.self, from: data))
            }
            guard page.documents.count == 100 else { return records }
            cursor = page.documents.last
        }
    }
    static func save(_ record: TranslationHistoryRecord, userID: String) async throws {
        guard Auth.auth().currentUser?.uid == userID else { throw TranslationHistoryCloudError.unauthenticated }
        let cloudTurns = record.turns.map {
            TranslationHistoryTurn(id: $0.id, fromWearer: $0.fromWearer,
                sourceText: $0.sourceText, translatedText: $0.translatedText, audioPCM: nil)
        }
        let cloudRecord = TranslationHistoryRecord(id: record.id, startedAt: record.startedAt,
            endedAt: record.endedAt, turns: cloudTurns, partnerLanguage: record.partnerLanguage)
        let id = record.id.uuidString.lowercased()
        let userDocument = Firestore.firestore().collection("users").document(userID)
        let key = try await FirebaseLibrarySync.encryptionKey(uid: userID, userDocument: userDocument)
        let payload = try FirebasePayloadCipher.seal(try PropertyListEncoder().encode(cloudRecord), key: key,
            authenticating: context(userID: userID, id: id))
        guard payload.count <= 900_000 else { throw TranslationHistoryCloudError.tooLarge }
        try await collection(userID).document(id).setData([
            "payload": payload, "createdAt": record.startedAt ?? Date(),
            "updatedAt": FieldValue.serverTimestamp(), "schemaVersion": 1
        ])
    }
    static func delete(_ id: UUID, userID: String) async throws {
        guard Auth.auth().currentUser?.uid == userID else { throw TranslationHistoryCloudError.unauthenticated }
        try await collection(userID).document(id.uuidString.lowercased()).delete()
    }
    private enum TranslationHistoryCloudError: Error { case unauthenticated, invalidRecord, tooLarge }
}

/// #408: the app's "한국어" panel as a Live Activity, so interpretation stays visible on the Lock Screen and in the
/// Dynamic Island: the partner's speech translated into Korean on the left, the wearer's own Korean on the right.
/// Updates are grouped to at most one a second, like the meeting recording's.
@MainActor final class TranslationLiveActivity {
    static let shared = TranslationLiveActivity()

    typealias State = TranslationActivityAttributes.ContentState
    private var activity: Activity<TranslationActivityAttributes>?
    private var shown: State?
    private var pending: State?
    private var flush: Task<Void, Never>?
    private var lastSentAt = Date.distantPast
    /// Every recent sentence, and how many of the newest are skipped by ▲ (0: the newest is at the bottom).
    private var allLines: [TranslationActivityAttributes.Line] = []
    private var back = 0
    private var latest = State(lines: [], status: "통역 준비 중")
    private var scrollObserver: NSObjectProtocol?
    private static let visibleCount = 4
    /// Keeps the activity data under iOS's 4 KB limit. Only the start of a very long sentence is dropped, and that
    /// part is already out of view at the top of the activity, so no "…" is shown.
    private static let maximumLineLength = 240

    private init() {
        // An activity left by a previous launch no longer follows any interpretation. Read the list now: the first
        // use is a begin, and its own new activity must not be ended with them.
        let leftovers = Activity<TranslationActivityAttributes>.activities
        Task { for leftover in leftovers { await leftover.end(nil, dismissalPolicy: .immediate) } }
        // ▲▼ on the activity (#408). The intent runs in the app and posts this.
        scrollObserver = NotificationCenter.default.addObserver(forName: .scrollTranslationActivity, object: nil, queue: .main) { note in
            let up = note.userInfo?["up"] as? Bool ?? true
            Task { @MainActor in TranslationLiveActivity.shared.scroll(up: up) }
        }
    }

    /// Interpretation starts from a tap in the app, so iOS lets the activity start here.
    func begin(language: String) {
        let previous = activity
        activity = nil; shown = nil; pending = nil; flush?.cancel(); flush = nil
        allLines = []; back = 0
        Task { await previous?.end(nil, dismissalPolicy: .immediate) }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = State(lines: [], status: "통역 준비 중")
        do {
            activity = try Activity.request(attributes: TranslationActivityAttributes(partnerLanguage: language, startedAt: .now),
                                            content: ActivityContent(state: state, staleDate: nil), pushType: nil)
            shown = state; lastSentAt = .now
        } catch {
            NSLog("[Translation] #408 live activity request failed: %@", String(describing: error))
        }
    }

    /// `state.lines` holds every recent sentence; the activity shows a window of four of them.
    func show(_ state: State) {
        guard activity != nil else { return }
        // A new sentence brings the window back to the newest.
        // The list is capped, so when full a new sentence shows as the oldest one dropping off the front.
        if state.lines.count != allLines.count || state.lines.first != allLines.first { back = 0 }
        allLines = state.lines; latest = state
        send(windowed(), immediately: false)
    }

    func scroll(up: Bool) {
        guard activity != nil else { return }
        let limit = max(0, allLines.count - Self.visibleCount)
        let next = up ? min(limit, back + 1) : max(0, back - 1)
        guard next != back else { return }
        back = next
        send(windowed(), immediately: true)
    }

    private func windowed() -> State {
        back = min(back, max(0, allLines.count - Self.visibleCount))
        let end = allLines.count - back
        var state = latest
        state.lines = Array(allLines[max(0, end - Self.visibleCount)..<end])
        state.canScrollUp = end > Self.visibleCount
        state.canScrollDown = back > 0
        return state
    }

    private func send(_ state: State, immediately: Bool) {
        if immediately, let activity {
            // A tap should answer at once, not wait for the one-second grouping.
            flush?.cancel(); flush = nil; pending = nil
            guard state != shown else { return }
            shown = state; lastSentAt = .now
            Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
            return
        }
        pending = state
        guard flush == nil else { return }
        let wait = max(0, 1 - Date().timeIntervalSince(lastSentAt))
        flush = Task { @MainActor [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled, let self else { return }
            self.flush = nil
            guard let activity = self.activity, let next = self.pending else { return }
            self.pending = nil
            guard next != self.shown else { return }
            self.shown = next; self.lastSentAt = .now
            await activity.update(ActivityContent(state: next, staleDate: nil))
        }
    }

    func finish() {
        flush?.cancel(); flush = nil; pending = nil; shown = nil; allLines = []; back = 0
        let finished = activity; activity = nil
        Task { await finished?.end(nil, dismissalPolicy: .immediate) }
    }

    /// The same Korean the app's "한국어" panel shows: the partner's turns as their Korean translation, the wearer's
    /// turns as what they said, then the sentences still being spoken. The newest twenty, oldest first.
    static func koreanLines(turns: [RoutedTranslationTurn], wearerHeard: String, partnerDraft: String,
                            activeDirection: Bool?) -> [TranslationActivityAttributes.Line] {
        // The same rules as the app's "한국어" panel (TranslationDisplayLines), so a sentence is never shown twice:
        // a finished turn and the draft that is still holding its text used to appear together for a moment.
        func key(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber }.lowercased() }
        var lines: [TranslationActivityAttributes.Line] = []
        for turn in turns.suffix(24) {
            let text = (turn.fromWearer ? turn.sourceText : turn.translatedText).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let last = lines.last, last.wearer == turn.fromWearer, key(last.text) == key(text) { continue }
            lines.append(.init(text: text, wearer: turn.fromWearer))
        }
        // The wearer's own words appear once, at their latest place.
        var seenWearer = Set<String>()
        lines = Array(lines.reversed().filter { !$0.wearer || seenWearer.insert(key($0.text)).inserted }.reversed())
        func addDraft(_ raw: String, wearer: Bool) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines), draft = key(text)
            guard !draft.isEmpty else { return }
            // Already shown as a finished sentence, or the start/end of one the wearer is still saying.
            if lines.contains(where: { line in
                guard line.wearer == wearer else { return false }
                let shown = key(line.text)
                return shown == draft || (wearer && (shown.hasPrefix(draft) || draft.hasPrefix(shown)))
            }) { return }
            lines.append(.init(text: text, wearer: wearer))
        }
        // Whoever is speaking now goes last.
        if activeDirection == true { addDraft(partnerDraft, wearer: false); addDraft(wearerHeard, wearer: true) }
        else { addDraft(wearerHeard, wearer: true); addDraft(partnerDraft, wearer: false) }
        return lines.suffix(20).map { line in
            guard line.text.count > maximumLineLength else { return line }
            return .init(text: String(line.text.suffix(maximumLineLength)), wearer: line.wearer)
        }
    }

}
