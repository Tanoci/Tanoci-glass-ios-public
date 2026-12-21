import AVFoundation
import SwiftUI
import TanosiCore
import FirebaseAuth

enum ConversationAlertCopy {
    static let lockedSearch = "앱에서 시작한 음성 대화 중 주변 장소나 현재 날씨를 물으면 위치를 한 번 확인해요. 잠금 상태에서 새 위치를 조회하려면 위치 접근을 ‘항상’ 허용해야 해요. iPhone 설정에서 타노시의 위치 접근을 확인해 주세요. 위치를 확인할 수 없으면 앱을 열거나 동네·도시 이름을 말씀해 주세요. 이 설정만으로 음성 대화가 시작되지는 않아요."
}

enum GuidanceDestination {
    case place(PlaceCandidate)
    case name(String)

    var name: String {
        switch self {
        case .place(let place): place.name
        case .name(let name): name
        }
    }
    var address: String? {
        if case .place(let place) = self { return place.address }
        return nil
    }
}
@MainActor struct ConversationView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var voice: LiveVoiceConversation
    @ObservedObject private var gmail = GmailChatIntegration.shared
    @Binding var navigationConversationSessionID: UUID?
    let prepareConversationAudio: @MainActor () async -> Void
    @State private var showWalkingMap = false
    @State private var sourcesExpanded = false
    @State private var selectedChat = true
    @State private var selectedHistorySessionID: UUID?
    @State private var chatDraft = ""
    @State private var restoringHistory = true
    @State private var chatReplyAudio = true
    @State private var sendWhenReady = false
    // The text the user actually pressed send on, kept so later edits are not sent in its place.
    @State private var queuedDraft: String?
    @State private var routingUserLineID: String?
    @State private var routingAssistantLineID: String?
    @State private var navigationStartError: String?
    @State private var pendingGuidancePlace: PlaceCandidate?
    @State private var pendingGuidanceName: String?
    @State private var pendingGuidanceAutoStart = false
    @State private var queuedGuidance: GuidanceDestination?
    @State private var guidanceChoices: [PlaceCandidate] = []
    @State private var showConversationSearchConsent = false
    @State private var showConversationRouteConsent = false
    @State private var preparingConversationAudio = false
    @State private var deletingSessionID: UUID?
    @State private var conversationTransitionID = UUID()
    @State private var startingVoiceConversation = false
    @State private var showLockedSearchSettings = false
    @State private var showConversationAudioSettings = false
    @State private var showWakeSettings = false
    @State private var chatGuideDismissed = ChatFirstUseGuide.isDismissed()
    @State private var showChatGuideSheet = false
    @State private var chatGuideSession = ChatFirstUseGuide.savedSession()
    @State private var guideCopied: String?
    @State private var showVoiceSettings = false
    @State private var keyboardVisible = false
    @State private var responseScrollTask: Task<Void, Never>?
    @State private var showingHistory = false
    @State private var historyDragOffset: CGFloat = 0
    @State private var historyFilter: ConversationHistoryFilter = .all
    @State private var searchFilter: ConversationHistoryFilter = .all
    @State private var historyRecords: [LibraryRecord] = []
    @State private var historyLoadGeneration = UUID()
    @State private var historyLoadFailed = false
    @State private var showingHistorySearch = false
    @State private var historySearchText = ""
    @State private var renamingSession: ConversationHistorySession?
    @State private var deletingSession: ConversationHistorySession?
    @State private var historyTitleDraft = ""
    @State private var historyActionError: String?
    @State private var hiddenConversationLineIDs: Set<String> = []
    @State private var assistantChoice = AIAssistantChoice.saved
    @ObservedObject private var claudeBridge = ClaudeBridgeClient.shared
    @State private var voiceEntryLineIDs: Set<String> = []
    @FocusState private var historySearchFocused: Bool
    @FocusState private var composerFocused: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let openSettings: () -> Void
    private var active: Bool {
        model.demoEnabled ? (model.conversation != .idle && model.conversation != .failed) : voice.isRunning
    }
    private var chatMode: Bool { selectedChat }
    private var visibleConversationLines: [VoiceLine] {
        voice.lines.filter { !hiddenConversationLineIDs.contains($0.id) }
    }
    private var latestConversationLineKey: String {
        guard let line = visibleConversationLines.last else { return "" }
        return line.id + "\u{0}" + line.text
    }
    private var displayedConversationLines: [VoiceLine] {
        chatMode ? visibleConversationLines : visibleConversationLines.filter { !voiceEntryLineIDs.contains($0.id) }
    }
    private func handleGuidanceResult(_ result: ConversationWalkingResult,
                                      place: PlaceCandidate? = nil, name: String? = nil) {
        guard let failure = result.failure else { return }
        if workspace.navigation.current == .navigation {
            workspace.failConversationGuidance(result.detail ?? failure.message)
            return
        }
        if failure == .serverConsentRequired {
            pendingGuidancePlace = place
            pendingGuidanceName = name
            showConversationRouteConsent = true
        } else {
            navigationStartError = result.detail ?? failure.message
        }
    }
    private func requestGuidance(_ destination: GuidanceDestination, startWhenResolved: Bool = false) {
        composerFocused = false
        guidanceChoices = []
        navigationStartError = nil
        queuedGuidance = nil
        switch destination {
        case .place(let place):
            if startWhenResolved { beginGuidance(to: place) }
            else { queuedGuidance = destination }
        case .name(let name):
            beginGuidance(named: name, startWhenResolved: startWhenResolved)
        }
    }
    private func requestGuidanceChoices(_ places: [PlaceCandidate]) {
        composerFocused = false
        queuedGuidance = nil
        navigationStartError = nil
        guidanceChoices = places
    }
    private func startGuidance(_ destination: GuidanceDestination) {
        queuedGuidance = nil
        switch destination {
        case .place(let place): beginGuidance(to: place)
        case .name(let name): beginGuidance(named: name)
        }
    }
    private func beginGuidance(to place: PlaceCandidate) {
        guard workspace.navigationRouteConsented else {
            pendingGuidancePlace = place
            showConversationRouteConsent = true
            return
        }
        workspace.beginConversationGuidance(destination: place)
        Task {
            do {
                handleGuidanceResult(try await workspace.startWalkingFromConversation(place), place: place)
            } catch is CancellationError {
                return
            } catch {
                workspace.failConversationGuidance("추천 경로를 시작하지 못했어요. 다시 시도해 주세요.")
                navigationStartError = "추천 경로를 시작하지 못했어요. 다시 시도해 주세요."
            }
        }
    }
    private func beginGuidance(named destination: String, startWhenResolved: Bool = false) {
        guard workspace.navigationSearchConsented else {
            pendingGuidanceName = destination
            pendingGuidanceAutoStart = startWhenResolved
            showConversationSearchConsent = true
            return
        }
        let sessionID = navigationConversationSessionID
        let recentReplies = visibleConversationLines.filter { !$0.user }.suffix(4).map(\.text)
        Task {
            do {
                let verified = ConversationNavigationRequest.hasExplicitLocation(destination) ? ConversationNavigationRequest.confirmedPlace(
                    for: "안내해줘", replies: [destination],
                    places: workspace.conversationNavigationPlaces?(), nowMS: WalkingClock.milliseconds) : nil
                let candidates: [PlaceCandidate]
                if let verified { candidates = [verified] }
                else { candidates = try await workspace.resolveConversationDestinations(named: destination, replies: recentReplies) }
                guard workspace.navigation.current == .conversation,
                      navigationConversationSessionID == sessionID else { return }
                if candidates.count == 1 { requestGuidance(.place(candidates[0]), startWhenResolved: startWhenResolved) }
                else { requestGuidanceChoices(candidates) }
        } catch is CancellationError {
            return
            } catch let failure as NavigationFailure {
                guard workspace.navigation.current == .conversation,
                      navigationConversationSessionID == sessionID else { return }
                if failure == .destinationUnavailable && ConversationNavigationRequest.hasExplicitLocation(destination) {
                    workspace.openNavigationFromConversation(query: destination)
                } else {
                    navigationStartError = failure.message
                }
            } catch {
                guard workspace.navigation.current == .conversation,
                      navigationConversationSessionID == sessionID else { return }
                navigationStartError = "목적지 검색에 실패했어요. 잠시 후 다시 시도해 주세요."
            }
        }
    }
    private var historySessions: [ConversationHistorySession] { filteredHistorySessions(filter: historyFilter, query: "") }
    private var searchedHistorySessions: [ConversationHistorySession] { filteredHistorySessions(filter: searchFilter, query: historySearchText) }
    private func filteredHistorySessions(filter: ConversationHistoryFilter, query rawQuery: String) -> [ConversationHistorySession] {
        let records = historyRecords.filter { $0.kind == .aiConversation }
        let sessions = Dictionary(grouping: records, by: { $0.conversationSessionID ?? $0.id })
            .map { id, records in
                ConversationHistorySession(
                    id: id,
                    mode: records.first?.conversationMode ?? .text,
                    records: records.sorted { $0.createdAt < $1.createdAt }
                )
            }
            .sorted { $0.updatedAt > $1.updatedAt }
        return sessions.filter { session in
            let matchesFilter = filter == .all
                || (filter == .text && session.mode == .text)
                || (filter == .voice && session.mode == .voice)
            guard matchesFilter else { return false }
            let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return true }
            let content = ([session.title] + session.records.flatMap { [$0.transcript, $0.summary] }).joined(separator: " ")
            return content.localizedCaseInsensitiveContains(query)
        }
    }
    private var historyDrawerWidth: CGFloat {
        min(UIScreen.main.bounds.width * 0.74, 310)
    }
    private var historyDrawerPosition: CGFloat {
        min(max((showingHistory ? historyDrawerWidth : 0) + historyDragOffset, 0), historyDrawerWidth)
    }
    private var historyDragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard showingHistory || value.startLocation.x <= 24 else { return }
                guard abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                historyDragOffset = value.translation.width
            }
            .onEnded { value in
                guard showingHistory || value.startLocation.x <= 24 else {
                    historyDragOffset = 0
                    return
                }
                let horizontal = abs(value.translation.width) > abs(value.translation.height) * 1.2
                let predicted = (showingHistory ? historyDrawerWidth : 0) + value.predictedEndTranslation.width
                let shouldOpen: Bool
                if !horizontal { shouldOpen = showingHistory }
                else if showingHistory {
                    shouldOpen = historyDrawerPosition > historyDrawerWidth * 0.55 && predicted > historyDrawerWidth * 0.35
                } else {
                    shouldOpen = historyDrawerPosition > historyDrawerWidth * 0.35 || predicted > historyDrawerWidth * 0.65
                }
                if shouldOpen { composerFocused = false }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                    showingHistory = shouldOpen
                    historyDragOffset = 0
                }
            }
    }
    private var composerAction: ConversationTextInput.Action {
        ConversationTextInput.action(draft:chatDraft,foreground:scenePhase == .active && !model.demoEnabled,
            active:active,ready:voice.textReady,reconnecting:voice.phase == .reconnecting,pending:voice.textPending)
    }
    private var voiceStartupMessage: String? {
        guard !model.demoEnabled, startingVoiceConversation, !voice.isListening else { return nil }
        return preparingConversationAudio
            ? "음성 채팅을 생성하고 있어요. 잠시만 기다려 주세요."
            : "연결 중입니다. 잠시만 기다려 주세요."
    }
    /// True while the open conversation is being deleted: starting it now would split it across two session IDs.
    private func isDeletingOpenConversation(fresh: Bool = false) -> Bool {
        guard !fresh, let deleting = deletingSessionID else { return false }
        return deleting == (selectedHistorySessionID ?? navigationConversationSessionID)
    }
    /// #377: back from a screen the AI conversation opened: the conversation listens again on its own.
    private func resumeAfterFeatureIfNeeded() {
        guard workspace.navigation.current == .conversation, !voice.isRunning, let typed = voice.takeResumeAfterFeature() else { return }
        Task {
            // The screen just left (interpretation, camera) releases its microphone first: wait for it (up to 6 s),
            // otherwise the restart failed with the feature still holding the audio.
            for _ in 0..<30 where !workspace.activities.isAvailable(.microphone) { try? await Task.sleep(nanoseconds: 200_000_000) }
            // With the glasses' wake word, the standby comes back on its own (RootView): leave that to it.
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard workspace.navigation.current == .conversation, !voice.isRunning, !voice.wakeStandbyVisible,
                  !preparingConversationAudio else { return }
            if typed { startChat() } else { startVoice(keepChatVisible: true) }
        }
    }
    private func startChat(sendDraftWhenReady: Bool = false, freshConversation: Bool = false) {
        guard !preparingConversationAudio, !isDeletingOpenConversation(fresh: freshConversation) else { return }
        let transitionID = UUID()
        conversationTransitionID = transitionID
let existingSessionID = freshConversation ? nil : (selectedHistorySessionID ?? navigationConversationSessionID)
let continuingSessionID = existingSessionID ?? UUID()
navigationConversationSessionID = continuingSessionID
if freshConversation {
selectedHistorySessionID = nil
}
        selectedChat = true
        sendWhenReady = sendDraftWhenReady
        preparingConversationAudio = true
        Task {
            await prepareConversationAudio()
            await voice.awaitStoppedAudio()
            guard conversationTransitionID == transitionID else { return }
            guard workspace.navigation.current == .conversation else {
                preparingConversationAudio = false
                return
            }
            voice.startTextChat(speakReplies: chatReplyAudio,
                                freshConversation: existingSessionID == nil,
                                continuingSessionID: continuingSessionID)
            if sendWhenReady && !voice.isRunning { sendWhenReady = false }
            preparingConversationAudio = false
        }
    }
    private func selectChat(_ typed: Bool) {
        guard scenePhase == .active, !preparingConversationAudio, !isDeletingOpenConversation() else { return }
        let transitionID = UUID()
        conversationTransitionID = transitionID
        // The composer microphone changes the input, not the selected conversation screen.
        startingVoiceConversation = !typed
        preparingConversationAudio = true
        Task {
            await prepareConversationAudio()
            guard conversationTransitionID == transitionID else { return }
            guard workspace.navigation.current == .conversation else {
                preparingConversationAudio = false
                startingVoiceConversation = false
                return
            }
            voice.continuesAsTextOnAudioChange = !typed && selectedChat
            await voice.switchInputMode(typed: typed, speakReplies: chatReplyAudio,
                                        continuingSessionID: selectedHistorySessionID ?? navigationConversationSessionID ?? voice.currentSessionID)
            guard conversationTransitionID == transitionID else { return }
            if sendWhenReady && !voice.isRunning { sendWhenReady = false }
            if typed || !voice.isRunning { startingVoiceConversation = false }
            preparingConversationAudio = false
        }
    }
    private func startVoice(sendDraftWhenReady: Bool = false, freshConversation: Bool = false,
                            keepChatVisible: Bool = false) {
        guard !preparingConversationAudio, !isDeletingOpenConversation(fresh: freshConversation) else { return }
        let transitionID = UUID()
        conversationTransitionID = transitionID
        sendWhenReady = sendDraftWhenReady
        if !keepChatVisible { voiceEntryLineIDs = Set(visibleConversationLines.map(\.id)) }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) { selectedChat = keepChatVisible }
        startingVoiceConversation = true
        let existingSessionID = freshConversation ? nil : (selectedHistorySessionID ?? navigationConversationSessionID)
        let continuingSessionID = existingSessionID ?? UUID()
        navigationConversationSessionID = continuingSessionID
        if freshConversation {
            selectedHistorySessionID = nil
            hiddenConversationLineIDs.removeAll()
            voice.clearVisibleHistory()
        }
        preparingConversationAudio = true
        Task {
            await prepareConversationAudio()
            await voice.awaitStoppedAudio()
            guard conversationTransitionID == transitionID else { return }
            guard workspace.navigation.current == .conversation else {
                preparingConversationAudio = false
                startingVoiceConversation = false
                return
            }
            // #393: 채팅 화면에서 시작한 음성 대화는 주변 소리 환경이 바뀌어도 끝내지 않고 글 대화로 이어 간다.
            voice.continuesAsTextOnAudioChange = keepChatVisible
            voice.start(freshConversation: existingSessionID == nil, continuingSessionID: continuingSessionID)
            preparingConversationAudio = false
            if !voice.isRunning { startingVoiceConversation = false }
        }
    }
    private func handleComposerMicrophone() {
        composerFocused = false
        if active {
            if voice.textInput { selectChat(false) }
            else { model.stopConversation(); voice.stop() }
        } else {
            startVoice(keepChatVisible: selectedChat)
        }
    }
    private func sendChat() {
        switch composerAction {
        case .connect:
            queuedDraft = chatDraft
            if chatMode { startChat(sendDraftWhenReady: true) }
            else { startVoice(sendDraftWhenReady: true, keepChatVisible: true) }
        case .send: if voice.submitText(chatDraft) { chatDraft = "" }
        case .disabled: break
        }
    }
    private func loadHistory() async {
        let ticket = UUID()
        historyLoadGeneration = ticket
        restoringHistory = true
        await voice.awaitSavedHistory()
        do {
            let records = try await workspace.loadConversationHistory()
            guard historyLoadGeneration == ticket else { return }
            historyRecords = records
            historyLoadFailed = false
        } catch {
            guard historyLoadGeneration == ticket else { return }
            historyLoadFailed = true
        }
        restoringHistory = false
    }

    private func renameHistorySession() {
        guard let session = renamingSession else { return }
        let title = String(historyTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        renamingSession = nil
        guard !title.isEmpty else { return }
        Task {
            do {
                try await workspace.renameConversation(session.records, to: title)
                await loadHistory()
            } catch { historyActionError = "제목을 변경하지 못했어요. 다시 시도해 주세요." }
        }
    }

    private func deleteHistorySession() {
        guard let session = deletingSession else { return }
        deletingSession = nil
        // One delete at a time keeps the start block on the right conversation.
        guard deletingSessionID == nil else {
            historyActionError = "다른 대화를 삭제하고 있어요. 잠시 후 다시 시도해 주세요."
            return
        }
        let isOpenSession = selectedHistorySessionID == session.id || navigationConversationSessionID == session.id
        // A start that is still preparing audio would reopen the deleted session ID.
        if preparingConversationAudio && isOpenSession {
            historyActionError = "대화를 준비하고 있어요. 잠시 후 다시 시도해 주세요."
            return
        }
        deletingSessionID = session.id
        Task {
            defer { deletingSessionID = nil }
            if isOpenSession {
                model.stopConversation()
                voice.stop()
                await voice.awaitStoppedAudio()
            }
            do {
                // Answers saved after the confirmation opened must go too, so read the session's records again now.
                guard await voice.awaitSavedHistory() else {
                    historyActionError = "저장 중인 답변이 있어요. 잠시 후 다시 시도해 주세요."
                    return
                }
                let current = try await workspace.loadConversationHistory()
                    .filter { ($0.conversationSessionID ?? $0.id) == session.id }
                try await workspace.deleteConversation(current.isEmpty ? session.records : current)
                // Clear what is on screen only when the deleted conversation is the displayed one.
                if (selectedHistorySessionID ?? navigationConversationSessionID) == session.id {
                    hiddenConversationLineIDs.removeAll()
                    voice.clearVisibleHistory()
                }
                if navigationConversationSessionID == session.id { navigationConversationSessionID = nil }
                if selectedHistorySessionID == session.id { selectedHistorySessionID = nil }
                voice.forgetDeletedSession(session.id)
                await loadHistory()
            } catch {
                await loadHistory()
                historyActionError = "대화를 삭제하지 못했어요. 다시 시도해 주세요."
            }
        }
    }
    private func startNewConversationFromHistory(as mode: ConversationHistoryFilter) {
        let startsVoice = mode == .voice
        let transitionID = UUID()
        conversationTransitionID = transitionID
        preparingConversationAudio = false
        selectedHistorySessionID = nil
        navigationConversationSessionID = nil
        routingUserLineID = nil
        routingAssistantLineID = nil
        queuedGuidance = nil
        guidanceChoices = []
        navigationStartError = nil
        sendWhenReady = false
        voiceEntryLineIDs.removeAll()
        hiddenConversationLineIDs.formUnion(voice.lines.map(\.id))
        voice.flushCompletedHistory()
        voice.stop()
        model.stopConversation()
        chatDraft = ""
        selectedChat = !startsVoice
        closeHistoryDrawer()

        Task { @MainActor in
            await voice.awaitStoppedAudio()
            guard conversationTransitionID == transitionID else { return }
            voice.clearVisibleHistory()
            if startsVoice {
                // Demo mode must not prepare the real microphone and speaker.
                if !model.demoEnabled { startVoice(freshConversation: true) }
            } else { startChat(freshConversation: true) }
        }
    }
    private var historyBrowser: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("TANOCI AI")
                    .font(.system(size: 22, weight: .bold))
                    .tracking(0.4)
                Spacer()
                Button {
                    historySearchText = ""
                    searchFilter = .all
                    showingHistorySearch = true
                    Task { @MainActor in
                        await Task.yield()
                        historySearchFocused = true
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("대화 검색")
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 12)

            VStack(spacing: 4) {
                historyModeButton(.text)
                historyModeButton(.voice)
            }
            .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(12), step: "mode"))
            .padding(.horizontal, 16)
            .padding(.top, 4)

            Rectangle()
                .fill(TanosiTheme.outline.opacity(0.55))
                .frame(height: 1)
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 12)

            if restoringHistory {
                Spacer()
                ProgressView().tint(TanosiTheme.primary).frame(maxWidth: .infinity)
                Spacer()
            } else if historyLoadFailed {
                VStack(spacing: 12) {
                    ContentUnavailableView("대화 목록을 불러오지 못했어요", systemImage: "exclamationmark.bubble",
                        description: Text("잠시 후 다시 시도해 주세요."))
                    Button("다시 시도") { Task { await loadHistory() } }
                        .buttonStyle(.borderedProminent).tint(TanosiTheme.primary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if historySessions.isEmpty {
                ContentUnavailableView(
                    emptyHistoryTitle(historyFilter),
                    systemImage: emptyHistoryIcon(historyFilter),
                    description: Text("새 대화를 시작하면 여기에 기록이 표시됩니다.")
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(historySessions) { session in
                            historySessionButton(session)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 18)
                }
                .frame(maxHeight: .infinity)
                .scrollIndicators(.hidden)
            }

            Button { startNewConversationFromHistory(as: historyFilter == .voice ? .voice : .text) } label: {
                Label("새 대화", systemImage: "square.and.pencil")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(TanosiTheme.onPrimary)
                    .frame(minHeight: 48)
                    .padding(.horizontal, 22)
                    .background(TanosiTheme.primary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("conversation-new-chat")
            .fixedSize(horizontal: true, vertical: false)
            .padding(.leading, 20).padding(.top, 10).padding(.bottom, 12)
        }
        .task {
            guard !model.demoEnabled else { restoringHistory = false; return }
            if historyRecords.isEmpty { await loadHistory() }
            await voice.refreshNearbyLocationState()
        }
    }

    private func emptyHistoryTitle(_ filter: ConversationHistoryFilter) -> String {
        switch filter {
        case .all: return "대화가 없어요"
        case .text: return "텍스트 대화가 없어요"
        case .voice: return "음성 대화가 없어요"
        }
    }

    private func emptyHistoryIcon(_ filter: ConversationHistoryFilter) -> String {
        switch filter {
        case .all: return "bubble.left.and.bubble.right"
        case .text: return "text.bubble"
        case .voice: return "waveform"
        }
    }

    private func historyModeButton(_ mode: ConversationHistoryFilter) -> some View {
        Button {
            NotificationCenter.default.post(name: .featureGuideAction,
                object: FeatureGuideTap(route: .conversation, step: "mode"))
            startNewConversationFromHistory(as: mode)
        } label: {
            HStack(spacing: 16) {
                Image(systemName: mode.icon)
                    .font(.system(size: 20, weight: .regular))
                    .frame(width: 28, height: 32)
                Text(mode.title)
                    .font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(TanosiTheme.text)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("새 \(mode.title) 대화")
    }

    private func historyFilterButton(
        _ filter: ConversationHistoryFilter,
        opensConversation: Bool = true
    ) -> some View {
        let activeFilter = opensConversation ? historyFilter : searchFilter
        return Button {
            guard opensConversation, filter != .all else {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if opensConversation { historyFilter = filter } else { searchFilter = filter }
                }
                return
            }
            startNewConversationFromHistory(as: filter)
        } label: {
            Text(filter.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(activeFilter == filter ? TanosiTheme.text : TanosiTheme.muted)
                .padding(.horizontal, 18).frame(minHeight: 42)
                .background(activeFilter == filter ? TanosiTheme.surfaceVariant : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(activeFilter == filter ? .isSelected : [])
    }

    private var conversationHeader: some View {
            HStack {
                Button {
                    composerFocused = false
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) { showingHistory = true }
                } label: {
                    Image(systemName: "line.3.horizontal").font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                }.accessibilityLabel("대화 목록으로")
                .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(12), step: "history"))
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    if !model.demoEnabled {
                        TranslationRoutePicker().frame(width: 44, height: 44)
                            .accessibilityLabel("오디오 출력 기기 선택")
                    }
                    Menu {
                    Button("연결 설정", action: openSettings)
                    if !model.demoEnabled {
                        Button("내 호출어 등록") { showWakeSettings = true }
                        Button("사용 가이드") { showChatGuideSheet = true }
                        if voice.wakeStandbyVisible {
                            Button("호출어 대기 종료") { voice.cancelWake() }
                        }
                    }
                    Button("AI 목소리 설정") { showVoiceSettings = true }
                    // Not while a conversation is starting: the start would bring TANOCI AI back over the Claude screen.
                    if !active && !preparingConversationAudio {
                        Button { chooseAssistant(.chatgpt) } label: {
                            Label {
                                Text("ChatGPT 연결하기")
                            } icon: {
                                Image(uiImage: (UIImage(named: "chatgpt_mark") ?? UIImage()).withRenderingMode(.alwaysTemplate))
                            }
                        }
                        Button { chooseAssistant(.claude) } label: {
                            Label {
                                Text("Claude 연결하기")
                            } icon: {
                                // Original colours: menus tint custom images unless the UIImage itself opts out.
                                Image(uiImage: (UIImage(named: "claude_mark") ?? UIImage()).withRenderingMode(.alwaysOriginal))
                            }
                        }
                        Button { chooseAssistant(.gemini) } label: {
                            Label { Text("Gemini 연결하기") } icon: { Image(uiImage: AIConnectorService.gemini.menuMark) }
                        }
                    }
                    if active {
                        Button("대화 종료", role: .destructive) {
                            model.stopConversation()
                            voice.stop()
                        }
                    }
                    Section("대화 설정") {
                        Toggle("답변 음성 읽기", isOn: Binding(get: {
                            active ? voice.speakTextReplies : chatReplyAudio
                        }, set: { value in
                            if !active {
                                chatReplyAudio = value
                            } else if voice.textInput && voice.setTextReplyAudio(value) {
                                chatReplyAudio = value
                            }
                        }))
                        .disabled(voice.textPending || (active && !voice.textInput))
                        if model.demoEnabled {
                            Button("주변 검색 위치 허용", action: openSettings)
                        } else if voice.nearbyLocationState?.servicesEnabled == false {
                            Button("위치 서비스 설정 열기") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }
                        } else if let state = voice.nearbyLocationState,
                                  state.permission == .approximate || state.permission == .precise {
                            Label("주변 검색 위치 허용됨", systemImage: "location.fill")
                                .disabled(true)
                        } else if voice.nearbyLocationState?.canRequestPermission == false,
                                  voice.nearbyLocationState?.permission == .notGranted {
                            Button("주변 검색 위치 설정 열기") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }
                        } else {
                            Button(voice.preparingNearbyLocation ? "위치 확인 중…" : voice.isRunning ? "대화 종료 후 위치 허용" : "주변 검색 위치 허용") {
                                if voice.nearbyLocationState?.permission == .unknown {
                                    Task { await voice.refreshNearbyLocationState() }
                                } else {
                                    voice.prepareNearbyLocation()
                                }
                            }.disabled(voice.preparingNearbyLocation || voice.isRunning)
                        }
                    }
                    if !model.demoEnabled {PerplexityConsentMenu(consent:voice.deviceConfirmation.publicSearchConsent)}
                    Button("잠금 중 주변 검색") { showLockedSearchSettings = true }
                } label: {
                    MaterialIcon(icon: .more).foregroundStyle(TanosiTheme.text)
                        .frame(width: 24, height: 24).frame(width: 48, height: 48)
                    }.accessibilityLabel("대화 설정").disabled(scenePhase != .active)
                    .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(12), step: "settings"))
                }
            }
    }

    /// The guide belongs to the user's first chat session: it stays at the top of that session until dismissed.
    private var showInlineChatGuide: Bool {
        guard chatMode, !model.demoEnabled, !chatGuideDismissed else { return false }
        guard let chatGuideSession else { return true }
        return chatGuideSession == voice.currentSessionID
    }
    private var inlineChatGuide: some View {
        ChatFirstUseGuideCard(wakeRegistered: voice.wakeRegistered,
                              registerWake: { showWakeSettings = true },
                              copy: copyGuideQuestion,
                              dismiss: nil)
    }
    private func copyGuideQuestion(_ text: String) {
        UIPasteboard.general.string = text
        withAnimation { guideCopied = text }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if guideCopied == text { withAnimation { guideCopied = nil } }
        }
    }
    @ViewBuilder private var guideCopiedToast: some View {
        if guideCopied != nil {
            Text("복사했어요").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 10).background(.black.opacity(0.85), in: Capsule())
                .padding(.bottom, 90).transition(.opacity)
        }
    }

    private var conversationMessages: some View {
        Group {
            if showInlineChatGuide && displayedConversationLines.isEmpty && !voice.isThinking {
                ScrollView {
                    inlineChatGuide.padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
            } else if (displayedConversationLines.isEmpty && !voice.isThinking) || model.demoEnabled {
                VStack {
                    Spacer(minLength: 16)
                    VStack(spacing: 8) {
                        MaterialIcon(icon: chatMode ? .chat : .mic)
                            .foregroundStyle(TanosiTheme.highlight)
                            .frame(width: 40, height: 40)
                        Text(chatMode ? (active ? "무엇이 궁금하세요?" : "메시지로 대화해요") : "말로 대화해요")
                            .font(.system(size: 19, weight: .semibold)).multilineTextAlignment(.center)
                        Text(chatMode ? "질문을 입력하고 보내면 답변이 이어집니다." : model.demoEnabled ? "음성 대화 체험" : model.live.phase == .connected ? "안경 마이크로 대화합니다." : "iPhone 마이크로 대화하고 답변을 들을 수 있어요.")
                            .font(.system(size: 14)).foregroundStyle(TanosiTheme.muted).multilineTextAlignment(.center)
                    }
                    .id(chatMode)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    Spacer(minLength: 16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: chatMode)
                .contentShape(Rectangle())
                .onTapGesture { composerFocused = false }
            } else {
                GeometryReader { geometry in
                  ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            if showInlineChatGuide { inlineChatGuide.padding(.bottom, 12) }
                            ForEach(displayedConversationLines) { line in
                                ConversationMessageBubble(line: line, width: geometry.size.width)
                            }
                            if voice.isThinking || voice.isSearching || voice.isCheckingGmail {
                                ConversationThinkingBubble(label: voice.isCheckingGmail ? "메일 확인 중" : voice.isSearching ? "검색중" : "생각 중").id("thinking")
                            }
                            if !voice.searchSources.isEmpty {
                                conversationSources.id("answer-sources")
                            }
                            Color.clear.frame(height: 1).id("conversation-bottom")
                        }
                        .padding(.bottom, 20)
                        .frame(minHeight: geometry.size.height, alignment: .bottom)
                    }
                    .scrollIndicators(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                    .onTapGesture { composerFocused = false }
                    .onAppear {
                        guard let last = displayedConversationLines.last else { return }
                        // History may already be loaded when this tab appears.
                        DispatchQueue.main.async { reader.scrollTo(last.id, anchor: .bottom) }
                    }
                    .onChange(of: displayedConversationLines.last?.text) { _, _ in
                        // ASR/AI text arrives in frequent partial updates. Scrolling
                        // on every token repeatedly relayouts the lazy stack and
                        // makes the conversation screen visibly flash/jump.
                        responseScrollTask?.cancel()
                        responseScrollTask = Task { @MainActor in
                            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
                            if let last = displayedConversationLines.last { reader.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                    .onChange(of: displayedConversationLines.count) { _, _ in
                        if let last = displayedConversationLines.last { reader.scrollTo(last.id, anchor: .bottom) }
                    }
                    .onChange(of: geometry.size.height) { _, _ in
                        guard keyboardVisible else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                            reader.scrollTo("conversation-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: voice.isThinking) { _, thinking in
                        if thinking { reader.scrollTo("thinking", anchor: .bottom) }
                    }
                    .onChange(of: voice.searchSources.count) { _, _ in
                        if !voice.searchSources.isEmpty && !keyboardVisible {
                            reader.scrollTo("answer-sources", anchor: .bottom)
                        }
                    }
                    .onChange(of: sourcesExpanded) { _, expanded in
                    if expanded {
                        responseScrollTask?.cancel()
                        responseScrollTask = Task { @MainActor in
                            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                            withAnimation(.easeInOut(duration: 0.35)) {
                                reader.scrollTo("answer-sources", anchor: .bottom)
                            }
                        }
                    }
                    }
                  }
                }.frame(maxHeight: .infinity)
            }
        }
    }

    private var conversationSources: some View {
        Group {
            if !model.demoEnabled && !voice.searchSources.isEmpty && !keyboardVisible {
                Button("답변 출처 \(voice.searchSources.count)개") { sourcesExpanded.toggle() }
                    .font(.system(size:14))
                if sourcesExpanded {
                    ScrollView {
                        VStack(alignment:.leading,spacing:8) {
                            ForEach(voice.searchSources,id:\.url) { source in
                                if let url = URL(string:source.url) {
                                    Link(source.title,destination:url).font(.system(size:12)).lineLimit(2)
                                }
                                if let attribution = source.attribution { Text(attribution).font(.system(size:12)).foregroundStyle(TanosiTheme.muted) }
                                if let notice = source.licenseNotice { Text(notice).font(.system(size:12)).foregroundStyle(TanosiTheme.muted) }
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(maxHeight:160)
                }
            }
        }
    }

    private var conversationComposer: some View {
        Group {
            if !model.demoEnabled {
                HStack(alignment: .top, spacing: 10) {
                    TextField("메시지 보내기", text: Binding(get: { chatDraft }, set: { if $0.utf16.count <= ConversationTextInput.maximumCharacters { chatDraft = $0 } }), axis: .vertical)
                        .lineLimit(1...5).textFieldStyle(.plain).focused($composerFocused)
                        .accessibilityLabel("메시지 입력").submitLabel(.send).onSubmit(sendChat)
                        // Keep composing while the assistant is generating or speaking.
                        // Sending remains gated by composerAction until the current turn is ready.
                        .disabled(scenePhase != .active)
                        .padding(.vertical, 12).padding(.leading, 15)
                        .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(16), step: "text"))
                    let hasDraft = !chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button(action: { hasDraft ? sendChat() : handleComposerMicrophone() }) {
                        Group {
                            if preparingConversationAudio { ProgressView().tint(TanosiTheme.background) }
                            else { Image(systemName: hasDraft ? "arrow.up" : "mic.fill").font(.system(size: 17, weight: .bold)) }
                        }
                        .frame(width: 42, height: 42)
                        .foregroundStyle(.white)
                        .background((voice.isListening || voice.wakingFromStandby) && !hasDraft ? TanosiTheme.highlight : TanosiTheme.primary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(scenePhase != .active || preparingConversationAudio || (hasDraft && composerAction == .disabled))
                    .accessibilityLabel(hasDraft ? (composerAction == .connect ? "연결 후 메시지 전송" : "메시지 전송") : (voiceStartupMessage ?? (active && !voice.textInput ? "음성 대화 종료" : "음성 대화 시작")))
                    .modifier(FeatureGuideTarget(route: .conversation, shape: .circle))
                    .padding(.top, 2)
                    .padding(.trailing, 2)
                }
                .background(TanosiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 25))
                .overlay(RoundedRectangle(cornerRadius: 25).strokeBorder(TanosiTheme.outline.opacity(0.8), lineWidth: 1))
                .onChange(of: voice.textReady) { _, ready in
                    guard ready, sendWhenReady, let queued = queuedDraft, !queued.isEmpty else { return }
                    sendWhenReady = false
                    // Keep anything typed while connecting; only clear the box if it still holds what was sent.
                    if voice.submitText(queued), chatDraft == queued { chatDraft = "" }
                }
                .onChange(of: sendWhenReady) { _, waiting in
                    if !waiting { queuedDraft = nil }
                }
            }
        }
    }

    private var conversationDemoAction: some View {
        Group {
            if model.demoEnabled {
            Button {
                if active { model.stopConversation(); voice.stop() }
                else if model.demoEnabled && model.connection.audio == .connected { model.startConversation() }
                else if model.demoEnabled { openSettings() }
                else if selectedChat { startChat() }
                else { startVoice() }
            } label: {
                HStack(spacing: 8) {
                    MaterialIcon(icon: active ? .stop : .mic).frame(width: 24, height: 24)
                    Text(active ? "대화 종료" : "음성 대화 시작")
                }
            }.buttonStyle(TanosiPrimaryButtonStyle(minHeight: keyboardVisible ? 44 : 54)).accessibilityIdentifier("conversation-action")
            }
        }
    }

    private var conversationContent: some View {
        VStack(alignment: .leading, spacing: keyboardVisible ? 6 : 12) {
            conversationHeader
            if !model.demoEnabled, !keyboardVisible, let walking = workspace.walking,
               walking.phase == .running || walking.phase == .arriving {
                ConversationWalkingPanel(session: walking, showMap: $showWalkingMap, stop: workspace.stopWalking)
            }
            conversationMessages
            if let voiceStartupMessage {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(TanosiTheme.primary)
                    Text(voiceStartupMessage)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(TanosiTheme.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("voice-startup-status")
            }
            if voice.wakeStandbyVisible {
                HStack(spacing: 10) {
                    Image(systemName: "waveform")
                    Text("호출어 대기 중 · ")
                    + Text("타노시").bold().foregroundColor(.black)
                    + Text("라고 말해 주세요")
                    Spacer(minLength: 0)
                    Button("종료") { voice.cancelWake() }
                }
                .font(.footnote).foregroundStyle(TanosiTheme.muted)
                .accessibilityElement(children: .combine)
            }
            if case .failed(let reason) = voice.wakeState {
                Label(reason, systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(TanosiTheme.muted)
                    .accessibilityElement(children: .combine)
            }
            conversationComposer
            conversationDemoAction
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .sheet(isPresented: Binding(
            get: { gmail.connectionPromptPresented },
            set: { if !$0 && gmail.connectionPromptPresented { gmail.cancelConnectionPrompt() } }
        )) {
            GmailConnectionPromptSheet(model: gmail)
        }
    }

    private var conversationPresentation: some View {
        conversationContent
            .overlay(alignment: .top) {
                // #393: 음성이 멈추고 글 대화로 이어 갈 때 잠깐 보여 준다. 오류 창이 아니라 안내다.
                if let notice = voice.audioPausedNotice {
                    Text(notice)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 18).padding(.top, 64)
                        .onTapGesture { voice.audioPausedNotice = nil }
                        .transition(.opacity)
                        .task(id: notice) {
                            try? await Task.sleep(nanoseconds: 5_000_000_000)
                            if voice.audioPausedNotice == notice { voice.audioPausedNotice = nil }
                        }
                        .accessibilityAddTraits(.isStaticText)
                }
            }
            .onAppear {
                if (voice.isRunning && !voice.startedFromPhysicalButton) || voice.wakeStandbyVisible { selectedChat = false }
            }
            .modifier(PerplexityConsentPresenter(consent:voice.deviceConfirmation.publicSearchConsent))
        // One-turn mode without a wake word (#337): open its registration.
        .onChange(of: voice.wakeRegistrationReason) { _, reason in if reason != nil { showWakeSettings = true } }
        .overlay(alignment: .bottom) { guideCopiedToast }
        .onChange(of: voice.lines.count) { _, count in
            // The first message fixes which session carries the guide; other sessions never show it.
            guard count > 0, !chatGuideDismissed, chatGuideSession == nil, let id = voice.currentSessionID else { return }
            ChatFirstUseGuide.saveSession(id); chatGuideSession = id
        }
        .sheet(isPresented: $showChatGuideSheet) {
            ScrollView {
                ChatFirstUseGuideCard(wakeRegistered: voice.wakeRegistered,
                                      registerWake: { showChatGuideSheet = false; showWakeSettings = true },
                                      copy: copyGuideQuestion,
                                      dismiss: { showChatGuideSheet = false })
                    .padding(16)
            }
            .overlay(alignment: .bottom) { guideCopiedToast }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showWakeSettings, onDismiss: {
            voice.wakeRegistrationReason = nil
            switch voice.wakeState {
            case .preparing, .registering: voice.cancelWake()
            default: break
            }
        }) {
            PersonalWakeSettingsSheet(voice: voice)
                .presentationDetents([.fraction(0.46), .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(TanosiTheme.surface)
        }
            .sheet(isPresented: $showVoiceSettings) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("AI 목소리 설정").font(.title2.bold())
                        VoiceStyleSettingsCard(voice: voice, activities: workspace.activities)
                    }
                    .padding(24)
                    .padding(.top, 16)
                }
                .presentationDetents([.height(390)])
                .presentationDragIndicator(.visible)
                .presentationBackground(TanosiTheme.surface)
            }
            .sheet(isPresented: $showConversationAudioSettings, onDismiss: {
                if voice.choosingOutput { voice.stop() }
            }) {
                ConversationAudioSettingsSheet(voice: voice, initialSelection: voice.choosingOutput)
                    .presentationDetents([.height(320)])
                    .presentationDragIndicator(.visible)
            }
            .onChange(of: voice.choosingOutput) { _, choosing in
                if choosing { showConversationAudioSettings = true }
                else if showConversationAudioSettings { showConversationAudioSettings = false }
            }
            .onChange(of:voice.searchSources) { _,_ in sourcesExpanded = false }
            .onChange(of: voice.confirmedUserLineID) { _, lineID in
                // #377: with Claude, navigate_place finds the address and starts guidance; a second, screen-side
                // guidance from the same sentence raced it and showed "길찾기를 시작하지 못했어요".
                guard !voice.usesClaudeBrain, workspace.navigation.current == .conversation,
                      workspace.walking == nil, let lineID,
                      let line = visibleConversationLines.first(where: { $0.id == lineID }),
                      line.user, routingUserLineID != line.id else { return }
                let priorQuestions = visibleConversationLines.dropLast().suffix(12)
                    .filter(\.user).map(\.text)
                if let target = ConversationNavigationRequest.nearestGuidanceFollowUpTarget(
                    line.text, priorUserQuestions: priorQuestions) {
                    if let place = ConversationNavigationRequest.nearestNearbyGuidancePlace(
                        target: target, places: workspace.conversationNavigationPlaces?(),
                        nowMS: WalkingClock.milliseconds) {
                        routingUserLineID = line.id
                        requestGuidance(.place(place))
                        return
                    }
                }
                if let target = ConversationNavigationRequest.nearbyGuidanceTarget(line.text) {
                    if line.text.hasPrefix("가까운"),
                       let place = ConversationNavigationRequest.nearestNearbyGuidancePlace(
                           target: target, places: workspace.conversationNavigationPlaces?(),
                           nowMS: WalkingClock.milliseconds) {
                        routingUserLineID = line.id
                        requestGuidance(.place(place))
                        return
                    }
                }
                let replies = visibleConversationLines.dropLast().filter { !$0.user }.map(\.text)
                let destination = ConversationNavigationRequest.destinationForGuidance(
                    line.text, priorUserQuestions: priorQuestions)
                    .flatMap { ConversationNavigationRequest.isGenericPlaceCategory($0) ? nil : $0 }
                let useNearbySearch = destination.map { !ConversationNavigationRequest.hasExplicitLocation($0) } ?? false
                let place = useNearbySearch ? nil : ConversationNavigationRequest.confirmedPlace(
                    for: line.text, replies: replies, places: workspace.conversationNavigationPlaces?(),
                    nowMS: WalkingClock.milliseconds)
                if ConversationNavigationRequest.isGuidanceFollowUp(line.text), place == nil {
                    let choices = ConversationNavigationRequest.guidanceChoices(
                        workspace.conversationNavigationPlaces?(), nowMS: WalkingClock.milliseconds)
                    if let destination { requestGuidance(.name(destination), startWhenResolved: true) }
                    else if choices.count == 1 { requestGuidance(.place(choices[0])) }
                    else if !choices.isEmpty { requestGuidanceChoices(choices) }
                    else if let promised = replies.suffix(4).reversed().lazy.compactMap({
                        ConversationNavigationRequest.promisedDestination(in: $0)
                    }).first { requestGuidance(.name(promised)) }
                    else { return }
                    routingUserLineID = line.id
                    return
                }
                guard place != nil || destination != nil else { return }
                routingUserLineID = line.id
                if let place { requestGuidance(.place(place), startWhenResolved: true) }
                else if let destination { requestGuidance(.name(destination), startWhenResolved: true) }
            }
            .onChange(of: latestConversationLineKey) { _, _ in
                guard workspace.navigation.current == .conversation, workspace.walking == nil,
                      let answer = visibleConversationLines.last, !answer.user,
                routingAssistantLineID != answer.id,
                      let question = visibleConversationLines.dropLast().last(where: { $0.user }) else { return }
            guard routingUserLineID != question.id else { return }
                if let target = ConversationNavigationRequest.nearbyGuidanceTarget(question.text) {
                    guard let place = ConversationNavigationRequest.nearestNearbyGuidancePlace(
                        target: target, places: workspace.conversationNavigationPlaces?(),
                        nowMS: WalkingClock.milliseconds) else { return }
                    routingAssistantLineID = answer.id
                    requestGuidance(.place(place))
                } else if let destination = ConversationNavigationRequest.promisedDestination(in: answer.text) {
                    routingAssistantLineID = answer.id
                    if queuedGuidance == nil && guidanceChoices.isEmpty && navigationStartError == nil {
                        let place = ConversationNavigationRequest.confirmedPlace(
                            for: "안내해줘", replies: [destination],
                            places: workspace.conversationNavigationPlaces?(), nowMS: WalkingClock.milliseconds)
                        if let place { requestGuidance(.place(place)) }
                        else { requestGuidance(.name(destination)) }
                    }
                } else if ConversationNavigationRequest.promisesGuidanceStart(answer.text) {
                    routingAssistantLineID = answer.id
                    guard queuedGuidance == nil && guidanceChoices.isEmpty && navigationStartError == nil else { return }
                    let previousDestination = visibleConversationLines.dropLast().filter { !$0.user }
                        .suffix(4).reversed().lazy.compactMap {
                            ConversationNavigationRequest.promisedDestination(in: $0.text)
                        }.first
                    if let previousDestination {
                        requestGuidance(.name(previousDestination))
                    } else {
                        let choices = ConversationNavigationRequest.guidanceChoices(
                            workspace.conversationNavigationPlaces?(), nowMS: WalkingClock.milliseconds)
                        if choices.count == 1 { requestGuidance(.place(choices[0])) }
                        else if !choices.isEmpty { requestGuidanceChoices(choices) }
                        else { navigationStartError = "안내할 장소를 확인하지 못했어요. 장소 이름을 다시 말씀해 주세요." }
                    }
                }
            }
            .onChange(of: workspace.walking?.id) { _, walkingID in
                showWalkingMap = false
                if walkingID != nil, workspace.navigation.current == .conversation {
                    workspace.open(.navigation)
                }
            }
            .systemAlert("목적지 검색 연결", isPresented: $showConversationSearchConsent) {
                Button("동의하고 안내 시작") {
                    workspace.allowNavigationSearch()
                    if let name = pendingGuidanceName { beginGuidance(named: name, startWhenResolved: pendingGuidanceAutoStart) }
                    pendingGuidanceName = nil
                    pendingGuidanceAutoStart = false
                }.tint(TanosiTheme.alertAction)
                Button("동의하지 않음", role: .cancel) { pendingGuidanceName = nil; pendingGuidanceAutoStart = false }
            } message: {
                Text("장소 검색어를 타노시 서버와 카카오 장소 검색에 전달합니다. 주변 장소 검색을 요청하면 현재 위치 좌표도 전달합니다.")
            }
            .systemAlert("경로·위치 전송", isPresented: $showConversationRouteConsent) {
                Button("동의하고 안내 시작") {
                    workspace.allowNavigationRoutes()
                    let place = pendingGuidancePlace
                    let name = pendingGuidanceName
                    let autoStart = pendingGuidanceAutoStart
                    pendingGuidanceAutoStart = false
                    pendingGuidancePlace = nil
                    pendingGuidanceName = nil
                    if let place { beginGuidance(to: place) }
                    else if let name { beginGuidance(named: name, startWhenResolved: autoStart) }
                }.tint(TanosiTheme.alertAction)
                Button("동의하지 않음", role: .cancel) {
                    pendingGuidancePlace = nil
                    pendingGuidanceName = nil
                }
            } message: {
                Text("출발·목적지 좌표를 타노시 서버와 카카오 경로 API에 전달합니다. 위치 권한을 허용한 경우 현재 위치와 경로 좌표를 카카오 지도에도 표시합니다.")
            }
            .onChange(of: voice.isRunning) { _, running in
                // #366: 안경 물리 버튼으로 시작한 대화는 화면을 바꾸지 않고 지금 화면(텍스트 대화) 그대로 둔다.
                if running && !preparingConversationAudio && !startingVoiceConversation && !voice.textInput
                    && !voice.startedFromPhysicalButton {
                    selectedChat = false
                }
                if !running && !preparingConversationAudio {
                    sendWhenReady = false
                    startingVoiceConversation = false
                }
            }
            .onChange(of: voice.isListening) { _, listening in
                if listening { startingVoiceConversation = false }
            }
            .systemAlert("잠금 중 주변 검색", isPresented: $showLockedSearchSettings) {
                Button("iPhone 설정 열기") {
                    if let settingsURL = URL(string: UIApplication.openSettingsURLString) { openURL(settingsURL) }
                }.tint(TanosiTheme.alertAction)
                Button("닫기", role: .cancel) { }
            } message: {
                Text(ConversationAlertCopy.lockedSearch)
            }
        .systemAlert("대화 제목 변경", isPresented: Binding(
            get: { renamingSession != nil },
            set: { if !$0 { renamingSession = nil } }
        )) {
            TextField("제목", text: $historyTitleDraft)
            Button("저장") { renameHistorySession() }.tint(TanosiTheme.alertAction)
            Button("취소", role: .cancel) { renamingSession = nil }
        } message: {
            Text("대화 목록에 표시할 제목을 입력해 주세요.")
        }
        .systemAlert("대화를 삭제할까요?", isPresented: Binding(
            get: { deletingSession != nil },
            set: { if !$0 { deletingSession = nil } }
        )) {
            Button("삭제", role: .destructive) { deleteHistorySession() }.tint(.red)
            Button("취소", role: .cancel) { deletingSession = nil }
        } message: {
            Text("이 대화의 모든 메시지가 삭제됩니다.")
        }
        .systemAlert("대화 작업 실패", isPresented: Binding(
            get: { historyActionError != nil },
            set: { if !$0 { historyActionError = nil } }
        )) {
            Button("확인", role: .cancel) { historyActionError = nil }.tint(TanosiTheme.alertAction)
        } message: {
            Text(historyActionError ?? "")
        }
    }

    private var conversationLifecycle: some View {
        conversationPresentation
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
            .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
            .task {
                if !model.demoEnabled {
                    restoringHistory = false
                    await voice.refreshNearbyLocationState()
                } else {
                    restoringHistory = false
                }
            }
            .onChange(of:scenePhase) { _,phase in
                if phase != .active { showLockedSearchSettings = false;voice.deviceConfirmation.publicSearchConsent.dismiss() }
                if phase == .active && !model.demoEnabled { Task { await voice.refreshNearbyLocationState() } }
            }
    }

    private var navigationPrompt: some View {
        ZStack(alignment: .bottom) {
            if queuedGuidance != nil || !guidanceChoices.isEmpty || navigationStartError != nil {
                Color.black.opacity(0.7)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture {
                        queuedGuidance = nil
                        guidanceChoices = []
                        navigationStartError = nil
                    }

                VStack(alignment: .leading, spacing: 16) {
                    Capsule()
                        .fill(TanosiTheme.outline)
                        .frame(width: 40, height: 5)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 8)

                    Text(navigationStartError != nil ? "길찾기를 시작하지 못했어요" :
                         guidanceChoices.isEmpty ? "\(queuedGuidance?.name ?? "목적지")로 길안내" : "길 안내할 장소를 선택해 주세요")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(TanosiTheme.text)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(navigationStartError ?? (guidanceChoices.isEmpty
                        ? queuedGuidance?.address ?? "추천 경로로 길안내를 시작합니다."
                        : "검색 결과에서 목적지를 선택해 주세요."))
                        .font(.system(size: 16))
                        .foregroundStyle(TanosiTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    if !guidanceChoices.isEmpty {
                        ScrollView {
                            VStack(spacing: 8) {
                                ForEach(guidanceChoices) { place in
                                    Button {
                                        requestGuidance(.place(place))
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(place.name).font(.system(size: 17, weight: .semibold))
                                            Text(place.address).font(.system(size: 14))
                                        }
                                        .foregroundStyle(TanosiTheme.text)
                                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                                        .padding(.horizontal, 16)
                                        .background(TanosiTheme.background, in: RoundedRectangle(cornerRadius: 12))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(maxHeight: 300)
                        Button("취소") { guidanceChoices = [] }
                            .frame(maxWidth: .infinity, minHeight: 56)
                    } else if let destination = queuedGuidance, navigationStartError == nil {
                        Button("길찾기 시작") { startGuidance(destination) }
                            .buttonStyle(TanosiPrimaryButtonStyle(minHeight: 60))
                            .accessibilityIdentifier("conversation-open-navigation")
                        Button("취소") { queuedGuidance = nil }
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(TanosiTheme.text)
                            .frame(maxWidth: .infinity, minHeight: 56)
                    } else {
                        Button("확인") { navigationStartError = nil }
                            .buttonStyle(TanosiPrimaryButtonStyle(minHeight: 60))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity)
                .background {
                    UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
                        .fill(TanosiTheme.surface)
                        .ignoresSafeArea(edges: .bottom)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("conversation-navigation-sheet")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// TANOCI AI, the Claude connection screen, or the first-time choice between them.
    /// True when the TANOCI AI conversation (with its history drawer) is on screen.
    private var showsTanociConversation: Bool {
        assistantChoice == .tanoci || voice.isRunning || voice.wakeStandbyVisible || model.demoEnabled
    }

    /// The AI 대화 screen on display, for the matching first-use guide.
    private var guideScreen: ConversationGuideScreen {
        if showsTanociConversation { return .tanoci }
        switch assistantChoice {
        case .claude: return .claude
        case .chatgpt: return .chatgpt
        case .gemini: return .gemini
        case .tanoci, nil: return .choice
        }
    }

    @ViewBuilder private var assistantScreen: some View {
        if showsTanociConversation {
            conversationLifecycle
        } else if let service = assistantChoice?.connector {
            // One view per service, so switching between Claude, ChatGPT and Gemini starts fresh (copied text, dialogs).
            ClaudeConnectView(service: service, bridge: claudeBridge, useTanoci: { chooseAssistant(.tanoci) },
                              useOther: { chooseAssistant(AIAssistantChoice(connector: $0)) })
                .id(service)
        } else {
            AIAssistantChoiceView(useTanoci: { chooseAssistant(.tanoci) }, connectChatGPT: { chooseAssistant(.chatgpt) },
                                  connectClaude: { chooseAssistant(.claude) }, connectGemini: { chooseAssistant(.gemini) })
        }
    }

    private func chooseAssistant(_ choice: AIAssistantChoice) {
        if choice.connector != nil {
            guard !preparingConversationAudio else { return }
            // The history drawer belongs to TANOCI AI; its rename and delete dialogs are not shown on the Claude or ChatGPT screen.
            closeHistoryDrawer()
        }
        AIAssistantChoice.save(choice)
        withAnimation(.easeInOut(duration: 0.2)) { assistantChoice = choice }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            historyBrowser
                .frame(width: historyDrawerWidth)
                .frame(maxHeight: .infinity)
                .background(TanosiTheme.surface)
                .zIndex(showingHistory && historyDragOffset == 0 ? 2 : 0)

            VStack(spacing: 0) {
                assistantScreen.frame(maxHeight: .infinity)
                if !keyboardVisible { PrimaryTabBar(workspace: workspace) }
            }
                .frame(width: UIScreen.main.bounds.width)
                .frame(maxHeight: .infinity)
                .background(TanosiTheme.background)
                .clipShape(RoundedRectangle(cornerRadius: 26 * historyDrawerPosition / historyDrawerWidth))
                .overlay {
                    if historyDrawerPosition > 0 {
                        Color.black.opacity(0.38 * historyDrawerPosition / historyDrawerWidth)
                            .contentShape(Rectangle())
                            .onTapGesture { closeHistoryDrawer() }
                            .allowsHitTesting(showingHistory)
                    }
                }
                .offset(x: historyDrawerPosition)
                .shadow(color: .black.opacity(0.32 * historyDrawerPosition / historyDrawerWidth), radius: 18, x: -6)
                .zIndex(1)
                // The history drawer only opens over the TANOCI AI conversation.
                .simultaneousGesture(historyDragGesture, including: showsTanociConversation ? .all : .subviews)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background {
            (historyDrawerPosition > 0 ? TanosiTheme.surface : TanosiTheme.background)
                .ignoresSafeArea(edges: [.top, .bottom])
        }
        .overlay { navigationPrompt.allowsHitTesting(queuedGuidance != nil || !guidanceChoices.isEmpty || navigationStartError != nil) }
        .animation(.easeOut(duration: 0.28), value: queuedGuidance != nil)
        .animation(.easeOut(duration: 0.28), value: !guidanceChoices.isEmpty)
        .animation(.easeOut(duration: 0.28), value: navigationStartError != nil)
        .onChange(of: showingHistory) { _, isShowing in
            guard isShowing else { return }
            Task { await loadHistory() }
        }
        .onChange(of: workspace.library.records.count) { _, _ in
            if showingHistory { Task { await loadHistory() } }
        }
        .fullScreenCover(isPresented: $showingHistorySearch) {
            historySearchPage
        }
        .onAppear { ConversationGuideState.shared.screen = guideScreen; resumeAfterFeatureIfNeeded() }
        .onChange(of: workspace.navigation.current) { _, current in
            if current == .conversation { resumeAfterFeatureIfNeeded() }
        }
        .onChange(of: guideScreen) { _, screen in ConversationGuideState.shared.screen = screen }
        .onDisappear { ConversationGuideState.shared.screen = nil }
    }

    private var historySearchPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    historySearchFocused = false
                    showingHistorySearch = false
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("뒤로")

                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(TanosiTheme.muted)
                    TextField("대화 검색", text: $historySearchText)
                        .focused($historySearchFocused)
                        .submitLabel(.search)
                        .accessibilityLabel("대화 검색")
                    if !historySearchText.isEmpty {
                        Button { historySearchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(TanosiTheme.muted)
                        }
                        .accessibilityLabel("검색어 지우기")
                    }
                }
                .padding(.horizontal, 14).frame(minHeight: 46)
                .background(TanosiTheme.surfaceVariant, in: Capsule())
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(ConversationHistoryFilter.allCases) { filter in
                        historyFilterButton(filter, opensConversation: false)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .padding(.bottom, 12)

            Rectangle()
                .fill(TanosiTheme.outline.opacity(0.55))
                .frame(height: 1)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)

            if restoringHistory {
                ProgressView().tint(TanosiTheme.primary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if historyLoadFailed {
                VStack(spacing: 12) {
                    ContentUnavailableView("대화 목록을 불러오지 못했어요", systemImage: "exclamationmark.bubble",
                        description: Text("잠시 후 다시 시도해 주세요."))
                    Button("다시 시도") { Task { await loadHistory() } }
                        .buttonStyle(.borderedProminent).tint(TanosiTheme.primary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if searchedHistorySessions.isEmpty {
                ContentUnavailableView(
                    historySearchText.isEmpty ? emptyHistoryTitle(searchFilter) : "검색 결과가 없어요",
                    systemImage: historySearchText.isEmpty ? emptyHistoryIcon(searchFilter) : "magnifyingglass",
                    description: Text(historySearchText.isEmpty ? "새 대화를 시작하면 여기에 기록이 표시됩니다." : "다른 검색어를 입력해 보세요.")
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(searchedHistorySessions) { session in
                            historySessionButton(session)
                        }
                    }.padding(.horizontal, 12)
                }
                .scrollIndicators(.hidden)
            }
            Spacer(minLength: 0)
        }
        .background(TanosiTheme.background.ignoresSafeArea())
        .preferredColorScheme(.light)
    }

    private func historySessionButton(_ session: ConversationHistorySession) -> some View {
        Button {
            conversationTransitionID = UUID()
            preparingConversationAudio = false
            startingVoiceConversation = false
            if voice.isRunning {
                voice.flushCompletedHistory()
                model.stopConversation()
                voice.stop()
            }
            hiddenConversationLineIDs.removeAll()
            voiceEntryLineIDs.removeAll()
            sendWhenReady = false
            chatDraft = ""
            selectedHistorySessionID = session.id
            navigationConversationSessionID = session.id
            selectedChat = true
            voice.restoreHistory(from: session.records)
            routingUserLineID = voice.lines.last(where: { $0.user })?.id
            routingAssistantLineID = voice.lines.last(where: { !$0.user })?.id
            queuedGuidance = nil
            guidanceChoices = []
            navigationStartError = nil
            showingHistorySearch = false
            closeHistoryDrawer()
        } label: {
            HStack {
                Text(session.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: historyDrawerWidth - 72, alignment: .leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(session.mode == .text ? "텍스트" : "음성") 대화, \(session.title)")
    .contextMenu {
        Button {
            historyTitleDraft = session.title
            renamingSession = session
        } label: {
            Label("제목 변경", systemImage: "pencil")
        }
        Button(role: .destructive) {
            deletingSession = session
        } label: {
            Label("삭제", systemImage: "trash")
        }
    }
    }

    private func openHistoryDrawer() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) { showingHistory = true }
    }

    private func closeHistoryDrawer() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) { showingHistory = false }
    }
}

/// Remembers per account that the first-chat guide has been seen (#356).
enum ChatFirstUseGuide {
    private static var key: String? {
        guard let uid = Auth.auth().currentUser?.uid, !uid.isEmpty else { return nil }
        return "tanosi.chat.guide.dismissed.\(uid)"
    }
    static func isDismissed() -> Bool { key.map { UserDefaults.standard.bool(forKey: $0) } ?? false }
    static func dismiss() { if let key { UserDefaults.standard.set(true, forKey: key) } }
    private static var sessionKey: String? { key.map { $0.replacingOccurrences(of: "dismissed", with: "session") } }
    static func savedSession() -> UUID? {
        sessionKey.flatMap { UserDefaults.standard.string(forKey: $0) }.flatMap(UUID.init(uuidString:))
    }
    static func saveSession(_ id: UUID) { if let sessionKey { UserDefaults.standard.set(id.uuidString, forKey: sessionKey) } }

    static let questions = [
        "오늘 서울 날씨 어때?",
        "근처 맛집 찾아줘",
        "강남역까지 걸어서 길 안내해줘",
        "내일 오후 3시에 회의 일정 추가해줘",
        "방금 찍은 사진이 뭔지 알려줘"
    ]
}

/// First-chat guide: short intro, a wake word registration button, and tap-to-copy sample questions.
struct ChatFirstUseGuideCard: View {
    let wakeRegistered: Bool
    let registerWake: () -> Void
    let copy: (String) -> Void
    /// `nil` = shown inside the chat as a plain assistant reply (no title, no confirm button).
    let dismiss: (() -> Void)?

    var body: some View {
        if let dismiss { sheetBody(dismiss: dismiss) } else { chatBody }
    }

    /// Looks like an assistant answer: 16 pt plain text on the left, a compact rounded wake word button.
    private var chatBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(TanosiTheme.highlight)
                Text("타노시 AI 채팅").font(.system(size: 19, weight: .bold)).foregroundStyle(TanosiTheme.text)
            }
            .padding(.bottom, 10)
            VStack(alignment: .leading, spacing: 4) {
                Text("글로 묻거나, 마이크로 말해 보세요.")
                Text("안경을 연결하면 \"타노시\"라고 불러도 돼요.")
            }
            .font(.system(size: 15)).lineSpacing(3).foregroundStyle(TanosiTheme.text)
            Button(action: registerWake) {
                Text("호출어 등록하기")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TanosiTheme.highlight)
                    .padding(.horizontal, 15).frame(height: 36)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(TanosiTheme.highlight, lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .padding(.top, 14)
            Text("눌러서 복사해 물어보세요").font(.system(size: 13)).foregroundStyle(TanosiTheme.muted)
                .padding(.top, 20)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(ChatFirstUseGuide.questions, id: \.self) { question in
                    Button { copy(question) } label: {
                        Text(question).font(.system(size: 15, weight: .bold)).foregroundStyle(TanosiTheme.text)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("눌러서 복사")
                }
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sheetBody(dismiss: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(TanosiTheme.highlight)
                Text("타노시 AI 채팅").font(.system(size: 20, weight: .bold)).foregroundStyle(TanosiTheme.text)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("글로 묻거나, 마이크로 말해 보세요.")
                Text("안경을 연결하면 \"타노시\"라고 불러도 돼요.")
            }
            .font(.system(size: 16)).foregroundStyle(TanosiTheme.muted)
            .padding(.top, 12)
            Button(action: registerWake) {
                Text("호출어 등록하기")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(TanosiTheme.highlight)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(TanosiTheme.highlight, lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .padding(.top, 24)
            Text("눌러서 복사해 물어보세요").font(.system(size: 15)).foregroundStyle(TanosiTheme.muted)
                .padding(.top, 32)
            VStack(alignment: .leading, spacing: 18) {
                ForEach(ChatFirstUseGuide.questions, id: \.self) { question in
                    Button { copy(question) } label: {
                        Text(question).font(.system(size: 16, weight: .bold)).foregroundStyle(TanosiTheme.text)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("눌러서 복사")
                }
            }
            .padding(.top, 16)
            Button(action: dismiss) {
                Text("확인").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 58)
                    .background(TanosiTheme.text, in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .padding(.top, 60)
        }
        .padding(.horizontal, 4).padding(.top, 36)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
