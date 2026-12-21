import AVFoundation
import Foundation
import Combine
import MediaPlayer
import UIKit
import ActivityKit
import FirebaseFunctions
import TanosiCore

struct VoiceLine: Identifiable {
    let id: String
    let user: Bool
    var text: String
    var photoJPEG: Data? = nil
    let createdAt = Date()
}
enum LiveVoicePhase { case idle, preparing, active, reconnecting, failed }

@MainActor final class LiveVoiceConversation: ObservableObject {
    var onQuickAction: (@MainActor (ConversationQuickAction, Bool) -> Bool)?
    var onAlbumShare: (@MainActor (ConversationAlbumShareIntent) -> Bool)?
    var onAlbumFind: (@MainActor (String) -> Bool)?
var onAlbumCreate: (@MainActor (ConversationAlbumCreation) -> Bool)?
    /// The glasses manual's voice commands (#337). Runs the command and returns what to tell the user, or nil when the
    /// app cannot run it now (the words then go to the model as usual).
    var onVoiceCommand: (@MainActor (ConversationVoiceCommand) -> (ok: Bool, message: String)?)?
    /// "계속 대화" (true, default) or "한 번씩만" (false): in one-turn mode a spoken answer ends the turn and TANOCI goes
    /// back to waiting for the wake word.
    var followUpEnabled: @MainActor () -> Bool = { true }
    /// A spoken answer ended in one-turn mode: wait for the wake word once playback and tools are done.
    private var oneTurnEndPending = false
    /// One-turn mode: end the turn once the tool result being read out has finished.
    private var oneTurnAfterReceipt = false
    /// Why the wake word registration screen should open now (one-turn mode needs "타노시" to be called again).
    /// The conversation screen shows the registration sheet while this is set and clears it when the sheet closes.
    @Published var wakeRegistrationReason: String?
    /// The one-turn notice ("호출어가 없어 대화를 이어 갈게요") was shown in this conversation.
    private var oneTurnNoticeShown = false
    /// 음성 대화 중 볼륨 감시 (#397). 볼륨 버튼은 백그라운드·잠금에서도 이 값으로 들어온다.
    private var volumeObservation: NSKeyValueObservation?
    /// "소리가 작아요"를 알린 뒤 아직 볼륨이 다시 올라가지 않았는지. 낮아질 때마다 반복해 울리지 않게 한다.
    private var lowVolumeNotified = false
private var awaitingAlbumCreation = false
    /// Lock Screen / Dynamic Island status of this conversation (#383). The map conversation sets its own title.
    var liveActivityTitle = "음성 대화"
    private var voiceActivity: VoiceLiveActivity { .shared }
    private var voiceActivityPoll: Task<Void, Never>?
    /// The last "thinking / searching / checking mail" shown and when it was last seen (#383).
    private var voiceActivityWorking: (status: VoiceConversationActivityAttributes.Status, at: Date)?
private var pendingMacroAnswers = 0
    @Published private(set) var phase: LiveVoicePhase = .idle {
        didSet {
            guard oldValue != phase else {return}
            syncBackgroundLocation()
            syncVoiceActivity()
            syncVolumeWatch()
            if phase == .active { activeSince = ProcessInfo.processInfo.systemUptime }
            syncPhysicalMediaKeys()
            let codes:[LiveVoicePhase] = [.idle,.preparing,.active,.reconnecting,.failed]
            SupportRing.shared.record(.conversation,"event=3 code=\((codes.firstIndex(of:phase) ?? 0)+1) ok=\(phase != .failed)")
        }
    }
    /// #393: 마지막으로 대화를 끝낸 실패 종류. 화면은 문구가 아니라 이것으로 오류 창/안내 창을 고른다.
    @Published private(set) var lastFailure: VoiceFailure?
    /// #393: 채팅 화면이 보이는 상태에서 마이크로 시작한 대화다. 전화·다른 앱 소리·안경 연결 같은 주변 소리
    /// 환경이 바뀌어 음성이 멈추면 대화를 끝내지 않고 같은 대화를 글 대화로 이어 간다. 대화 화면이 시작 직전에 정한다.
    var continuesAsTextOnAudioChange = false
    /// 글 대화로 이어 갈 때 대화 화면에 잠깐 보여 주는 안내. 화면이 보여 준 뒤 지운다.
    @Published var audioPausedNotice: String?
    @Published private(set) var lines: [VoiceLine] = []
    @Published private(set) var searchSources: [MainSearchSource] = []
    @Published private(set) var nearbyLocationState: MainLocationState?
    @Published private(set) var preparingNearbyLocation = false
    @Published private(set) var message = "iPhone 마이크로 대화할 수 있어요."
    @Published private(set) var choosingOutput = false
    @Published private(set) var outputCandidate: ConversationOutputCandidate?
    @Published private(set) var canChoosePhoneOutput = false
    @Published private(set) var textInput = false
    @Published private(set) var speakTextReplies = false
    @Published private(set) var textPending = false
    @Published private(set) var isThinking = false
    @Published private(set) var isSearching = false
    @Published private(set) var isCheckingGmail = false
    @Published private(set) var confirmedUserLineID: String?
    @Published private(set) var isListening = false
    @Published private(set) var wakingFromStandby = false
    @Published private(set) var enteringWakeStandby = false { didSet { syncBackgroundLocation(); syncVoiceActivity() } }
    @Published private(set) var wakeState: PersonalWakeStandby.State = .idle {
        didSet {
            syncBackgroundLocation()
            wakeListeningSince = wakeState == .listening ? (wakeListeningSince ?? Date()) : nil
            syncVoiceActivity()
        }
    }
    /// 호출어 대기가 마이크를 연 시각 (#366). 막 연 직후의 펌웨어 신호를 버튼으로 오해하지 않게 한다.
    private var wakeListeningSince: Date?
    /// #397: 음성 대화가 켜지면 볼륨을 바로 한 번 보고(인사 전에), 대화가 끝날 때까지 볼륨 변화를 지켜본다.
    /// 볼륨이 25% 이하로 내려가면 "소리가 작아요" 알림을 띄우고, 다시 올라가면 그 알림을 지운다.
    private func syncVolumeWatch() {
        let on = isRunning && !textInput
        if on, volumeObservation == nil {
            lowVolumeNotified = false
            let session = AVAudioSession.sharedInstance()
            volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] session, _ in
                let volume = session.outputVolume
                Task { @MainActor [weak self] in self?.checkConversationVolume(volume) }
            }
            checkConversationVolume(session.outputVolume)
        } else if !on, let observation = volumeObservation {
            observation.invalidate(); volumeObservation = nil
            lowVolumeNotified = false
        }
    }
    private func checkConversationVolume(_ volume: Float) {
        guard isRunning, !textInput else { return }
        if volume <= ConversationVolumeNotice.threshold {
            guard !lowVolumeNotified else { return }
            lowVolumeNotified = true
            #if DEBUG
            NSLog("[TanosiVoice] #397 low volume notice volume=%.2f background=%d", volume, inBackground ? 1 : 0)
            #endif
            ConversationVolumeNotice.postIfLow(volume)
        } else if lowVolumeNotified {
            lowVolumeNotified = false
            ConversationVolumeNotice.clear()
        }
    }
    /// #377: the phone's position stays readable in the background while the conversation or its standby is on.
    private func syncBackgroundLocation() {
        let on = isRunning || enteringWakeStandby || wakeState == .listening || wakeState == .preparing
        ConversationBackgroundLocation.shared.update(owner: self, active: on)
    }
    var wakeStandbyVisible: Bool {
        if case .listening = wakeState { return true }
        return enteringWakeStandby
    }
    var wakeRegistered: Bool { wakeStandby?.registered == true }
    private var typedVoiceTurn = false
    @Published private(set) var backgroundVoiceOwner: UUID?
    @Published private(set) var backgroundControlsUnavailable = false
    var onBackgroundOwnerChange: (@MainActor (UUID?) -> Void)?
    private var inBackground = false, backgroundVoiceEligible = false
    var isInBackground: Bool { inBackground }
    /// 안경 사진 가져오기(파일 모드)가 안경 마이크를 막고 있으면 멈추게 한다 (#365). TanosiApp이 연결.
    var yieldGlassesMedia: (@MainActor () async -> Void)?
    /// #377: a glasses photo/video import is in progress (TanosiApp connects it).
    var glassesMediaBusy: (@MainActor () -> Bool)?
    /// 대기모드로 들어가기 직전 (#365): 대화 중에 찍어 둔 안경 사진을 먼저 가져온다. 끝날 때까지 기다린 뒤 호출어 대기를 연다.
    var importGlassesMediaBeforeStandby: (@MainActor () async -> Void)?
    /// 대화나 호출어 대기가 안경 마이크를 쓰는 중인지.
    var usesGlassesMicrophone: Bool { (isRunning && !textInput) || wakeState == .listening || wakeState == .preparing }
    /// 음성 대화가 안경 마이크를 쓰는 중인지 (#365 리뷰). 호출어 대기는 빼서, 대기만 켜져 있을 때 사진 알림이 늦어지지 않게 한다.
    var conversationUsesGlassesMicrophone: Bool { isRunning && !textInput }
    /// 호출어 대기를 연 대화 기록 ID (#365). 사진·영상을 가져오느라 잠시 멈춘 대기를 다시 열 때 쓴다.
    private var standbySessionID: UUID?
    private var wakePausedForMedia: UUID?
    /// 사진·영상 가져오기가 안경 미디어를 써야 해서 호출어 대기를 잠시 멈춘다 (#365). 멈췄으면 true.
    func pauseWakeStandbyForMedia(notice: String = "사진을 가져온 뒤 호출어 대기를 다시 켤게요.") async -> Bool {
        guard !isRunning, wakeState == .listening || wakeState == .preparing, let sessionID = standbySessionID else { return false }
        wakePausedForMedia = sessionID; wakeResumeToken = UUID()
        #if DEBUG
        NSLog("[TanosiVoice] wake standby paused for glasses media")
        #endif
        wakeStandby?.cancel()
        // 가져오는 동안에도 대기모드로 보이게 한다 (#365). 끝나면 아래에서 다시 연다.
        enteringWakeStandby = true
        message = notice
        await wakeStandby?.awaitStopped()
        return true
    }
    /// #377: a photo import needs the glasses' microphone: a glasses voice conversation ends for it (standby after).
    func pauseConversationForMedia() async -> Bool {
        guard isRunning, !textInput, audio.fromGlasses else { return false }
        markResumeAfterFeature()
        stop()
        await awaitStoppedAudio()
        return true
    }
    /// 가져오기가 끝나면 멈췄던 호출어 대기를 다시 연다. 그 사이 대화가 시작됐으면 건드리지 않는다.
    /// 안경이 파일 모드에서 막 돌아온 직후에는 연결·마이크 시작이 실패할 수 있어 2초 간격으로 최대 8번 다시 시도한다 (#365).
    func resumeWakeStandbyAfterMedia() async {
        guard let sessionID = wakePausedForMedia, let token = wakeResumeToken else { return }
        wakePausedForMedia = nil
        for attempt in 1...8 {
            // 사용자가 멈췄거나 대화가 시작됐으면 다시 열지 않는다.
            guard !isRunning, wakeResumeToken == token else { return }
            enteringWakeStandby = true
            if wakeState != .idle { wakeStandby?.cancel(); await wakeStandby?.awaitStopped() }
            #if DEBUG
            NSLog("[TanosiVoice] wake standby resuming after glasses media attempt=%ld", attempt)
            #endif
            await wakeStandby?.beginListening(sessionID: sessionID)
            // 시작은 비동기로 이어지므로 잠시 기다려 대기가 실제로 열렸는지 본다.
            for _ in 0..<20 where wakeState == .preparing { try? await Task.sleep(for: .milliseconds(250)) }
            if wakeState == .listening { wakeResumeToken = nil; return }
            try? await Task.sleep(for: .seconds(2))
        }
        if !isRunning, wakeState != .listening, wakeResumeToken == token { enteringWakeStandby = false }
        if wakeResumeToken == token { wakeResumeToken = nil }
    }
    private var wakeResumeToken: UUID?
    /// 대화를 시작하거나 사용자가 멈출 때마다 바뀐다. 백그라운드 재시도가 멈춘 요청을 다시 시작하지 않게 한다 (#365 리뷰).
    private(set) var startRequestID = UUID()
    var maintainsBackgroundVoice: Bool {
        guard !textInput, !choosingOutput else { return false }
        // 마이크 버튼을 누르고 "연결 중"일 때 바로 백그라운드로 가도 끊지 않고 이어서 연결한다 (#365).
        if phase == .preparing { return backgroundVoiceEligible }
        return backgroundVoiceOwner == generation && (phase == .active || phase == .reconnecting)
    }
    var textReady: Bool { phase == .active && machine.ready && !machine.turnInProgress && buttonOwner == nil }
    @Published private(set) var audioRouteLabel = "iPhone 음성 대화"
    var isRunning: Bool { phase == .preparing || phase == .active || phase == .reconnecting }
    var currentSessionID: UUID? { conversationMemory?.sessionID }
    /// #377: the conversation ended to open a screen it asked for (interpretation, camera, …). Coming back to the
    /// conversation screen restarts it in the same mode (voice or text) instead of needing the button again.
    private var resumeAfterFeature: (typed: Bool, at: Date)?
    private var resumeSessionID: UUID?
    private let inputLink: @MainActor () -> MainConversationInputLink
    /// #377: interpretation (or another audio feature) that took over from the conversation has ended: with a
    /// registered wake word on the glasses, go back to wake-word standby right away (no screen visit needed).
    /// Otherwise the conversation restarts when its screen is shown again.
    func resumeStandbyAfterFeature() async {
        // #377 device test: the conversation may already have ended before interpretation started, so the
        // standby comes back whenever the wake word is registered and the glasses are connected.
        // Only when the conversation or its standby handed over to the feature (a plain visit to navigation
        // or the camera never turns standby on by itself).
        guard let value = resumeAfterFeature, !value.typed, Date().timeIntervalSince(value.at) < 1_800,
              !isRunning, !enteringWakeStandby,
              wakeState != .listening, wakeState != .preparing,
              wakeStandby?.registered == true, case .glasses = inputLink() else { return }
        let sessionID = resumeSessionID ?? currentSessionID ?? standbySessionID ?? UUID()
        resumeAfterFeature = nil
        await awaitStoppedAudio()
        guard !isRunning, wakeState != .listening, wakeState != .preparing else { return }
        // #377: a photo import from the glasses (Wi-Fi join, transfer) finishes first; taking the glasses back now
        // cancelled it at 0%. Up to 3 minutes; the import turns standby back on itself if it paused it.
        for _ in 0..<900 where glassesMediaBusy?() == true { try? await Task.sleep(nanoseconds: 200_000_000) }
        guard glassesMediaBusy?() != true else { return }
        await yieldGlassesMedia?()
        guard !isRunning, wakeState != .listening, wakeState != .preparing else { return }
        standbySessionID = sessionID
        message = "호출어 대기를 다시 켰어요."
        await wakeStandby?.beginListening(sessionID: sessionID)
    }
    /// 백그라운드에서 호출어·안경 버튼으로 시작한 대화가 준비 중에 실패하면 호출어 대기를 다시 연다 (#366).
    /// 그대로 두면 대기가 꺼져서 잠금 상태에서는 다시 부를 방법이 없다.
    private func reopenWakeStandbyAfterFailedStart(sessionID: UUID?) async {
        guard wakeStandby?.registered == true, case .glasses = inputLink() else { return }
        let ticket = generation
        await awaitStoppedAudio()
        guard generation == ticket, !isRunning, wakeState != .listening, wakeState != .preparing else { return }
        let id = sessionID ?? standbySessionID ?? currentSessionID ?? UUID()
        standbySessionID = id
        #if DEBUG
        NSLog("[TanosiVoice] wake standby reopened after failed background start")
        #endif
        message = "호출어 대기를 다시 켰어요."
        await wakeStandby?.beginListening(sessionID: id)
    }
    /// #366: 대화 중에 길 안내가 시작되면 대화를 끝내고 바로 호출어 대기로 넘긴다. 길 안내 음성은 스피커만,
    /// 호출어 대기는 안경 마이크만 써서 함께 돈다. 안내를 뒤로가기나 종료 버튼으로 끝내도 대기는 그대로 유지된다.
    /// 이미 대기 중이면 건드리지 않는다. 호출어가 없거나 안경이 아니면 예전처럼 대화만 끝낸다.
    func handOverToStandbyForNavigation() {
        guard isRunning || wakeStandbyVisible || wakeState == .listening || wakeState == .preparing else { return }
        markResumeAfterFeature()
        guard isRunning else { return }
        let sessionID = currentSessionID ?? standbySessionID ?? UUID()
        guard wakeStandby?.registered == true, case .glasses = inputLink() else { stop(); return }
        stop()
        enteringWakeStandby = true
        message = "길 안내 중에는 호출어 대기로 기다릴게요."
        let ticket = generation
        #if DEBUG
        NSLog("[TanosiVoice] conversation handed over to wake standby for navigation")
        #endif
        Task { [weak self] in
            guard let self else { return }
            await self.awaitStoppedAudio()
            guard self.generation == ticket, !self.isRunning else { return }
            await self.yieldGlassesMedia?()
            guard self.generation == ticket, !self.isRunning, self.wakeState != .listening, self.wakeState != .preparing else { return }
            self.standbySessionID = sessionID
            await self.wakeStandby?.beginListening(sessionID: sessionID)
            if self.generation == ticket, self.wakeState != .listening, self.wakeState != .preparing { self.enteringWakeStandby = false }
        }
    }
    /// The quick actions ("사진 찍어줘", "통역 켜줘") leave the conversation the same way.
    /// `force`: the feature was opened from the conversation's own notification, even if the conversation has ended.
    func markResumeAfterFeature(force: Bool = false) {
        guard force || isRunning || wakeStandbyVisible || wakeState == .listening || wakeState == .preparing else { return }
        resumeAfterFeature = (force && !isRunning ? false : textInput, Date())
        resumeSessionID = currentSessionID ?? standbySessionID ?? resumeSessionID
    }
    /// The mode to restart in (true = text), once, if the screen handoff was in the last 30 minutes.
    func takeResumeAfterFeature() -> Bool? {
        defer { resumeAfterFeature = nil }
        guard let value = resumeAfterFeature, Date().timeIntervalSince(value.at) < 1_800 else { return nil }
        return value.typed
    }

    func restoreHistory(from records: [LibraryRecord]) {
        searchSources = []
        lines = records
            .filter {
                $0.kind == .aiConversation &&
                !$0.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !$0.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            .suffix(25)
            .flatMap { record in
                var restored: [VoiceLine] = []
                if !record.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    restored.append(VoiceLine(id: record.id.uuidString + "-user", user: true, text: record.transcript, photoJPEG: record.conversationPhotoJPEG))
                }
                if !record.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    restored.append(VoiceLine(id: record.id.uuidString + "-assistant", user: false, text: record.summary))
                }
                return restored
            }
    }
    func forgetDeletedSession(_ id: UUID) { conversationMemory?.forgetSession(id) }
    func clearVisibleHistory() {
        lines = []
        searchSources = []
    }
    /// Returns true when no answer is still being saved.
    @discardableResult func awaitSavedHistory() async -> Bool {
        flushCompletedHistory()
        for _ in 0..<100 {
            guard (conversationMemory?.pendingWrites ?? 0) > 0 else { return true }
            do { try await Task.sleep(nanoseconds: 10_000_000) } catch { return false }
        }
        return (conversationMemory?.pendingWrites ?? 0) == 0
    }
    func flushCompletedHistory() {
        conversationMemory?.poll(playbackBusy: false)
    }
    private let audio: ConversationAudioRouter
    private var wakeStandby: PersonalWakeStandby?
    private var standbyTransition: Task<Void, Never>?
    private lazy var searchProgress=ConversationSearchProgress(audio:audio,gate:{[weak self] ownPlayback in
        guard let self else{return .init(owner:.init(session:"",turn:""),active:false)}
        return .init(owner:self.searchProgressOwner,active:self.phase == .active && !self.personalizationPreview(),
            voiceEnabled:!self.textInput || self.speakTextReplies,
            audioBusy:self.machine.userSpeaking || self.navigationHeld || self.walkingAudio.busy || self.choosingOutput || self.receiptPlayback != nil,
            answerPlaying:self.audio.isPlaying && !ownPlayback)
    })
    /// 진행 안내를 시작한 차례 (#365). 도구를 실행하는 동안 서버 차례 값이 비면 안내 주인이 바뀐 것으로 보여 안내가 멈췄다.
    private var progressTurnID = ""
    private var searchProgressOwner:MainSearchProgressPolicy.Owner {.init(session:generation.uuidString,turn:machine.currentTurnItemID ?? progressTurnID)}
    private var captureWork: Task<Void,Never>?
    private static let translationSpeechPreRollBytes = 48_000
    // shortcut: cap each utterance at 60 seconds; use rolling capture for longer turns.
    private static let translationSpeechMaximumPCMBytes = 1_920_000
    private var speechPreRoll = Data()
    /// 호출어 뒤 명령 음성을 보조 전사 캡처가 시작될 때까지 자르지 않고 보관하는지 (#365).
    private var speechPreRollHeld = false
    private var speechCaptureItemID: String?
    private var speechCapture = Data()
    private var speechCaptureExceeded = false
    private var translationSpeechPending = Set<String>()
    private var translationSpeechFallback: [String:String] = [:]
    private var translationSpeechResults: [String:String] = [:]
    private var translationSpeechInputReceived = Set<String>()
    private var handledVoiceTranscripts = Set<String>()
    private var translationSpeechWork: [String:Task<Void,Never>] = [:]
    private var translationSpeechStarts: [String:Task<Bool,Never>] = [:]
    private var translationSpeechSockets: [String:LiveTranslationSocket] = [:]
    private var translationSpeechSegments: [String:[(id:String,text:String)]] = [:]
    private var translationSpeechSentBytes: [String:Int] = [:]
