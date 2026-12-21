import SwiftUI

@MainActor struct PhoneActionPermissionCard: View {
    @StateObject private var model = PhoneContactPermissionSettings()
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric private var titleSize = 17.0
    @ScaledMetric private var bodySize = 16.0
    @ScaledMetric private var captionSize = 12.0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("전화·연락처 권한").font(.system(size: titleSize, weight: .semibold))
            Text("이름으로 연락처 찾기: \(model.state.text)")
                .accessibilityIdentifier("contact-permission-state")
            Text("전화는 AI 대화에서 승인해야 걸려요.")
                .font(.system(size: captionSize)).fixedSize(horizontal: false, vertical: true)
            if model.state == .limited {
                Text("선택한 연락처만 이름으로 찾을 수 있어요.")
                    .font(.system(size: captionSize)).foregroundStyle(TanosiTheme.muted).padding(.top, 8)
            }
            if let message = model.message {
                Text(message).font(.system(size: captionSize)).foregroundStyle(TanosiTheme.muted).padding(.top, 8)
            }
            Button("연락처 권한 허용", action: model.request)
                .buttonStyle(AndroidSettingsButtonStyle()).padding(.top, 8)
                .disabled(model.busy || model.state.permitted || model.state == .checking || scenePhase != .active)
        }.font(.system(size: bodySize)).foregroundStyle(TanosiTheme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .task { model.refresh() }
            .onDisappear { model.cancel() }
            .onChange(of: scenePhase) { _, value in
                if value == .active { model.refresh() }
                else if value == .background { model.cancel() }
            }
    }
}
