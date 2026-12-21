import SwiftUI

/// Same content order and retention checkbox as Android's meeting AlertDialog.
/// The consent belongs to the app user at recording time, not development approval.
struct MeetingConsentDialog: View {
    let recovering: Bool
    @Binding var keepAudio: Bool
    let cancel: () -> Void
    let confirm: () -> Void
    @AccessibilityFocusState private var titleFocused: Bool
    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 700
            ZStack {
                Color.black.opacity(0.6).ignoresSafeArea().onTapGesture(perform: cancel).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: compact ? 14 : 18) {
                    Text(recovering ? "회의 복구·재요약" : "회의 기록")
                        .font(.system(size: compact ? 22 : 25, weight: .bold))
                        .accessibilityAddTraits(.isHeader).accessibilityFocused($titleFocused)
                    VStack(alignment: .leading, spacing: compact ? 9 : 12) {
                        consentLine(icon: "waveform", text: "휴대폰 마이크로 녹음하고 음성·기록을 Alibaba Cloud Singapore Omni로 보내 분석합니다. 참석자에게 미리 알려 주세요.", compact: compact)
                        consentLine(icon: "clock", text: "30초 단위 저장 · 최대 2시간 · 연결이 끊긴 구간은 복구 시 다시 전송", compact: compact)
                        consentLine(icon: "moon.zzz", text: "화면을 잠그거나 다른 앱을 사용해도 녹음은 계속됩니다.", compact: compact)
                        consentLine(icon: "lock.fill", text: "잠금 중 녹음을 이어가도록 회의 파일은 암호화해 저장하며, 한 번 잠금 해제한 뒤에는 잠금 중에도 앱이 읽을 수 있습니다.", compact: compact)
                        if !recovering {
                            Toggle("원본 음성 보관", isOn: $keepAudio).toggleStyle(MeetingCheckboxStyle())
                            Text("끄면 분석 완료 원본은 삭제하고, 미분석 원본은 복구를 위해 보관합니다.")
                                .font(.system(size: compact ? 12 : 13)).foregroundStyle(TanosiTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 27)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 16) {
                        Spacer(minLength: 0)
                        Button("취소", action: cancel).tint(.red)
                        Button(recovering ? "동의하고 복구" : "동의하고 시작", action: confirm).tint(TanosiTheme.alertAction)
                    }.font(.system(size: compact ? 13 : 14, weight: .semibold))
                }.padding(24).frame(maxWidth: min(560, geometry.size.width - 48))
                    .background(TanosiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 28))
                    .foregroundStyle(TanosiTheme.text).accessibilityAddTraits(.isModal)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.onAppear { titleFocused = true }
    }

    private func consentLine(icon: String, text: String, compact: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: compact ? 14 : 16, weight: .semibold))
                .foregroundStyle(TanosiTheme.primary)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(text).font(.system(size: compact ? 13 : 14)).foregroundStyle(TanosiTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MeetingCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 2).fill(configuration.isOn ? TanosiTheme.primary : .clear)
                    RoundedRectangle(cornerRadius: 2).strokeBorder(configuration.isOn ? TanosiTheme.primary : TanosiTheme.muted, lineWidth: 2)
                    if configuration.isOn {
                        Path { path in path.move(to: CGPoint(x: 3, y: 7.5)); path.addLine(to: CGPoint(x: 6, y: 10.5)); path.addLine(to: CGPoint(x: 12, y: 4)) }
                            .stroke(TanosiTheme.onPrimary, style: StrokeStyle(lineWidth: 1.7, lineCap: .square, lineJoin: .miter))
                    }
                }.frame(width: 15, height: 15).padding(2)
                configuration.label.foregroundStyle(TanosiTheme.text)
            }.frame(minHeight: 40).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("원본 음성 보관")
            .accessibilityValue(configuration.isOn ? "선택됨" : "선택 안 됨")
            .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