private var playbackWork: Task<Void,Never>?
private var replySpeechWork: Task<Void,Never>?
private var replySpeechSyntheses: [UUID: Task<Data, Error>] = [:]
private var replySpeechChunker = SpeechSentenceChunker()
private var playbackQueue: [Data] = []
private var playbackQueueBytes = 0
private var playbackEpoch = UUID()
    private var captureRefreshPending = false
    private var listeningSince: Double = 0
    /// Last moment the AI was still answering (thinking, a tool, a search or speaking). The quiet countdown for
    /// standby/end starts after it, so an answer's own time is not counted as the user's silence.
    private var answerBusyAt: Double = 0
    private var lastListeningDiagnosticAt: Double = 0
    private var lastForwardedPCMAt: Double = 0
    private var captureRecheckAfter: Int64 = 0
    private var glassesInputAfter: Double = 0
    private let nearbyLocation = PhoneCurrentLocation()
    private var nearbyPermissionWork: Task<Void,Never>?
    private let broker: AIAccessBroker
    private let activities: ActivityCoordinator
    private let walkingAudio: WalkingAudioGate
    private let baseToolExecutor: (any ConversationToolExecuting)?
    private var toolExecutor: (any ConversationToolExecuting)?
    private let personalization: HermesConversationSession?
    private let personalizationPreview: @MainActor () -> Bool
    private let personalizedTools: (@MainActor (MainPersonalizationTools) throws -> any ConversationToolExecuting)?
    private let featureTools: MainFeatureTools?
    /// #377: songs asked for in the conversation play once the answer ends and the conversation lets go.
    private let musicTools: MainMusicTools?
    private let communicationActions: MainCommunicationActions?
    private let communicationPending: @MainActor () -> Bool
    private let weatherConversation: WeatherConversationContext?
    private let searchConversation: MainPublicSearchConversation?
    private let conversationMemory: ConversationMemory?
    private let userProfile: @MainActor () -> String
    private let awaitPhysicalDialogueExit: @MainActor () async -> Bool
    let communicationUI: PhoneCommunicationUI
    let deviceConfirmation: DeviceConfirmationModel
    private var toolWork: Task<Void, Never>?
    private var screenWork: Task<Void, Never>?
    private var receiptPlayback: Task<Void, Never>?
    private var navigationHeld = false
    private var cleanup: Task<Void, Never>?
    private var quietWindow = ConversationCueQuietWindow(startedAt: 0)
    private var lease: ActivityLease?
    private var machine = OmniProtocol()
    /// Claude answers instead of Qwen while the server has the brain on (#377); Qwen still hears the user.
    private var claudeBrain: ClaudeRealtimeBrain? { didSet { ClaudeBrainMode.set(self, active: claudeBrain != nil); if claudeBrain == nil { dictation.stop() } } }
    private let dictation = ConversationKoreanDictation()
    /// The conversation screen leaves navigation to Claude's tools instead of starting its own (#377).
    var usesClaudeBrain: Bool { claudeBrain != nil }
    /// With Claude, failed tool results go back to Claude instead of being read out as they are (#377).
    private var machineToolConfiguration: OmniToolConfiguration? {
        claudeBrain == nil ? toolExecutor?.configuration : toolExecutor?.configuration.forClaudeBrain()
    }
    private var outbound = VoiceSendQueue(limit: 2_000_000, messageLimit: 1_024)
    private var generation = UUID()
    private var transport = UUID()
    private var buttonOwner: UUID?
    private var buttonPrepared = false, buttonSending = false
    private var buttonUpload: ConversationButtonUpload?
    private var buttonWork: Task<Void,Never>?, buttonRetirement: Task<Void,Never>?
    private var announceStartup = false
    private var standbyNoticePCM: Task<Data, Error>?
    private var startupGreetingPCM: Task<Data, Error>?
    private var physicalGreetingPlayback: Task<Bool, Never>?
    /// 이번 대화를 안경 물리 버튼으로 시작했는지 (#366). 화면은 텍스트 대화 그대로 두고, 마이크 시작 재시도에 쓴다.
    @Published private(set) var startedFromPhysicalButton = false
    private var startupGreetingFailed = false
    /// 버튼으로 시작할 때 서버 연결과 함께 미리 여는 안경 스피커 (#366).
    private var outputWarmup: Task<Void, Never>?
    /// #366 진단: 물리 버튼 대화의 단계별 시각. DEBUG 콘솔에서 `#366`으로 찾는다.
    private var physicalTraceStart: Double?
    /// 말로 대기모드를 요청한 문장 (#366). 서버 전사와 휴대폰 전사가 같은 문장으로 두 번 올 수 있다.
    private var standbyRequestItems: Set<String> = []
    private var physicalTraceSeen: Set<String> = []
    private func physicalTrace(_ stage: String, once: Bool = false) {
        #if DEBUG
        guard let start = physicalTraceStart else { return }
        if once { guard physicalTraceSeen.insert(stage).inserted else { return } }
        NSLog("[TanosiVoice] #366 +%.2fs %@", ProcessInfo.processInfo.systemUptime - start, stage)
        #endif
    }
    /// "타노시 + 명령"에서 호출어 뒤에 이어 말한 명령 소리 (#365).
    private var wakeCommandPCM: Data?
    /// 연결 경로 변경(안경 Wi-Fi 전환 등)으로 끊긴 AI 연결을 다시 붙인 횟수. 대화마다 새로 센다.
    private var networkRecoveries = 0, networkRecoveryPending = false
    private var awaitingRecoveredSpeech = false
    private var transportHasSentAudio = false
    private var transportAudioInFlight = false
    private var liveness = ConversationLiveness()
    private var inputWatch: ConversationInputWatchdog?
    private var supervisor: Task<Void, Never>?
    private var heartbeat: WebSocketHeartbeat?
    private var startup: Task<Void, Never>?
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var connectionDeadline: Int64?
    private var socket: URLSessionWebSocketTask?
    private var session: URLSession?

    init(activities: ActivityCoordinator, walkingAudio: WalkingAudioGate, configuration: VoiceConfiguration = .read(), tools: (any ConversationToolExecuting)? = nil, featureTools: MainFeatureTools? = nil, musicTools: MainMusicTools? = nil, deviceConfirmation: DeviceConfirmationModel? = nil,
         communicationActions: MainCommunicationActions? = nil, communicationUI: PhoneCommunicationUI? = nil,
         communicationPending: @escaping @MainActor () -> Bool = { false }, weatherConversation: WeatherConversationContext? = nil,
         searchConversation: MainPublicSearchConversation? = nil, personalization: HermesConversationSession? = nil, conversationMemory: ConversationMemory? = nil,
         userProfile: @escaping @MainActor () -> String = { "" },
         personalizationPreview: @escaping @MainActor () -> Bool = { false },
         audioLink: @escaping @MainActor () -> MainConversationInputLink = { .phone },
         audioLinkHeld: (@MainActor () -> MainConversationInputLink)? = nil,
         makeGlassesInput: (@MainActor () -> MainConversationGlassesInput)? = nil,
         canResumeGlassesInput: @escaping @MainActor () -> Bool = { true },
         awaitPhysicalDialogueExit: @escaping @MainActor () async -> Bool = { true },
         personalizedTools: (@MainActor (MainPersonalizationTools) throws -> any ConversationToolExecuting)? = nil) {
        self.activities = activities; self.walkingAudio = walkingAudio
        audio = ConversationAudioRouter(link:audioLink,linkHeld:audioLinkHeld,makeInput:makeGlassesInput,canResume:canResumeGlassesInput)
        inputLink = audioLink
        broker = AIAccessBroker(configuration: configuration)
        baseToolExecutor = tools; toolExecutor = nil; machine = OmniProtocol()
        self.personalization = personalization; self.personalizationPreview = personalizationPreview; self.personalizedTools = personalizedTools
        self.featureTools = featureTools
        self.musicTools = musicTools
        self.deviceConfirmation = deviceConfirmation ?? DeviceConfirmationModel()
        self.communicationActions = communicationActions
        self.communicationPending = communicationPending
        self.weatherConversation = weatherConversation
        self.searchConversation = searchConversation
        self.conversationMemory = conversationMemory
        self.userProfile = userProfile
        self.awaitPhysicalDialogueExit = awaitPhysicalDialogueExit
        self.communicationUI = communicationUI ?? PhoneCommunicationUI()
        self.communicationUI.onMessageResult = { [weak self] result in
            guard let self, !self.isRunning else { return }; self.message = result.message
        }
        audio.onChange = { [weak self] in
            guard let self else { return }
            self.choosingOutput = self.audio.choosingOutput
            self.outputCandidate = self.audio.candidate
            self.canChoosePhoneOutput = self.audio.canChoosePhoneOutput
            self.audioRouteLabel = self.textInput ? "텍스트 채팅" : self.audio.routeLabel
            if self.inBackground, self.backgroundVoiceOwner != nil, self.choosingOutput {
                self.terminate(failure: .audioUnavailable)
                // 백그라운드에서는 출력 선택 창을 띄울 수 없다. 대화는 끝내도 호출어 대기는 다시 연다 (#366).
                Task { await self.reopenWakeStandbyAfterFailedStart(sessionID: nil) }
                return
            }
            if self.choosingOutput { self.message = "안경으로 소리를 보낼 기기를 선택해 주세요." }
        }
        personalization?.onInvalidated = { [weak self] in self?.stopForPersonalizationChange() }
        if let makeGlassesInput {
            let standby = PersonalWakeStandby(activities: activities, link: audioLink, makeInput: makeGlassesInput)
            standby.onChange = { [weak self] state in
                self?.wakeState = state
                switch state {
                case .listening:
                    _ = Self.closingNoticePCM()
                    self?.enteringWakeStandby = false
                    self?.message = "호출어 대기 중 · 안경에 타노시라고 말해 주세요."
                case .completed: self?.message = "호출어 등록을 완료했어요."
                case .failed(let reason):
                    self?.enteringWakeStandby = false
                    self?.wakingFromStandby = false
                    self?.message = reason
                default: break
                }
            }
            standby.onWakeDetected = { [weak self] in
                // 백그라운드 대기모드에서도 "타노시" 호출을 받는다 (#365).
                guard let self, !self.isRunning else { return }
                self.wakingFromStandby = true
                self.message = "호출어를 확인했어요."
            }
            standby.onWake = { [weak self] sessionID, readyPrompt, command in
                guard let self, !self.isRunning else {
                    readyPrompt.cancel(); return
                }
                if command != nil { readyPrompt.cancel() }
                self.start(buttonOwner: nil, continuingSessionID: sessionID,
                           wakingFromStandby: true, wakePromptPCM: command == nil ? readyPrompt : nil,
                           wakeCommandPCM: command)
            }
            wakeStandby = standby
        }
    }
    func start(freshConversation: Bool = false, continuingSessionID: UUID? = nil) {
        start(buttonOwner:nil, freshConversation:freshConversation, continuingSessionID:continuingSessionID)
    }
    func startFromPhysicalButton(continuingSessionID: UUID?) {
        startRequestID = UUID()
        start(buttonOwner:nil, continuingSessionID:continuingSessionID, physicalButton:true)
    }
    func startTextChat(speakReplies: Bool = true, freshConversation: Bool = false, continuingSessionID: UUID? = nil) {
        start(buttonOwner:nil,typed:true,speakReplies:speakReplies,freshConversation:freshConversation,
              continuingSessionID:continuingSessionID)
    }
    func switchInputMode(typed: Bool,speakReplies: Bool = true, continuingSessionID: UUID? = nil) async {
        let restart = isRunning
        terminate(failure:nil); let ticket = generation
        await cleanup?.value; await buttonRetirement?.value
        while navigationHeld, generation == ticket, !Task.isCancelled {
            do { try await Task.sleep(nanoseconds:20_000_000) } catch { return }
        }
        await cleanup?.value
        guard restart, generation == ticket, !Task.isCancelled else { return }
        start(buttonOwner:nil,typed:typed,speakReplies:speakReplies,continuingSessionID:continuingSessionID)
    }
    @discardableResult func setTextReplyAudio(_ enabled: Bool) -> Bool {
        guard textInput, isRunning, !textPending, !machine.turnInProgress,
              !navigationHeld, !walkingAudio.busy, cleanup == nil else { return false }
        if enabled == speakTextReplies { return true }
        if enabled {
            guard audio.currentGlassesOutputUID != nil else { return false }
            do { lease = try activities.acquire(.conversation,resources:[.speaker]) } catch { return false }
        } else {
            // TTS is an optional output lane. A deactivation retry must not
            // tear down a healthy text transport.
            if audio.stopTextOutput() { releaseAudioLease() } else { retireAudio() }
        }
        speakTextReplies = enabled
        return true
    }
    @discardableResult func submitText(_ value: String) -> Bool {
        guard textReady, !textPending, !machine.turnInProgress,
              !navigationHeld, !walkingAudio.busy, checkPersonalizationConsent(), let socket else { return false }
        guard ConversationTextInput.normalize(value) != nil else { return false }
        if let command = ConversationVoiceCommand.detect(value), let reply = onVoiceCommand?(command)?.message {
            updateLine(id: generation.uuidString + "-user-quick-" + UUID().uuidString, user: true, text: value)
            recordMacroAnswer(value, answer: reply)
            if command == .followUpOff, wakeStandby != nil, wakeStandby?.registered != true {
                wakeRegistrationReason = "한 번씩만 모드에서는 대답 후 '타노시'라고 불러야 다시 대화해요. 안경 마이크로 호출어를 등록해 주세요."
            }
            return true
        }
if handleAlbumCreation(value) {
updateLine(id: generation.uuidString + "-user-quick-" + UUID().uuidString, user: true, text: value)
return true
}
        if let albumName = ConversationAlbumFindIntent.detect(value), onAlbumFind?(albumName) == true {
            updateLine(id: generation.uuidString + "-user-quick-" + UUID().uuidString, user: true, text: value)
            recordAlbumFind(albumName, utterance: value)
            return true
        }
        if let intent = ConversationAlbumShareIntent.detect(value), onAlbumShare?(intent) == true {
            updateLine(id: generation.uuidString + "-user-quick-" + UUID().uuidString, user: true, text: value)
            recordAlbumShare(intent, utterance: value)
            return true
        }
        // #377: with Claude the request goes to Claude (photo at once, interpretation in the spoken language),
        // not to the confirmation sheet of the quick actions.
        if claudeBrain == nil, let action = ConversationQuickAction.detect(value), onQuickAction?(action, true) == true {
            updateLine(id: generation.uuidString + "-user-quick-" + UUID().uuidString, user: true, text: value)
            recordQuickAction(action, utterance: value, typed: true)
            return true
        }
        // A new user turn takes priority over optional reply playback. Let users
        // compose during TTS, then retire the old audio when they actually send.
        receiptPlayback?.cancel(); receiptPlayback = nil
        stopQueuedPlayback()
        if audio.isPlaying { audio.interruptOutput() }
        do {
            machine.communicationPending = communicationPending()
            machine.searchPriorUserTurns = searchConversation?.guardPriorUserTurns ?? []
            machine.cityWeatherFollowup = weatherConversation?.cityFollowupAvailable ?? false
            let actions = try machine.submitText(value,itemID:"typed-"+UUID().uuidString.lowercased())
            let messages = actions.compactMap { if case .send(let value) = $0 { return value }; return nil }
            try outbound.appendBatch(messages)
            typedVoiceTurn = !textInput
            searchProgress.reset(); isSearching = false; isCheckingGmail = false
            featureTools?.cancelPending(); deviceConfirmation.controller.cancelSession()
            textPending = true; searchSources = []
            isThinking = true
            for action in actions {
                liveness.observe(action,now:WalkingClock.milliseconds)
                if case .inputText(let id,let text) = action {
                    let lineID = transport.uuidString+"-user-"+id
                    updateLine(id:lineID,user:true,text:text)
                    confirmedUserLineID = lineID
                }
            }
            weatherConversation?.receive(actions,from:machine,playbackBusy:false)
            searchConversation?.receive(from:machine)
            conversationMemory?.receive(actions,from:machine,playbackBusy:false,communicationPending:communicationPending())
            message = "더 좋은 답변을 준비하고 있어요."
            startWriter(socket:socket,ticket:generation)
            return true
        } catch { terminate(failure:.network); return false }
    }
    private func start(
        buttonOwner: UUID?,
        typed: Bool = false,
        speakReplies: Bool = false,
        freshConversation: Bool = false,
        continuingSessionID: UUID? = nil,
        wakingFromStandby: Bool = false,
        wakePromptPCM: Task<Data, Error>? = nil,
        wakeCommandPCM: Data? = nil,
        physicalButton: Bool = false
    ) {
        // 안경 물리 버튼과 호출어("타노시") 시작은 백그라운드에서도 허용한다 (#365).
        guard !inBackground || physicalButton || wakingFromStandby else { return }
        guard !isRunning else { return }
        if typed || physicalButton || wakingFromStandby || buttonOwner != nil { continuesAsTextOnAudioChange = false }
        guard !preparingNearbyLocation else { message = "위치 확인이 끝나면 대화를 시작해 주세요."; return }
        guard !communicationUI.busy else { message = "전화·문자 화면의 처리가 끝나면 다시 시작해 주세요."; return }
        guard !navigationHeld, cleanup == nil, buttonRetirement == nil else {
            message = "이전 음성이 끝나면 다시 시작해 주세요."; return
        }
        guard let version = broker.configuration.approvedBrokerVersion, version >= 2_026_100_212 else {
            terminate(failure: .configuration); return
        }
        wakeStandby?.cancel()
        terminate(failure: nil)
        _ = Self.closingNoticePCM()
        searchSources = []
        guard cleanup == nil else { return }
        do { if !typed || speakReplies { lease = try activities.acquire(.conversation, resources: typed ? [.speaker] : [.microphone, .speaker]) } }
        catch ActivityFailure.busy(let owner) {
            terminate(failure: .busy)
            message = "\(owner.title)에서 오디오를 사용 중이에요. 해당 기능을 종료한 뒤 다시 시작해 주세요."
            // #366: 길 안내 음성이 나오는 순간 "타노시"를 부르면 스피커가 겹친다. 대기가 꺼진 채로 남지 않게 다시 연다.
            if wakingFromStandby { Task { await self.reopenWakeStandbyAfterFailedStart(sessionID: continuingSessionID) } }
            return
        }
        catch { terminate(failure: .busy); return }
        // Freeze preview once, before any permission/restore suspension. Android
        // previews never declare tools or read persistent conversation/profile.
        let preview = !typed && buttonOwner == nil && personalizationPreview()
        backgroundVoiceEligible = !typed && !preview && buttonOwner == nil
        textInput = typed; speakTextReplies = typed && speakReplies && audio.currentGlassesOutputUID != nil; textPending = false; typedVoiceTurn = false
        if typed { audioRouteLabel = "텍스트 채팅" }
        self.buttonOwner = buttonOwner; buttonPrepared = false
        lastForwardedPCMAt = 0
        self.wakingFromStandby = wakingFromStandby
        networkRecoveries = 0; networkRecoveryPending = false
        self.wakeCommandPCM = wakingFromStandby ? wakeCommandPCM : nil
        announceStartup = !typed && !preview && buttonOwner == nil && !wakingFromStandby
        startupGreetingFailed = false
        if buttonOwner != nil { awaitingRecoveredSpeech = true }
        let ticket = generation
        quietWindow = ConversationCueQuietWindow(startedAt: WalkingClock.seconds)
        liveness = ConversationLiveness()
        startedFromPhysicalButton = physicalButton
        physicalTraceStart = physicalButton ? ProcessInfo.processInfo.systemUptime : nil
        physicalTraceSeen = []
        physicalTrace("start")
        phase = .preparing; message = wakingFromStandby ? "호출어를 확인했어요." : physicalButton ? "안녕하세요. 타노시입니다. 무엇을 도와 드릴까요?" : "대화를 준비중이에요."
        if continuingSessionID == nil { lines = [] }
        let physicalGreetingPCM = physicalButton && announceStartup
            ? Task { try await ChirpSpeech.synthesize("안녕하세요. 타노시입니다. 무엇을 도와 드릴까요?") }
            : nil
        startup = Task { [weak self] in
            guard let self else { return }
            do {
                // 호출어로 깨운 경우 (#365): 대기용 안경 마이크를 끄는 데 펌웨어 응답을 몇 초 기다린다. 그 동안
                // "네, 말씀하세요."를 미루지 않도록 끄기는 기다리지 않고 먼저 안내를 틀고, 듣기 시작 직전에 기다린다.
                if !wakingFromStandby { await self.wakeStandby?.awaitStopped() }
                guard self.generation == ticket, !Task.isCancelled else { return }
                if physicalButton {
                    guard await self.awaitPhysicalDialogueExit() else { throw VoiceFailure.audioUnavailable }
                    self.physicalTrace("firmware AI exit done")
                    guard self.generation == ticket, !Task.isCancelled else { return }
                }
                if !typed {
                    await self.yieldGlassesMedia?()
                    guard self.generation == ticket, !Task.isCancelled else { return }
                    try await self.audio.prepare()
                    self.physicalTrace("audio prepared route=\(self.audio.routeLabel)")
                }
                guard self.generation == ticket, !Task.isCancelled else { return }
                self.buttonPrepared = true
                self.message = wakingFromStandby ? "호출어를 확인했어요." : physicalButton ? "안녕하세요. 타노시입니다. 무엇을 도와 드릴까요?" : "대화를 준비중이에요."
                let preparingPCM = self.announceStartup && !physicalButton
                    ? Task { try await ChirpSpeech.synthesize("대화를 준비중이에요.") }
                    : nil
                self.startupGreetingPCM = wakingFromStandby
                    ? (self.wakeCommandPCM != nil ? nil : (wakePromptPCM ?? Task { try await ChirpSpeech.synthesize("네, 타노시입니다. 말씀하세요.") }))
                    : self.announceStartup && !physicalButton
                        ? Task { try await ChirpSpeech.synthesize("안녕하세요. 타노시입니다. 무엇을 도와드릴까요?") }
                        : nil
                // 호출어로 깨운 경우 (#365): 서버 연결을 기다리지 않고 오디오가 준비되면 바로 "네, 말씀하세요."를 들려준다.
                // 백그라운드에서도 같다. 서버가 준비되면 인사말이 끝난 뒤 바로 듣기 시작한다.
                if wakingFromStandby, self.wakeCommandPCM == nil, let wakePCM = self.startupGreetingPCM {
                    self.startupGreetingPCM = nil
                    self.physicalGreetingPlayback = Task { [weak self] in
                        guard let self else { return false }
                        return await self.audio.playStartupNotice {
                            Data(count: 19_200) + (try await wakePCM.value)
                        }
                    }
                }
                if let physicalGreetingPCM {
                    // #366: 인사를 먼저 따로 틀면, 그 재생기가 완전히 닫힌 뒤에야 안경 마이크를 열기 시작해서
                    // "무엇을 도와 드릴까요?" 뒤 한참 지나서야 들었다. 호출어 시작처럼 서버가 준비되면 마이크를 먼저
                    // 열어 막아 두고, 열린 대화 오디오로 인사를 튼 뒤 끝나는 순간 마이크를 켠다.
                    // 안경 블루투스 스피커가 깨어나는 동안 앞부분이 잘리지 않게 0.8초 무음을 붙인다 (#365).
                    self.startupGreetingPCM = Task { [weak self] in
                        let pcm = try await physicalGreetingPCM.value
                        self?.physicalTrace("greeting tts ready bytes=\(pcm.count)")
                        return Data(count: 38_400) + pcm
                    }
                    // #366: 안경 스피커를 서버 연결(약 1초)을 기다리지 않고 지금 연다. 연결 뒤에 열면 연 지 0.2초 만에
                    // 인사를 틀어, 안경 블루투스 스피커가 늦게 깨어날 때 "안녕하세요"가 잘렸다(로그 12-04 15:41:29).
                    if self.audio.fromGlasses {
                        self.outputWarmup = Task { [weak self] in
                            guard let self else { return }
                            do {
                                try await self.audio.startOutputBeforeInput()
                                self.physicalTrace("glasses output opened early")
                            } catch {
                                #if DEBUG
                                NSLog("[TanosiVoice] #366 early output open failed error=%@", String(describing: error))
                                #endif
                            }
                        }
                    }
                }
                if self.announceStartup && !physicalButton {
                    await self.audio.playStartupNotice {
                        if let preparingPCM { return try await preparingPCM.value }
                        return try await ChirpSpeech.synthesize("대화를 준비중이에요.")
                    }
                    guard self.generation == ticket, !Task.isCancelled else { return }
                }
                let previousSessionID = self.conversationMemory?.sessionID
                let restored = try await self.conversationMemory?.begin(
                    preview:preview,
                    mode:typed ? .text : .voice,
                    includeHistory: !freshConversation,
                    continuingSessionID: continuingSessionID
                )
                guard self.generation == ticket, !Task.isCancelled else { return }
                if continuingSessionID == nil || continuingSessionID != previousSessionID {
                    self.lines = (restored?.recent ?? []).enumerated().map { .init(id:"restored-\($0.offset)",user:$0.element.user,text:$0.element.text) }
                }
                let personal = try await self.personalization?.prepare(preview:preview)
                guard self.generation == ticket, !Task.isCancelled else { return }
                if !preview, let personal {
                    guard let factory = self.personalizedTools else { throw VoiceFailure.invalidProtocol }
                    self.toolExecutor = try factory(personal)
                } else { self.toolExecutor = preview ? nil : self.baseToolExecutor }
                guard self.checkPersonalizationConsent() else { return }
                // #377: the same instructions and tools, answered by Claude. Previews (no tools) and SDK button turns keep Qwen, as on Android.
                let useBrain = !preview && buttonOwner == nil && self.toolExecutor != nil
                    ? await ClaudeBrainTransport.enabledForNewConversation() : false
                guard self.generation == ticket, !Task.isCancelled else { return }
                self.claudeBrain = useBrain ? ClaudeRealtimeBrain(send: { try await ClaudeBrainTransport.send($0) },
                    receiptMessage: { [weak self] in self?.machine.pendingReceiptMessage },
                    onError: { label in
                        #if DEBUG
                        NSLog("[TanosiVoice] brain error=%@", label)
                        #endif
                    }) : nil
                if let brain = self.claudeBrain {
                    // #377: the phone also recognizes each sentence on-device; the clearer one is shown and sent.
                    brain.localTranscript = { [weak self] id in await self?.dictation.result(for: id) }
                    brain.onTranscript = { [weak self] id, text in
                        guard let self, self.generation == ticket else { return }
                        self.updateLine(id: self.transport.uuidString + "-user-" + id, user: true, text: text)
                        self.conversationMemory?.resolveVoiceTranscript(itemID: id, text: text)
                        // #366: 휴대폰 전사가 더 정확해 바뀐 문장도 대기모드 요청인지 본다.
                        self.handleStandbyRequest(text, itemID: id)
                    }
                    Task { await TranslationPhoneKoreanListener.requestAuthorizationIfNeeded() }
                }
                self.machine = OmniProtocol(tools:self.machineToolConfiguration,pastConversation:self.conversationMemory?.reference ?? "",userProfile:self.userProfile(),textInput:typed)
            } catch {
                #if DEBUG
                if physicalButton || wakingFromStandby { NSLog("[TanosiVoice] background-capable startup failed physical=%d wake=%d background=%d error=%@", physicalButton ? 1 : 0, wakingFromStandby ? 1 : 0, self.inBackground ? 1 : 0, String(describing: error)) }
                #endif
                if self.generation == ticket {
                    // 백그라운드(잠금 포함)에서 호출어·안경 버튼 시작이 실패해도 대기모드는 계속 유지한다 (#366).
                    let keepStandby = (wakingFromStandby || physicalButton) && self.inBackground
                    self.terminate(failure:error as? VoiceFailure ?? .interrupted)
                    if keepStandby { Task { await self.reopenWakeStandbyAfterFailedStart(sessionID: continuingSessionID) } }
                }; return
            }
            await self.openTransport(ticket: ticket, transportID: self.transport, recovering: false)
        }
    }
    /// Internal handoff for a separately proven SDK button owner. The SDK
    /// adapter is responsible for collecting a complete, generation-owned turn.
    /// Restart explicitly interrupts the previous answer and awaits retirement.
    @discardableResult func beginButtonTurn(owner: UUID) async -> Bool {
        terminate(failure:nil)
        let ticket = generation
        await cleanup?.value; await buttonRetirement?.value
        while navigationHeld, generation == ticket, !Task.isCancelled {
            do { try await Task.sleep(nanoseconds:20_000_000) } catch { return false }
        }
        // Releasing a borrowed cue may only now have begun native retirement.
        await cleanup?.value
        guard generation == ticket, !Task.isCancelled else { return false }
        start(buttonOwner:owner)
        return self.buttonOwner == owner && isRunning
    }
    @discardableResult func submitButtonAudio(_ pcm16: Data, owner: UUID) -> Bool {
        guard buttonOwner == owner, isRunning, buttonWork == nil, buttonUpload == nil else { return false }
        guard !pcm16.isEmpty, pcm16.count.isMultiple(of:2), pcm16.count <= 1_440_000 else {
            terminate(failure:.audioUnavailable); message = "말씀을 다시 해 주세요."; return false
        }
        let ticket = generation, transportID = transport
        let current: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.generation == ticket && self.transport == transportID && self.buttonOwner == owner &&
                self.isRunning && self.checkPersonalizationConsent()
        }
        let upload = ConversationButtonUpload(ready:{[weak self] in self?.machine.ready == true && self?.socket != nil},
            current:current,preparingNotice:{[weak self] in
                guard let self else { throw CancellationError() }
                let deadline = ProcessInfo.processInfo.systemUptime + 28
                while !self.buttonPrepared {
                    try Task.checkCancellation()
                    guard current() else { throw CancellationError() }
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw VoiceFailure.timeout }
                    try await Task.sleep(nanoseconds:20_000_000)
                }
                guard current() else { throw CancellationError() }
                await self.audio.playStartupNotice { try await ChirpSpeech.synthesize("대화를 준비중이에요.") }
            },send:{[weak self] pcm in
                guard let self else { throw CancellationError() }
                try await self.sendButtonPCM(pcm,ticket:ticket,transportID:transportID)
            })
        buttonUpload = upload
        buttonWork = Task { [weak self] in
            guard let self else { return }
            do {
                try await upload.submit(pcm16:pcm16)
                guard current(), !Task.isCancelled else { return }
                // The first utterance plus trailing silence is fully sent.
                // Start the frozen capture lane only after that handoff.
                self.inputWatch = ConversationInputWatchdog(now:WalkingClock.milliseconds)
                try await self.startCapture(ticket:ticket)
                guard current(), !Task.isCancelled else { return }
                self.buttonOwner = nil; self.buttonWork = nil; self.buttonUpload = nil
                self.attachWalkingAudio(ticket:ticket)
                if !self.machine.turnInProgress { self.message = "편하게 말씀해 주세요." }
            } catch {
                if self.generation == ticket, self.transport == transportID {
                    self.terminate(failure:error as? VoiceFailure ?? .network)
                    self.message = "버튼 음성을 전송하지 못했어요. 다시 말씀해 주세요."
                }
            }
        }
        return true
    }
    private func sendButtonPCM(_ pcm: Data,ticket: UUID,transportID: UUID) async throws {
        // Control and retained PCM share one native send at a time. Waiting on
        // the existing writer preserves session/tool ordering without enqueue
        // acceptance being confused with actual successful PCM transmission.
        while let pending = writer {
            await pending.value
            try Task.checkCancellation()
            guard generation == ticket, transport == transportID else { throw CancellationError() }
        }
        try Task.checkCancellation()
        guard generation == ticket, transport == transportID, buttonOwner != nil,
              !buttonSending, machine.ready, let socket, checkPersonalizationConsent() else { throw CancellationError() }
        appendTranslationSpeechPCM(pcm)
        buttonSending = true; transportAudioInFlight = true
        defer {
            if generation == ticket, transport == transportID {
                buttonSending = false; transportAudioInFlight = false
                startWriter(socket:socket,ticket:ticket)
            }
        }
        try await socket.send(.string(OmniProtocol.appendAudio(pcm)))
        try Task.checkCancellation()
        guard generation == ticket, transport == transportID, checkPersonalizationConsent() else { throw CancellationError() }
        transportHasSentAudio = true
    }
    func stop() { startRequestID = UUID(); wakeResumeToken = nil; wakePausedForMedia = nil; wakeStandby?.cancel(); terminate(failure: nil) }
    /// 안경 왼쪽 버튼 (#366): 대화 중이거나 호출어 대기모드면 끝내고 "대화를 종료합니다."를 안경 스피커로 들려준다.
    /// 끝낼 대화·대기가 없으면 false를 돌려주고, 그때는 버튼이 새 대화를 시작한다.
    /// `signal`: 어떤 안경 신호로 불렸는지 (#366 리뷰).
    /// - 버튼 이벤트·시리 신호: 항상 끝낸다.
    /// - 펌웨어 AI 켜짐: 대기모드에서는 끝낸다. 대화 중에는 펌웨어 AI가 충분히 꺼져 있다가 켜졌을 때만 끝낸다.
    /// - 펌웨어 AI 음성 데이터: 호출어 대기가 2초 넘게 열려 있을 때만 끝낸다.
    /// - 앱 명령과 무관한 오디오 시작: 대화 중에는 끝낸다. 대기모드에서는 펌웨어 AI 음성 데이터와 같은 기준이다.
    /// - 앱 마이크 명령에 대한 오디오 시작: 끝내지 않는다.
    /// `interruptAnswer`: the Live Activity's "대화 종료" (#383) ends right away, even while the answer is spoken.
    func stopFromPhysicalButton(signal: PhysicalButtonSignal = .button, interruptAnswer: Bool = false) -> Bool {
        let standby = wakeStandbyVisible || wakeState == .listening || wakeState == .preparing
        guard isRunning || standby else { return false }
        // 이미 버튼으로 끝내는 중(종료 안내 재생 중)이면 같은 누름의 다른 신호(미디어 키, 펌웨어 신호)로 안내를 다시 틀지 않는다 (#366).
        if isRunning, closingFromButton == generation || (!interruptAnswer && standbyAfterAnswer == generation) { return true }
        if interruptAnswer { standbyAfterAnswer = nil }
        // #366: 답변 음성이 나오는 중에 누르면 펌웨어가 AI 켜짐·음성 데이터만 보내기도 한다. 예전 기준(충분히 꺼져 있음,
        // 대기모드에서만)에 걸려 누름이 버려졌고, 답변이 끝난 뒤 한 번씩만 모드가 대기모드로 넘어갔다.
        // 대화가 8초 넘게 이어졌고 답변 음성이 나오는 중이면 이 신호도 누름으로 보고 바로 끝낸다.
        let answering = isRunning && phase == .active && !textInput
            && (audio.isPlaying || playbackWork != nil || replySpeechWork != nil)
            && ProcessInfo.processInfo.systemUptime - activeSince >= 8
        let accepted: Bool
        switch signal {
        case .button: accepted = true
        case .firmwareAI(let settled): accepted = !isRunning || settled || answering
        case .firmwareAudio:
            accepted = answering || (!isRunning && wakeState == .listening
                && (wakeListeningSince.map { Date().timeIntervalSince($0) >= 2 } ?? false))
        case .firmwareAudioStart:
            // #366: 대화 중 버튼을 누르면 펌웨어가 오디오 시작을 가장 먼저 보낸다. 앱 마이크 명령의 응답이 아니므로 누름이다.
            // 예전에는 이 신호를 거절하면서 펌웨어 AI 끄기를 보냈고, 바로 뒤 펌웨어 AI 켜짐이 "끄는 중 흔들림"으로 판정돼
            // 대화가 끝나지 않았다. 대기모드는 예전 기준(호출어 대기가 2초 넘게 열려 있음)을 그대로 쓴다.
            accepted = isRunning || (wakeState == .listening
                && (wakeListeningSince.map { Date().timeIntervalSince($0) >= 2 } ?? false))
        case .captureStart: accepted = false
        }
        guard accepted else {
            #if DEBUG
            NSLog("[TanosiVoice] #366 physical button stop ignored signal=%@ running=%d answering=%d wake=%@",
                  String(describing: signal), isRunning ? 1 : 0, answering ? 1 : 0, String(describing: wakeState))
            #endif
            return false
        }
        // 사용자 결정(12-04): 답변이 나오는(준비되는) 중에 누르면 답변을 끝까지 들려준 뒤 대기모드로 넘어간다.
        // 듣는 중에 누르면 지금처럼 "대화를 종료합니다."로 끝낸다. 대기모드 전환은 하트비트가 답변이 끝난 뒤 한다.
        if !interruptAnswer, isRunning, phase == .active, !textInput, standbyTransition == nil, cleanup == nil,
           audio.isPlaying || playbackWork != nil || replySpeechWork != nil || machine.turnInProgress {
            standbyAfterAnswer = generation
            #if DEBUG
            NSLog("[TanosiVoice] #366 physical button during answer: standby after answer signal=%@", String(describing: signal))
            #endif
            return true
        }
        #if DEBUG
        NSLog("[TanosiVoice] #366 physical button stop running=%d standby=%d", isRunning ? 1 : 0, standby ? 1 : 0)
        #endif
        let notice = "대화를 종료합니다."
        // #397: 알림창 종료 버튼이 원을 채운 뒤 체크로 끝나게 한다(회의 기록과 같은 모양).
        closingStartedAt = Date()
        voiceActivity.finishWithCheck = true
        let pcm = Self.closingNoticePCM()
        message = notice
        // 대화 중: 대화를 다 정리한 뒤 오디오를 다시 열면 늦다. 답변을 끊고 열려 있는 대화 오디오로 바로 안내한 뒤 끝낸다.
        if phase == .active, standbyTransition == nil, cleanup == nil, !textInput {
            let ticket = generation
            closingFromButton = ticket
            // #397: 0.5초마다 도는 상태 읽기를 기다리지 않고 누르자마자 알림창을 "종료 중"으로 바꾼다.
            showEndingNow()
            // #366 리뷰: 안내가 나오는 동안 서버에서 온 도구 호출(길 안내, 사진 등)·자막이 처리되지 않게,
            // 지금 연결의 수신을 끊고 진행 중인 도구 작업을 취소한다. 소리는 이미 열린 오디오로만 낸다.
            transport = UUID()
            toolWork?.cancel(); toolWork = nil; toolExecutor?.reset(); claudeBrain?.cancel()
            featureTools?.cancelPending()
            receiptPlayback?.cancel(); receiptPlayback = nil
            stopQueuedPlayback(); audio.interruptOutput()
            audio.suppressMicrophone(true)
            Task { [weak self] in
                guard let self else { return }
                // #366: 재생이 끝났다고 보는 시점은 앱이 소리를 다 내보낸 때라, 블루투스로 안경 스피커까지 가는 동안
                // 오디오를 닫으면 "종료합니다"의 끝이 잘렸다. 뒤에 0.4초 무음을 붙여 끝까지 나온 뒤 닫는다.
                // 답변을 끊은 직후에는 안경 스피커가 다시 소리를 받기까지 시간이 걸려 "대화를"이 잘렸다(사용자 확인: "종료합니다"만 들림).
                // 인사·대기모드 안내처럼 앞 무음을 0.8초로 둔다.
                let played = await self.audio.playStartupNotice { Data(count: 38_400) + (try await pcm.value) + Data(count: 19_200) }
                guard self.generation == ticket else { return }
                // 대화 오디오로 못 들려줬으면 멈춘 뒤 다시 들려준다. 그동안도 알림창은 "종료 중"이다.
                if !played { self.closingNoticeActive = true }
                self.stop()
                self.message = notice
                guard !played else { return }
                await self.playClosingNoticeAfterStop(pcm, request: self.startRequestID, waitForAudio: true)
                self.closingNoticeActive = false
            }
            return true
        }
        // 대기모드: 호출어 대기는 안경 마이크만 쓰므로 마이크가 다 닫히기를 기다리지 않고 바로 안내한다.
        let waitForAudio = isRunning
        // #397: 대화가 먼저 멈추는 경우(준비 중·대기모드)에도 안내가 끝날 때까지 알림창은 "종료 중"이다.
        closingNoticeActive = true
        showEndingNow()
        stop()
        message = notice
        let request = startRequestID
        Task { [weak self] in
            await self?.playClosingNoticeAfterStop(pcm, request: request, waitForAudio: waitForAudio)
            self?.closingNoticeActive = false
        }
        return true
    }
    /// 버튼으로 끝내는 중인 대화 (#366). 안내가 나오는 동안 들어온 답변 음성은 틀지 않는다.
    private var closingFromButton: UUID?
    /// 버튼으로 끝내기 시작한 시각. 알림창 종료 버튼의 원을 이 시각부터 채운다 (#397).
    private var closingStartedAt: Date?
    /// 대화를 멈춘 뒤 "대화를 종료합니다."를 들려주는 중 (#397). 이 동안 알림창은 "종료 중"이다.
    private var closingNoticeActive = false
    /// 답변 중 왼쪽 버튼을 누른 대화 (#366). 답변이 끝나면 대기모드로 넘어간다.
    private var standbyAfterAnswer: UUID?
    private func playClosingNoticeAfterStop(_ pcm: Task<Data, Error>, request: UUID, waitForAudio: Bool) async {
        if waitForAudio {
            await awaitStoppedAudio()
            await wakeStandby?.awaitStopped()
        }
        // 그 사이 새 대화가 시작됐으면 안내를 틀지 않는다.
        guard startRequestID == request, !isRunning else {
            #if DEBUG
            NSLog("[TanosiVoice] closing notice dropped: new request=%d running=%d", startRequestID == request ? 0 : 1, isRunning ? 1 : 0)
            #endif
            return
        }
        guard let data = try? await pcm.value else {
            #if DEBUG
            NSLog("[TanosiVoice] closing notice dropped: speech synthesis failed")
            #endif
            return
        }
        // 안경 스피커가 깨어나는 동안 앞부분이 잘리지 않게 무음을 붙인다 (#366). 0.2초로 줄였더니 대기모드 종료 때
        // "대화를"의 앞부분이 잘려, 물리 버튼 인사와 같은 0.8초로 맞췄다. 대기모드에서는 안경 스피커가 쉬고 있다 깨어난다.
        // 버튼을 누른 직후에는 펌웨어 AI가 안경 오디오를 잠시 잡고 있어 재생이 실패할 수 있다. 짧게 쉬고 두 번까지 다시 시도한다.
        for attempt in 0..<3 {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(300))
                guard startRequestID == request, !isRunning else { return }
            }
            // 끝에도 0.4초 무음을 붙인다. 안경 스피커까지 가는 블루투스 지연 동안 오디오를 닫아 끝이 잘리지 않게 한다 (#366).
            if await audio.playClosingNotice(Data(count: 38_400) + data + Data(count: 19_200)) { return }
        }
    }

    /// 안경 왼쪽 버튼의 미디어 키 (#366). 안경이 답변 음성을 재생하는 동안에는 버튼 누름이 펌웨어 AI 신호가 아니라
    /// 블루투스 스피커처럼 재생/일시정지 키로 온다. 앱이 이 키를 받지 않아 답변 중 누름이 무시됐고, 답변이 끝난 뒤
    /// "한 번씩만" 설정으로 대기모드가 됐다. 대화하는 동안 이 키를 받아 대화를 끝낸다. 대화가 끝나면 해제한다.
    private var physicalMediaKeyTargets: [(MPRemoteCommand, Any)] = []
    /// 대화가 듣기 상태(active)가 된 시각. 시작 직후 들어오는 미디어 키를 거르는 데 쓴다 (#366).
    private var activeSince: Double = 0
    private func syncPhysicalMediaKeys() {
        if isRunning, !textInput {
            guard physicalMediaKeyTargets.isEmpty else { return }
            let center = MPRemoteCommandCenter.shared()
            // iOS는 "지금 재생 중"으로 등록된 앱에만 미디어 키를 보낸다. 재생 정보를 등록해야 답변 음성 중 누름이 앱으로 온다.
            UIApplication.shared.beginReceivingRemoteControlEvents()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: Self.nowPlayingTitle]
            MPNowPlayingInfoCenter.default().playbackState = .playing
            // 재생(play) 키는 받지 않는다. 버튼으로 시작할 때 인사 재생과 함께 들어와 시작하자마자 끝나는 원인이 된다.
            // 다음·이전 곡 키도 받는다. 안경에 따라 재생 중 짧게 누름을 이 키로 보내기도 한다.
            for command in [center.togglePlayPauseCommand, center.pauseCommand, center.nextTrackCommand, center.previousTrackCommand] {
                command.isEnabled = true
                let target = command.addTarget { [weak self] _ in
                    Task { @MainActor [weak self] in
                        // 이미 버튼으로 끝내는 중이면(안내 재생 중) 다시 누른 키는 무시한다.
                        guard let self else { return }
                        #if DEBUG
                        let answering = self.audio.isPlaying || self.playbackWork != nil
                        NSLog("[TanosiVoice] #366 media key received phase=%@ answering=%d", String(describing: self.phase), answering ? 1 : 0)
                        #endif
                        // 시작 누름과 헷갈리지 않게 듣기 시작 2초 뒤부터 받는다. 답변 음성 중이 아니어도 받는다. 같은 누름의 펌웨어
                        // 신호와 겹쳐도 `stopFromPhysicalButton`이 한 번만 끝낸다.
                        guard self.phase == .active, !self.textInput, self.audio.fromGlasses,
                              ProcessInfo.processInfo.systemUptime - self.activeSince >= 2,
                              self.closingFromButton != self.generation else {
                            #if DEBUG
                            NSLog("[TanosiVoice] #366 media key ignored phase=%@ answering=%d", String(describing: self.phase), answering ? 1 : 0)
                            #endif
                            return
                        }
                        #if DEBUG
                        NSLog("[TanosiVoice] #366 media key from glasses: stopping conversation")
                        #endif
                        _ = self.stopFromPhysicalButton(signal: .button)
                    }
                    return .success
                }
                physicalMediaKeyTargets.append((command, target))
            }
        } else {
            guard !physicalMediaKeyTargets.isEmpty else { return }
            for (command, target) in physicalMediaKeyTargets { command.removeTarget(target) }
            physicalMediaKeyTargets = []
            // 대화가 등록한 재생 정보만 지운다. 음악 화면이 등록한 것은 건드리지 않는다.
            let info = MPNowPlayingInfoCenter.default()
            if info.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == Self.nowPlayingTitle {
                info.nowPlayingInfo = nil; info.playbackState = .stopped
            }
        }
    }
    private static let nowPlayingTitle = "타노시 AI 대화"

    /// "대화를 종료합니다." 음성 (#366). 버튼을 누를 때마다 서버 합성을 기다리면 늦어서, 대화나 호출어 대기가
    /// 시작될 때 한 번 만들어 앱이 켜져 있는 동안 재사용한다. 목소리 설정이 바뀌면 새로 만들고, 실패하면 다음에 다시 만든다.
    private static var closingNotice: (style: ChirpVoiceStyle, pcm: Task<Data, Error>)?
    private static func closingNoticePCM() -> Task<Data, Error> {
        let style = ChirpVoiceStyle.selected()
        if let cached = closingNotice, cached.style == style { return cached.pcm }
        let task = Task { try await ChirpSpeech.synthesize("대화를 종료합니다.", voiceStyle: style) }
        closingNotice = (style, task)
        Task {
            if (try? await task.value) == nil, closingNotice?.pcm == task { closingNotice = nil }
        }
        return task
    }

    func registerWake() async {
        guard !inBackground, let wakeStandby else { return }
        stop()
        await awaitStoppedAudio()
        await wakeStandby.beginRegistration()
    }

    /// #393: 안경이 "연결 확인 중" 유예 시간이 지나도 돌아오지 않았다. 안경으로 진행 중이던 대화만 끝낸다.
    func glassesLinkLost() {
        if isRunning, audio.fromGlasses { terminate(failure: .glassesDisconnected); return }
        wakeConnectionChanged()
    }

    func cancelWake() {
        if enteringWakeStandby { stop() }
        else { wakeStandby?.cancel() }
    }

    func wakeConnectionChanged() {
        if standbyTransition != nil { terminate(failure: .glassesDisconnected); return }
        guard wakeState != .idle, wakeState != .completed else { return }
        wakeStandby?.connectionChanged()
    }

    func deleteWake() {
        do { try wakeStandby?.deleteRegistration(); message = "호출어 등록을 삭제했어요." }
        catch { message = "호출어 등록을 삭제하지 못했어요." }
    }
    func setBackground(_ value: Bool) {
        inBackground = value
        guard value else { return }
        // 대화가 끝나 대기모드로 넘어가는 중(사진 가져오기 대기 포함)이면 그대로 둔다 (#365 리뷰).
        // 여기서 멈추면 가져오기가 끝난 뒤 호출어 대기가 다시 열리지 않는다. 사용자가 멈춘 경우는 stop()이 이 상태를 지운다.
        if enteringWakeStandby && !isRunning { return }
        // 대기모드("타노시" 호출 대기)는 백그라운드에서도 계속 듣는다 (#365).
        let keepWake = wakeState == .listening && !isRunning
        if !keepWake { wakeStandby?.cancel() }
        deviceConfirmation.controller.cancelSession()
        deviceConfirmation.publicSearchConsent.dismiss()
        featureTools?.cancelPending()
        nearbyPermissionWork?.cancel(); nearbyPermissionWork = nil
        nearbyLocation.cancel(); preparingNearbyLocation = false
        if !maintainsBackgroundVoice { if keepWake { terminate(failure: nil) } else { stop() } }
    }
    func stopFromBackgroundControl(_ owner: UUID) {
        guard backgroundVoiceOwner == owner, generation == owner else { return }
        stop()
    }
    func backgroundControlUnavailable(_ owner: UUID) {
        guard backgroundVoiceOwner == owner, generation == owner else { return }
        backgroundControlsUnavailable = true
    }
    /// Keep the BLE transport alive until its owned SDK stop and audio release
    /// have completed. A new foreground start is checked by the caller afterward.
    func awaitStoppedAudio() async {
        guard !isRunning else { return }
        await wakeStandby?.awaitStopped()
        await buttonRetirement?.value
        while navigationHeld, !isRunning {
            do { try await Task.sleep(nanoseconds: 20_000_000) } catch { return }
        }
        await cleanup?.value
    }
    /// Another feature the user just started (interpretation) needs the audio now. A running
    /// conversation ends, and its shared lease is given back within a few seconds even when
    /// the audio session deactivation keeps failing: players and microphones are already
    /// stopped by then, so only the session flag was holding every other feature out.
    func yieldAudio(timeoutMilliseconds: Int64 = 3_000) async {
        // #377: interpretation (or another audio feature) takes over at once: the conversation and its
        // wake-word standby both step aside (standby used to keep the audio and block interpretation),
        // and the conversation restarts when the user is back on its screen.
        let standby = wakeStandbyVisible || wakeState == .listening || wakeState == .preparing
        if isRunning || standby {
            if resumeAfterFeature == nil { resumeAfterFeature = (textInput, Date()) }
            resumeSessionID = currentSessionID ?? standbySessionID ?? resumeSessionID
            stop()
            if standby { await wakeStandby?.awaitStopped(); enteringWakeStandby = false }
        }
        let deadline = WalkingClock.milliseconds + timeoutMilliseconds
        while lease != nil || cleanup != nil || buttonRetirement != nil || navigationHeld,
              !isRunning, WalkingClock.milliseconds < deadline {
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
        }
        guard !isRunning, !navigationHeld, lease != nil || cleanup != nil else { return }
        #if DEBUG
        NSLog("[TanosiVoice] audio lease given back for another feature after a stuck cleanup")
        #endif
        cleanup?.cancel(); cleanup = nil
        releaseAudioLease()
    }
    func confirmOutput(_ candidate: UUID) { audio.confirmOutput(candidate) }
    func refreshOutput() { audio.refreshOutput() }
    func choosePhoneOutput() { audio.choosePhoneOutput() }
    @discardableResult func rememberCurrentOutput() -> Bool { audio.rememberCurrentOutput() }
    func rememberPhoneOutput() { audio.rememberPhoneOutput() }
    private func openTransport(ticket: UUID, transportID: UUID, recovering: Bool) async {
        guard generation == ticket, transport == transportID, !Task.isCancelled, checkPersonalizationConsent() else { return }
        connectionDeadline = WalkingClock.milliseconds + 28_000
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 28_000_000_000) } catch { return }
            guard let self, self.generation == ticket, self.transport == transportID,
                  self.phase == .preparing || self.phase == .reconnecting else { return }
            _ = self.checkConnectionDeadline()
        }
        do {
            let credentials = try await broker.access(installationID: Self.installationID())
            guard generation == ticket, transport == transportID, !Task.isCancelled, checkPersonalizationConsent() else { return }
            guard checkConnectionDeadline() else { return }
            var request = URLRequest(url: credentials.webSocketURL)
            request.timeoutInterval = 12
            request.setValue(try credentials.authorization(for: credentials.webSocketURL,
                now: .init(Int64(Date().timeIntervalSince1970))), forHTTPHeaderField: "Authorization")
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false; config.urlCache = nil; config.urlCredentialStorage = nil
            let nextSession = URLSession(configuration: config, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
            let nextSocket = nextSession.webSocketTask(with: request)
            nextSocket.maximumMessageSize = 262_144
            session = nextSession; socket = nextSocket
            nextSocket.resume()
            startSupervisor(socket: nextSocket, ticket: ticket, transportID: transportID)
            reader = Task { [weak self] in
                await self?.receiveLoop(socket: nextSocket, ticket: ticket, transportID: transportID)
            }
        } catch {
            if generation == ticket, transport == transportID,
               !recoverFromNetworkLoss(error, ticket: ticket, transportID: transportID) {
                terminate(failure: error as? VoiceFailure ?? .network)
            }
        }
    }
    /// 안경 사진을 가져오려고 iPhone이 안경 Wi-Fi로 바뀌면 인터넷 경로가 바뀌어 AI 웹소켓이 끊긴다 (#365:
    /// NSURLError -1005 "네트워크 연결이 유실되었습니다"). 대화 중이면 오류를 띄우지 않고 셀룰러 등 새 경로로 다시 연결한다.
    private func recoverFromNetworkLoss(_ error: Error, ticket: UUID, transportID: UUID) -> Bool {
        if let failure = error as? VoiceFailure, failure != .network, failure != .timeout { return false }
        guard generation == ticket, transport == transportID, !textInput,
              phase == .active || phase == .reconnecting else { return false }
        if networkRecoveryPending { return true }
        guard networkRecoveries < 4 else { return false }
        networkRecoveries += 1; networkRecoveryPending = true
        let delay = Double(networkRecoveries)
        #if DEBUG
        NSLog("[TanosiVoice] network path lost; reconnecting attempt=%ld error=%@", networkRecoveries, String(describing: error))
        #endif
        // 끊기기 전 발화의 응답 대기 상태를 비운다. 남아 있으면 재연결 뒤에도 안경 마이크 입력을 거부하고
        // 응답 마감시간이 지나 대화가 끝난다.
        liveness.beginNetworkRecovery()
        phase = .reconnecting; message = "연결 경로가 바뀌어 AI에 다시 연결하고 있어요."
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            // 이전 대화의 늦은 작업이 새 대화의 재연결 예약 상태를 지우지 않게 대화부터 확인한다 (#365 리뷰).
            guard let self, self.generation == ticket else { return }
            self.networkRecoveryPending = false
            guard self.phase == .reconnecting else { return }
            self.restartVoiceTransport(ticket: ticket, message: "연결 경로가 바뀌어 AI에 다시 연결하고 있어요.")
        }
        return true
    }
    private func receiveLoop(socket: URLSessionWebSocketTask, ticket: UUID, transportID: UUID) async {
        // #377: with the Claude brain, Qwen's events and Claude's replies arrive through one ordered inbox.
        let inbox = claudeBrain.map { brain in
            ClaudeBrainInbox(brain: brain) {
                switch try await socket.receive() {
                case .string(let text): return Data(text.utf8)
                case .data(let bytes): return bytes
                @unknown default: throw VoiceFailure.invalidProtocol
                }
            }
        }
        defer { inbox?.close() }
        do {
            while generation == ticket, transport == transportID, !Task.isCancelled {
                let data: Data
                if let inbox { data = try await inbox.next() } else {
                    switch try await socket.receive() {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: throw VoiceFailure.invalidProtocol
                    }
                }
                guard generation == ticket, transport == transportID, !Task.isCancelled, checkPersonalizationConsent() else { return }
                guard checkConnectionDeadline(), checkResponseDeadline() else { return }
                guard try await admitRecoveredEvent(data,ticket:ticket,transportID:transportID) else { continue }
                guard generation == ticket, transport == transportID, !Task.isCancelled, checkPersonalizationConsent() else { return }
                let actions: [OmniAction]
                machine.communicationPending = communicationPending()
                machine.searchPriorUserTurns = searchConversation?.guardPriorUserTurns ?? []
                machine.cityWeatherFollowup = weatherConversation?.cityFollowupAvailable ?? false
                do { actions = try machine.receive(data) } catch { throw VoiceFailure.invalidProtocol }
                if actions.contains(.speechStarted) { physicalTrace("server heard speech start") }
                if actions.contains(.speechStopped) { physicalTrace("server heard speech stop") }
                // #377: with Claude, the Korean-fixed Qwen transcript is the one line shown and sent to the AI.
                // The auto-detecting second transcription could show Japanese/Chinese and differ from what the AI got.
                if !textInput, claudeBrain != nil, actions.contains(.speechStarted), let itemID = machine.currentTurnItemID {
                    dictation.begin(itemID: itemID, preRoll: speechPreRoll)
                }
                if claudeBrain != nil, actions.contains(.speechStopped) { dictation.finish() }
                if !textInput, claudeBrain == nil, actions.contains(.speechStarted), let itemID = machine.currentTurnItemID {
                    beginTranslationSpeechCapture(itemID: itemID, ticket: ticket, transportID: transportID)
                }
                weatherConversation?.receive(actions, from: machine, playbackBusy: audio.isPlaying || playbackWork != nil || receiptPlayback != nil)
                searchConversation?.receive(from: machine)
                conversationMemory?.receive(actions,from:machine,playbackBusy:audio.isPlaying || playbackWork != nil || receiptPlayback != nil,communicationPending:communicationPending())
                if !textInput, claudeBrain == nil, actions.contains(.speechStopped) { finishTranslationSpeechCapture(ticket: ticket, transportID: transportID) }
                // A late server VAD/response can race the local quiet window.
                // Never play or retain that response over an already spoken cue.
                if navigationHeld && machine.turnInProgress { throw VoiceFailure.interrupted }
                for action in actions {
                    guard generation == ticket, transport == transportID else { return }
                    liveness.observe(action, now: WalkingClock.milliseconds)
                    _ = glassesInputAllowed()
                    switch action {
                    case .send(let text): try enqueue(text, ticket: ticket)
                    case .ready:
                        if textInput {
                            deadline?.cancel(); deadline = nil; connectionDeadline = nil
                            phase = .active; message = "메시지를 입력해 주세요."
                            continue
                        }
                        if phase == .reconnecting {
                            guard let lease, activities.owns(lease), !walkingAudio.busy,
                                  let captureID = inputWatch?.captureID else { throw VoiceFailure.busy }
                            liveness.recovered(); phase = .active
                            inputWatch = ConversationInputWatchdog(now: WalkingClock.milliseconds, captureID: captureID)
                            quietWindow = ConversationCueQuietWindow(startedAt: WalkingClock.seconds)
                            audio.suppressMicrophone(false)
                            message = "연결을 복구했어요. 편하게 말씀해 주세요."
                            deadline?.cancel(); deadline = nil; connectionDeadline = nil
                            continue
                        }
                        if buttonOwner != nil {
                            deadline?.cancel(); deadline = nil; connectionDeadline = nil
                            phase = .active; message = "안경 버튼으로 말씀하신 내용을 준비하고 있어요."
                            continue
                        }
                        // Connection is ready. Greeting retirement has its own
                        // bounded playback; do not charge it to broker startup.
                        deadline?.cancel(); deadline = nil; connectionDeadline = nil
                        inputWatch = ConversationInputWatchdog(now: WalkingClock.milliseconds)
                        // "타노시 + 명령"이면 안내 없이 바로 듣기 시작하고, 이미 말한 명령 소리를 먼저 보낸다.
                        let pendingCommand = wakeCommandPCM
                        wakeCommandPCM = nil
                        let woke = wakingFromStandby && pendingCommand == nil && physicalGreetingPlayback == nil
                        assert(!woke || !announceStartup)
                        assert(!woke || startupGreetingPCM != nil)
                        physicalTrace("connection ready")
                        if announceStartup || woke {
                            announceStartup = false
                            audio.suppressMicrophone(true)
                            await wakeStandby?.awaitStopped()
                            guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                            // #366: 안경 스피커만 먼저 열어 인사를 끝까지 튼 뒤 마이크를 연다. 마이크를 연 채 인사를 틀면
                            // 블루투스로 마이크 소리를 받는 동안 인사가 끊기고, 마이크 소리도 끊겨 인사 뒤 마이크를 다시
                            // 여느라 7초가 걸렸다(12-04 15:18 로그). 스피커를 먼저 열 수 없으면 예전처럼 마이크를 먼저 연다.
                            var captureOpened = false
                            if audio.fromGlasses {
                                if let outputWarmup {
                                    self.outputWarmup = nil
                                    await outputWarmup.value
                                    guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                                }
                                // 미리 열었으면 바로 돌아온다. 미리 열지 못했으면 여기서 다시 연다.
                                do { try await audio.startOutputBeforeInput() }
                                catch {
                                    #if DEBUG
                                    NSLog("[TanosiVoice] #366 output before input failed error=%@", String(describing: error))
                                    #endif
                                }
                                guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                            } else {
                                try await startCaptureAfterWake(ticket: ticket)
                                guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                                captureOpened = true
                                physicalTrace("capture started")
                            }
                            let greetingPCM = startupGreetingPCM
                            startupGreetingPCM = nil
                            let greetingPlayed = await audio.playStartupNotice {
                                guard let greetingPCM else { throw CancellationError() }
                                return try await greetingPCM.value
                            }
                            startupGreetingFailed = !greetingPlayed
                            physicalTrace("greeting played=\(greetingPlayed)")
                            guard generation == ticket, transport == transportID, !Task.isCancelled,
                                  checkPersonalizationConsent() else { return }
                            if !captureOpened {
                                try await startCaptureAfterWake(ticket: ticket)
                                guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                                physicalTrace("capture started after greeting")
                            }
                            // #366: 인사 동안 안경 마이크 소리가 끊겼으면(1초 넘게 없음) 듣기 전에 바로 다시 연다.
                            // 그대로 두면 8초 감시가 다시 열 때까지 마이크가 켜져 보여도 말이 들어가지 않는다.
                            // 인사 뒤에 막 연 마이크는 첫 소리를 받은 뒤에야 열린 것으로 보므로 다시 열 필요가 없다.
                            if captureOpened, audio.fromGlasses, ProcessInfo.processInfo.systemUptime - audio.lastGlassesPCMAt > 1 {
                                physicalTrace("no glasses pcm during greeting; reopening capture")
                                #if DEBUG
                                NSLog("[TanosiVoice] glasses capture silent after greeting; reopening")
                                #endif
                                try await startCapture(ticket: ticket, restarting: true)
                                guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                                physicalTrace("capture reopened")
                            }
                            audio.suppressMicrophone(false)
                            physicalTrace("microphone open")
                        } else {
                            if let physicalGreetingPlayback {
                                let played = await physicalGreetingPlayback.value
                                guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                                startupGreetingFailed = !played
                                self.physicalGreetingPlayback = nil
                                #if DEBUG
                                if !played {
                                    NSLog("[TanosiVoice] physical button greeting failed; route=%@, glassesOutput=%@",
                                          audio.routeLabel, audio.currentGlassesOutputUID ?? "none")
                                }
                                #endif
                            }
                            await wakeStandby?.awaitStopped()
                            guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                            // "타노시 + 명령"의 명령 음성은 마이크를 열기 전에 먼저 보낸다 (#365 리뷰). 마이크를 연 뒤 보내면
                            // 그 사이 들어온 지금 소리가 명령보다 앞서 서버와 보조 전사에 들어가 말 순서가 뒤집힌다.
                            if let pendingCommand, let captureID = inputWatch?.captureID {
                                // #409: appendAudio takes at most 3,200 bytes; 6,400-byte chunks threw invalidProtocol and
                                // every "타노시 + 명령" ended right after the standby microphone stopped.
                                for offset in stride(from: 0, to: pendingCommand.count, by: 3_200) {
                                    let chunk = pendingCommand.subdata(in: offset..<min(offset + 3_200, pendingCommand.count))
                                    try enqueue(OmniProtocol.appendAudio(chunk), ticket: ticket, captureID: captureID)
                                }
                                // 보조 전사(화면 대화 줄·대화 기록·앱 내 명령 판정)도 명령 음성 전체를 받게 한다 (#365).
                                // 앞부분 보관 버퍼는 크기 제한이 있어, 명령이 길면 그 길이만큼 늘려 잘리지 않게 넣는다.
                                speechPreRoll = pendingCommand.suffix(Self.translationSpeechMaximumPCMBytes)
                                speechPreRollHeld = true
                                lastForwardedPCMAt = ProcessInfo.processInfo.systemUptime
                                #if DEBUG
                                NSLog("[TanosiVoice] wake command audio forwarded bytes=%ld", pendingCommand.count)
                                #endif
                            }
                            try await startCaptureAfterWake(ticket: ticket)
                            guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                            audio.suppressMicrophone(false)
                        }
                        guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                        phase = .active
                        message = startupGreetingFailed
                            ? "음성 안내를 재생하지 못했어요. 안경 연결과 네트워크를 확인해 주세요."
                            : (wakingFromStandby ? "말씀하세요." : "편하게 말씀해 주세요.")
                        if audio.fromGlasses && wakeStandby?.registered == true {
                            standbyNoticePCM?.cancel()
                            standbyNoticePCM = Task { try await ChirpSpeech.synthesize("대기모드로 전환합니다.") }
                        }
                        if backgroundVoiceEligible {
                            backgroundVoiceOwner = generation
                            onBackgroundOwnerChange?(generation)
                            guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                        }
                        attachWalkingAudio(ticket: ticket)
                        deadline?.cancel(); deadline = nil; connectionDeadline = nil
                    case .audio(_, _):
                        await searchProgress.finish(gentle: claudeBrain != nil)
                        guard generation == ticket,transport == transportID,!Task.isCancelled else{return}
                        guard receiptPlayback == nil else { throw VoiceFailure.invalidProtocol }
                    case .responseEnded(let responseID) where !textInput || speakTextReplies:
                        // One-turn mode ("한 번씩만"): the final spoken answer of a turn (no further tool call) ends the
                        // turn once it has been played; the supervisor then goes to wake word standby.
                        let endsOneTurn = !textInput && !typedVoiceTurn && !followUpEnabled() && !actions.contains(where: {
                            if case .toolCalls = $0 { return true }
                            if case .localVisualRequest = $0 { return true }
                            return false
                        })
                        if actions.contains(where: {
                            if case .verifiedReceiptAudio = $0 { return true }
                            if case .verifiedReceiptText = $0 { return true }
                            return false
                        }) {
                            // A tool result read out: end the turn when that playback is done.
                            if endsOneTurn { if receiptPlayback != nil { oneTurnAfterReceipt = true } else { oneTurnEndPending = true } }
                            break
                        }
                        guard let answer = machine.completedTurn?.answer else { break }
                        if textInput {
                            for sentence in replySpeechChunker.append(responseID: responseID, cumulativeText: answer, final: true) {
                                queueTextReplySpeech(sentence, responseID: responseID, ticket: ticket, transportID: transportID)
                            }
                        } else {
                            do {
                                let pcm = try await ChirpSpeech.synthesize(answer)
                                // #377: a progress notice still ending its sentence is not talked over.
                                await searchProgress.waitForCueToFinish()
                                guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                                for start in stride(from: 0, to: pcm.count, by: 48_000) {
                                    try queuePlayback(pcm.subdata(in: start..<min(start + 48_000, pcm.count)), ticket: ticket, transportID: transportID)
                                }
                                // Only now that the answer is queued: while it was synthesized nothing was playing, and
                                // the supervisor would have gone to standby before the answer.
                                if endsOneTurn { oneTurnEndPending = true }
                            } catch {
                                throw error as? VoiceFailure ?? .network
                            }
                        }
                    case .interruptOutput:
                        // #377: Claude asking for a tool sends this too: the progress notice ends its sentence and
                        // carries on during the search (it used to be cut off mid-word here).
                        if let brain = claudeBrain, brain.emittingToolCalls { searchProgress.letCurrentCueFinish(); break }
                        await searchProgress.pauseAndDrain()
                        guard generation == ticket,transport == transportID,!Task.isCancelled else{return}
                        receiptPlayback?.cancel(); receiptPlayback=nil; stopQueuedPlayback(); audio.interruptOutput()
                    case .responseProgress: break
                    case .verifiedReceiptAudio:
                        await searchProgress.finish(gentle: claudeBrain != nil)
                        guard generation == ticket,transport == transportID,!Task.isCancelled else{return}
                        guard receiptPlayback == nil else { throw VoiceFailure.invalidProtocol }
                        if !textInput || speakTextReplies {
                            guard let text = machine.completedTurn?.answer else { throw VoiceFailure.invalidProtocol }
                            let pcm = try await ChirpSpeech.synthesize(text)
                            guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                            let packets = stride(from: 0, to: pcm.count, by: 48_000).map { pcm.subdata(in: $0..<min($0 + 48_000, pcm.count)) }
                            beginReceiptPlayback(packets,ticket:ticket,transportID:transportID)
                        }
case .verifiedReceiptText(_, let text):
await searchProgress.finish(gentle: claudeBrain != nil)
guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
guard receiptPlayback == nil else { throw VoiceFailure.invalidProtocol }
if !textInput || speakTextReplies {
let pcm = try await ChirpSpeech.synthesize(text)
guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
let packets = stride(from: 0, to: pcm.count, by: 48_000).map { pcm.subdata(in: $0..<min($0 + 48_000, pcm.count)) }
beginReceiptPlayback(packets,ticket:ticket,transportID:transportID)
}
                    case .receiptRejected(let text):
                        featureTools?.cancelPending()
                        message = text
                case .inputDraft:
                    break
                case .inputText(let id, let text):
                    let lineID = transportID.uuidString + "-user-" + id
                    if claudeBrain != nil, !textInput, !id.hasPrefix("typed-") {
                        // #377: no second transcription; this exact text is what Claude answers.
                        conversationMemory?.resolveVoiceTranscript(itemID: id, text: text)
                        // Speech the Korean recognizer could not read is not shown; Claude asks again.
                        guard KoreanTranscript.acceptable(text) else { continue }
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            // A new sentence (not a VAD blip) retires the previous turn's search.
                            toolWork?.cancel(); toolWork = nil; isSearching = false; isCheckingGmail = false; searchSources = []
                            deviceConfirmation.controller.cancelSession()
                            // #377: while Claude works on the sentence (deciding, searching, writing), "잠시만요. 지금
                            // 찾아보고 있어요." after 2.5 s and "검색을 계속하고 있습니다…" every 6 s, until the answer starts.
                            progressTurnID = id
                            searchProgress.begin(owner: searchProgressOwner, question: text, localOrWeather: true,
                                                 initialDelayMS: 2_500, intervalMS: 6_000)
                        }
                    }
                    if !textInput { translationSpeechInputReceived.insert(id) }
                    if !textInput, translationSpeechPending.contains(id) {
                        translationSpeechFallback[id] = text
                        let sourceText = translationSpeechSegments[id]?.map(\.text).joined(separator: " ")
                        updateLine(id: lineID, user: true, text: sourceText.flatMap { $0.isEmpty ? nil : $0 } ?? text)
                        confirmedUserLineID = lineID
                        if !text.isEmpty { isThinking = true }
                        continue
                    }
                    let visibleText = !textInput ? translationSpeechResults.removeValue(forKey: id) ?? text : text
                    translationSpeechInputReceived.remove(id)
                    updateLine(id: lineID, user: true, text: visibleText)
                    confirmedUserLineID = lineID
                    if !visibleText.isEmpty { isThinking = true }
                    if !textInput && handleVoiceTranscript(id: id, text: visibleText, ticket: ticket, transportID: transportID) { return }
                    if textInput && ConversationVoiceStopIntent.matches(visibleText) {
                        terminate(failure: nil)
                        return
                    }
                case .outputText(let id, let text):
                    if textInput && speakTextReplies {
                        for sentence in replySpeechChunker.append(responseID: id, cumulativeText: text, final: false) {
                            queueTextReplySpeech(sentence, responseID: id, ticket: ticket, transportID: transportID)
                        }
                    }
                    if !text.isEmpty {
                        isThinking = false
                        isCheckingGmail = false
                        isSearching = text.contains("검색") && (text.contains("진행") || text.contains("하고") || text.contains("중"))
                    }
                    updateLine(id: transportID.uuidString + "-assistant-" + id, user: false, text: text)
                    case .responseEnded:
                        searchConversation?.receive(completed: machine.completedTurn)
                        captureRefreshPending = !textInput && buttonOwner == nil && !audio.inputReady
                        if !actions.contains(where:{
                            if case .toolCalls = $0 { return true }
                            if case .localVisualRequest = $0 { return true }
                            return false
                        }) {
                        isThinking = false
                        isSearching = false
                        isCheckingGmail = false
                            await searchProgress.finish(gentle: claudeBrain != nil)
                            guard generation == ticket,transport == transportID,!Task.isCancelled else{return}
                        }
                        if audio.requiresEchoSuppression { glassesInputAfter = ProcessInfo.processInfo.systemUptime + 0.2 }
                        if !machine.turnInProgress, !typedVoiceTurn, let captureID = inputWatch?.captureID {
                            inputWatch = ConversationInputWatchdog(now: WalkingClock.milliseconds, captureID: captureID)
                        }
                        message = receiptPlayback == nil ? (audio.inputSuspended ? "안경 작업이 끝나면 다시 들을게요." : "편하게 말씀해 주세요.") : "기능 결과를 안내하고 있어요."
                        if !machine.turnInProgress, receiptPlayback == nil {
                            featureTools?.answerEnded(input: machine.completedTurnInput, now: WalkingClock.seconds)
                            musicTools?.answerEnded(input: machine.completedTurnInput, now: WalkingClock.seconds)
                        }
                    case .speechStarted: oneTurnEndPending = false
                        // #377: with Claude a VAD start (room noise, the notice's own echo) is not a new request: it
                        // reset the progress notices, so "검색을 계속하고 있습니다" never came. The next sentence resets them.
                        if claudeBrain == nil { searchProgress.reset(); isSearching = false; isCheckingGmail = false; searchSources = []; toolWork?.cancel(); toolWork = nil }
                        // #377: with Claude a VAD blip (room noise) is not a new request; the next sentence retires these.
                        if claudeBrain == nil { featureTools?.cancelPending(); musicTools?.cancelPending(); deviceConfirmation.controller.cancelSession() }
                        message = "말씀을 듣고 있어요."
                    case .responseStarted:
                        // #377: Claude asking for a tool has no audio of its own: the progress notice keeps its
                        // sentence and the search starts at once (no output reset, which cut the notice off).
                        if let brain = claudeBrain, brain.emittingToolCalls {
                            searchProgress.letCurrentCueFinish()
                            message = "더 좋은 답변을 준비하고 있어요."
                            break
                        }
                        stopQueuedPlayback()
                        let continueProgress=searchProgress.preparingAnswer
                        // #377: with Claude the notice finishes its sentence while work goes on (no cut, no wait).
                        // #377: with Claude the answer waits only for the rest of a notice's sentence (no cut).
                        if claudeBrain != nil { searchProgress.letCurrentCueFinish(); await searchProgress.waitForCueToFinish() }
                        else { await searchProgress.pauseAndDrain() }
                        await buttonWork?.value
                        guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                        guard receiptPlayback == nil else { throw VoiceFailure.invalidProtocol }
                        await captureWork?.value
                        guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                        if textInput {
                            if speakTextReplies {
                                do {
                                    try await audio.beginTextResponse { [weak self] _ in
                                        guard let self, self.generation == ticket, self.transport == transportID else { return }
                                        self.reportTextReplyAudioFailure("답변은 표시했지만 음성 읽기를 연결하지 못했어요.")
                                    }
                                } catch {
                                    guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                                    reportTextReplyAudioFailure("답변은 표시했지만 음성 읽기를 연결하지 못했어요.")
                                }
                            }
                        } else { try await audio.beginResponse() }
                        guard generation == ticket, transport == transportID, !Task.isCancelled, checkPersonalizationConsent() else { return }
                        // #377: Claude's answer arrives whole: the notice stopped above stays stopped. Re-arming it here
                        // made "찾은 자료를 정리하고 있습니다." play after every answer. (A tool call also starts a
                        // response, so the notice is only paused here, and searching can resume it.)
                        if continueProgress && claudeBrain == nil {searchProgress.prepareAnswer()}
                        message = "더 좋은 답변을 준비하고 있어요."
                    case .speechStopped: message = "더 좋은 답변을 준비하고 있어요."
                    case .toolCalls(let responseID, let calls):
                        try beginTools(responseID: responseID, calls: calls, ticket: ticket, transportID: transportID)
                    case .localVisualRequest(let responseID, let input):
                        try beginLocalVisualRequest(responseID: responseID, input: input, ticket: ticket, transportID: transportID)
                    case .idleConnectionExpired:
                        guard beginIdleRecovery(ticket: ticket) else { throw VoiceFailure.network }
                        return
                    }
                }
                conversationMemory?.poll(playbackBusy:audio.isPlaying || playbackWork != nil || receiptPlayback != nil)
                refreshTextPending()
            }
        } catch {
            if generation == ticket, transport == transportID,
               !recoverFromNetworkLoss(error, ticket: ticket, transportID: transportID) {
                terminate(failure: error as? VoiceFailure ?? .network)
            }
        }
    }
    /// Reconnected prompt/history cannot create a new turn by itself. Android
    /// waits for fresh VAD only after this exact transport has actually sent PCM.
    /// A server VAD may beat the completion of a real in-flight send by 100 ms;
    /// queued/captured audio and session/tool control messages are not proof.
    private func admitRecoveredEvent(_ data: Data,ticket: UUID,transportID: UUID) async throws -> Bool {
        guard awaitingRecoveredSpeech else { return true }
        guard data.count <= 262_144,
              let event = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
              let type = event["type"] as? String else { throw VoiceFailure.invalidProtocol }
        if ["session.created","session.updated","error"].contains(type) { return true }
        guard type == "input_audio_buffer.speech_started", phase == .active, machine.ready else { return false }
        if !transportHasSentAudio, transportAudioInFlight {
            let deadline = ProcessInfo.processInfo.systemUptime + 0.1
            while generation == ticket, transport == transportID, !transportHasSentAudio, transportAudioInFlight,
                  ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds:1_000_000)
            }
        }
        try Task.checkCancellation()
        guard generation == ticket, transport == transportID, phase == .active, transportHasSentAudio else { return false }
        awaitingRecoveredSpeech = false
        return true
    }
    private func enqueue(_ text: String, ticket: UUID, captureID: UUID? = nil) throws {
        guard generation == ticket, isRunning, checkPersonalizationConsent(), let socket else { return }
        try outbound.append(text, captureID: captureID)
        startWriter(socket: socket, ticket: ticket)
    }
    private func startWriter(socket: URLSessionWebSocketTask, ticket: UUID) {
        guard writer == nil, !buttonSending else { return }
        let transportID = transport
        writer = Task { [weak self] in
            guard let self else { return }
            do {
                while self.generation == ticket, self.transport == transportID, var next = self.outbound.first {
                    guard self.checkPersonalizationConsent() else { return }
                    let captureID = self.outbound.firstCaptureID
                    if captureID == nil, let brain = self.claudeBrain {
                        // #377: Claude answers the turn; only audio and session messages reach Qwen.
                        switch brain.outbound(next) {
                        case .consumed: self.outbound.removeFirst(); continue
                        case .forward(let text): next = text
                        }
                    }
                    if captureID != nil { self.transportAudioInFlight = true }
                    do { try await socket.send(.string(next)) }
                    catch {
                        if self.generation == ticket, self.transport == transportID { self.transportAudioInFlight = false }
                        throw error
                    }
                    guard self.generation == ticket, self.transport == transportID, !Task.isCancelled, self.checkPersonalizationConsent() else { return }
                    if captureID != nil { self.transportAudioInFlight = false; self.transportHasSentAudio = true }
                    self.outbound.removeFirst()
                    if let captureID, self.inputWatch?.sentFrame(captureID: captureID) == true,
                       self.inputWatch?.retrying == true, !self.machine.turnInProgress,
                       self.phase == .active {
                        self.message = "마이크 연결을 복구했어요. 편하게 말씀해 주세요."
                    }
                }
                if self.generation == ticket, self.transport == transportID { self.writer = nil }
            } catch {
                if self.generation == ticket, self.transport == transportID,
                   !self.recoverFromNetworkLoss(VoiceFailure.network, ticket: ticket, transportID: transportID) {
                    self.terminate(failure: .network)
                }
            }
        }
    }
    private func beginLocalVisualRequest(responseID: String, input: OmniToolInput, ticket: UUID, transportID: UUID) throws {
        guard toolWork == nil else {
            machine.completeLocalVisualRequest(inputID: input.itemID)
            isThinking = false
            updateLine(id: transportID.uuidString + "-assistant-" + responseID, user: false,
                       text: "요청을 처리 중이에요. 계속 말씀해 주세요.")
            return
        }
        guard let toolExecutor else {
            machine.completeLocalVisualRequest(inputID: input.itemID)
            isThinking = false
            updateLine(id: transportID.uuidString + "-assistant-" + responseID, user: false,
                       text: "눈앞의 사진을 확인할 수 없어요. 계속 말씀해 주세요.")
            message = "편하게 말씀해 주세요."
            return
        }
        let call = OmniToolCall(responseID: responseID, callID: UUID().uuidString,
            name: "inspect_view", arguments: "{}")
        stopQueuedPlayback(); audio.interruptOutput()
        isThinking = true; message = "눈앞의 사진을 확인하고 있어요."
        toolWork = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.audio.suspendForTools([call])
                guard self.generation == ticket, self.transport == transportID,
                    self.machine.currentTurnItemID == input.itemID, !Task.isCancelled else { throw CancellationError() }
                let outputs = try await toolExecutor.execute(calls: [call], input: input)
                guard self.generation == ticket, self.transport == transportID,
                    self.machine.currentTurnItemID == input.itemID, !Task.isCancelled else { throw CancellationError() }
                guard let output = outputs.first, outputs.count == 1, output.callID == call.callID,
                    let body = try JSONSerialization.jsonObject(with: Data(output.json.utf8)) as? [String: Any] else {
                    throw VoiceFailure.invalidProtocol
                }
                let result = body["result"] as? [String: Any]
                let answer = (body["ok"] as? Bool == true && result?["fresh_image_analyzed"] as? Bool == true)
                    ? result?["untrusted_visual_evidence"] as? String : body["message"] as? String
                guard let answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw VoiceFailure.invalidProtocol
                }
                self.updateLine(id: transportID.uuidString + "-assistant-" + responseID, user: false, text: answer)
                self.isThinking = false
                self.machine.completeLocalVisualRequest(inputID: input.itemID)
                self.toolWork = nil
                self.message = "편하게 말씀해 주세요."
                self.resumeInputAfterTools(ticket: ticket)
            } catch is CancellationError {
                // A newer utterance owns the conversation; its handler resets the turn.
            } catch {
                if self.generation == ticket, self.transport == transportID {
                    self.machine.completeLocalVisualRequest(inputID: input.itemID)
                    self.toolWork = nil
                    self.isThinking = false
                    self.updateLine(id: transportID.uuidString + "-assistant-" + responseID,
                        user: false, text: "사진 확인을 완료하지 못했어요. 다시 요청해 주세요.")
                    self.resumeInputAfterTools(ticket: ticket)
                }
            }
        }
    }
    /// 기다리는 동안 진행 안내를 말하는 조회 도구 (#365). 확인 화면이나 안경 촬영처럼 다른 소리·화면이 필요한 도구는 뺀다.
    private static let progressToolNames: Set<String> = ["public_search", "current_weather", "navigate_place", "map_nearby", "map_place",
        "search_gmail", "read_gmail_message", "current_location", "read_today_schedule", "read_recent_notes"]
    private func beginTools(responseID: String, calls: [OmniToolCall], ticket: UUID, transportID: UUID) throws {
        guard let toolExecutor, toolWork == nil else { throw VoiceFailure.invalidProtocol }
        isCheckingGmail = calls.contains { ["search_gmail", "read_gmail_message"].contains($0.name) }
        isSearching = calls.contains { ["public_search", "current_weather", "navigate_place", "map_nearby"].contains($0.name) }
        stopQueuedPlayback()
        if claudeBrain == nil || !searchProgress.cueFinishing { audio.interruptOutput() }
        message = "더 좋은 답변을 준비하고 있어요."
        toolWork = Task { [weak self] in
            guard let self else { return }
            do {
                guard self.generation==ticket,self.transport==transportID,!Task.isCancelled,self.machine.toolResponseIsCurrent(responseID) else{throw CancellationError()}
                // 정보를 찾는 도구는 기다리는 동안 "잠시만요. 지금 찾아보고 있어요." 같은 안내를 말하고, 오래 걸리면
                // 10초마다 이어서 알린다. 화면이 없는 백그라운드 대화에서도 그냥 조용히 기다리지 않게 한다 (#365).
                let progressEligible=calls.contains{Self.progressToolNames.contains($0.name)}
                // 말한 내용의 최종 전사가 아직 오지 않았어도 안내는 시작한다 (#365). 전사는 첫 안내 문구를 고를 때만 쓴다.
                if progressEligible {
                    self.progressTurnID = self.machine.currentTurnItemID ?? UUID().uuidString
                    let question = self.machine.confirmedToolInput(responseID:responseID)?.transcript ?? ""
                    self.searchProgress.begin(owner:self.searchProgressOwner,question:question,
                        localOrWeather:question.isEmpty || !calls.contains{$0.name=="public_search"} || MainSearchPolicy.route(question) == .local)
                }
                let outputs: [OmniToolOutput]
                do {
                    try await self.audio.suspendForTools(calls)
                    outputs = try await OmniToolBatchRunner.run(calls: calls, executor: toolExecutor,
                        current: { [weak self] in
                            guard let self else { return false }
                            return self.checkPersonalizationConsent() && self.generation == ticket && self.transport == transportID &&
                                self.phase == .active && self.machine.toolResponseIsCurrent(responseID)
                        }, input: { [weak self] in self?.machine.confirmedToolInput(responseID: responseID) })
                } catch {
                    guard self.generation == ticket, self.transport == transportID, !Task.isCancelled,
                          self.machine.toolResponseIsCurrent(responseID) else { return }
                    let failure = try OmniProtocol.json(["ok": false, "error": "tool_unavailable",
                        "message": "요청한 정보를 확인하지 못했어요. 다시 시도해 주세요."])
                    outputs = calls.map { .init(callID: $0.callID, json: failure) }
                }
                guard self.generation == ticket, self.transport == transportID, !Task.isCancelled, self.checkPersonalizationConsent(),
                      let socket = self.socket else { return }
                if progressEligible {
                    if self.claudeBrain != nil { self.searchProgress.letCurrentCueFinish() } else { await self.searchProgress.pauseAndDrain() }
                }
                guard self.generation==ticket,self.transport==transportID,!Task.isCancelled,self.machine.toolResponseIsCurrent(responseID) else{return}
                if let request = self.communicationActions?.takeConfirmed() {
                    self.completeCommunicationHandoff(request)
                    return
                }
                let messages = try self.machine.submitToolOutputs(responseID: responseID, outputs: outputs)
                self.conversationMemory?.observeTools(calls:calls,outputs:outputs)
                self.searchSources = MainSearchEvidence.mergeSources(outputs.flatMap { output -> [MainSearchSource] in
                    guard let result = try? JSONSerialization.jsonObject(with:Data(output.json.utf8)) as? [String:Any] else { return [] }
                    return MainSearchEvidence.sources(result)
                })
                try self.outbound.appendBatch(messages)
                self.startWriter(socket: socket, ticket: ticket)
                self.toolWork = nil; self.message = "더 좋은 답변을 준비하고 있어요."
                // #377: with Claude the answer is still being written after any lookup: keep the notices going.
                if progressEligible,self.claudeBrain != nil || outputs.contains(where:{output in
                    guard let result=try? JSONSerialization.jsonObject(with:Data(output.json.utf8)) as? [String:Any] else{return false}
                    return result["ok"] as? Bool==true && !(result["evidence"] as? String ?? "").isEmpty && !MainSearchEvidence.sources(result).isEmpty
                }) {self.searchProgress.prepareAnswer()}
            } catch is CancellationError {
                // A new utterance/stop retires this task. Never clear its replacement.
                if self.generation == ticket, self.transport == transportID,
                   self.machine.toolResponseIsCurrent(responseID) {
                    // #377: a tool that gave up (its screen or input changed) answers "unavailable" so the
                    // conversation goes on, instead of ending with "AI 연결에 문제가 생겼어요".
                    if let socket = self.socket,
                       let failure = try? OmniProtocol.json(["ok": false, "error": "tool_unavailable",
                           "message": "요청한 기능을 끝까지 실행하지 못했어요. 다시 말씀해 주시면 바로 해 볼게요."]),
                       let messages = try? self.machine.submitToolOutputs(responseID: responseID,
                           outputs: calls.map { .init(callID: $0.callID, json: failure) }),
                       (try? self.outbound.appendBatch(messages)) != nil {
                        self.toolWork = nil
                        self.startWriter(socket: socket, ticket: ticket)
                    } else { self.terminate(failure: .invalidProtocol) }
                }
            } catch {
                if self.generation == ticket, self.transport == transportID { self.terminate(failure: .invalidProtocol) }
            }
        }
    }
    func observeSearchProgress(request:MainPublicSearchRequest,progress:MainSearchCoordinator.Progress) {
        guard phase == .active,searchConversation?.sessionID==request.sessionID,machine.currentTurnItemID==request.input.itemID else{return}
        searchProgress.observe(owner:searchProgressOwner,progress:progress)
    }
    private func queueTextReplySpeech(_ sentence: String, responseID: String, ticket: UUID, transportID: UUID) {
        let workID = UUID()
        let synthesis = Task { try await ChirpSpeech.synthesize(sentence) }
        replySpeechSyntheses[workID] = synthesis
        let previous = replySpeechWork
        let epoch = playbackEpoch
        replySpeechWork = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                replySpeechSyntheses.removeValue(forKey: workID)
                if replySpeechSyntheses.isEmpty { replySpeechWork = nil }
            }
            guard generation == ticket, transport == transportID, playbackEpoch == epoch, !Task.isCancelled else { return }
            do {
                let pcm = try await synthesis.value
                await searchProgress.waitForCueToFinish()
                guard generation == ticket, transport == transportID, playbackEpoch == epoch, !Task.isCancelled else { return }
                for start in stride(from: 0, to: pcm.count, by: 48_000) {
                    try queuePlayback(pcm.subdata(in: start..<min(start + 48_000, pcm.count)), ticket: ticket, transportID: transportID)
                }
            } catch {
                guard generation == ticket, transport == transportID, !Task.isCancelled else { return }
                reportTextReplyAudioFailure("답변은 표시했지만 음성 읽기를 연결하지 못했어요.")
            }
        }
    }
    private func queuePlayback(_ pcm: Data, ticket: UUID, transportID: UUID) throws {
        // Keep socket reads independent of the speaker FIFO so VAD can interrupt TTS.
        // shortcut: cap pending PCM at 8 MB; use a streaming channel if replies exceed this budget.
        guard playbackQueueBytes + pcm.count <= 8_000_000 else { throw VoiceFailure.overloaded }
        // #366: 왼쪽 버튼으로 끝내는 중이면 "대화를 종료합니다" 위에 답변이 겹치지 않게 버린다.
        guard closingFromButton != generation else { return }
        playbackQueue.append(pcm)
        playbackQueueBytes += pcm.count
        assert(playbackQueueBytes <= 8_000_000)
        guard playbackWork == nil else { return }
        // #366: 답변 음성이 나오기 시작할 때도 볼륨을 본다. 낮으면(25% 이하) 알린다. 백그라운드·잠금에서도 같다.
        checkConversationVolume(AVAudioSession.sharedInstance().outputVolume)
        let epoch = playbackEpoch
        #if DEBUG
        NSLog("[TanosiVoice] #366 answer playback started")
        #endif
        playbackWork = Task { [weak self] in
            guard let self else { return }
            while self.generation == ticket, self.transport == transportID,
                  self.playbackEpoch == epoch, !Task.isCancelled, !self.playbackQueue.isEmpty {
                let next = self.playbackQueue.removeFirst()
                self.playbackQueueBytes -= next.count
                do { try await self.audio.playStreaming(next) }
                catch is CancellationError { break }
                catch {
                    if self.generation == ticket, self.transport == transportID,
                       self.playbackEpoch == epoch {
                        self.stopQueuedPlayback()
                        if self.textInput { self.reportTextReplyAudioFailure("답변은 표시했지만 음성 읽기를 연결하지 못했어요.") }
                        else { self.terminate(failure: error as? VoiceFailure ?? .audioUnavailable) }
                    }
                    break
                }
            }
            #if DEBUG
            NSLog("[TanosiVoice] #366 answer playback queue drained current=%d", self.playbackEpoch == epoch ? 1 : 0)
            #endif
            if self.playbackEpoch == epoch { self.playbackWork = nil }
        }
    }
    private func stopQueuedPlayback() {
        playbackEpoch = UUID()
        playbackWork?.cancel(); playbackWork = nil
        replySpeechWork?.cancel(); replySpeechWork = nil
        replySpeechSyntheses.values.forEach { $0.cancel() }; replySpeechSyntheses.removeAll()
        replySpeechChunker = SpeechSentenceChunker()
        playbackQueue.removeAll(keepingCapacity: true)
        playbackQueueBytes = 0
    }

    /// `oneTurn`: started by one-turn mode ("한 번씩만"); it is dropped if "계속 대화" is chosen while the notice plays.
    /// The quiet-time standby (30 seconds of silence) does not depend on that setting.
    private func enterWakeStandby(ticket: UUID, oneTurn: Bool = false, endIfNoticeFails: Bool = false) {
        guard standbyTransition == nil, let sessionID = currentSessionID else { return }
        let preparedNotice = standbyNoticePCM
        standbyNoticePCM = nil
        enteringWakeStandby = true
        standbyTransition = Task { [weak self] in
            guard let self, self.generation == ticket else { return }
            let notice = "대기모드로 전환합니다."
            self.message = notice
            self.audio.suppressMicrophone(true)
            let announced = await self.audio.playStartupNotice {
                if let preparedNotice { return try await preparedNotice.value }
                return try await ChirpSpeech.synthesize(notice)
            }
            guard self.generation == ticket, !Task.isCancelled else { return }
            guard announced else {
                self.standbyTransition = nil
                self.enteringWakeStandby = false
                // 말로 요청한 대기 전환은 이미 서버 수신을 끊었다. 대화를 이어 갈 수 없으니 끝낸다 (#366).
                if endIfNoticeFails {
                    self.terminate(failure: nil)
                    self.message = "대기모드 안내를 재생하지 못해 대화를 끝냈어요. 다시 시작해 주세요."
                    return
                }
                self.audio.suppressMicrophone(false)
                self.message = "대기모드 안내를 재생하지 못했어요. 잠시 후 다시 시도해 주세요."
                self.quietWindow = ConversationCueQuietWindow(startedAt: WalkingClock.seconds)
                return
            }
            if oneTurn && self.followUpEnabled() {
                // "계속 대화" was chosen meanwhile: keep the conversation and listen again, as when the notice fails.
                self.standbyTransition = nil
                self.enteringWakeStandby = false
                self.audio.suppressMicrophone(false)
                self.message = "편하게 말씀해 주세요."
                self.quietWindow = ConversationCueQuietWindow(startedAt: WalkingClock.seconds)
                return
            }
            self.standbyTransition = nil
            self.terminate(failure: nil)
            self.enteringWakeStandby = true
            let idleTicket = self.generation
            self.message = "호출어 대기를 준비하고 있어요."
            await self.awaitStoppedAudio()
            guard self.generation == idleTicket else { return }
            // 대화가 끝나 안경 마이크가 비었으니, 대화 중 찍은 사진을 먼저 가져온다 (#365). 안경이 파일 모드·Wi-Fi로
            // 바뀌는 동안에는 대화가 없으므로 연결이 끊길 일이 없고, 가져오기가 끝나면 아래에서 호출어 대기를 다시 연다.
            self.message = "대화 중 찍은 사진을 가져오고 있어요."
            await self.importGlassesMediaBeforeStandby?()
            guard self.generation == idleTicket else { return }
            self.message = "호출어 대기를 준비하고 있어요."
            await self.yieldGlassesMedia?()
            guard self.generation == idleTicket else { return }
            self.standbySessionID = sessionID
            await self.wakeStandby?.beginListening(sessionID: sessionID)
            guard self.generation == idleTicket else { return }
            if case .failed = self.wakeState { return }
        }
    }
    private func startCapture(ticket: UUID, restarting: Bool = false) async throws {
        guard generation == ticket, let lease, activities.owns(lease),
              let captureID = inputWatch?.captureID, !navigationHeld, !walkingAudio.busy,
              !audio.isPlaying else { throw VoiceFailure.busy }
        do { try await audio.start(restartGlassesInput: restarting, onPCM: { [weak self] pcm in
            self?.physicalTrace("first pcm received", once: true)
            guard let self, self.generation == ticket,
                  self.phase == .active || (self.audio.fromGlasses && self.phase == .preparing && self.machine.ready),
                  self.inputWatch?.captureID == captureID else { return }
            guard self.buttonOwner == nil, !self.navigationHeld, !self.walkingAudio.busy else { return }
            guard self.glassesInputAllowed() else { return }
                self.appendTranslationSpeechPCM(pcm)
            self.quietWindow.observe(pcm, at: WalkingClock.seconds)
            do {
                try self.enqueue(OmniProtocol.appendAudio(pcm), ticket: ticket, captureID: captureID)
                self.lastForwardedPCMAt = ProcessInfo.processInfo.systemUptime
                self.physicalTrace("first pcm sent to server", once: true)
            }
            catch VoiceFailure.overloaded {
                self.recoverFromAudioBackpressure(ticket: ticket)
            } catch { self.terminate(failure: error as? VoiceFailure ?? .invalidProtocol) }
        }, onFailure: { [weak self] failure in
            guard let self, self.generation == ticket, self.inputWatch?.captureID == captureID else { return }
            self.terminate(failure: failure)
        }) } catch { throw error as? VoiceFailure ?? VoiceFailure.audioUnavailable }
    }
    private func appendTranslationSpeechPCM(_ pcm: Data) {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { speechCaptureExceeded = speechCaptureItemID != nil; return }
        if claudeBrain != nil { dictation.append(pcm) }
        speechPreRoll.append(pcm)
        let preRollLimit = speechPreRollHeld ? Self.translationSpeechMaximumPCMBytes : Self.translationSpeechPreRollBytes
        if speechPreRoll.count > preRollLimit {
            speechPreRoll.removeSubrange(0..<(speechPreRoll.count - preRollLimit))
        }
        guard speechCaptureItemID != nil, !speechCaptureExceeded else { return }
        guard pcm.count <= Self.translationSpeechMaximumPCMBytes - speechCapture.count else {
            speechCaptureExceeded = true; speechCapture.removeAll(keepingCapacity: false); return
        }
        speechCapture.append(pcm)
        if let itemID = speechCaptureItemID { try? flushTranslationSpeechCapture(itemID: itemID) }
    }
    private func beginTranslationSpeechCapture(itemID: String, ticket: UUID, transportID: UUID) {
        speechCaptureItemID = itemID; speechCapture = speechPreRoll; speechCaptureExceeded = false
        speechPreRollHeld = false
        translationSpeechPending.insert(itemID)
        translationSpeechSentBytes[itemID] = 0
        let socket = LiveTranslationSocket()
        translationSpeechSockets[itemID] = socket
        translationSpeechStarts[itemID] = Task { [weak self] in
            guard let self else { return false }
            do {
                let configuration = try TranslationConfiguration(targetLanguage: "en", includeAudio: false, turnDetection: .serverVAD)
                try await socket.start(configuration: configuration, installationID: Self.installationID(), onEvent: { [weak self] event in
                    guard let self, self.generation == ticket, self.transport == transportID,
                          self.translationSpeechPending.contains(itemID) else { return }
                    if case let .source(sourceID, text, _, _, _) = event {
                        self.receiveTranslationSpeech(text, sourceID: sourceID, itemID: itemID, transportID: transportID)
                    }
                }, onFailure: { _ in })
                try self.flushTranslationSpeechCapture(itemID: itemID)
                return true
            } catch { return false }
        }
    }
    private func flushTranslationSpeechCapture(itemID: String) throws {
        guard speechCaptureItemID == itemID, !speechCaptureExceeded,
              let socket = translationSpeechSockets[itemID], socket.phase == .active else { return }
        var offset = translationSpeechSentBytes[itemID] ?? 0
        while offset < speechCapture.count {
            let end = min(offset + 16_000, speechCapture.count)
            try socket.send(speechCapture.subdata(in: offset..<end))
            offset = end
        }
        translationSpeechSentBytes[itemID] = offset
    }
    private func receiveTranslationSpeech(_ text: String, sourceID: String, itemID: String, transportID: UUID) {
        var segments = translationSpeechSegments[itemID] ?? []
        if let index = segments.firstIndex(where: { $0.id == sourceID }) {
            segments[index].text = text
        } else {
            segments.append((sourceID, text))
        }
        translationSpeechSegments[itemID] = segments
        let transcript = segments.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty, transcript.utf16.count <= 12_000 else { return }
        let lineID = transportID.uuidString + "-user-" + itemID
        updateLine(id: lineID, user: true, text: transcript)
        confirmedUserLineID = lineID
    }
    private func finishTranslationSpeechCapture(ticket: UUID, transportID: UUID) {
        guard let itemID = speechCaptureItemID else { return }
        let pcm = speechCapture, exceeded = speechCaptureExceeded
        let sentBytes = translationSpeechSentBytes[itemID] ?? 0
        speechCaptureItemID = nil; speechCapture = Data(); speechCaptureExceeded = false
        speechPreRoll.removeAll(keepingCapacity: true); speechPreRollHeld = false
        translationSpeechWork[itemID]?.cancel()
        translationSpeechWork[itemID] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.translationSpeechSockets.removeValue(forKey: itemID)?.cancel()
                self.translationSpeechStarts.removeValue(forKey: itemID)
                self.translationSpeechSegments.removeValue(forKey: itemID)
                self.translationSpeechSentBytes.removeValue(forKey: itemID)
                self.translationSpeechWork.removeValue(forKey: itemID)
            }
            do {
                guard !exceeded, !pcm.isEmpty, pcm.count.isMultiple(of: 2),
                      await self.translationSpeechStarts[itemID]?.value == true,
                      let socket = self.translationSpeechSockets[itemID] else { throw VoiceFailure.invalidProtocol }
                for offset in stride(from: sentBytes, to: pcm.count, by: 16_000) {
                    try Task.checkCancellation()
                    try socket.send(pcm.subdata(in: offset..<min(offset + 16_000, pcm.count)))
                }
                try await socket.finish()
                let transcript = self.translationSpeechSegments[itemID]?.map(\.text).joined(separator: " ")
                self.applyTranslationSpeechTranscript(transcript, itemID: itemID, ticket: ticket, transportID: transportID)
            } catch {
                self.applyTranslationSpeechTranscript(nil, itemID: itemID, ticket: ticket, transportID: transportID)
            }
        }
    }
    private func applyTranslationSpeechTranscript(_ transcript: String?, itemID: String, ticket: UUID, transportID: UUID) {
        guard generation == ticket, transport == transportID else { return }
        translationSpeechPending.remove(itemID)
        let inputAlreadyReceived = translationSpeechInputReceived.remove(itemID) != nil
        let value = transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
        let final = value?.isEmpty == false ? value : nil
        conversationMemory?.resolveVoiceTranscript(itemID: itemID, text: final)
        conversationMemory?.poll(playbackBusy: audio.isPlaying || playbackWork != nil || receiptPlayback != nil)
        if let final {
            translationSpeechFallback[itemID] = nil
            if !inputAlreadyReceived { translationSpeechResults[itemID] = final }
            updateLine(id: transportID.uuidString + "-user-" + itemID, user: true, text: final)
            confirmedUserLineID = transportID.uuidString + "-user-" + itemID
            if handleVoiceTranscript(id: itemID, text: final, ticket: ticket, transportID: transportID) { return }
        } else if let fallback = translationSpeechFallback.removeValue(forKey: itemID) {
            updateLine(id: transportID.uuidString + "-user-" + itemID, user: true, text: fallback)
            confirmedUserLineID = transportID.uuidString + "-user-" + itemID
            if handleVoiceTranscript(id: itemID, text: fallback, ticket: ticket, transportID: transportID) { return }
        }
    }
    /// "대기 모드로 전환해" (#366): 말로 대기모드로 넘긴다. AI가 이 말에 답하지 않게 답변과 서버 수신을 끊고,
    /// 30초 조용할 때와 같은 대기 전환(안내 → 대화 끝 → 사진 가져오기 → 호출어 대기)을 쓴다. 넘겼으면 true.
    @discardableResult private func handleStandbyRequest(_ text: String, itemID: String) -> Bool {
        guard !textInput, phase == .active, standbyTransition == nil, closingFromButton != generation,
              ConversationStandbyIntent.matches(text), standbyRequestItems.insert(itemID).inserted else { return false }
        guard audio.fromGlasses, wakeStandby?.registered == true, currentSessionID != nil else {
            // 대기모드로 기다릴 수 없으면 이유를 알려 주고 대화를 이어 간다. AI 답변은 그대로 둔다.
            let notice = wakeStandby?.registered == true
                ? "휴대폰 마이크로 대화할 때는 대기 모드가 없어요. 안경 마이크로 대화하면 대기 모드로 바꿀 수 있어요."
                : "호출어 '타노시'가 등록되지 않아 대기 모드로 기다릴 수 없어요. 호출어를 먼저 등록해 주세요."
            message = notice
            updateLine(id: generation.uuidString + "-assistant-notice-" + UUID().uuidString, user: false, text: notice)
            return false
        }
        #if DEBUG
        NSLog("[TanosiVoice] standby requested by voice")
        #endif
        transport = UUID()
        claudeBrain?.cancel()
        toolWork?.cancel(); toolWork = nil; toolExecutor?.reset()
        receiptPlayback?.cancel(); receiptPlayback = nil
        stopQueuedPlayback(); audio.interruptOutput()
        enterWakeStandby(ticket: generation, endIfNoticeFails: true)
        return true
    }
    private func handleVoiceTranscript(id: String, text: String, ticket: UUID, transportID: UUID) -> Bool {
        guard handledVoiceTranscripts.insert(id).inserted else { return false }
        if handleStandbyRequest(text, itemID: id) { return true }
        // Skipped when the model's `voice_command` already ran it for this item (the transcript can arrive later).
        if let command = ConversationVoiceCommand.detect(text), !ConversationVoiceCommand.ranRecently(command, itemID: id),
           let outcome = onVoiceCommand?(command) {
            let reply = outcome.message
            // The model hears the same words and may call `voice_command` for this very item: it must not run it twice.
            // Only a command that ran is noted, so a failed one can still be run by the model.
            if outcome.ok { ConversationVoiceCommand.noteRun(command, itemID: id) }
            switch command {
            case .followUpOn, .followUpOff:
                // The mode is set; the model still answers this turn out loud ("알겠어요"). In one-turn mode the
                // turn then ends after that answer, like every answer from now on.
                message = reply
                return false
            case .timeMachineOn, .timeMachineOff, .timeMachineSave:
                // The app has run it. The conversation keeps going, so the next command ("타임머신 저장", "타임머신 꺼")
                // can be said while the time machine runs. False keeps the receive loop running: true would end it.
                recordMacroAnswer(text, answer: reply)
                message = reply
                return false
            }
        }
if handleAlbumCreation(text) {
terminate(failure: nil); return true
}
        if let albumName = ConversationAlbumFindIntent.detect(text), onAlbumFind?(albumName) == true {
            recordAlbumFind(albumName, utterance: text)
            terminate(failure: nil); return true
        }
        if let intent = ConversationAlbumShareIntent.detect(text), onAlbumShare?(intent) == true {
            recordAlbumShare(intent, utterance: text)
            terminate(failure: nil); return true
        }
        if claudeBrain == nil, let action = ConversationQuickAction.detect(text), onQuickAction?(action, false) == true {
            recordQuickAction(action, utterance: text, typed: false)
            terminate(failure: nil); return true
        }
        guard generation == ticket, transport == transportID else { return true }
        if ConversationVoiceStopIntent.matches(text) { terminate(failure: nil); return true }
        return false
    }
    /// One-turn mode ("한 번씩만"), after an answer: wait for the wake word when the conversation uses the glasses
    /// microphone and "타노시" is registered. Otherwise nothing could wake it again, so the conversation keeps going and
    /// says why once per conversation (and offers the wake word registration when it is missing).
    private func endTurnForOneTurnMode(ticket: UUID) {
        oneTurnEndPending = false
        // Switched back to "계속 대화" after the end was scheduled: keep talking.
        guard !followUpEnabled() else { return }
        let registered = wakeStandby?.registered == true
        if audio.fromGlasses && registered { enterWakeStandby(ticket: ticket, oneTurn: true); return } // 백그라운드에서도 대기모드로 (#365)
        guard !oneTurnNoticeShown else { return }
        oneTurnNoticeShown = true
        let notice = !registered
            ? "호출어 '타노시'가 등록되지 않아 대기 모드로 기다릴 수 없어요. 등록하기 전까지는 대화를 이어 갈게요."
            : "휴대폰 마이크로 대화할 때는 대기 모드가 없어 대화를 이어 갈게요. 안경 마이크로 대화하면 대답 후 호출어를 기다려요."
        message = notice
        updateLine(id: generation.uuidString + "-assistant-notice-" + UUID().uuidString, user: false, text: notice)
        if !registered, wakeStandby != nil, !inBackground {
            wakeRegistrationReason = "한 번씩만 모드에서는 대답 후 '타노시'라고 불러야 다시 대화해요. 안경 마이크로 호출어를 등록해 주세요."
        }
    }
    private func beginReceiptPlayback(_ packets:[Data],ticket:UUID,transportID:UUID) {
        receiptPlayback = Task { [weak self] in
            guard let self else { return }
            await self.searchProgress.waitForCueToFinish()
            do {
                try await DeviceReceiptPlayback.play(packets,
                    current:{ [weak self] in self?.checkPersonalizationConsent() == true && self?.generation == ticket && self?.transport == transportID && self?.phase == .active },
                    capacity:{ [weak self] in self?.audio.availablePlaybackBytes ?? 0 },
                    playing:{ [weak self] in self?.audio.isPlaying ?? false },
                    append:{ [weak self] pcm in guard let self else { throw CancellationError() };try self.audio.play(pcm) })
                guard self.generation == ticket,self.transport == transportID,!Task.isCancelled else { return }
                self.receiptPlayback=nil
                if self.oneTurnAfterReceipt { self.oneTurnAfterReceipt = false; self.oneTurnEndPending = true }
                self.conversationMemory?.poll(playbackBusy:self.audio.isPlaying || self.playbackWork != nil)
                self.featureTools?.answerEnded(input:self.machine.completedTurnInput,now:WalkingClock.seconds)
                self.musicTools?.answerEnded(input:self.machine.completedTurnInput,now:WalkingClock.seconds)
                self.message = self.audio.inputSuspended ? "안경 작업이 끝나면 다시 들을게요." : "편하게 말씀해 주세요."
                self.refreshTextPending()
            } catch is CancellationError { }
            catch {
                if self.generation == ticket,self.transport == transportID,!Task.isCancelled {
                    if self.textInput {
                        self.receiptPlayback = nil
                        self.reportTextReplyAudioFailure("답변은 표시했지만 음성 읽기를 연결하지 못했어요.")
                        self.refreshTextPending()
                    } else {
                        self.terminate(failure:.audioUnavailable)
                        self.message="기능 결과 음성을 재생하지 못했어요. 같은 작업을 다시 요청하기 전에 결과를 확인해 주세요."
                    }
                }
            }
        }
    }
    private func completeCommunicationHandoff(_ request: ConfirmedCommunication) {
        // The phone confirmation authorizes this handoff; no generated voice
        // success sentence is needed. Never let the OS and AI own audio together.
        guard phase == .active, !navigationHeld, !walkingAudio.busy else {
            terminate(failure: nil); message = "다른 음성이 사용 중이어서 전화·문자를 실행하지 않았어요."; return
        }
        terminate(failure: nil)
        let ticket = generation, retirement = cleanup
        message = "AI 대화를 종료하고 전화·문자 화면을 준비하고 있어요."
        screenWork = Task { [weak self] in
            await retirement?.value
            guard let self, self.generation == ticket, !Task.isCancelled, self.phase == .idle,
                  self.cleanup == nil, self.lease == nil, !self.navigationHeld, !self.walkingAudio.busy else { return }
            defer { if self.generation == ticket { self.screenWork = nil } }
            do {
                let valid = try await PhoneContactSearch.revalidate(request.contact)
                guard self.generation == ticket, !Task.isCancelled else { return }
                guard valid else { self.message = "연락처가 바뀌었거나 접근할 수 없어 실행하지 않았어요. 다시 요청해 주세요."; return }
                self.communicationUI.open(request, allowed: { [weak self] in
                    guard let self else { return false }
                    return self.generation == ticket && self.phase == .idle && self.cleanup == nil && self.lease == nil && !self.navigationHeld && !self.walkingAudio.busy
                }) { [weak self] result in
                    // Opening the Phone app can background TANOCI and end the
                    // old voice generation. Preserve the OS receipt for return;
                    // the UI adapter correlates callbacks and blocks new starts
                    // until this native request actually retires.
                    guard let self, !self.isRunning else { return }
                    self.message = result.message
                }
            } catch {
                guard self.generation == ticket, !Task.isCancelled else { return }
                self.message = "연락처나 권한을 확인하지 못해 전화·문자를 실행하지 않았어요."
            }
        }
    }
    /// #377: something that needs the glasses' microphone free (a photo): it runs once the answer has been spoken
    /// and the conversation has ended; then the wake-word standby comes back.
    private var afterAnswer: (window: ConversationHandoffWindow, run: @MainActor () async -> String?)?
    func runAfterAnswer(_ run: @escaping @MainActor () async -> String?) -> Bool {
        guard isRunning, !textInput, afterAnswer == nil else { return false }
        afterAnswer = (ConversationHandoffWindow(), run); return true
    }
    private func completeAfterAnswer() -> Bool {
        guard phase == .active, receiptPlayback == nil, var pending = afterAnswer else { return false }
        switch pending.window.decide(sameInput: true, claude: true, now: WalkingClock.seconds,
                                     playing: audio.isPlaying || playbackWork != nil, turnBusy: machine.turnInProgress) {
        case .wait: afterAnswer = pending; return true
        case .drop: afterAnswer = nil; return false
        case .take:
            afterAnswer = nil
            // The same verified path as the 30-second quiet standby (#365): notice, end, wait for the audio to stop,
            // import the photos taken (Wi-Fi), then listen for the wake word. A separate sequence here left the
            // photo import at 0% without the Wi-Fi join prompt.
            if audio.fromGlasses, wakeStandby?.registered == true, currentSessionID != nil {
                enterWakeStandby(ticket: generation)
            } else {
                let ticket = generation
                terminate(failure: nil)
                Task { [weak self] in
                    guard let self, self.generation != ticket || !self.isRunning else { return }
                    if let note = await pending.run() { self.message = note }
                }
            }
            return true
        }
    }
    private func completeScreenHandoff() {
        if completeAfterAnswer() { return }
        if phase == .active, receiptPlayback == nil, !navigationHeld, !walkingAudio.busy,
           let song = musicTools?.takeReady(input: machine.completedTurnInput,
               now: WalkingClock.seconds, playing: audio.isPlaying || playbackWork != nil, turnBusy: machine.turnInProgress) {
            // #377: end the conversation, wait until its audio session is released, then play.
            terminate(failure: nil)
            let ticket = generation, retirement = cleanup
            screenWork = Task { [weak self] in
                await retirement?.value
                guard let self, self.generation == ticket, !Task.isCancelled, self.phase == .idle else { return }
                if self.musicTools?.playPrepared(song) == nil {
                    self.message = ClaudeFeatureTools.musicTracks().isEmpty
                        ? "앱에 넣은 노래가 없어요. 음악 화면에서 노래를 먼저 추가해 주세요."
                        : "노래를 재생하지 못했어요. 음악 화면에서 다시 시도해 주세요."
                }
                if self.generation == ticket { self.screenWork = nil }
            }
            return
        }
        guard phase == .active, receiptPlayback == nil, !navigationHeld, !walkingAudio.busy,
              let feature = featureTools?.takeReady(input: machine.completedTurnInput,
                  now: WalkingClock.seconds, playing: audio.isPlaying || playbackWork != nil, turnBusy: machine.turnInProgress) else { return }
        // Stop microphone/socket first, then wait for actual AVAudioSession
        // retirement before a destination view can acquire camera/audio resources.
        resumeAfterFeature = (textInput, Date())
        terminate(failure: nil)
        let ticket = generation, retirement = cleanup
        screenWork = Task { [weak self] in
            await retirement?.value
            guard let self, self.generation == ticket, !Task.isCancelled, self.phase == .idle else { return }
            _ = self.featureTools?.openPrepared(feature)
            if self.generation == ticket { self.screenWork = nil }
        }
    }
    // The SDK stream has no verified acoustic echo cancellation. Match Android's
    // admission policy: discard during the response and until physical output
    // drains plus its 200 ms tail. Phone voiceChat retains its existing VAD path.
    private func glassesInputAllowed() -> Bool {
        guard audio.requiresEchoSuppression else { return true }
        let now = ProcessInfo.processInfo.systemUptime
        if toolWork == nil && (machine.turnInProgress || audio.isPlaying) { return true }
        if !liveness.expectsMicrophoneFrames || audio.isPlaying || receiptPlayback != nil || toolWork != nil {
            glassesInputAfter = now + 0.2; return false
        }
        return now >= max(glassesInputAfter,audio.inputEchoTailUntil)
    }
    private func scheduleCapture(ticket: UUID, resumed: Bool) {
        guard captureWork == nil else { return }
        if resumed { inputWatch = ConversationInputWatchdog(now:WalkingClock.milliseconds) }
        captureWork = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.startCapture(ticket:ticket, restarting: !resumed)
                guard self.generation == ticket, !Task.isCancelled else { return }
                self.captureWork = nil
                if resumed { self.message = "편하게 말씀해 주세요." }
                self.captureRecheckAfter = WalkingClock.milliseconds + 8_000
                self.quietWindow = ConversationCueQuietWindow(startedAt:WalkingClock.seconds)
            } catch {
                if self.generation == ticket { self.terminate(failure:error as? VoiceFailure ?? .audioUnavailable) }
            }
        }
    }
    private func resumeInputAfterTools(ticket: UUID) {
        guard !textInput else { return }
        guard buttonOwner == nil else { return }
        guard phase == .active, audio.needsResume, captureWork == nil, toolWork == nil,
              receiptPlayback == nil, !machine.turnInProgress, writer == nil, outbound.first == nil,
              !navigationHeld, !walkingAudio.busy, !audio.isPlaying, glassesInputAllowed() else { return }
        scheduleCapture(ticket:ticket,resumed:true)
    }
    private func checkMicrophoneInput(ticket: UUID) -> Bool {
        guard !textInput else { return true }
        guard buttonOwner == nil else { return true }
        if audio.needsResume { resumeInputAfterTools(ticket: ticket); return true }
        // A native SDK restart can take seconds. Keep heartbeat supervision alive
        // without consuming/resetting the watchdog's one permitted capture retry.
        guard captureWork == nil, WalkingClock.milliseconds >= captureRecheckAfter else { return true }
        let enabled = phase == .active && audio.inputReady && liveness.expectsMicrophoneFrames &&
            outbound.first == nil && !transportAudioInFlight &&
            !navigationHeld && !walkingAudio.busy && !audio.isPlaying && receiptPlayback == nil && glassesInputAllowed()
        guard let action = inputWatch?.poll(now: WalkingClock.milliseconds, enabled: enabled) else { return true }
        switch action {
        case .restartCapture:
            message = "마이크 연결을 다시 확인하고 있어요."
            scheduleCapture(ticket:ticket,resumed:false); return true
        case .microphoneMissing:
            terminate(failure: .audioUnavailable)
            message = "AI 서버는 연결됐지만 마이크 소리가 들어오지 않아요. 연결과 마이크를 확인한 뒤 다시 시작해 주세요."
            return false
        }
    }
    private func refreshListeningState() {
        let wasListening = isListening
        let acceptingInterruption = toolWork == nil && (machine.turnInProgress || audio.isPlaying)
        isListening = phase == .active && !textInput && buttonOwner == nil &&
            !captureRefreshPending && captureWork == nil &&
            (liveness.expectsMicrophoneFrames || acceptingInterruption) && audio.inputReady &&
            !navigationHeld && !walkingAudio.busy &&
            (acceptingInterruption || ProcessInfo.processInfo.systemUptime >= audio.inputEchoTailUntil)
        if isListening { wakingFromStandby = false }
        if isListening && !wasListening { listeningSince = WalkingClock.seconds }
        if isListening != wasListening { physicalTrace("listening=\(isListening)") }
#if DEBUG
        let now = WalkingClock.seconds
        if !isListening && phase == .active &&
            now - lastListeningDiagnosticAt >= 5 {
            lastListeningDiagnosticAt = now
            NSLog("TanosiVoice listening blocked: status=%@ textInput=%@ buttonOwner=%@ navigationHeld=%@ walkingBusy=%@ capturePending=%@ captureWork=%@ expectsFrames=%@ inputReady=%@ playing=%@ receipt=%@ echoTail=%f lastGlassesPCM=%f forwardedPCM=%f",
                  message,
                  String(textInput), String(buttonOwner != nil), String(navigationHeld), String(walkingAudio.busy),
                  String(captureRefreshPending), String(captureWork != nil), String(liveness.expectsMicrophoneFrames),
                  String(audio.inputReady), String(audio.isPlaying), String(receiptPlayback != nil), audio.inputEchoTailUntil,
                  audio.lastGlassesPCMAt, lastForwardedPCMAt)
        }
#endif
    }
    private func refreshCaptureAfterResponse(ticket: UUID) {
        guard captureRefreshPending, phase == .active, !machine.turnInProgress,
              receiptPlayback == nil, captureWork == nil, !audio.isPlaying,
              !navigationHeld, !walkingAudio.busy,
              ProcessInfo.processInfo.systemUptime >= audio.inputEchoTailUntil else { return }
        captureRefreshPending = false
        if audio.fromGlasses && audio.inputSuspended { scheduleCapture(ticket: ticket, resumed: true) }
    }
    private func beginIdleRecovery(ticket: UUID) -> Bool {
        guard !textInput else { return false }
        guard buttonOwner == nil, buttonWork == nil, phase == .active, audio.inputReady, captureWork == nil, receiptPlayback == nil, let lease,
              liveness.beginIdleRecovery(now: WalkingClock.milliseconds,
                  quiet: quietWindow.allowsCue(at: WalkingClock.seconds,
                      turnInProgress: machine.turnInProgress, playing: audio.isPlaying),
                  playing: audio.isPlaying, cueBusy: navigationHeld || walkingAudio.busy,
                  ownsResources: activities.owns(lease)), checkPersonalizationConsent() else { return false }
restartVoiceTransport(ticket: ticket, message: "AI 음성 연결을 다시 확인하고 있어요.")
return true
}
private func recoverFromAudioBackpressure(ticket: UUID) {
guard generation == ticket, phase == .active, liveness.beginCongestionRecovery() else { return }
restartVoiceTransport(ticket: ticket, message: "음성 연결을 복구하고 있어요. 방금 말씀은 다시 들려주세요.")
}
private func restartVoiceTransport(ticket: UUID, message: String) {
        stopQueuedPlayback()
        // 끊긴 연결의 보조 전사와 앞부분 소리를 정리한다 (#365 리뷰). 남으면 새 연결의 첫 발화에 이전 소리가 섞이고
        // 이전 전사 소켓이 대화가 끝날 때까지 남는다.
        if let itemID = speechCaptureItemID {
            translationSpeechWork.removeValue(forKey: itemID)?.cancel()
            translationSpeechStarts.removeValue(forKey: itemID)?.cancel()
            translationSpeechSockets.removeValue(forKey: itemID)?.cancel()
            translationSpeechPending.remove(itemID); translationSpeechSentBytes.removeValue(forKey: itemID)
            translationSpeechSegments.removeValue(forKey: itemID)
        }
        speechCaptureItemID = nil; speechCapture = Data(); speechCaptureExceeded = false
        speechPreRoll.removeAll(keepingCapacity: true); speechPreRollHeld = false
        // 재생 중이던 답변 음성 작업을 정리한다 (#365). 취소된 재생은 핸들을 지우지 않아, 남으면 다음 답변 수신이
        // invalidProtocol로 끝나고 마이크 재개 조건도 계속 실패한다.
        receiptPlayback?.cancel(); receiptPlayback = nil
        toolWork?.cancel(); toolWork = nil; toolExecutor?.reset(); claudeBrain?.cancel()
        conversationMemory?.poll(playbackBusy:false)
        weatherConversation?.reset()
        searchConversation?.reset()
        searchSources = []
        featureTools?.cancelPending()
        deviceConfirmation.controller.cancelSession()
phase = .reconnecting; self.message = message
        isThinking = false
        audio.suppressMicrophone(true)
        transport = UUID(); let nextTransport = transport
        awaitingRecoveredSpeech = true; transportHasSentAudio = false; transportAudioInFlight = false
        reader?.cancel(); reader = nil; writer?.cancel(); writer = nil
        supervisor?.cancel(); supervisor = nil; heartbeat?.close(); heartbeat = nil
        deadline?.cancel(); deadline = nil; connectionDeadline = nil; startup?.cancel()
        startupGreetingPCM?.cancel(); startupGreetingPCM = nil
        outputWarmup = nil
        physicalGreetingPlayback?.cancel(); physicalGreetingPlayback = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        session?.invalidateAndCancel(); session = nil
        machine = OmniProtocol(tools: machineToolConfiguration,pastConversation:conversationMemory?.reference ?? "",userProfile:userProfile()); outbound = VoiceSendQueue(limit: 2_000_000, messageLimit: 1_024)
        // Same capture/lease and fresh broker authorization. Completed history
        // is reference text only; no audio/tool replay or response.create.
        startup = Task { [weak self] in
            await self?.openTransport(ticket: ticket, transportID: nextTransport, recovering: true)
        }
    }
    private func checkResponseDeadline() -> Bool {
        guard let failure = liveness.poll(now: WalkingClock.milliseconds) else { return true }
        terminate(failure: .timeout); message = failure.message; return false
    }
    private func checkConnectionDeadline() -> Bool {
        guard let connectionDeadline, WalkingClock.milliseconds >= connectionDeadline else { return true }
        #if DEBUG
        NSLog("[TanosiVoice] broker or WebSocket ready timed out")
        #endif
        let recovering = phase == .reconnecting
        terminate(failure: .timeout)
        if recovering { message = "대화 연결 복구가 지연됐어요. 다시 시작해 주세요." }
        return false
    }
    private func startSupervisor(socket: URLSessionWebSocketTask, ticket: UUID, transportID: UUID) {
        heartbeat = WebSocketHeartbeat(nowMilliseconds: WalkingClock.milliseconds)
        supervisor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard let self, self.generation == ticket, self.transport == transportID,
                      self.checkPersonalizationConsent(),
                      self.checkConnectionDeadline(), self.checkResponseDeadline(), self.checkMicrophoneInput(ticket: ticket) else { return }
                self.handleHeartbeat(self.heartbeat?.poll(nowMilliseconds: WalkingClock.milliseconds),
                    socket: socket, ticket: ticket, transportID: transportID)
                if self.generation == ticket, self.transport == transportID {
                    if self.audio.recoverStalledPlayback(at: ProcessInfo.processInfo.systemUptime) {
                        self.message = "안경 음성 재생 상태를 복구했어요. 편하게 말씀해 주세요."
                    }
                    self.conversationMemory?.poll(playbackBusy:self.audio.isPlaying || self.playbackWork != nil || self.receiptPlayback != nil)
                    self.refreshTextPending()
                    self.refreshCaptureAfterResponse(ticket: ticket)
                    self.refreshListeningState()
                if self.machine.turnInProgress || self.toolWork != nil || self.isSearching || self.isCheckingGmail ||
                    self.audio.isPlaying || self.playbackWork != nil || self.receiptPlayback != nil || self.replySpeechWork != nil {
                    self.answerBusyAt = WalkingClock.seconds
                }
                if self.isListening && !self.machine.turnInProgress && self.toolWork == nil &&
                    !self.isSearching && !self.isCheckingGmail && !self.audio.isPlaying &&
                    self.playbackWork == nil && self.receiptPlayback == nil {
                    // #366: 답변 중 왼쪽 버튼을 눌렀으면 답변이 끝난 지금 대기모드로 넘어간다.
                    // 호출어 대기를 쓸 수 없으면(휴대폰 마이크, 호출어 미등록) "대화를 종료합니다."로 끝낸다.
                    if self.standbyAfterAnswer == ticket {
                        self.standbyAfterAnswer = nil
                        if self.audio.fromGlasses && self.wakeStandby?.registered == true {
                            self.enterWakeStandby(ticket: ticket, endIfNoticeFails: true)
                        } else {
                            _ = self.stopFromPhysicalButton(signal: .button)
                        }
                        return
                    }
                    if self.oneTurnEndPending {
                        self.endTurnForOneTurnMode(ticket: ticket)
                        // Standby ends this conversation (a new generation); if its notice fails, the conversation and
                        // this loop keep going.
                        if self.generation != ticket { return }
                    }
                    if self.audio.fromGlasses && self.wakeStandby?.registered == true,
                       self.quietWindow.hasBeenQuiet(for: 30, at: WalkingClock.seconds, since: max(self.listeningSince, self.answerBusyAt)) {
                        self.enterWakeStandby(ticket: ticket)
                        return
                    }
                    if self.quietWindow.hasBeenQuiet(for: 60, at: WalkingClock.seconds, since: max(self.listeningSince, self.answerBusyAt)) {
                        self.terminate(failure: nil)
                        return
                    }
                }
                    _ = self.glassesInputAllowed()
                    self.completeScreenHandoff()
                    if self.generation == ticket { self.resumeInputAfterTools(ticket:ticket) }
                }
            }
        }
    }
    private func handleHeartbeat(_ action: WebSocketHeartbeatAction?, socket: URLSessionWebSocketTask,
                                 ticket: UUID, transportID: UUID) {
        guard generation == ticket, transport == transportID, let action else { return }
        switch action {
        case .timeout, .connectionFailure:
            if !recoverFromNetworkLoss(VoiceFailure.network, ticket: ticket, transportID: transportID) { terminate(failure: .network) }
        case .ping(let id):
            socket.sendPing { [weak self] error in
                let succeeded = error == nil
                Task { @MainActor [weak self] in
                    guard let self, self.generation == ticket, self.transport == transportID else { return }
                    let result = self.heartbeat?.pong(id: id, succeeded: succeeded, nowMilliseconds: WalkingClock.milliseconds)
                    self.handleHeartbeat(result, socket: socket, ticket: ticket, transportID: transportID)
                }
            }
        }
    }
    func attachCapturedPhoto(_ jpeg: Data, inputID: String) {
        guard phase == .active, machine.currentTurnItemID == inputID,
              (4...150_000).contains(jpeg.count),
              let index = lines.firstIndex(where: { $0.id == transport.uuidString + "-user-" + inputID && $0.user }) else { return }
        lines[index].photoJPEG = jpeg
        conversationMemory?.attachCapturedPhoto(jpeg, inputID: inputID)
    }
    private func recordQuickAction(_ action: ConversationQuickAction, utterance: String, typed: Bool) {
        let answer: String
        switch (action, typed) {
        case (.translation, true): answer = "통역 시작을 확인해 주세요."
        case (.translation, false): answer = "통역을 시작합니다."
        case (.photo, true): answer = "사진 촬영을 확인해 주세요."
        case (.photo, false): answer = "사진을 촬영합니다."
        }
        recordMacroAnswer(utterance, answer: answer)
    }
