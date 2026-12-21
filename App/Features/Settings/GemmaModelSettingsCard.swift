import SwiftUI
import UniformTypeIdentifiers

/// Android's model card is developer-only. The customer build does not opt in
/// to TANOSI_DEVELOPER_TOOLS, even in Debug; no customer navigation is added.
@MainActor struct GemmaModelSettingsCard: View {
    @ObservedObject var model: GemmaModelController
    @State private var importing = false
    @State private var importFailure: String?
    private var enabled: Bool { !model.isBusy && !model.runtimeBusy }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.artifact.displayName).font(.system(size: 17, weight: .semibold))
            Text(model.phase.title).foregroundStyle(TanosiTheme.muted)
            Text("\(String(format: "%.1f", Double(model.artifact.expectedBytes) / 1_073_741_824))GB 다운로드 후 기기 안에서만 실행합니다. 모델·대화·사진은 이 화면의 설치 과정에서 서버로 전송하지 않습니다.")
                .font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
            HStack(spacing: 8) {
                Button("Gemma E4B") { model.select(.e4b) }.frame(maxWidth: .infinity)
                Button("Gemma E2B") { model.select(.e2b) }.frame(maxWidth: .infinity)
            }.buttonStyle(AndroidSettingsButtonStyle()).disabled(model.isBusy)
            if model.phase == .downloading || model.phase == .verifying || model.phase == .stopping {
                ProgressView(value: min(1, max(0, Double(model.downloadedBytes) / Double(model.artifact.expectedBytes))))
            }
            switch model.phase {
            case .uninstalled, .failed:
                Button("모델 다운로드") { model.download() }.buttonStyle(TanosiPrimaryButtonStyle()).disabled(!enabled)
                Button("다운로드한 .litertlm 파일 가져오기") { importFailure = nil; importing = true }
                    .buttonStyle(AndroidSettingsButtonStyle()).disabled(!enabled)
            case .downloading, .verifying:
                Button("일시 중지") { model.pause() }.buttonStyle(AndroidSettingsButtonStyle()).disabled(!model.canStopDownload)
                Button("다운로드 취소 및 부분 파일 삭제") { model.pause(discardPartial: true) }
                    .buttonStyle(AndroidSettingsButtonStyle()).disabled(!model.canStopDownload)
            case .installed:
                Button("모델 로드") { model.load() }.buttonStyle(TanosiPrimaryButtonStyle()).disabled(!enabled)
            case .ready:
                Button("메모리에서 내리기") { model.unload() }.buttonStyle(AndroidSettingsButtonStyle()).disabled(!enabled)
                Button("짧은 응답 속도 측정") { model.benchmark() }.buttonStyle(AndroidSettingsButtonStyle()).disabled(!enabled)
            case .loading, .measuring, .stopping:
                ProgressView().frame(maxWidth: .infinity)
            }
            if model.phase != .uninstalled && !model.isBusy {
                Button("기기에서 모델 삭제", role: .destructive) { model.delete() }
                    .buttonStyle(AndroidSettingsButtonStyle()).disabled(!enabled)
            }
            if model.phase == .uninstalled && model.downloadedBytes > 0 && !model.isBusy {
                Button("다운로드 취소 및 부분 파일 삭제") { model.discardPartial() }.buttonStyle(AndroidSettingsButtonStyle())
            }
            Toggle(isOn: Binding(get: { model.warmOnStart }, set: model.setWarmOnStart)) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("빠른 응답 준비").font(.system(size: 14, weight: .semibold))
                    Text("앱을 열 때 모델을 백그라운드에서 로드하고 짧게 워밍업합니다. 첫 답변은 빨라지지만 메모리와 배터리를 사용합니다.")
                        .font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
                }
            }.disabled(model.isBusy)
            if let message = importFailure ?? model.message {
                Text(message).font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
                switch result {
                case .success(let url): model.importFile(url)
                case .failure: importFailure = "모델 파일을 선택하지 못했습니다. 다시 시도해 주세요."
                }
            }
            .task {
                while !Task.isCancelled {
                    await model.refresh()
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
                }
            }
    }
}
