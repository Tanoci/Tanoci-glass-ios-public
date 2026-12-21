import SwiftUI
import UIKit
import TanosiCore

private struct LiveProgressPercentage: View, Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }
    var body: some View { Text("\(Int(value * 100))%") }
}

@MainActor struct LiveFeatureView: View {
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var broadcast: LiveBroadcastModel
    @ObservedObject var model: AppModel
    @ObservedObject private var settings = LiveStreamSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var ingest = ""
    @State private var enteredKey = ""
    @State private var loaded = false
    @State private var privacyHelp = false
    @State private var showServerAddress = true
    @State private var revealKey = false
    @State private var showBroadcastCompletion = false
    @State private var showProgressComplete = false
    @State private var completionTask: Task<Void, Never>?
    @State private var displayedProgress = 0.0
    @State private var endHoldProgress: CGFloat = 0
    @State private var endHoldFeedback: Task<Void, Never>?
    @State private var showYouTubeEndPrompt = false
    @FocusState private var inputFocused: Bool

    private var glassesBatteryLow: Bool {
        guard model.live.phase == .connected,
              let batteryPercent = model.live.information?.batteryPercent else { return false }
        return batteryPercent < 30
    }

    init(workspace: FeatureWorkspace, model: AppModel) {
        self.workspace = workspace
        self.broadcast = workspace.broadcast
        self.model = model
    }

