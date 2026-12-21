import SwiftUI
import TanosiCore

/// #416: Recording length is kept in the app and sent with each start command,
/// because the glasses do not answer a separate settings readback.
@MainActor struct MediaSettingsCard: View {
    @ObservedObject var model: AppModel
    @State private var minutes: Double = 10
    @State private var saved: String?
    private var device: UUID? { model.demoEnabled ? nil : model.live.selected?.id }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("녹화 시간").font(.system(size: 14)); Spacer()
                Text("\(Int(minutes))분").font(.system(size: 14, weight: .semibold)).monospacedDigit()
            }
            Slider(value: $minutes, in: 1...10, step: 1) {
                Text("녹화 시간")
            } minimumValueLabel: {
                Text("1분").font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
            } maximumValueLabel: {
                Text("10분").font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
            } onEditingChanged: { editing in
                if !editing { save() }
            }
            .disabled(device == nil)
            .accessibilityValue("\(Int(minutes))분")
            Text(device == nil ? "안경을 연결해 주세요." : saved ?? "이 시간이 지나면 녹화가 멈춰요.")
                .font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .task(id: device) {
                saved = nil
                if let device { minutes = Double(model.savedVideoSettings(device: device).seconds / 60) }
            }
    }
    private func save() {
        guard let device else { return }
        let seconds = Int(minutes.rounded()) * 60
        saved = model.saveVideoDuration(seconds, device: device) == nil ? "저장하지 못했어요. 다시 시도해 주세요." : "\(seconds / 60)분으로 저장했어요."
    }
}