private func handleAlbumCreation(_ text: String) -> Bool {
    let request = ConversationAlbumCreation.detectRequest(text)
    let creation = ConversationAlbumCreation.parse(text)
    guard request || awaitingAlbumCreation || creation != nil else { return false }
    if !request, ConversationAlbumShareIntent.detect(text) != nil || ConversationAlbumFindIntent.detect(text) != nil {
        awaitingAlbumCreation = false
        return false
    }
    if awaitingAlbumCreation && text.trimmingCharacters(in: .whitespacesAndNewlines) == "취소" {
        awaitingAlbumCreation = false
        recordAlbumCreation(text, answer: "앨범 만들기를 취소했어요.")
        return true
    }
    if !request, !(text.contains("이름") && text.contains("날짜")) {
        awaitingAlbumCreation = false
        return false
    }
    if let creation {
        awaitingAlbumCreation = false
        if onAlbumCreate?(creation) == true {
            recordAlbumCreation(text, answer: "아래 확인 시트에서 \(creation.name) 앨범의 이름과 여행 날짜를 확인해 주세요. 확인을 누르면 앨범을 만들고 열게요.")
        } else {
            recordAlbumCreation(text, answer: "앨범 확인 화면을 열지 못했어요. AI 대화 화면에서 다시 요청해 주세요.")
        }
        return true
    }
    awaitingAlbumCreation = true
    let answer = "앨범 이름과 여행 날짜를 선택해 주세요. 아래 형식의 숫자를 실제 여행 날짜로 바꿔 채팅에 입력해 주세요.\n앨범 이름: 여행 앨범\n여행 날짜: 0000년 0월 0일 ~ 0000년 0월 0일\n당일 여행은 시작일과 종료일을 같게 입력해 주세요."
    recordAlbumCreation(text, answer: answer)
    return true
}

