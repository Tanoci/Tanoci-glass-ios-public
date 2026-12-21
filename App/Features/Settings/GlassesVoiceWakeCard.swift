import SwiftUI
import TanosiCore

@MainActor struct GlassesVoiceWakeCard: View {
    @ObservedObject var model: AppModel
    private var connected: Bool { !model.demoEnabled && model.live.phase == .connected }
    private var status: String {
        let state = model.voiceWake
        if !connected { return "안경을 연결해 주세요." }
        if state.busy { return "안경 설정 확인 중" }
        if let error = state.error {
            return error + (state.actual.map { $0 ? " 현재 안경은 켜짐 상태예요." : " 현재 안경은 꺼짐 상태예요." } ?? "")
        }
        if state.actual == false { return "꺼짐 · AI 대화 탭으로 시작하세요." }
        if state.actual == true { return "켜짐 · 안경의 음성 호출 기능이 켜져 있어요." }
        return "안경 상태 확인 전"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("헬로에코로 시작", isOn: Binding(get: { model.voiceWake.desired }, set: model.setVoiceWakeEnabled))
                .font(.system(size: 17, weight: .semibold)).disabled(!connected || model.voiceWake.busy)
            Text(status).font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
            if connected && !model.voiceWake.busy && (model.voiceWake.error != nil || model.voiceWake.actual == nil) {
                Button("다시 적용", action: model.retryVoiceWakeSetting).buttonStyle(.bordered)
            }
        }
    }
}
