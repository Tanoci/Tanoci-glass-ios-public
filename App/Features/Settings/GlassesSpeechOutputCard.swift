import SwiftUI
import TanosiCore

@MainActor struct GlassesSpeechOutputCard: View {
    @State private var enhanced = GlassesSpeechOutputPreference.isEnhanced()
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { enhanced }, set: {
                GlassesSpeechOutputPreference.setEnhanced($0)
                enhanced = GlassesSpeechOutputPreference.isEnhanced()
            })) {
                Text("안경 음성 강화").font(.system(size: 17, weight: .semibold))
            }
            Text("AI 음성을 안경에서 더 크게 들려줘요.")
                .foregroundStyle(TanosiTheme.muted)
        }.font(.system(size: 12))
            .onAppear { enhanced = GlassesSpeechOutputPreference.isEnhanced() }
    }
}
