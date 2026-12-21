import SwiftUI
import UIKit

/// Android NearbyLocationAccuracyCard content order, typography, gaps and capsule actions.
@MainActor struct NearbyLocationAccuracyCard: View {
    @StateObject private var model = PhoneLocationSettings()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @ScaledMetric private var titleSize = 17.0
    @ScaledMetric private var bodySize = 14.0
    @ScaledMetric private var captionSize = 12.0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("위치 권한").font(.system(size: titleSize, weight: .semibold))
            Text(model.state.text).font(.system(size: bodySize)).padding(.top, 8)
                .accessibilityIdentifier("location-permission-state")
            caption("정확한 위치는 주변 장소 찾기에 쓰여요.")
                .padding(.top, 8)
            if model.state != .precise && model.state != .checking {
                Button(action: model.improvePrecision) {
                    Text("정확한 위치 선택하기").frame(maxWidth: .infinity)
                }.buttonStyle(AndroidSettingsButtonStyle(filled: true)).padding(.top, 12)
                    .disabled(model.busy || scenePhase != .active)
            }
            if let message = model.message { caption(message).padding(.top, 8) }
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: { Text("앱 위치 설정 열기").frame(maxWidth: .infinity) }
                .buttonStyle(AndroidSettingsButtonStyle()).padding(.top, 8).disabled(scenePhase != .active)
        }.foregroundStyle(TanosiTheme.text).frame(maxWidth: .infinity, alignment: .leading)
            .task { model.refresh() }
            .onDisappear { model.cancel() }
            .onChange(of: scenePhase) { _, value in
                if value == .active { model.refresh() }
                else if value == .background { model.cancel() }
            }
    }
    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: captionSize)).foregroundStyle(TanosiTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