private func recordAlbumCreation(_ utterance: String, answer: String) {
    recordMacroAnswer(utterance, answer: answer)
}

private func recordAlbumShare(_ intent: ConversationAlbumShareIntent, utterance: String) {
        let answer: String
        if let recipientName = intent.recipientName {
            answer = "\(intent.albumName) 앨범 영상을 준비할게요. 앱에서 \(recipientName)님에게 바로 전송할 수는 없어요. 공유 시트에서 보낼 사람을 직접 선택하고 전송해 주세요."
        } else {
            answer = "\(intent.albumName) 앨범 영상을 만들어 공유 시트를 열게요. 보낼 사람은 공유 시트에서 선택해 주세요."
        }
        recordMacroAnswer(utterance, answer: answer)
    }
    private func recordAlbumFind(_ albumName: String, utterance: String) {
        let answer = "\(albumName) 앨범을 찾아볼게요. 찾으면 앨범 화면을 열게요."
        recordMacroAnswer(utterance, answer: answer)
    }
    private func recordMacroAnswer(_ utterance: String, answer: String) {
        conversationMemory?.recordQuickAction(user: utterance, answer: answer)
        let lineID = generation.uuidString + "-assistant-quick-" + UUID().uuidString
        pendingMacroAnswers += 1
        isThinking = true
        Task { @MainActor in
            // Voice quick actions terminate their transport immediately, which clears this flag.
            await Task.yield()
            let userLineID = lines.last(where: { $0.user && $0.text == utterance })?.id
            if userLineID != nil { isThinking = true }
            try? await Task.sleep(for: .seconds(2))
            if let userLineID, lines.contains(where: { $0.id == userLineID }) {
                updateLine(id: lineID, user: false, text: answer)
            }
            pendingMacroAnswers -= 1
            if pendingMacroAnswers == 0 && !machine.turnInProgress && toolWork == nil { isThinking = false }
        }
    }
    private func updateLine(id: String, user: Bool, text: String) {
        guard !text.isEmpty else { if !user { lines.removeAll { $0.id == id } }; return }
        if user, !lines.contains(where: { $0.id == id }) { physicalTrace("user line shown") }
        if let index = lines.firstIndex(where: { $0.id == id }) { lines[index].text = text }
        else { lines.append(VoiceLine(id: id, user: user, text: text)); if lines.count > 50 { lines.removeFirst() } }
    }
    private func refreshTextPending() {
        guard textInput || typedVoiceTurn else { return }
        // This state gates sending, not editing. Speaker playback/echo-tail are
        // independent and must never disable the text field.
        textPending = machine.turnInProgress || toolWork != nil
        if !textPending, phase == .active {
            if typedVoiceTurn {
                typedVoiceTurn = false
                if let captureID = inputWatch?.captureID {
                    inputWatch = ConversationInputWatchdog(now: WalkingClock.milliseconds, captureID: captureID)
                }
                message = "편하게 말씀해 주세요."
            } else { message = "메시지를 입력해 주세요." }
        }
    }
    private func reportTextReplyAudioFailure(_ status: String) {
        guard textInput else { return }
        // TTS is optional: a route hiccup must not silently rewrite the user's
        // setting or close the text websocket. Keep the speaker lease so the
        // next response can retry after the route/session settles.
        _ = audio.stopTextOutput()
        message = status
    }
    /// 호출어로 깨운 뒤 안경 마이크를 연다 (#365). 대기용 마이크를 끄는 펌웨어 응답이 늦으면(stopResponse 시간 초과)
    /// 첫 시작이 실패해 "타노시"를 부른 직후 대화가 끊겼다. 호출어로 깨운 경우에만 잠시 뒤 한 번 더 연다.
    private func startCaptureAfterWake(ticket: UUID) async throws {
        do { try await startCapture(ticket: ticket) }
        catch {
            guard wakingFromStandby || startedFromPhysicalButton, generation == ticket, !Task.isCancelled else { throw error }
            #if DEBUG
            NSLog("[TanosiVoice] capture after wake failed; retrying error=%@", String(describing: error))
            #endif
            try? await Task.sleep(for: .milliseconds(1_500))
            guard generation == ticket, !Task.isCancelled else { throw error }
            try await startCapture(ticket: ticket, restarting: true)
        }
    }
    private func terminate(failure: VoiceFailure?) {
        #if DEBUG
        if isRunning || failure != nil {
            NSLog("[TanosiVoice] conversation ended failure=%@ phase=%@ wake=%d message=%@",
                  String(describing: failure), String(describing: phase), wakingFromStandby ? 1 : 0, message)
        }
        #endif
        // #393: 음성 대화가 주변 소리 환경 변화로 멈췄다. 채팅 화면에서 시작한 대화면 끝내지 않고 글 대화로 이어 간다.
        let continueAsText = failure?.isEnvironmentChange == true && continuesAsTextOnAudioChange && isRunning
            && !textInput && !inBackground && !navigationHeld
        let continuingSession = continueAsText ? currentSessionID : nil
        oneTurnEndPending = false
        oneTurnAfterReceipt = false
        oneTurnNoticeShown = false
        claudeBrain?.cancel(); claudeBrain = nil; afterAnswer = nil
        standbyTransition?.cancel(); standbyTransition = nil
        standbyNoticePCM?.cancel(); standbyNoticePCM = nil
        enteringWakeStandby = false
        startupGreetingPCM?.cancel(); startupGreetingPCM = nil
        outputWarmup = nil
        physicalGreetingPlayback?.cancel(); physicalGreetingPlayback = nil
        isListening = false
        backgroundVoiceEligible = false; backgroundControlsUnavailable = false
        if backgroundVoiceOwner != nil {
            backgroundVoiceOwner = nil; onBackgroundOwnerChange?(nil)
        }
        searchProgress.reset()
        let usedGlasses = audio.fromGlasses
        buttonUpload?.cancel(); buttonUpload = nil
        if let pending = buttonWork {
            pending.cancel(); buttonWork = nil
            if buttonRetirement == nil {
                buttonRetirement = Task { [self] in await pending.value; buttonRetirement = nil }
            }
        }
        buttonOwner = nil; buttonPrepared = false; buttonSending = false
        conversationMemory?.stop()
        personalization?.cancel()
        nearbyPermissionWork?.cancel(); nearbyPermissionWork = nil; nearbyLocation.cancel(); preparingNearbyLocation = false
        weatherConversation?.reset()
        searchConversation?.reset()
        receiptPlayback?.cancel();receiptPlayback=nil
        deviceConfirmation.controller.cancelSession()
        screenWork?.cancel(); screenWork = nil
        toolWork?.cancel(); toolWork = nil; toolExecutor?.reset()
        toolExecutor = nil
        featureTools?.cancelPending()
        walkingAudio.detach(owner: generation)
        generation = UUID(); transport = UUID(); liveness.close()
        translationSpeechWork.values.forEach { $0.cancel() }; translationSpeechWork.removeAll()
        translationSpeechStarts.values.forEach { $0.cancel() }; translationSpeechStarts.removeAll()
        translationSpeechSockets.values.forEach { $0.cancel() }; translationSpeechSockets.removeAll()
        translationSpeechSegments.removeAll(); translationSpeechSentBytes.removeAll()
        translationSpeechPending.removeAll(); translationSpeechFallback.removeAll(); translationSpeechResults.removeAll(); translationSpeechInputReceived.removeAll(); handledVoiceTranscripts.removeAll()
        speechPreRoll.removeAll(keepingCapacity: false); speechPreRollHeld = false; speechCapture.removeAll(keepingCapacity: false)
        wakeCommandPCM = nil
        speechCaptureItemID = nil; speechCaptureExceeded = false
        announceStartup = false
        wakingFromStandby = false
        textInput = false; speakTextReplies = false; textPending = false; typedVoiceTurn = false; isThinking = false; isSearching = false; isCheckingGmail = false
        awaitingRecoveredSpeech = false; transportHasSentAudio = false; transportAudioInFlight = false
        inputWatch?.close(); inputWatch = nil
        captureRefreshPending = false
        captureWork?.cancel(); captureWork = nil; captureRecheckAfter = 0; glassesInputAfter = 0
        stopQueuedPlayback()
        supervisor?.cancel(); supervisor = nil; heartbeat?.close(); heartbeat = nil
        startup?.cancel(); startup = nil; reader?.cancel(); reader = nil; writer?.cancel(); writer = nil
        deadline?.cancel(); deadline = nil; connectionDeadline = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        session?.invalidateAndCancel(); session = nil
        audio.suppressMicrophone(true)
        machine = OmniProtocol(tools: toolExecutor?.configuration); outbound = VoiceSendQueue(limit: 2_000_000, messageLimit: 1_024)
        // Borrowed TTS uses our AVAudioSession. Keep it and the resource lease
        // alive until WalkingSpeech acknowledges physical idle + the echo tail.
        if navigationHeld { audio.stopDevicesKeepingSession() } else { retireAudio() }
        if let failure, let continuingSession {
            SupportRing.shared.record(.conversation, "event=4 count=\(failure == .glassesDisconnected ? 13 : failure == .busy ? 12 : 11) resumed=true")
            lastFailure = nil; phase = .idle
            audioPausedNotice = failure == .glassesDisconnected
                ? "안경 연결이 잠깐 끊겨 음성을 멈췄어요. 글로 이어서 대화하거나 마이크를 다시 눌러 주세요."
                : "전화나 다른 앱 소리 때문에 음성을 멈췄어요. 글로 이어서 대화하거나 마이크를 다시 눌러 주세요."
            let ticket = generation
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.cleanup?.value; await self.buttonRetirement?.value
                guard self.generation == ticket, !self.isRunning, !self.inBackground, !Task.isCancelled else { return }
                self.startTextChat(speakReplies: false, continuingSessionID: continuingSession)
            }
            return
        }
        lastFailure = failure
        if let failure {
            // #393: 다음 신고 때 끊긴 이유(안경·전화·인터넷 등)를 바로 구분하도록 종류 번호를 남긴다.
            let kinds: [VoiceFailure] = [.configuration, .microphoneDenied, .network, .accessDenied, .rateLimited, .invalidProtocol,
                                         .audioUnavailable, .glassesMicrophoneUnavailable, .overloaded, .timeout, .interrupted, .busy, .glassesDisconnected]
            SupportRing.shared.record(.conversation, "event=4 count=\((kinds.firstIndex(of: failure) ?? -2) + 1)")
        }
        phase = failure == nil ? .idle : .failed
        message = usedGlasses && failure == .audioUnavailable ? "안경 마이크와 오디오 연결을 준비하지 못했어요. 연결을 확인한 뒤 다시 시작해 주세요." : (failure?.message ?? "")
    }
    private func checkPersonalizationConsent() -> Bool {
        guard personalization?.consentIsCurrent != false else { stopForPersonalizationChange(); return false }; return true
    }
    private func stopForPersonalizationChange() {
        guard isRunning else { return }
        terminate(failure:nil)
        message = "개인화 동의 또는 서버 상태가 바뀌었어요. 설정을 확인한 뒤 다시 시작해 주세요."
    }
    private func attachWalkingAudio(ticket: UUID) {
        guard let lease else { return }
        walkingAudio.attach(owner: ticket, lease: lease, reserve: { [weak self] in
            guard let self, self.generation == ticket, self.phase == .active,
                  !self.navigationHeld, self.cleanup == nil, self.receiptPlayback == nil,
                  self.audio.allowsBorrowedOutput, self.captureWork == nil,
                  self.writer == nil, self.outbound.first == nil,
                  self.quietWindow.allowsCue(at: WalkingClock.seconds,
                      turnInProgress: self.machine.turnInProgress, playing: self.audio.isPlaying) else { return false }
            self.navigationHeld = true; self.audio.suppressMicrophone(true)
            return true
        }, release: { [weak self] in
            guard let self, self.navigationHeld else { return }
            self.navigationHeld = false
            if self.generation == ticket, self.phase == .active {
                self.audio.suppressMicrophone(false)
            } else { self.retireAudio() }
        })
    }
    private func retireAudio() {
        guard cleanup == nil else { return }
        if audio.stop(), buttonRetirement == nil { releaseAudioLease(); return }
        // A failed AVAudioSession deactivation is not physical retirement.
        // Preserve ownership and reject new starts while retrying cleanup.
        cleanup = Task { [self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if !Task.isCancelled, audio.stop(), buttonRetirement == nil { releaseAudioLease(); cleanup = nil; return }
            }
        }
    }
    private func releaseAudioLease() {
        if let lease { activities.release(lease); self.lease = nil }
    }
    static func installationID() -> String {
        let key = "tanosi.ai-installation.v1"
        if let saved = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: saved), id.uuidString.lowercased() == saved { return saved }
        let id = UUID().uuidString.lowercased(); UserDefaults.standard.set(id, forKey: key); return id
    }
    func refreshNearbyLocationState() async {
        let ticket = generation
        guard let state = try? await PhoneLocationState.read(sessionReady:{false}), generation == ticket, !Task.isCancelled else { return }
        nearbyLocationState = state
    }
    func prepareNearbyLocation() {
        guard !isRunning, nearbyPermissionWork == nil else { return }
        preparingNearbyLocation = true; message = "주변 검색을 위한 위치를 확인하고 있어요."
        let ticket = generation
        nearbyPermissionWork = Task { [weak self] in
            guard let self else { return }
            defer { if generation == ticket { nearbyPermissionWork = nil; preparingNearbyLocation = false } }
            do {
                let result = try await nearbyLocation.read()
                guard generation == ticket, !Task.isCancelled else { return }
                nearbyLocationState = result.state
                if result.state.accessIssue == nil {
                    message = result.region == nil ? "위치 권한은 허용됐지만 현재 지역은 확인하지 못했어요. 대화에서 동네나 역 이름을 말씀해 주세요." : "주변 검색을 위한 위치를 확인했어요. 대화를 시작해 주세요."
                } else { message = "위치 권한과 iPhone 위치 서비스 설정을 확인해 주세요." }
            } catch is CancellationError { }
            catch { if generation == ticket { message = "위치 상태를 확인하지 못했어요. 다시 시도해 주세요." } }
        }
    }
}

