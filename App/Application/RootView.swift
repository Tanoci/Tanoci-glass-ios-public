import AVFoundation
import SwiftUI
import TanosiCore
import FirebaseAuth

@MainActor private struct LivePreparationBackground: View {
    @ObservedObject var broadcast: LiveBroadcastModel
    let isLiveRoute: Bool

    var body: some View {
        (isLiveRoute && broadcast.showsBroadcastScreen ? Color.white : TanosiTheme.background)
            .ignoresSafeArea()
    }
}

@MainActor private struct LivePreparationTabBar: View {
    let workspace: FeatureWorkspace
    @ObservedObject var broadcast: LiveBroadcastModel

    var body: some View {
        if !broadcast.showsBroadcastScreen { PrimaryTabBar(workspace: workspace) }
    }
}

/// Shown on other screens while the time machine keeps running there (#392). Tap to go back to it.
@MainActor private struct TimeMachineStatusBar: View {
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject private var capture: TimeMachineCaptureModel

    init(workspace: FeatureWorkspace) {
        self.workspace = workspace
        capture = workspace.timeMachineCapture
    }

    private var running: Bool { capture.isActive || capture.isSaving }

    var body: some View {
        if workspace.navigation.current != .timeMachine {
            if running {
                Button { workspace.open(.timeMachine) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: capture.isRecording ? "record.circle.fill" : "clock.arrow.circlepath")
                            .foregroundStyle(capture.isRecording ? Color.red : TanosiTheme.highlight)
                            .accessibilityHidden(true)
                        Text(title).lineLimit(1)
                        Spacer(minLength: 0)
                        Text("열기").foregroundStyle(TanosiTheme.highlight)
                    }
                    .modifier(StatusBarStyle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("time-machine-status")
            } else if let id = workspace.timeMachineSavedVideoID {
                HStack(spacing: 8) {
                    Button { workspace.openTimeMachineVideo(id) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(TanosiTheme.highlight)
                                .accessibilityHidden(true)
                            Text("타임머신 영상을 저장했어요").lineLimit(1)
                            Spacer(minLength: 0)
                            Text("보기").foregroundStyle(TanosiTheme.highlight)
                        }
                    }
                    .buttonStyle(.plain)
                    Button { workspace.timeMachineSavedVideoID = nil } label: {
                        Image(systemName: "xmark").foregroundStyle(TanosiTheme.muted).frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("닫기")
                }
                .modifier(StatusBarStyle())
                .task(id: id) {
                    try? await Task.sleep(for: .seconds(8))
                    if workspace.timeMachineSavedVideoID == id { workspace.timeMachineSavedVideoID = nil }
                }
            }
        }
    }

    private var title: String {
        if capture.isSaving { return "타임머신 영상을 저장하고 있어요" }
        if capture.isRecording { return "타임머신 촬영 중" }
        if capture.isStopping { return "타임머신을 끄고 있어요" }
        switch capture.link {
        case .waitingForWiFi: return "타임머신 · 와이파이 연결 대기 중"
        case .reconnecting: return "타임머신 · 다시 연결 중"
        case .wifi: return "타임머신 · 와이파이 연결 중"
        case .glasses, .video: break
        }
        if !capture.receivingVideo { return "타임머신 준비 중" }
        return "타임머신 켜짐 · 지난 \(capture.bufferedSeconds)초 보관 중"
    }

    private struct StatusBarStyle: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(TanosiTheme.text)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(TanosiTheme.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(TanosiTheme.outline.opacity(0.3)))
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
        }
    }
}

@MainActor private struct RootModalOverlay: View {
    let meetingIsBusy: Bool
    @Binding var reportDraft: BugReportDraft?

