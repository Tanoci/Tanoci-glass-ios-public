import SwiftUI
import TanosiCore

@MainActor private final class KakaoWalkingMapModel: ObservableObject {
    let controller: KakaoMapController
    init(route: NavigationRoute, destination: NavigationPoint, origin: NavigationPoint?) {
        controller = KakaoMapController(initial: KakaoStaticMapPolicy.initial(route: route, destination: destination, origin: origin),
            provider: KakaoStaticMapClient(settings: .shared))
        controller.onChange = { [weak self] in self?.objectWillChange.send() }
    }
}
@MainActor struct KakaoWalkingMap: View {
    let destination: NavigationPoint
    let origin: NavigationPoint?
    var current: NavigationPoint?
    @StateObject private var model: KakaoWalkingMapModel
    @ObservedObject private var settings = KakaoMapSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var appeared = false
    init(route: NavigationRoute, destination: NavigationPoint, origin: NavigationPoint?, current: NavigationPoint? = nil) {
        self.destination = destination; self.origin = origin ?? route.steps.first?.points.first; self.current = current
        _model = StateObject(wrappedValue: KakaoWalkingMapModel(route: route, destination: destination, origin: origin))
    }
    var body: some View {
        let controller = model.controller
        VStack(alignment: .leading, spacing: 6) {
            Text("주변 지도 · 카카오맵").font(.system(size: 14, weight: .medium))
            ZStack {
                if let data = controller.image, let image = UIImage(data: data) {
                    // Preserve every provider-rendered pixel including the logo.
                    // Route/current overlays use the independent overview below.
                    Image(uiImage: image).resizable().scaledToFit()
                        .accessibilityLabel("카카오 도로·건물 지도와 출발·목적지 위치 표시")
                }
                if controller.loading { ProgressView() }
                if let failure = controller.failure { Text(failure.message).font(.system(size: 13)).foregroundStyle(TanosiTheme.primary) }
            }.frame(maxWidth: .infinity).aspectRatio(800.0 / 560.0, contentMode: .fit)
            HStack {
                Button("확대 +") { controller.zoom(-1) }.disabled(controller.viewport.level <= 1)
                Button("축소 −") { controller.zoom(1) }.disabled(controller.viewport.level >= 15)
                Button("전체") { controller.reset() }
            }.buttonStyle(.bordered)
            HStack {
                Button("도착지") { controller.center(on: destination) }
                if let origin { Button("출발지") { controller.center(on: origin) } }
                if let current { Button("내 위치 중심") { controller.center(on: current) } }
            }.font(.system(size: 13))
            if controller.failure != nil { Button("다시 불러오기") { controller.reload() } }
            FeatureCaption("지도 이미지예요. 중심·범위를 바꾸면 카카오에 표시 좌표를 보내요. GPS 이동마다 자동 전송하지 않아요.")
        }
        .onAppear { appeared = true; controller.setVisible(scenePhase == .active) }
        .onDisappear { appeared = false; controller.setVisible(false) }
        .onChange(of: scenePhase) { _, phase in controller.setVisible(appeared && phase == .active) }
        .onChange(of: settings.revision) { _, _ in controller.reload() }
    }
}

#if DEBUG
@MainActor struct KakaoMapConfiguration: View {
    @ObservedObject private var settings = KakaoMapSettings.shared
    @State private var key = ""
    var body: some View {
        DisclosureGroup("개발용 카카오 지도 연결") {
            Text(settings.configured ? "지도 키 설정됨" : "지도 키 없음")
            SecureField("카카오 REST API 키", text: $key)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("저장하면 지도 표시 좌표와 보행 시작 시 최대 6개 회전 지점 좌표를 카카오로 직접 보냅니다. 이동 중 GPS를 계속 전송하지 않습니다. 키는 이 iPhone의 Keychain에 보관합니다.").font(.system(size: 12))
            HStack {
                Button("저장") { settings.save(key); key = "" }
                Button("삭제") { settings.clear(); key = "" }
            }.buttonStyle(.bordered)
            if let message = settings.message { Text(message).font(.system(size: 12)) }
        }.onDisappear { key = "" }
    }
}
#endif
