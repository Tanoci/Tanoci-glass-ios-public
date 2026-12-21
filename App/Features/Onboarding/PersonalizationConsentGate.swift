import SwiftUI
import TanosiCore

/// Instantiated only after the four-page guide. The app workspace and its
/// device/audio services are constructed only when this choice is resolved.
@MainActor struct PersonalizationConsentGate<Content: View>: View {
    @ViewBuilder let content: (PhoneHermesPersonalization) -> Content
    @StateObject private var model = PhonePersonalizationConsent()
    @ScaledMetric private var bodySize = 16.0
    @ScaledMetric private var titleSize = 26.0
    var body: some View {
        Group {
            switch model.screen {
            case .ready: content(model.personalization)
            case .loading:
EntryScreen(isCharged: true)
            case .ask, .retry:
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        Text(model.screen == .retry ? "개인화 연결을 다시 확인할까요?" : "서버 개인화를 사용할까요?")
                            .font(.system(size:titleSize,weight:.bold)).lineSpacing(3).accessibilityAddTraits(.isHeader)
                        ForEach(PersonalizationConsentCopy.paragraphs,id:\.self) { paragraph in
                            Text(paragraph).fixedSize(horizontal:false,vertical:true)
                        }
                        if model.screen == .retry {
                            Text("앞선 시도가 완료되지 않았습니다. 다시 시도하거나 지금은 사용하지 않을 수 있어요.").foregroundStyle(TanosiTheme.danger)
                        }
                        if let failure = model.failure { Text(failure).foregroundStyle(TanosiTheme.danger).accessibilityIdentifier("personalization-consent-error") }
                        if model.busy { HStack { Spacer(); ProgressView().tint(TanosiTheme.primary); Spacer() } }
                        Spacer().frame(height:4)
                        Button(model.screen == .retry ? "다시 시도" : "동의하고 시작",action:model.accept)
                            .buttonStyle(ConsentChoiceButtonStyle(filled:true)).disabled(model.busy)
                            .accessibilityIdentifier("personalization-consent-accept")
                        Button("지금은 사용 안 함",action:model.skip)
                            .buttonStyle(ConsentChoiceButtonStyle(filled:false)).disabled(model.busy)
                            .accessibilityIdentifier("personalization-consent-skip")
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,24).padding(.vertical,28)
                }.font(.system(size:bodySize)).lineSpacing(5).foregroundStyle(TanosiTheme.text)
                    .background(TanosiTheme.surface.ignoresSafeArea()).preferredColorScheme(.light)
            }
        }.task { await model.load() }
    }
}
private struct ConsentChoiceButtonStyle: ButtonStyle {
    let filled: Bool
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:15,weight:.semibold))
            .foregroundStyle(filled ? TanosiTheme.onPrimary : TanosiTheme.primary)
            .padding(.horizontal,24).frame(maxWidth:.infinity,minHeight:52)
            .background(filled ? TanosiTheme.primary : .clear,in:Capsule())
            .overlay(Capsule().stroke(filled ? .clear : TanosiTheme.outline,lineWidth:1))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.38)
    }
}
