import SwiftUI
import TanosiCore

@MainActor struct WalkingRouteOverview: View {
    let route: NavigationRoute
    var current: NavigationPoint? = nil
    var nextStep: Int? = nil
    var landmarks: [Int: PlaceCandidate] = [:]
    private var paths: [[NavigationPoint]] { route.steps.map(\.points).filter { $0.count >= 2 } }
    private var marks: [(step: Int, place: PlaceCandidate, point: NavigationPoint)] {
        landmarks.keys.sorted().compactMap { step in
            guard let place = landmarks[step], let point = try? NavigationPoint(latitude: place.latitude, longitude: place.longitude) else { return nil }
            return (step, place, point)
        }
    }
    var body: some View {
        let paths = paths; let marks = marks
        if let projection = WalkingDiagramProjection(points: paths.flatMap { $0 } + marks.map(\.point)) {
            VStack(alignment: .leading, spacing: 4) {
                Text("경로 개요 · 북쪽이 위 · 위 지도와 별도").font(.system(size: 14, weight: .medium))
                Canvas { context, size in
                    let bounds = Path(CGRect(origin: .zero, size: size))
                    context.fill(bounds, with: .color(TanosiTheme.surfaceVariant)); context.clip(to: bounds)
                    let scale = min(max(0, size.width - 48) / projection.width, max(0, size.height - 48) / projection.height)
                    func xy(_ point: NavigationPoint) -> CGPoint {
                        let p = projection.project(point)
                        return CGPoint(x: size.width / 2 + (p.x - projection.width / 2) * scale,
                            y: size.height / 2 + (p.y - projection.height / 2) * scale)
                    }
                    func circle(_ point: CGPoint, _ radius: CGFloat) -> Path {
                        Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
                    }
                    for line in paths {
                        var path = Path()
                        for (index, point) in line.enumerated() {
                            if index == 0 { path.move(to: xy(point)) } else { path.addLine(to: xy(point)) }
                        }
                        context.stroke(path, with: .color(TanosiTheme.primary), lineWidth: 4)
                    }
                    if let first = paths.first?.first { context.stroke(circle(xy(first), 5), with: .color(.white), lineWidth: 2) }
                    if let last = paths.last?.last { context.fill(circle(xy(last), 7), with: .color(TanosiTheme.primary)) }
                    for (index, mark) in marks.enumerated() {
                        let p = xy(mark.point), selected = mark.step == nextStep
                        context.fill(circle(p, 10), with: .color(selected ? .white : TanosiTheme.surfaceVariant))
                        context.stroke(circle(p, 10), with: .color(TanosiTheme.primary), lineWidth: 2)
                        context.draw(Text("\(index + 1)").font(.system(size: 12)).foregroundColor(selected ? .black : .white), at: p)
                    }
                    if let current { context.fill(circle(xy(current), 7), with: .color(.white)); context.fill(circle(xy(current), 3), with: .color(.black)) }
                }.frame(height: 260).accessibilityLabel("북쪽이 위인 경로 개요. 실제 도로와 건물의 배경 지도는 별도입니다.")
                FeatureCaption("검은 선: 경로 · 흰점: 현재 위치 · 번호: 지도 기준점")
                ForEach(Array(marks.enumerated()), id: \.offset) { index, mark in FeatureCaption("\(index + 1). \(mark.place.name)") }
                if marks.isEmpty { FeatureCaption("별도 표시할 기준점이 없는 구간은 경로 안내를 이용해요.") }
            }.padding(.bottom, 8)
        } else { FeatureCaption("세부 경로 모양이 없어 사진 위 방향 표시는 하지 않아요.") }
    }
}
