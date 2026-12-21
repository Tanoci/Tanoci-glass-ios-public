import SwiftUI
import TanosiCore

@MainActor struct WalkingGuidancePanel: View {
    let session: WalkingGuidanceSession
    let stop: () -> Void
    @Environment(\.openURL) private var openURL
    var body: some View {
        FeaturePanel {
            Text("TANOCI 기준점 안내").font(.system(size: 17, weight: .semibold))
            Text(session.destination.name)
            Text(session.guidance.status).foregroundStyle(TanosiTheme.primary)
            if let point = try? NavigationPoint(latitude: session.destination.latitude, longitude: session.destination.longitude) {
                KakaoWalkingMap(route: session.route, destination: point, origin: session.origin,
                    current: session.guidance.uncertain || session.guidance.offRoute ? nil : session.displayPoint)
            }
            WalkingRouteOverview(route: session.route,
                current: session.guidance.uncertain || session.guidance.offRoute ? nil : session.displayPoint,
                nextStep: session.guidance.stepIndex, landmarks: session.landmarks)
            if !session.guidance.uncertain, !session.guidance.offRoute {
                if let distance = session.guidance.nextInstructionDistanceMeters { Text("다음 경로 지점까지 약 \(distance)m") }
                if let instruction = session.guidance.instruction { Text(instruction) }
                if let remaining = session.guidance.remainingDistanceMeters { FeatureCaption("남은 경로 약 \(remaining)m") }
            }
            FeatureCaption("GPS 이동 방향은 바라보는 방향을 뜻하지 않아요. 실제 도로와 입구를 확인해 주세요.")
            if let message = session.message { Text(message).foregroundStyle(TanosiTheme.primary) }
            if let status = session.landmarkStatus { FeatureCaption(status) }
            if session.phase == .running {
                HStack {
                    Button("다시 듣기") { session.repeatInstruction() }.disabled(session.muted || session.guidance.uncertain || session.guidance.offRoute)
                    Button(session.muted ? "음소거 해제" : "음소거") { session.setMuted(!session.muted) }
                }.buttonStyle(.bordered)
            }
            if session.phase == .stopping { ProgressView("음성 안내를 종료하고 있어요.") }
            else if session.phase == .finished { FeatureCaption("안내가 종료되었습니다.") }
            else { Button("안내 중지", action: stop).buttonStyle(.bordered) }
            Button("안내를 중지하고 카카오맵 열기") {
                stop()
                if let url = try? NavigationLinks.kakaoDestination(session.destination) { openURL(url) }
            }.buttonStyle(.bordered)
        }
    }
}
