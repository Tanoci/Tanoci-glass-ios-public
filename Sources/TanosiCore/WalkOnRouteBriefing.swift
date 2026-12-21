import Foundation

/// Swift translation of WalkOn's initial distance, time and caution briefing.
/// Live directions follow only after Tanosi has a usable GPS fix.
public enum WalkOnRouteBriefing {
    public static func initialText(for route: NavigationRoute, destinationName: String) -> String {
        "안내를 시작합니다. " + text(for: route, destinationName: destinationName)
    }
    public static func text(for route: NavigationRoute, destinationName: String? = nil,
                            landmarks: [Int: PlaceCandidate] = [:]) -> String {
        let kilometers = WalkingSpeechText.explicitDecimalPoints(
            String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"),
                   arguments: [Double(max(0, route.totalDistanceMeters)) / 1_000]))
        let minutes = max(1, (max(0, route.totalTimeSeconds) + 59) / 60)
        let spokenMinutes = WalkingSpeechText.spelledOutNumber(Double(minutes)) ?? "\(minutes)"
        var sentences = ["목적지까지 \(kilometers) 킬로미터, 약 \(spokenMinutes) 분 걸립니다."]
        if let first = route.steps.first(where: { $0.kind == .walking }),
           let instruction = WalkingSpeechText.guidance(first.guidance) {
            sentences.append(instruction)
        }
        let namedLandmarks = landmarks.keys.sorted().compactMap { index -> String? in
            guard let name = landmarks[index].flatMap({ WalkingSpeechText.landmark($0.name) }) else { return nil }
            return name
        }.reduce(into: [String]()) { names, name in
            if !names.contains(name) { names.append(name) }
        }
        let routeLandmarks = route.steps.compactMap { step -> String? in
            guard let hint = NavigationLandmarks.providerNamedHint(step) else { return nil }
            return hint.replacingOccurrences(of: "지도 기준 · ", with: "")
                .replacingOccurrences(of: " 부근", with: "")
        }
        var directions: [String] = []
        for name in namedLandmarks + routeLandmarks where !directions.contains(name) {
            directions.append(name)
        }
        let destination = destinationName.flatMap(WalkingSpeechText.landmark)
        for name in directions.prefix(2) {
            sentences.append("\(name) 방향으로 이동하세요.")
        }
        if let destination, !directions.contains(destination) {
            sentences.append("목적지인 \(destination) 방향으로 이동하세요.")
        }
        var notices: [String] = []
        for step in route.steps {
            if let label = WalkOnManeuver.noticeLabel(step.guidance), !notices.contains(label) {
                notices.append(label)
            }
        }
        let crosswalkCount = route.steps.filter { WalkOnManeuver.noticeLabel($0.guidance) == "횡단보도" }.count
        if crosswalkCount > 0 {
            let count = [1: "한 곳", 2: "두 곳", 3: "세 곳"][crosswalkCount] ?? "\(crosswalkCount)곳"
            sentences.append("경로에 횡단보도 \(count)이 있습니다. 주변을 살피며 이동해 주세요.")
        } else if !notices.isEmpty {
            sentences.append("경로에 \(notices.joined(separator: ", ")) 구간이 있습니다. 이동할 때 주의해 주세요.")
        }
        return sentences.joined(separator: " ")
    }
}