// MARK: - Live Activity (#383)

extension LiveVoiceConversation {
    /// What the conversation is doing now, for the Live Activity. nil when there is no voice conversation or standby.
    /// Text chat is not shown: it has no voice to follow from the Lock Screen.
    private var voiceActivityStatus: VoiceConversationActivityAttributes.Status? {
        if closingNoticeActive { return .ending }
        if isRunning && !textInput {
            // While the conversation is being prepared it already shows as listening, so the activity appears at once.
            // #397: 왼쪽 버튼으로 끝내며 "대화를 종료합니다."를 들려주는 동안은 "말하는 중"이 아니라 "종료 중"이다.
            if closingFromButton == generation { return .ending }
            if phase == .reconnecting { return .reconnecting }
            if isCheckingGmail { return .checkingMail }
            if isSearching { return .searching }
            if audio.isPlaying || playbackWork != nil || replySpeechWork != nil { return .speaking }
            if isThinking { return .thinking }
            return .listening
        }
        if enteringWakeStandby || wakeState == .listening || wakeState == .preparing { return .standby }
        return nil
    }

    /// Between thinking (or searching) and the spoken answer there is a moment where nothing is flagged yet: the
    /// answer is being turned into speech, or a tool result is being read. Showing "듣는 중" there flickered, so the
    /// working status is kept until the answer is heard, for at most 8 seconds once its flag is gone.
    private func displayedVoiceActivityStatus() -> VoiceConversationActivityAttributes.Status? {
        guard let status = voiceActivityStatus else { return nil }
        switch status {
        case .thinking, .searching, .checkingMail:
            voiceActivityWorking = (status, Date())
            return status
        case .listening:
            guard let working = voiceActivityWorking else { return status }
            if machine.turnInProgress || toolWork != nil || receiptPlayback != nil
                || Date().timeIntervalSince(working.at) < 8 { return working.status }
            voiceActivityWorking = nil
            return status
        default:
            voiceActivityWorking = nil
            return status
        }
    }

