import AVFoundation
import SwiftUI
import TanosiCore
import FirebaseAuth

@MainActor struct PersonalWakeSettingsSheet: View {
    @ObservedObject var voice: LiveVoiceConversation

    private var progress: Int {
        if case .registering(let count, _) = voice.wakeState { return count }
        return voice.wakeState == .completed && voice.wakeRegistered ? 4 : 0
    }

    private var registrationRunning: Bool {
        switch voice.wakeState {
        case .preparing, .registering: return true
        default: return false
        }
    }

    private var registrationComplete: Bool {
        switch voice.wakeState {
        case .completed: return voice.wakeRegistered
        case .idle: return voice.wakeRegistered
        default: return false
        }
    }

    private var status: String {
        switch voice.wakeState {
        case .idle: return voice.wakeRegistered ? "등록된 호출어를 사용 중이에요." : "안경 마이크로 ‘타노시’를 4회 등록해 주세요."
        case .preparing: return "안경 마이크를 준비하고 있어요."
        case .registering(_, let text): return text
        case .listening: return "호출어 대기 중이에요."
        case .completed: return "등록이 완료됐어요."
        case .failed(let text): return text
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("내 호출어 등록").font(.title2.bold())
                if let reason = voice.wakeRegistrationReason, !voice.wakeRegistered {
                    Text(reason).font(.subheadline).foregroundStyle(TanosiTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if registrationComplete {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(TanosiTheme.highlight)
                        Text("타노시 호출어가 등록됐어요.")
                            .font(.system(size: 18, weight: .semibold))
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Text(status).font(.body)
                }
                VStack(spacing: 10) {
                    HStack {
                        Text("등록 진행")
                        Spacer()
                        Text("\(progress) / 4회")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TanosiTheme.highlight)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(TanosiTheme.highlight.opacity(0.14))
                            Capsule().fill(TanosiTheme.highlight)
                                .frame(width: geometry.size.width * CGFloat(progress) / 4)
                        }
                    }
                    .frame(height: 18)
                    .accessibilityLabel("호출어 등록 진행")
                    .accessibilityValue("4회 중 \(progress)회")
                }
                Text("녹음은 바로 지우고, 발음 특징만 이 기기에 저장합니다. 서버 전송과 백업은 하지 않습니다.")
                    .font(.footnote).foregroundStyle(TanosiTheme.muted)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
            .padding(.top, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(TanosiTheme.surface)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                Button {
                    Task { await voice.registerWake() }
                } label: {
                    Text(voice.wakeRegistered ? "타노시 다시 등록하기" : "타노시 호출어 등록하기")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(TanosiTheme.highlight, in: RoundedRectangle(cornerRadius: 16))
                }
                .disabled(registrationRunning)
                .opacity(registrationRunning ? 0.5 : 1)
                if case .registering = voice.wakeState {
                    Button("등록 취소") { voice.cancelWake() }.frame(minHeight: 44)
                }
                if voice.wakeRegistered {
                    Button("등록 삭제", role: .destructive) { voice.deleteWake() }
                        .frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(TanosiTheme.surface)
        }
    }
}

@MainActor struct VoiceStyleSettingsCard: View {
    @ObservedObject var voice: LiveVoiceConversation
    let activities: ActivityCoordinator
    @State private var selected = ChirpVoiceStyle.selected()
    @State private var playing: ChirpVoiceStyle?
    @State private var previewTask: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(ChirpVoiceStyle.allCases, id: \.self) { style in
                HStack(spacing: 12) {
                    Button {
                        style.save()
                        selected = style
                    } label: {
                        Label(style.title, systemImage: selected == style ? "largecircle.fill.circle" : "circle")
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected == style ? .isSelected : [])
                    Button(playing == style ? "재생 중…" : "들어보기") { preview(style) }
                        .buttonStyle(AndroidSettingsButtonStyle())
                        .disabled(playing != nil)
                        .accessibilityLabel("\(style.title) 들어보기")
                }
            }
            Text("미리 듣기를 누르면 진행 중인 음성 대화가 끝나요.")
                .font(.footnote).foregroundStyle(TanosiTheme.muted)
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .onAppear { selected = ChirpVoiceStyle.selected() }
        .onDisappear { previewTask?.cancel() }
    }

    private func preview(_ style: ChirpVoiceStyle) {
        error = nil
        playing = style
        previewTask = Task {
            if voice.isRunning || voice.wakeStandbyVisible {
                voice.stop()
                await voice.awaitStoppedAudio()
            }
            guard !Task.isCancelled else { playing = nil; return }
            let lease: ActivityLease
            do { lease = try activities.acquire(.settings, resources: [.speaker]) }
            catch { self.error = "다른 음성 기능이 사용 중이에요."; playing = nil; return }
            let output = ConversationGlassesOutput()
            do {
                let pcm = try await ChirpSpeech.synthesize("안녕하세요. 타노시입니다.", voiceStyle: style)
                try Task.checkCancellation()
                let routes = AVAudioSession.sharedInstance().currentRoute.outputs
                guard routes.count == 1, let route = routes.first else { throw VoiceFailure.audioUnavailable }
                if route.portType == .bluetoothA2DP {
                    try await output.start(outputUID: route.uid, onFailure: { _ in })
                } else if route.portType == .builtInSpeaker {
                    try await output.startPhone(onFailure: { _ in })
                } else { throw VoiceFailure.audioUnavailable }
                for offset in stride(from: 0, to: pcm.count, by: 48_000) {
                    let end = min(offset + 48_000, pcm.count)
                    while output.availablePlaybackBytes < end - offset {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    try Task.checkCancellation()
                    try output.play(pcm.subdata(in: offset..<end))
                }
                while output.isPlaying { try await Task.sleep(for: .milliseconds(20)) }
            } catch {
                if !Task.isCancelled { self.error = "미리 듣기를 재생하지 못했어요. 오디오 연결을 확인해 주세요." }
            }
            while !output.stop() {
                await Task { try? await Task.sleep(for: .milliseconds(100)) }.value
            }
            activities.release(lease)
            playing = nil
        }
    }
}

@MainActor struct ConversationAudioSettingsSheet: View {
    @ObservedObject var voice: LiveVoiceConversation
    let initialSelection: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?
    @State private var pickerRequest = 0
    @State private var awaitingGlassesPick = false
    @State private var pickGeneration = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(initialSelection ? "안경 오디오를 선택해 주세요" : "안경 오디오 설정")
                .font(.system(size: 20, weight: .semibold))
            Text("오디오 기기 버튼을 눌러 M08 계열 안경을 선택하세요. 선택은 저장되어 다음 대화부터 다시 묻지 않습니다.")
                .font(.system(size: 14)).foregroundStyle(TanosiTheme.muted)
            HStack(spacing: 12) {
                TranslationRoutePicker().frame(width: 56, height: 56)
                    .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                Text("오디오 기기 선택").font(.system(size: 15, weight: .medium))
                Spacer()
            }
            if initialSelection {
                Button {
                    message = nil
                    voice.refreshOutput()
                    awaitingGlassesPick = true
                    pickGeneration += 1
                    let generation = pickGeneration
                    pickerRequest += 1
                    // If the system list never opens, do not keep waiting for a pick.
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(90))
                        if generation == pickGeneration { awaitingGlassesPick = false }
                    }
                } label: {
                    Text("안경 스피커 찾기")
                }
                .buttonStyle(TanosiPrimaryButtonStyle(minHeight: 52))
                .background {
                    TranslationRoutePickerTrigger(request: pickerRequest, onDidEnd: { pickerDidEnd() })
                        .frame(width: 44, height: 44).opacity(0.01).allowsHitTesting(false)
                }
                if voice.canChoosePhoneOutput {
                    Button("휴대폰 스피커 사용") { voice.choosePhoneOutput() }
                        .buttonStyle(.bordered)
                }
            } else {
                Button {
                    if voice.rememberCurrentOutput() { dismiss() }
                    else { message = "안경을 출력 기기로 선택한 뒤 다시 눌러 주세요." }
                } label: {
                    Label("현재 안경 출력 저장", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(TanosiPrimaryButtonStyle(minHeight: 52))
                Button("휴대폰 스피커 사용") { voice.rememberPhoneOutput(); dismiss() }
                    .buttonStyle(.bordered)
            }
            if let message { Text(message).font(.system(size: 13)).foregroundStyle(TanosiTheme.muted) }
            if !initialSelection {
                Button("닫기") { dismiss() }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(24)
        .onChange(of: voice.outputCandidate) { _, candidate in
            guard initialSelection, let candidate else { return }
            if awaitingGlassesPick {
                // The user just picked this output in the system list, so save it as the glasses.
                // Keep waiting when the confirmation is refused (for example during a route switch).
                voice.confirmOutput(candidate.id)
                if !voice.choosingOutput { awaitingGlassesPick = false; pickGeneration += 1 }
            } else {
                message = "\(candidate.name)을(를) 찾았어요. 안경 스피커 찾기를 눌러 선택해 주세요."
            }
        }
    }

    /// The system list closed. Save the output that is routed now (this also covers picking the output that was
    /// already detected). The pending state is dropped shortly after, so a cancelled list cannot save later.
    private func pickerDidEnd() {
        guard awaitingGlassesPick else { return }
        pickGeneration += 1
        let generation = pickGeneration
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            // Retry for a few seconds: a Bluetooth switch can leave the route unconfirmed for a moment.
            for _ in 0..<10 {
                guard awaitingGlassesPick, generation == pickGeneration else { return }
                if confirmRoutedOutput() { awaitingGlassesPick = false; pickGeneration += 1; return }
                try? await Task.sleep(for: .milliseconds(300))
            }
            if generation == pickGeneration { awaitingGlassesPick = false }
        }
    }

    /// Saves the output that is routed now. Returns true only when the router accepted it.
    private func confirmRoutedOutput() -> Bool {
        voice.refreshOutput()
        guard let candidate = voice.outputCandidate else { return false }
        voice.confirmOutput(candidate.id)
        return !voice.choosingOutput
    }
}

/// MainOmniPanel play36: retain the existing route owner while showing its status
/// inside the conversation. The map is constructed only after an explicit tap.
@MainActor struct ConversationWalkingPanel: View {
    let session: WalkingGuidanceSession
    @Binding var showMap: Bool
    let stop: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("도보 안내 · \(session.destination.name)").font(.system(size: 14, weight: .medium))
            Text(session.guidance.status).font(.system(size: 12))
            HStack {
                Button(showMap ? "지도 접기" : "지도 보기") { showMap.toggle() }
                Button("길 안내 종료", action: stop)
            }.font(.system(size: 15, weight: .semibold)).buttonStyle(.plain)
                .foregroundStyle(TanosiTheme.primary).frame(minHeight: 48)
            if showMap, let destination = try? NavigationPoint(latitude: session.destination.latitude,
                                                              longitude: session.destination.longitude) {
                // Existing iOS map includes attribution and controls. Keep those
                // reachable within Android's 220-point expanded map region.
                ScrollView {
                    KakaoWalkingMap(route: session.route, destination: destination, origin: session.origin,
                    current: session.guidance.uncertain || session.guidance.offRoute ? nil : session.displayPoint)
                        .id(session.id)
                }.frame(height: 220)
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(TanosiTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
    }
}
