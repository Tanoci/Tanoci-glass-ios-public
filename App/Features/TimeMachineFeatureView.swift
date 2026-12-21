import SwiftUI
import PhotosUI
import AVFoundation
import MediaPlayer
import UniformTypeIdentifiers
import FirebaseAuth
import TanosiCore

@MainActor struct TimeMachineFeatureView: View {
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var model: AppModel
    @ObservedObject private var capture: TimeMachineCaptureModel

    init(workspace: FeatureWorkspace, model: AppModel) {
        self.workspace = workspace; self.model = model
        capture = workspace.timeMachineCapture
    }

    private var glassesConnected: Bool {
        !model.demoEnabled && model.live.phase == .connected && model.live.selected != nil
    }
    private var isPreparing: Bool {
        capture.isActive && !capture.isRecording && !capture.isSaving && capture.activationProgress < 1
    }
    private var primaryDisabled: Bool {
        capture.isSaving || capture.isStopping || isPreparing || (!capture.isActive && !glassesConnected)
    }
    private var statusTitle: String {
        if capture.isSaving { return "영상을 저장하고 있어요" }
        if capture.isRecording { return "지금 이 순간을 촬영 중" }
        if capture.isStopping { return "타임머신을 종료하고 있어요" }
        if capture.isActive, capture.micBusy { return "\(ClaudeBridgeClient.shared.voiceAppSubject) 안경 마이크를 쓰고 있어요" }
        if capture.isActive {
            return isPreparing ? "타임머신 기능을 준비 중이에요" : "촬영할 준비가 됐어요"
        }
        return glassesConnected ? "놓치고 싶지 않은 순간을 위해" : "안경을 연결해 주세요"
    }
    private var statusMessage: String {
        if capture.isSaving || capture.isRecording { return capture.message }
        if capture.isStopping { return "안경 연결을 정리하고 있어요." }
        if isPreparing, capture.micBusy { return TimeMachineCaptureModel.micBusyText }
        if isPreparing {
            switch capture.link {
            case .wifi: return "안경 Wi-Fi에 연결하고 있어요."
            case .waitingForWiFi, .reconnecting: return capture.message
            case .glasses, .video: return "안경 카메라를 연결하고 있어요."
            }
        }
        if capture.isActive {
            return "지난 30초와 촬영 영상을 이어 저장해요."
        }
        return capture.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Image("time_machine_clock")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 76, height: 76, alignment: .leading)
                    .accessibilityHidden(true)
                    .padding(.bottom, 4)
                Text(statusTitle)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(TanosiTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(statusMessage)
                    .font(.system(size: 17))
                    .foregroundStyle(TanosiTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                if !capture.isActive && !capture.isStopping {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("시작하면 직전 30초와 촬영 영상을 하나로 저장해요.")
                        Text("켜 둔 채 다른 화면·다른 앱으로 가거나 화면을 잠가도 계속 보관해요. 잠금 화면에서도 촬영할 수 있어요.")
                    }
                    .font(.system(size: 17))
                    .foregroundStyle(TanosiTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }

                if isPreparing {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text("\(Int(capture.activationProgress * 100))")
                                .font(.system(size: 52, weight: .bold, design: .rounded))
                                .contentTransition(.numericText())
                            Text("%")
                                .font(.system(size: 24, weight: .semibold, design: .rounded))
                        }
                        .monospacedDigit()
                        .foregroundStyle(TanosiTheme.highlight)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("타임머신 준비 \(Int(capture.activationProgress * 100))퍼센트")

                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(TanosiTheme.highlight.opacity(0.16))
                                Capsule().fill(TanosiTheme.highlight)
                                    .frame(width: geometry.size.width * capture.activationProgress)
                            }
                        }
                        .frame(height: 14)
                        .accessibilityHidden(true)
                        Text(isPreparing ? "준비가 끝나면 촬영할 수 있어요" : "타임머신 활성화 완료")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(TanosiTheme.highlight)
                    }
                    .padding(.top, 22)
                    .animation(.easeOut(duration: 0.4), value: capture.activationProgress)
                } else if capture.isSaving {
                    ProgressView()
                        .tint(TanosiTheme.highlight)
                        .padding(.top, 16)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 32)

            if capture.isActive && !isPreparing && !capture.isSaving {
                VStack(spacing: 20) {
                    if capture.isRecording {
                        Label("촬영 중", systemImage: "record.circle.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.red)
                    }
                    if let batteryPercent = model.live.information?.batteryPercent, model.live.phase == .connected {
                        HStack(spacing: 8) {
                            Image(systemName: batteryPercent >= 75 ? "battery.100percent"
                                  : batteryPercent >= 50 ? "battery.75percent"
                                  : batteryPercent >= 25 ? "battery.50percent" : "battery.25percent")
                                .accessibilityHidden(true)
                            Text("안경 배터리 \(batteryPercent)%")
                        }
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(TanosiTheme.highlight)
                    }
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 32)
            }

            VStack(spacing: 12) {
                if capture.isRecording {
                    Text("다른 화면에서도 안경 버튼으로 촬영을 끝낼 수 있어요.")
                        .font(.caption)
                        .foregroundStyle(TanosiTheme.muted)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                }

                Button {
                    if capture.isRecording { capture.stopClip() }
                    else if capture.isActive { capture.startClip() }
                    else if let device = model.live.selected?.id, glassesConnected {
                        workspace.startCameraPhotoObservation()
                        capture.start(device: device, makeConnection: { model.makeTimeMachineConnection() })
                    }
                } label: {
                    Text(capture.isRecording ? "촬영 종료 및 저장" : capture.isStopping ? "종료 중" : capture.isActive ? (isPreparing ? "준비 중" : "촬영하기") : "타임머신 시작하기")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(primaryDisabled ? TanosiTheme.muted : .white)
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .background(primaryDisabled ? TanosiTheme.outline : capture.isActive ? Color.red : TanosiTheme.highlight, in: RoundedRectangle(cornerRadius: 20))
                }
                .buttonStyle(.plain)
                .disabled(primaryDisabled)
.modifier(FeatureGuideTarget(route: .timeMachine, shape: .rounded(20)))

                if capture.isActive && !capture.isRecording {
                    Button("타임머신 끄기") { capture.stop() }
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(capture.isSaving ? TanosiTheme.muted : TanosiTheme.text)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .buttonStyle(.plain)
                        // Stopping while a clip is saving discards it.
                        .disabled(capture.isSaving)
                        .modifier(FeatureGuideTarget(route: .timeMachine, step: "stop"))
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Leaving the screen or going to the background no longer stops it (#392): FeatureWorkspace owns
        // saving and background handling.
    }
}