    var body: some View {
        FeatureScroll(title: "유튜브 라이브") {
            previewSection.onTapGesture { inputFocused = false }
            connectionSection
            privacySection.onTapGesture { inputFocused = false }
        }
        .scrollDismissesKeyboard(.interactively)
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture { inputFocused = false }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !inputFocused && !isPreparingBroadcast && broadcast.phase != .stopping {
                broadcastSection
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color(.systemBackground))
            }
        }
        .overlay {
            if isPreparingBroadcast { broadcastPreparationOverlay }
            else if broadcast.publishing || broadcast.phase == .reconnecting { liveOngoingOverlay }
        }
        .systemAlert("YouTube 방송 종료", isPresented: $showYouTubeEndPrompt) {
            Button("YouTube Studio 열기") {
                if let url = URL(string: "https://studio.youtube.com") { openURL(url) }
            }
            Button("닫기", role: .cancel) { }
        } message: {
            Text("앱 송출을 중지했어요. YouTube Studio에서 ‘스트림 종료’를 눌러 방송도 종료해 주세요.")
        }
        .onChange(of: broadcast.phase) { _, phase in
            if phase == .publishing {
                completionTask?.cancel()
                showBroadcastCompletion = true
                showProgressComplete = false
                withAnimation(.linear(duration: 0.8)) { displayedProgress = 1 }
                completionTask = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
                    guard broadcast.phase == .publishing else { return }
                    showProgressComplete = true
                    do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                    showBroadcastCompletion = false
                    showProgressComplete = false
                    completionTask = nil
                }
            } else if phase == .failed || phase == .stopping || phase == .reconnecting || phase == .idle {
                completionTask?.cancel()
                completionTask = nil
                showBroadcastCompletion = false
                showProgressComplete = false
                displayedProgress = 0
            }
        }
        .onAppear {
            settings.refresh()
            if !loaded { ingest = settings.snapshot.ingest; loaded = true }
        }
        .onDisappear {
            enteredKey = ""
            completionTask?.cancel()
            completionTask = nil
            showBroadcastCompletion = false
            showProgressComplete = false
            broadcast.setPreview(false)
        }
        .onChange(of: settings.snapshot.ingest) { _, value in
            if !inputFocused { ingest = value }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { settings.refresh() }
            else if phase == .background { enteredKey = ""; broadcast.setPreview(false) }
        }
    }

    private var previewSection: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(Color(.systemGray5))
                if !glassesBatteryLow, let frame = broadcast.preview {
                GeometryReader { geometry in
                    Image(decorative: frame.image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                } else {
                    VStack(spacing: 12) {
                        if glassesBatteryLow {
                            Image(systemName: "battery.25percent")
                                .font(.system(size: 50, weight: .ultraLight))
                            Text("안경 배터리가 부족합니다")
                                .font(.system(size: 17, weight: .semibold))
                            Text("30% 이상 충전한 후 다시 시도해 주세요.")
                                .font(.system(size: 15))
                        } else if broadcast.previewEnabled && broadcast.phase != .failed {
                            ProgressView()
                                .controlSize(.large)
                                .tint(.gray)
                            Text("미리보기를 준비 중입니다")
                                .font(.system(size: 15))
                        } else {
                            Image(systemName: "video.slash").font(.system(size: 50, weight: .ultraLight))
                            Text("미리보기가 꺼져 있습니다.")
                                .font(.system(size: 15))
                        }
                    }
                    .foregroundStyle(.secondary)
                }
                VStack {
                    HStack {
                    Text(glassesBatteryLow ? "배터리 부족" : broadcast.statusLabel)
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .foregroundStyle(.white)
                            .background(Color.black.opacity(0.4), in: Capsule())
                        Spacer()
                    }
                    Spacer()
                }
                .padding(10)
            }
            .frame(height: 240)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(glassesBatteryLow ? "안경 배터리가 부족합니다. 30% 이상 충전한 후 다시 시도해 주세요." : (broadcast.preview != nil ? "얼굴 보호가 적용된 방송 미리보기" : (broadcast.previewEnabled ? "미리보기를 준비 중입니다" : "방송 미리보기, 영상 없음")))
            Button {
                if broadcast.previewEnabled { broadcast.setPreview(false) }
                else { broadcast.startPreview(mode: workspace.preferences.broadcastPrivacy) }
            } label: {
                Text(broadcast.previewEnabled ? "방송 미리보기 끄기" : "방송 미리보기 켜기")
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(broadcast.previewEnabled ? Color.red : TanosiTheme.highlight)
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(broadcast.previewEnabled ? Color.red : TanosiTheme.highlight))
            .disabled(broadcast.preparingPreview || (glassesBatteryLow && !broadcast.previewEnabled))
            .modifier(FeatureGuideTarget(route: .live, shape: .rounded(15), step: "preview"))
        }
    }

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("프라이버시 설정")
            helpCard("프라이버시 처리 안내", expanded: $privacyHelp) {
                Text("• 중앙 인물은 안정적으로 잡힌 한 명의 추적 번호를 고정합니다.\n• 추적 실패 시 다른 사람으로 바꾸지 않고 화면을 닫습니다.\n• 얼굴 검출이 멈추면 화면 전체를 닫습니다.\n• 새 얼굴은 검출 전 잠깐 보일 수 있습니다.")
                Text("얼굴 블러는 베타입니다. 번호판·문서·화면은 별도 보호되지 않습니다.")
            }
            VStack(spacing: 0) {
                ForEach(BroadcastPrivacy.allCases, id: \.self) { privacy in
                    Button {
                        workspace.preferences.broadcastPrivacy = privacy
                        broadcast.selectPrivacy(privacy)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: workspace.preferences.broadcastPrivacy == privacy ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 18))
                                .foregroundStyle(workspace.preferences.broadcastPrivacy == privacy ? TanosiTheme.highlight : Color.secondary)
                            Text(privacy.label).font(.system(size: 14)).foregroundStyle(.primary)
                            Spacer()
                        }
                        .frame(minHeight: 52).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(workspace.preferences.broadcastPrivacy == privacy ? .isSelected : [])
                    .modifier(FeatureGuideTarget(route: .live, shape: .rounded(10), step: "privacy"))
                    if privacy != BroadcastPrivacy.allCases.last { Divider() }
                }
                Button("공개할 인물 다시 선택") { broadcast.selectPrivacy(.centerPresenter) }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(.separator)))
                    .padding(.top, 8)
                    .disabled(workspace.preferences.broadcastPrivacy != .centerPresenter)
            }
        .padding(10)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(.separator).opacity(0.45)))
        }
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("YouTube 연결")
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 12) {
                    stepNumber(1)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("YouTube Studio에서 스트림 키 복사")
                            .font(.system(size: 15, weight: .medium))
                        Text("라이브 관리 → 스트림 설정 → 스트림 키")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Link("YouTube Studio 열기", destination: URL(string: "https://studio.youtube.com")!)
                            .font(.system(size: 14, weight: .medium))
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    stepNumber(2)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("여기에 스트림 키 붙여넣기")
                            .font(.system(size: 15, weight: .medium))
                        HStack {
                            Group {
                                if revealKey {
                                    TextField("스트림 키", text: $enteredKey).focused($inputFocused)
                                } else {
                                    SecureField("스트림 키", text: $enteredKey).focused($inputFocused)
                                }
                            }
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityLabel("YouTube Studio에서 복사한 스트림 키")
                            Button { revealKey.toggle() } label: {
                                Image(systemName: revealKey ? "eye.slash" : "eye")
                                    .frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(revealKey ? "스트림 키 숨기기" : "스트림 키 보기")
                        }
                        .padding(.leading, 10)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.separator)))
                        .anchorPreference(key: FeatureGuideTargetKey.self, value: .bounds) {
                            ["\(AppFeature.live.rawValue).key": FeatureGuideAnchor(anchor: $0, shape: .rounded(8))]
                        }
                        if settings.snapshot.hasKey {
                            Label("스트림 키 저장됨", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12)).foregroundStyle(.green)
                        }
                        Button {
                            Task {
                                if await settings.save(ingest: ingest, enteredKey: enteredKey) {
                                    enteredKey = ""; revealKey = false; ingest = settings.snapshot.ingest
                                }
                            }
                        } label: {
                            Text("연결 설정 저장").frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.plain)
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(.separator)))
                    }
                }
                DisclosureGroup("서버 주소 변경", isExpanded: $showServerAddress) {
                    TextField("rtmps:// 서버 주소 입력", text: $ingest)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .focused($inputFocused)
                        .accessibilityLabel("송출 서버 주소")
                    if settings.snapshot.hasKey {
                        Button("저장된 스트림 키 삭제", role: .destructive) {
                            enteredKey = ""; Task { await settings.clearKey() }
                        }
                        .font(.system(size: 12))
                    }
                }
                .font(.system(size: 13)).foregroundStyle(.secondary)
                if let message = settings.message {
                    Text(message).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if settings.snapshot.storageUnavailable {
                    Text(LiveStreamTargetFailure.storageUnavailable.message).foregroundStyle(.red)
                    Button("다시 불러오기") { settings.refresh() }
                } else if settings.snapshot.endpointInvalid {
                    Text("서버 주소를 확인해 주세요.").foregroundStyle(.red)
                }
            }
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: 16).fill(Color(.systemBackground))
                    .onTapGesture { inputFocused = false }
            }
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(.separator).opacity(0.45)))
        }
    }
    private func stepNumber(_ number: Int) -> some View {
        Text(number.formatted())
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(TanosiTheme.highlight, in: Circle())
            .accessibilityHidden(true)
    }
    private var broadcastSection: some View {
        VStack(spacing: 8) {
            if broadcast.active {
                liveEndHoldButton
            } else {
                Button {
                    broadcast.begin(mode: workspace.preferences.broadcastPrivacy)
                } label: {
                    Text("라이브 시작")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.plain)
                .foregroundStyle(glassesBatteryLow ? Color.secondary : .white)
                .background(glassesBatteryLow ? Color(.systemGray4) : .black, in: Capsule())
                .disabled(broadcast.phase == .stopping || broadcast.preparingPreview ||
                    glassesBatteryLow || !settings.snapshot.hasKey || settings.snapshot.endpointInvalid)
                .modifier(FeatureGuideTarget(route: .live, shape: .rounded(26)))
            }
            if broadcast.active {
                HStack {
                    Text(broadcast.message)
                    Spacer()
                    if broadcast.publishing { Text("\(broadcast.bitrate) kbps") }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary)
                Text(broadcast.audioReady ? "안경 마이크 입력 확인됨" : "안경 마이크 확인 중")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    private var isPreparingBroadcast: Bool {
        broadcast.isPreparingBroadcast || showBroadcastCompletion
    }

    private var liveOngoingOverlay: some View {
        ZStack {
            Color.white.ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer()
                VStack(spacing: 20) {
                    Image(systemName: broadcast.publishing ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                        .font(.system(size: 58))
                        .foregroundStyle(TanosiTheme.highlight)
                        .accessibilityHidden(true)
                    Text(broadcast.publishing ? "라이브 진행 중" : "라이브 재연결 중")
                        .font(.system(size: 27, weight: .bold))
                    Text(broadcast.message)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let batteryPercent = model.live.information?.batteryPercent,
                       model.live.phase == .connected {
                        HStack(spacing: 8) {
                            Image(systemName: batteryPercent >= 75 ? "battery.100percent"
                                  : batteryPercent >= 50 ? "battery.75percent"
                                  : batteryPercent >= 25 ? "battery.50percent" : "battery.25percent")
                                .accessibilityHidden(true)
                            Text("\(batteryPercent)%")
                        }
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(TanosiTheme.highlight)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("안경 배터리 \(batteryPercent)%")
                    }
                }
                .padding(.horizontal, 28)
                Spacer()
                liveEndHoldButton
                    .padding(.horizontal, 28)
                    .padding(.bottom, 24)
            }
        }
    }

    private var liveEndHoldButton: some View {
        ZStack {
            GeometryReader { geometry in
                Capsule()
                    .fill(TanosiTheme.highlight.opacity(0.18))
                    .frame(width: geometry.size.width * endHoldProgress)
            }
            .clipShape(Capsule())
            Text("라이브 종료")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(TanosiTheme.highlight)
        }
        .frame(maxWidth: .infinity, minHeight: 52, maxHeight: 52)
        .overlay(Capsule().stroke(TanosiTheme.highlight))
        .contentShape(Capsule())
        .onLongPressGesture(minimumDuration: 1.5, maximumDistance: 40) {
            endHoldFeedback?.cancel()
            endHoldFeedback = nil
            endHoldProgress = 0
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            finishLive()
        } onPressingChanged: { pressing in
            endHoldFeedback?.cancel()
            if pressing {
                endHoldProgress = 0
                withAnimation(.linear(duration: 1.5)) { endHoldProgress = 1 }
                endHoldFeedback = Task { @MainActor in
                    let feedback = UIImpactFeedbackGenerator(style: .heavy)
                    feedback.prepare()
                    for step in 1...7 {
                        try? await Task.sleep(for: .milliseconds(200))
                        guard !Task.isCancelled else { return }
                        feedback.impactOccurred(intensity: CGFloat(step) / 7)
                        feedback.prepare()
                    }
                }
            } else {
                withAnimation(.easeOut(duration: 0.15)) { endHoldProgress = 0 }
            }
        }
        .accessibilityLabel("라이브 종료")
        .accessibilityHint("1.5초 동안 길게 누르면 송출을 종료합니다")
        .accessibilityAction { finishLive() }
    }

    private func finishLive() {
        Task {
            await broadcast.stop()
            showYouTubeEndPrompt = true
        }
    }

    private var preparationProgress: Double {
        switch broadcast.phase {
        case .video: return 0.25
        case .audio: return 0.45
        case .checking: return 0.65
        case .connecting: return 0.9
        case .publishing: return 1
        default: return 0
        }
    }

    private var broadcastPreparationOverlay: some View {
        ZStack {
            Color.white.ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer()
                VStack(spacing: 20) {
                    Text(showProgressComplete ? "송출 시작 완료" : "송출 시작 준비 중")
                        .font(.system(size: 25, weight: .bold))
                        .foregroundStyle(.black)
                    Text(showProgressComplete ? "YouTube에 영상 송출을 시작했어요." : broadcast.message)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    VStack(spacing: 12) {
                        HStack {
                            Text("준비 진행")
                            Spacer()
                            LiveProgressPercentage(value: displayedProgress)
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(TanosiTheme.highlight)
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(TanosiTheme.highlight.opacity(0.14))
                                Capsule().fill(TanosiTheme.highlight)
                                    .frame(width: geometry.size.width * displayedProgress)
                            }
                        }
                        .frame(height: 18)
                        .accessibilityLabel("송출 준비 \(Int(displayedProgress * 100))퍼센트")
                    }
                    .padding(.top, 18)
                }
                .padding(.horizontal, 28)
                Spacer()
                Button("취소") { Task { await broadcast.stop() } }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(TanosiTheme.highlight)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .overlay(Capsule().stroke(TanosiTheme.highlight))
                    .padding(.horizontal, 28)
                    .padding(.bottom, 24)
                    .opacity(broadcast.publishing ? 0 : 1)
                    .disabled(broadcast.publishing)
            }
        }
        .onAppear {
            if !showBroadcastCompletion {
                displayedProgress = 0
                withAnimation(.easeInOut(duration: 1.2)) { displayedProgress = preparationProgress }
            }
        }
        .onChange(of: preparationProgress) { _, progress in
            if !showBroadcastCompletion {
                withAnimation(.easeInOut(duration: 1.2)) { displayedProgress = progress }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
    }

    private func helpCard<Content: View>(_ title: String, expanded: Binding<Bool>,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { expanded.wrappedValue.toggle() } label: {
                HStack {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                }
                .foregroundStyle(.primary)
                .frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded.wrappedValue ? "펼쳐짐" : "접힘")
            if expanded.wrappedValue {
                content().font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}