    var body: some View {
        ZStack {
            if meetingIsBusy {
                Color.black.opacity(0.62).ignoresSafeArea()
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large).tint(TanosiTheme.primary)
                    Text("회의 내용을 정리하고 있습니다")
                        .font(.system(size: 20, weight: .bold)).multilineTextAlignment(.center)
                    Text("완성된 회의 기록을 준비하고 있어요.")
                        .font(.system(size: 15)).foregroundStyle(TanosiTheme.muted).multilineTextAlignment(.center)
                }
                .padding(28).frame(maxWidth: 320)
                .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(TanosiTheme.outline.opacity(0.3)))
                .accessibilityElement(children: .combine)
                .zIndex(1)
            }
            if let draft = reportDraft {
                BugReportView(draft: draft) { reportDraft = nil }
                    .background(TanosiTheme.background.ignoresSafeArea())
                    .zIndex(100)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }
}

// Routed Android screens: DiscoveryScreen, MainOmniPanel, customer SettingsScreen.
// HomeScreen and DeviceHubScreen exist in Android but are not the active routes.
@MainActor struct RootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var voice: LiveVoiceConversation
@ObservedObject var mapVoice: LiveVoiceConversation
    @ObservedObject var translation: LiveTranslationModel
@Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var keyboardVisible = false
    @State private var edgeBackOffset: CGFloat = 0
    @State private var edgeBackDestination: AppFeature?
    @State private var edgeBackShowsRecordList = false
    @State private var navigationConversationSessionID: UUID?
    @State private var pendingQuickAction: ConversationQuickAction?
    @State private var pendingAlbumShare: ConversationAlbumShareIntent?
    @State private var pendingAlbumCreate: ConversationAlbumCreation?
    @State private var errorDraft: BugReportDraft?
    @State private var reportDraft: BugReportDraft?
    /// #393: 일시적 상황에 띄우는 "대화가 잠시 멈췄어요" 안내 창.
    @State private var pauseGuidance: PauseGuidance?
    @State private var transientFailureTimes: [Date] = []
    @State private var glassesGraceTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if edgeBackOffset > 0, workspace.navigation.current == .camera,
                   workspace.selectedPhoto != nil, workspace.photoReturnFeature == .camera {
                    FeatureDetailView(workspace: workspace, translation: translation, voice: voice, mapVoice: mapVoice,
                                      model: model, showsCameraCapture: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(TanosiTheme.background.ignoresSafeArea())
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                        .zIndex(0)
                } else if edgeBackOffset > 0, edgeBackShowsRecordList {
FeatureDetailView(workspace: workspace, translation: translation, voice: voice, mapVoice: mapVoice,
                                      model: model, showsRecordList: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(TanosiTheme.background.ignoresSafeArea())
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                        .zIndex(0)
                } else if edgeBackOffset > 0, let edgeBackDestination {
                    VStack(spacing: 0) {
                        if workspace.navigation.current == .gallery && workspace.galleryAlbumDetailVisible {
                            GalleryFeatureView(workspace: workspace, startsInAlbumList: true)
                        } else {
                            routedScreen(for: edgeBackDestination)
                        }
                        if workspace.navigation.current == .camera && workspace.selectedPhoto != nil {
                            PrimaryTabBar(workspace: workspace)
                        }
                    }
                        .offset(x: 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(TanosiTheme.background.ignoresSafeArea())
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                        .zIndex(0)
                }
                routedScreen(for: workspace.navigation.current)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        if workspace.navigation.current == .gallery {
                            Color.white.ignoresSafeArea()
                        } else if workspace.navigation.current == .music {
                            TanosiTheme.surface.ignoresSafeArea()
                        } else {
                            LivePreparationBackground(broadcast: workspace.broadcast, isLiveRoute: workspace.navigation.current == .live)
                        }
                    }
                    .offset(x: edgeBackOffset)
                    .zIndex(1)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .local)
                    .onChanged { value in
                        guard workspace.canUseEdgeBackGesture,
                              !(workspace.navigation.current == .translation && workspace.translationSessionOpen),
                              (workspace.navigation.current == .gallery && workspace.galleryAlbumDetailVisible ||
                               value.startLocation.x <= (workspace.navigation.current == .music ? 16 : 28)),
                              value.translation.width > 0,
                              abs(value.translation.width) > abs(value.translation.height) * 1.2,
                              abs(value.translation.height) < 56 else { return }
                        if edgeBackOffset == 0 {
                            if workspace.navigation.current == .gallery { workspace.gallerySuppressTapUntil = Date().addingTimeInterval(0.5) }
                            edgeBackShowsRecordList = workspace.navigation.current == .records && workspace.selectedRecord != nil
                            edgeBackDestination = edgeBackShowsRecordList ? nil :
                                (workspace.navigation.current == .gallery && workspace.galleryAlbumDetailVisible
                                    ? .gallery : workspace.navigation.current == .camera && workspace.selectedPhoto != nil
                                    ? workspace.photoReturnFeature : workspace.navigation.current.primaryTab)
                        }
                        edgeBackOffset = min(value.translation.width, 520)
                    }
                    .onEnded { value in
                        let isHorizontalEdgeSwipe = workspace.canUseEdgeBackGesture &&
                            (workspace.navigation.current == .gallery && workspace.galleryAlbumDetailVisible ||
                             value.startLocation.x <= (workspace.navigation.current == .music ? 16 : 28)) &&
                            value.translation.width > 0 &&
                            abs(value.translation.width) > abs(value.translation.height) * 1.2 &&
                            abs(value.translation.height) < 56
                        guard isHorizontalEdgeSwipe else {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { edgeBackOffset = 0 }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                                edgeBackDestination = nil
                                edgeBackShowsRecordList = false
                            }
                            return
                        }
                        if workspace.navigation.current == .gallery { workspace.gallerySuppressTapUntil = Date().addingTimeInterval(0.5) }
                        if workspace.navigation.current == .translation && workspace.translationSessionOpen {
                            // A running interpretation ends only from its own stop button: an edge swipe is easy to
                            // trigger by accident while the phone is held out to the partner.
                            if !translation.isRunning, value.translation.width >= 96 || value.predictedEndTranslation.width >= 150 { workspace.back() }
                            return
                        }
                        if value.translation.width >= 96 || value.predictedEndTranslation.width >= 150 {
                            if workspace.navigation.current == .gallery && workspace.galleryAlbumDetailVisible {
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) {
                                    workspace.galleryBackRequest = UUID()
                                    edgeBackOffset = 0
                                    edgeBackDestination = nil
                                    edgeBackShowsRecordList = false
                                }
                                return
                            }
                            if workspace.navigation.current == .camera && workspace.selectedPhoto != nil {
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) {
                                    workspace.leaveSelectedPhoto()
                                    edgeBackOffset = 0
                                    edgeBackDestination = nil
                                    edgeBackShowsRecordList = false
                                }
                                return
                            }
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) {
                                workspace.back()
                                edgeBackOffset = 0
                                edgeBackDestination = nil
                                edgeBackShowsRecordList = false
                            }
                        } else {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                edgeBackOffset = 0
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                                edgeBackDestination = nil
                                edgeBackShowsRecordList = false
                            }
                        }
                    }
            )