    /// "대화를 종료합니다."(앞 무음 0.8초 + 음성 + 뒤 무음 0.4초)가 보통 3초쯤 걸린다(기기 로그 actual=3.03s). 그동안 원을 채우고,
    /// 실제로 끝나 체크가 뜰 때까지 다 차지 않게 0.95에서 멈춘다 (#397).
    /// 버튼을 누르자마자 알림창을 "종료 중"으로 바꾼다 (#397). 이미 떠 있는 알림창만 바꾸고 새로 띄우지는 않는다.
    fileprivate func showEndingNow() {
        let title = liveActivityTitle
        Task { await voiceActivity.showEndingIfShown(title: title, owner: self) }
        syncVoiceActivity()
    }

    private var closingProgress: Double {
        guard let closingStartedAt else { return 0 }
        return min(0.95, Date().timeIntervalSince(closingStartedAt) / 3.0)
    }

    /// Starts following the conversation. "Speaking" comes from the audio queue, which publishes nothing,
    /// so the status is read twice a second while there is something to show and sent only when it changes.
    fileprivate func syncVoiceActivity() {
        guard voiceActivityPoll == nil, voiceActivityStatus != nil else { return }
        voiceActivityPoll = Task { @MainActor [weak self] in
            var goneSince: Date?
            while !Task.isCancelled {
                guard let self else { return }
                if let status = self.displayedVoiceActivityStatus() {
                    goneSince = nil
                    await self.voiceActivity.show(status, title: self.liveActivityTitle,
                                                  endingProgress: status == .ending ? self.closingProgress : 0, owner: self)
                } else {
                    // Moving between the conversation and its wake-word standby leaves a short gap;
                    // keep the same activity (and its timer) through it.
                    let since = goneSince ?? Date(); goneSince = since
                    self.voiceActivityWorking = nil
                    // 버튼으로 끝냈으면 다음 대화를 기다리지 않고 바로 체크를 보여 주고 닫는다 (#397).
                    if self.voiceActivity.finishWithCheck || Date().timeIntervalSince(since) >= 1.5 {
                        self.voiceActivityPoll = nil
                        await self.voiceActivity.release(owner: self)
                        // A conversation that started while this one was being taken down.
                        self.syncVoiceActivity()
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}

/// The AI voice conversation on the Lock Screen and in the Dynamic Island (#383). One for the whole app, shared by the
/// main and map conversations. It appears only when a conversation starts (glasses button or microphone button).
///
/// iOS refuses to start one while the app is in the background (`visibility`); a request refused that way is tried
/// again on every status read and goes through as soon as iOS allows it.
@MainActor final class VoiceLiveActivity {
    static let shared = VoiceLiveActivity()

    private typealias State = VoiceConversationActivityAttributes.ContentState
    private var activity: Activity<VoiceConversationActivityAttributes>?
    private var shown: State?
    /// The conversation showing its status now.
    private weak var owner: LiveVoiceConversation?
    private var conversationStartedAt: Date?
    /// #400: push-to-start token (hex). iOS hands it out on iOS 17.2+ and may change it at any time.
    private var pushStartToken: String?
    /// #400: when this conversation asked the server to start its activity by push. One request per conversation.
    private var pushStartRequestedAt: Date?

    private init() {
        // An activity left by a previous launch (the app was closed during a conversation) no longer follows anything.
        Task { await Self.endAll() }
        // #400: 백그라운드에서는 iOS가 알림창 시작을 막는다(visibility). 서버 푸시로 시작하기 위한 토큰을 받아 두고,
        // 푸시로 생긴 알림창을 넘겨받아 이후 상태는 지금처럼 앱이 바꾼다.
        if #available(iOS 17.2, *) {
            Task { @MainActor [weak self] in
                for await data in Activity<VoiceConversationActivityAttributes>.pushToStartTokenUpdates {
                    self?.pushStartToken = data.map { String(format: "%02x", $0) }.joined()
                }
            }
        }
        Task { @MainActor [weak self] in
            for await started in Activity<VoiceConversationActivityAttributes>.activityUpdates {
                self?.adopt(started)
            }
        }
        // "대화 종료" on the activity: end the conversation it shows, as the glasses button does, without waiting for the answer.
        NotificationCenter.default.addObserver(forName: .stopVoiceConversation, object: nil, queue: .main) { _ in
            Task { @MainActor in
                let stopped = VoiceLiveActivity.shared.owner?.stopFromPhysicalButton(signal: .button, interruptAnswer: true) ?? false
                NSLog("[TanosiVoice] #383 live activity stop tapped stopped=%d", stopped ? 1 : 0)
                if !stopped { await VoiceLiveActivity.shared.end() }
            }
        }
    }

    /// 버튼으로 끝냈다: 닫을 때 체크를 잠깐 보여 준다 (#397).
    var finishWithCheck = false

    /// 이 대화의 알림창이 떠 있으면 바로 "종료 중"으로 바꾼다 (#397).
    func showEndingIfShown(title: String, owner: LiveVoiceConversation) async {
        guard self.owner === owner, alive else { return }
        await show(.ending, title: title, endingProgress: 0, owner: owner)
    }

    func show(_ status: VoiceConversationActivityAttributes.Status, title: String, endingProgress: Double = 0,
              owner: LiveVoiceConversation) async {
        if self.owner !== owner || conversationStartedAt == nil { conversationStartedAt = .now }
        self.owner = owner
        // 새 대화가 보이면 지난 버튼 종료 표시는 쓰지 않는다.
        if status != .ending { finishWithCheck = false }
        await present(State(status: status, title: title, startedAt: conversationStartedAt, endingProgress: endingProgress))
    }

    /// The conversation (and its standby) is over.
    func release(owner: LiveVoiceConversation) async {
        guard self.owner === owner else { return }
        self.owner = nil; conversationStartedAt = nil
        await end()
    }

    /// A just-requested activity is .pending for a moment; it is still the same one and only needs an update.
    private var alive: Bool {
        guard let activity else { return false }
        return activity.activityState != .ended && activity.activityState != .dismissed
    }

    private func present(_ state: State) async {
        if let activity, alive {
            guard shown != state else { return }
            shown = state
            await activity.update(ActivityContent(state: state, staleDate: nil))
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // #400: 서버에 푸시 시작을 요청했으면 5초 동안은 그 알림창이 오기를 기다린다. 이 사이 로컬로도 띄우면 두 개가 뜬다.
        if let pushStartRequestedAt, Date().timeIntervalSince(pushStartRequestedAt) < 5 { return }
        // The user dismissed it or the system ended it: start one again only when the status moves on.
        if activity != nil, shown == state { return }
        await Self.endAll()
        shown = state
        do {
            activity = try Activity.request(attributes: VoiceConversationActivityAttributes(),
                                            content: ActivityContent(state: state, staleDate: nil), pushType: nil)
        } catch {
            activity = nil
            NSLog("[TanosiVoice] #383 live activity request failed: %@", String(describing: error))
            if let failure = error as? ActivityAuthorizationError, failure == .visibility { requestPushStart(state) }
        }
    }

    /// #400: 백그라운드라 로컬로 띄울 수 없을 때 서버(Firebase 함수)가 APNs로 알림창을 바로 띄우게 한다. 대화마다 한 번.
    private func requestPushStart(_ state: State) {
        guard pushStartRequestedAt == nil, owner != nil, let token = pushStartToken else { return }
        pushStartRequestedAt = .now
        #if DEBUG
        let environment = "development"
        #else
        let environment = "production"
        #endif
        var data: [String: Any] = ["token": token, "environment": environment,
                                   "status": state.status.rawValue, "title": state.title]
        if let startedAt = state.startedAt { data["startedAt"] = startedAt.timeIntervalSinceReferenceDate }
        let callable = Functions.functions(region: "asia-northeast3").httpsCallable("startVoiceActivity")
        callable.timeoutInterval = 10
        Task { @MainActor [weak self] in
            do {
                let result = try await callable.call(data)
                let started = (result.data as? [String: Any])?["started"] as? Bool ?? false
                NSLog("[TanosiVoice] #400 push start requested started=%d", started ? 1 : 0)
                if !started, self?.pushStartRequestedAt != nil { self?.pushStartRequestedAt = .distantPast }
            } catch {
                NSLog("[TanosiVoice] #400 push start failed: %@", String(describing: error))
                // 서버 요청이 실패하면 기다리지 않고 지금처럼 iOS가 허용할 때 로컬로 띄운다.
                if self?.pushStartRequestedAt != nil { self?.pushStartRequestedAt = .distantPast }
            }
        }
    }

    /// #400: 푸시로 생긴 알림창을 넘겨받는다. 이미 떠 있거나 대화가 끝났으면 새로 생긴 것은 바로 닫는다.
    private func adopt(_ started: Activity<VoiceConversationActivityAttributes>) {
        guard started.id != activity?.id else { return }
        guard owner != nil, !alive else {
            NSLog("[TanosiVoice] #400 extra live activity ended")
            Task { await started.end(nil, dismissalPolicy: .immediate) }
            return
        }
        NSLog("[TanosiVoice] #400 push-started live activity adopted")
        activity = started
        shown = started.content.state
    }

    private func end() async {
        let check = finishWithCheck
        owner = nil; conversationStartedAt = nil; finishWithCheck = false; pushStartRequestedAt = nil
        let finished = activity; activity = nil; shown = nil
        guard let finished else { return }
        // #397: 버튼으로 끝냈으면 원을 다 채우고 체크를 1.5초 보여 준 뒤 닫는다.
        guard check else {
            await finished.end(ActivityContent(state: finished.content.state, staleDate: nil), dismissalPolicy: .immediate)
            return
        }
        var done = finished.content.state
        done.status = .ended; done.endingProgress = 1
        // 닫을 때 넘긴 상태는 애니메이션 없이 바로 바뀐다. 먼저 update로 남은 원을 부드럽게 채우고 체크를 띄운 뒤 닫는다.
        await finished.update(ActivityContent(state: done, staleDate: nil))
        try? await Task.sleep(for: .milliseconds(900))
        await finished.end(ActivityContent(state: done, staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(1.2)))
    }

    private static func endAll() async {
        for leftover in Activity<VoiceConversationActivityAttributes>.activities {
            await leftover.end(nil, dismissalPolicy: .immediate)
        }
    }
}