.animation(reduceMotion || edgeBackOffset > 0 ? nil : .easeOut(duration: 0.18), value: edgeBackOffset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if workspace.navigation.current != .gallery && workspace.navigation.current != .conversation && workspace.navigation.current != .navigation &&
    workspace.navigation.current != .overseasNavigation &&
 !((workspace.navigation.current == .live || workspace.navigation.current == .music) && keyboardVisible) &&
                !(workspace.navigation.current == .camera && workspace.selectedPhoto != nil) {
            if workspace.navigation.current == .live {
                LivePreparationTabBar(workspace: workspace, broadcast: workspace.broadcast)
            } else {
                PrimaryTabBar(workspace: workspace)
            }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { TimeMachineStatusBar(workspace: workspace) }
        .modifier(FeatureFirstUseGuide(route: workspace.navigation.current, active: true))
        .foregroundStyle(TanosiTheme.text)
.background {
    if workspace.navigation.current == .music {
        TanosiTheme.surface.ignoresSafeArea()
    } else {
        LivePreparationBackground(broadcast: workspace.broadcast, isLiveRoute: workspace.navigation.current == .live)
    }
}
        .background(PhoneCommunicationAnchor(communication:voice.communicationUI).frame(width:0,height:0))
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
        .overlay { DeviceActionConfirmationOverlay(model:voice.deviceConfirmation) }
.sheet(item: $errorDraft) { draft in
let parts = draft.reason.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
let reason = parts.count == 2
    ? "\(parts[0]).\n\n\(String(parts[1]).trimmingCharacters(in: .whitespaces))"
    : draft.reason
VStack(alignment: .leading, spacing: 22) {
Text("오류가 발생했어요").font(.title2.bold())
Text(reason).foregroundStyle(TanosiTheme.muted)
Button("오류 신고") {
errorDraft = nil
reportDraft = draft
}.frame(maxWidth: .infinity, minHeight: 56)
.background(.red, in: RoundedRectangle(cornerRadius: 14))
.foregroundStyle(.white).font(.headline)
Link(destination: URL(string: "https://pf.kakao.com/_xmVxgyn")!) {
Text("문의하기")
    .frame(maxWidth: .infinity, minHeight: 56)
    .background(.black, in: RoundedRectangle(cornerRadius: 14))
    .foregroundStyle(.white).font(.headline)
}
.buttonStyle(.plain)
Button("취소") { errorDraft = nil }
.frame(maxWidth: .infinity, minHeight: 48)
}.padding(24)
.presentationDetents([.height(370)])
.presentationDragIndicator(.visible)
}
.sheet(item: $pauseGuidance) { guidance in
VStack(alignment: .leading, spacing: 18) {
Text("대화가 잠시 멈췄어요").font(.title2.bold())
Text(guidance.message).foregroundStyle(TanosiTheme.muted)
    .fixedSize(horizontal: false, vertical: true)
Button("확인") { pauseGuidance = nil }
.frame(maxWidth: .infinity, minHeight: 56)
.background(.black, in: RoundedRectangle(cornerRadius: 14))
.foregroundStyle(.white).font(.headline)
Link(destination: URL(string: "https://pf.kakao.com/_xmVxgyn")!) {
Text("계속 반복되면 문의하기")
    .font(.footnote)
    .foregroundStyle(TanosiTheme.muted)
    .frame(maxWidth: .infinity)
}
.buttonStyle(.plain)
}.padding(24)
.presentationDetents([.height(300)])
.presentationDragIndicator(.visible)
}
        .sheet(item: $pendingQuickAction) { action in
            VStack(alignment: .leading, spacing: 16) {
                Text(action == .photo ? "사진을 촬영할까요?" : "통역을 시작할까요?")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(TanosiTheme.text)
                Text(action == .photo ? "연결된 안경으로 사진을 찍고 결과를 보여드려요." : "통역 화면으로 이동해 바로 시작해요.")
                    .font(.system(size: 16))
                    .foregroundStyle(TanosiTheme.muted)
                Button(action == .photo ? "촬영" : "통역 시작") {
                    pendingQuickAction = nil
                    Task { await performQuickAction(action) }
                }
                .buttonStyle(TanosiPrimaryButtonStyle(minHeight: 60))
                Button("취소", role: .cancel) { pendingQuickAction = nil }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(TanosiTheme.text)
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
            .padding(.horizontal, 24)
            .padding(.top, 60)
            .presentationDetents([.height(330)])
            .presentationDragIndicator(.visible)
            .presentationBackground(TanosiTheme.surface)
            .presentationCornerRadius(28)
        }
        .sheet(item: $pendingAlbumShare) { intent in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("앨범 영상을 공유할까요?")
                        .font(.system(size: 24, weight: .bold))
                    Text("\(intent.albumName) 앨범 영상을 사진 보관함에 저장하고 공유 시트를 엽니다.")
                        .font(.system(size: 16))
                    Text(intent.recipientName.map { "\($0)님에게 앱이 바로 전송할 수는 없습니다. 공유 시트에서 보낼 사람을 직접 선택하고 전송해 주세요." } ?? "공유 시트에서 보낼 사람을 선택해 주세요.")
                        .font(.system(size: 16))
                    Button("영상 만들고 공유") {
                        pendingAlbumShare = nil
                        workspace.pendingAlbumShare = intent
                        workspace.open(.gallery)
                    }
                    .buttonStyle(TanosiPrimaryButtonStyle(minHeight: 56))
                    .padding(.top, 8)
                    Button("취소", role: .cancel) { pendingAlbumShare = nil }
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .padding(.horizontal, 24)
                .padding(.top, 40)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .presentationDetents([.height(intent.recipientName == nil ? 320 : 360), .large])
        }
        .sheet(item: $pendingAlbumCreate) { creation in
            VStack(alignment: .leading, spacing: 16) {
                Text("추억 앨범을 만들까요?")
                    .font(.system(size: 24, weight: .bold))
                Text("앨범 이름: \(creation.name)")
                Text("여행 날짜: \(creation.startDate.formatted(.dateTime.year().month().day().locale(Locale(identifier: "ko_KR")))) ~ \(creation.endDate.formatted(.dateTime.year().month().day().locale(Locale(identifier: "ko_KR"))))")
                Button("확인하고 앨범 열기") {
                    pendingAlbumCreate = nil
                    workspace.pendingAlbumCreation = creation
                    workspace.open(.gallery)
                }
                .buttonStyle(TanosiPrimaryButtonStyle(minHeight: 56))
                .padding(.top, 8)
                Button("취소", role: .cancel) { pendingAlbumCreate = nil }
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .font(.system(size: 16))
            .padding(.horizontal, 24)
            .padding(.top, 40)
            .padding(.bottom, 24)
            .presentationDetents([.height(340), .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(TanosiTheme.surface)
            .presentationCornerRadius(28)
        }
        .onAppear {
            voice.onAlbumFind = { albumName in
                guard workspace.navigation.current == .conversation,
                      pendingAlbumCreate == nil, pendingAlbumShare == nil, pendingQuickAction == nil else { return false }
                workspace.pendingAlbumFindName = albumName
                Task { await openPendingAlbum() }
                return true
            }
            voice.onAlbumCreate = { creation in
                guard workspace.navigation.current == .conversation,
                      workspace.pendingAlbumCreation == nil, pendingAlbumCreate == nil,
                      pendingAlbumShare == nil, pendingQuickAction == nil else { return false }
                pendingAlbumCreate = creation
                return true
            }
            voice.onAlbumShare = { intent in
                guard workspace.navigation.current == .conversation,
                      pendingAlbumCreate == nil, pendingAlbumShare == nil, pendingQuickAction == nil else { return false }
                pendingAlbumShare = intent
                return true
            }
            voice.onQuickAction = { action, _ in
                guard workspace.navigation.current == .conversation, pendingQuickAction == nil else { return false }
            pendingQuickAction = action
                return true
            }
            // The glasses manual's voice commands (#337). They work on any screen, the time machine screen included.
            voice.followUpEnabled = { workspace.preferences.followUpEnabled }
            voice.onVoiceCommand = { command in
                switch command {
                case .followUpOn, .followUpOff:
                    workspace.preferences.voiceFollowUp = command == .followUpOn
                    return (true, command.reply)
                case .timeMachineOn:
                    let result = TimeMachineControl.start(model: model, workspace: workspace); return (result.ok, result.message)
                case .timeMachineOff:
                    let result = TimeMachineControl.stop(workspace.timeMachineCapture); return (result.ok, result.message)
                case .timeMachineSave:
                    let result = TimeMachineControl.savePast(workspace.timeMachineCapture); return (result.ok, result.message)
                }
            }
            mapVoice.onQuickAction = { action, _ in
                guard workspace.navigation.current == .navigation, pendingQuickAction == nil else { return false }
                pendingQuickAction = action
                return true
            }
            if scenePhase == .active { workspace.startCameraPhotoObservation() }
        }
.alert("찍은 사진 가져오기", isPresented: Binding(
    get: { workspace.standbyPhotoPromptShots != nil },
    set: { if !$0 { workspace.answerStandbyPhotoPrompt(false) } })) {
    Button("나중에", role: .cancel) { workspace.answerStandbyPhotoPrompt(false) }
    Button("가져오기") { workspace.answerStandbyPhotoPrompt(true) }
} message: {
    Text("대화 중 안경으로 찍은 사진 \(workspace.standbyPhotoPromptShots ?? 1)장을 지금 가져올까요? 나중에를 누르면 알림으로 남겨 둘게요.")
}
.onChange(of: scenePhase) { _, phase in
if phase != .active { workspace.answerStandbyPhotoPrompt(false) }
if phase == .active { workspace.startCameraPhotoObservation(); ConversationBackgroundLocation.shared.seed() }
else if phase == .background { workspace.stopCameraPhotoObservationForBackground() }
}
        .onChange(of: workspace.navigation.current) { previous, current in
            guard previous != current else { return }
            if previous == .conversation {
                navigationConversationSessionID = navigationConversationSessionID ?? voice.currentSessionID
            }
            // Not the time machine: the conversation keeps running with it (#337).
            let needsAudio = AppFeature.takesConversationAudio.contains(current)
            if current == .navigation || current == .overseasNavigation {
                // #366: 길 안내 중에도 호출어 대기를 유지한다. 대화 중이었다면 대기로 넘긴다 (안내가 끝나도 대기 유지).
                if voice.isRunning { voice.flushCompletedHistory(); model.stopConversation() }
                voice.handOverToStandbyForNavigation()
            } else if needsAudio && (voice.isRunning || voice.wakeStandbyVisible) {
                // #377: remember to come back (standby or conversation) once that feature is done.
                // Not music: it keeps playing after its screen, and a restarted conversation would stop it.
                if current != .music { voice.markResumeAfterFeature() }
                voice.flushCompletedHistory()
                model.stopConversation(); voice.stop()
            }
            Task {
                switch previous {
                case .conversation:
                    if needsAudio { await voice.awaitStoppedAudio() }
                case .translation:
                    #if DEBUG
                    if translation.isRunning { NSLog("[Translation] interpretation ended: left the screen for %@", String(describing: current)) }
                    #endif
                    await translation.finishForExit()
                case .live:
                    await workspace.broadcast.stop()
                case .records:
                    await workspace.meetings.stopForAudioHandoff()
                    await workspace.voiceMemos.stopForAudioHandoff()
                default:
                    break
                }
                // #377: leaving interpretation, navigation, the camera, live or recording (and not into another
                // audio feature): the conversation that handed its audio over goes back to wake-word standby.
                if AppFeature.returnsConversationAudio.contains(previous), !needsAudio { await voice.resumeStandbyAfterFeature() }
            }
        }
        .onChange(of: mapVoice.isRunning) { _, running in
            // #366: 지도 AI 대화가 안경 마이크를 쓰느라 멈춘 호출어 대기를, 그 대화가 끝나면 다시 연다.
            guard !running else { return }
            Task {
                await mapVoice.awaitStoppedAudio()
                guard !mapVoice.isRunning, voice.glassesMediaBusy?() != true else { return }
                await voice.resumeWakeStandbyAfterMedia()
            }
        }
        .onChange(of: workspace.translationSessionOpen) { _, open in
            #if DEBUG
            if !open, translation.isRunning { NSLog("[Translation] interpretation ended: the live interpretation screen was closed") }
            #endif
            if !open { Task { await translation.finishForExit(); await voice.resumeStandbyAfterFeature() } }
        }
        .onChange(of: workspace.isBusy) { _, busy in
            if !busy { workspace.startCameraPhotoObservation() }
        }
        .onChange(of: workspace.selectedPhoto?.id) { _, photoID in
            if photoID == nil { workspace.startCameraPhotoObservation() }
        }
        .onChange(of: model.live.phase) { _, phase in
            SupportRing.shared.record(.app,"event=5 ok=\(phase == .connected)")
            // #393: 직전까지 연결돼 있던 안경이 "연결 확인 중"이 되면 바로 대화를 끝내지 않고 유예 시간만큼 기다린다.
            if model.glassesReconnectPending {
                if glassesGraceTask == nil {
                    glassesGraceTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: UInt64(AppModel.glassesReconnectGrace * 1_000_000_000))
                        guard !Task.isCancelled else { return }
                        glassesGraceTask = nil
                        guard model.live.phase != .connected else { return }
                        SupportRing.shared.record(.app,"event=6 ok=false")
                        voice.glassesLinkLost()
                    }
                }
            } else {
                if glassesGraceTask != nil {
                    glassesGraceTask?.cancel(); glassesGraceTask = nil
                    if phase == .connected { SupportRing.shared.record(.app,"event=6 ok=true") }
                }
                if phase != .connected { voice.wakeConnectionChanged() }
            }
            translation.connectionChanged()
if phase == .connected { workspace.startCameraPhotoObservation() }
else { workspace.stopCameraPhotoObservation() }
        }
.onChange(of: model.live.selected?.id) { _, _ in
            voice.wakeConnectionChanged()
translation.connectionChanged()
if model.live.phase == .connected { workspace.startCameraPhotoObservation() }
}
.onChange(of: voice.phase) { _, phase in
if phase == .failed {
Task { @MainActor in
guard voice.phase == .failed, errorDraft == nil, reportDraft == nil, pauseGuidance == nil else { return }
let reason = voice.message.isEmpty ? "AI 답변을 처리하지 못했어요." : voice.message
// #393: 다시 시작하면 되는 상황(안경 흔들림·전화·인터넷 등)은 오류 신고 창 대신 할 일을 알려 주는 안내 창을 띄운다.
// 같은 일시적 실패가 2분 안에 3번 이상 반복될 때만 오류 신고 창으로 넘어간다.
if let failure = voice.lastFailure, failure.isEnvironmentChange {
    // 전화·다른 앱 소리·안경 연결처럼 주변 환경이 바뀐 것은 몇 번이 나도 오류가 아니다.
    pauseGuidance = PauseGuidance(message: reason); return
}
if let failure = voice.lastFailure, failure.isTransient {
    let now = Date()
    transientFailureTimes = transientFailureTimes.filter { now.timeIntervalSince($0) < 120 } + [now]
    if transientFailureTimes.count < 3 { pauseGuidance = PauseGuidance(message: reason); return }
    transientFailureTimes.removeAll()
}
errorDraft = BugReportDraft.capture(reason: reason)
}
}
}
.onChange(of: model.demoEnabled) { _, enabled in
voice.stop(); translation.connectionChanged()
if enabled { workspace.stopCameraPhotoObservation() }
else if model.live.phase == .connected { workspace.startCameraPhotoObservation() }
}
        .task(id: "\(model.live.selected?.id.uuidString ?? "none")-\(model.live.phase)-\(workspace.broadcast.phase)") {
            let device = model.demoEnabled || model.live.phase != .connected ? nil : model.live.selected?.id
            GlassesBatteryNotifications.shared.bind(device: device)
            guard let device else { return }
            await monitorBattery(device: device)
        }
        .systemAlert("안내", isPresented: Binding(get: { workspace.notice != nil }, set: { if !$0 { workspace.notice = nil } })) {
            Button("확인", role: .cancel) { workspace.notice = nil }.tint(TanosiTheme.alertAction)
        } message: {
            Text(workspace.notice ?? "")
        }
        .overlay {
            RootModalOverlay(
                meetingIsBusy: workspace.meetings.phase == .saving || workspace.meetings.phase == .recovering,
                reportDraft: $reportDraft
            )
        }
    }

    private func monitorBattery(device: UUID) async {
        while !Task.isCancelled {
            // #408: a glasses command during interpretation can draw an SDK ACK error that interrupts the
            // glasses microphone. The battery alert waits until interpretation ends.
            if !translation.isRunning { model.readBatteryForAlert(device: device) { percent, charging in
                let live = workspace.broadcast.phase == .publishing || workspace.broadcast.phase == .reconnecting
                GlassesBatteryNotifications.shared.observe(device: device, percent: percent, charging: charging, live: live)
                // #434: plugged-in glasses turn themselves on and keep the iPhone's sound and calls.
                GlassesBatteryNotifications.shared.observeRoute(device: device, charging: charging)
            } }
            let live = workspace.broadcast.phase == .publishing || workspace.broadcast.phase == .reconnecting
            try? await Task.sleep(for: .seconds(live ? 15 : 30))
        }
    }

    @ViewBuilder private func routedScreen(for route: AppFeature) -> some View {
        Group {
            switch route {
            case .home: HomeView(model: model, workspace: workspace, openSettings: { workspace.open(.settings) }, openFeature: workspace.open)
            case .conversation: ConversationView(model: model, workspace: workspace, voice: voice,
                navigationConversationSessionID: $navigationConversationSessionID,
                prepareConversationAudio: {
                    await translation.stop(drain: false)
                    await workspace.broadcast.stop()
                    await workspace.meetings.stopForAudioHandoff()
                    await workspace.voiceMemos.stopForAudioHandoff()
                },
                openSettings: { workspace.open(.settings) })
case .settings: SettingsView(model: model, workspace: workspace, voice: voice, gemmaModels: workspace.gemmaModels, personalization: workspace.personalization,writeConsent:voice.deviceConfirmation.writeConsent, firebaseSync: workspace.firebaseSync,
                                         onBugReport: { reportDraft = BugReportDraft.capture(reason: "사용자 신고") })
default: FeatureDetailView(workspace: workspace, translation: translation, voice: voice, mapVoice: mapVoice, model: model)
            }
        }
        .id(route)
        .transition(route == .records ? .identity : workspace.navigationTransition.anyTransition)
        .animation(reduceMotion || route == .records ? nil : workspace.navigationTransition.animation, value: route)
    }

    private func performQuickAction(_ action: ConversationQuickAction) async {
        let activeVoice = workspace.navigation.current == .navigation ? mapVoice : voice
        guard workspace.navigation.current == .conversation || workspace.navigation.current == .navigation else { return }
        if activeVoice === voice { voice.markResumeAfterFeature() }
        activeVoice.stop()
        await activeVoice.awaitStoppedAudio()
        guard workspace.navigation.current == .conversation || workspace.navigation.current == .navigation else { return }
        switch action {
        case .photo:
            workspace.open(.camera)
            workspace.captureWithGlasses()
        case .translation:
            workspace.open(.translation)
            workspace.translationSessionOpen = true
            translation.begin(language: workspace.preferences.partnerLanguage,
                              audible: workspace.preferences.speakTranslation)
        }
    }
    private func openPendingAlbum() async {
        voice.stop()
        await voice.awaitStoppedAudio()
        guard workspace.navigation.current == .conversation,
              workspace.pendingAlbumFindName != nil else {
            workspace.pendingAlbumFindName = nil
            return
        }
        workspace.open(.gallery)
    }
}

/// #393: 다시 시작하면 되는 상황에 띄우는 안내 창 내용.
struct PauseGuidance: Identifiable {
    let id = UUID()
    let message: String
}
