import Foundation

public struct WalkingFix: Equatable, Sendable {
    public let point: NavigationPoint
    public let accuracyMeters: Double
    public let elapsedMilliseconds: Int64
    public init(point: NavigationPoint, accuracyMeters: Double, elapsedMilliseconds: Int64) {
        self.point = point; self.accuracyMeters = accuracyMeters; self.elapsedMilliseconds = elapsedMilliseconds
    }
}
public struct WalkingGuidanceState: Equatable, Sendable {
    public var stepIndex: Int?
    public var remainingDistanceMeters: Int?
    public var nextInstructionDistanceMeters: Int?
    public var instruction: String?
    public var status: String
    public var announcement: String?
    public var arrived = false
    public var routeEndReached = false
    public var offRoute = false
    public var uncertain = true
    public var movementBearingDegrees: Double?
    public var progressMeters = 0.0
}

/// Single-owner, phone-local progress on provider geometry. GPS movement is not
/// gaze, a compass, an entrance receipt, or evidence that crossing is safe.
public final class WalkingGuidanceEngine {
    public let diagnostic: WalkingGeometryDiagnostic
    public var isRouteUsable: Bool { geometry != nil }
    public private(set) var state: WalkingGuidanceState
    private let route: NavigationRoute
    private let destination: NavigationPoint?
    private let geometry: WalkingGeometry?
    private var labels: [Int: String] = [:]
    private var lastFix: WalkingFix?
    private var progressFix: WalkingFix?
    private var motionAnchor: WalkingFix?
    private var lastTimestamp: Int64 = -1
    private var progress = 0.0
    private var currentStep = 0
    private var bound = false
    private var offRouteCount = 0
    private var offRouteSince: Int64 = -1
    private var recoveryCount = 0
    private var offRouteWarningSpoken = false
    private var lastOffRouteWarning: Int64?
    private var uncertaintySpoken = false
    private var arrivalCount = 0
    private var arrivalSince: Int64 = -1
    private var announcedSteps: Set<Int> = []
    public init(route: NavigationRoute, destination: PlaceCandidate, landmarks: [Int: PlaceCandidate] = [:]) {
        self.route = route; self.destination = try? NavigationPoint(latitude: destination.latitude, longitude: destination.longitude)
        diagnostic = WalkingGeometryPolicy.inspect(route, destination: destination)
        geometry = WalkingGeometry(route, diagnostic: diagnostic)
        state = WalkingGuidanceState(status: geometry == nil ? diagnostic.reason.message ?? Self.invalidRoute : "휴대폰의 정확한 GPS 위치를 확인하고 있어요.")
        updateLandmarks(landmarks)
    }
    public func updateLandmarks(_ landmarks: [Int: PlaceCandidate]) {
        labels = [:]
        // Dictionary iteration is not stable in Swift: bound deterministically by
        // step order rather than letting a hash seed choose which labels survive.
        for index in landmarks.keys.sorted().prefix(32) {
            guard route.steps.indices.contains(index), let anchor = route.steps[index].points.first, let place = landmarks[index],
                  let point = try? NavigationPoint(latitude: place.latitude, longitude: place.longitude),
                  let name = WalkingSpeechText.landmark(place.name), WalkingMath.distance(anchor, point) <= 40 else { continue }
            labels[index] = name
        }
        state.announcement = nil
    }
    @discardableResult public func consume(_ fix: WalkingFix, nowMilliseconds now: Int64) -> WalkingGuidanceState {
        guard let shape = geometry, let destination else { state.announcement = nil; return state }
        if state.arrived || state.routeEndReached { state.announcement = nil; state.movementBearingDegrees = nil; return state }
        guard WalkingFixFreshness.isFresh(fix, nowMilliseconds: now), fix.accuracyMeters.isFinite,
              fix.accuracyMeters > 0 else {
            resetEvidence(); return uncertain(Self.inaccurateFix, announceOnce: true)
        }
        guard fix.accuracyMeters <= 50 else {
            resetEvidence()
            _ = uncertain(Self.inaccurateFix, announceOnce: true)
            if fix.accuracyMeters <= 100 {
                let next = currentStep + 1
                let target = route.steps.indices.contains(next) ? route.steps[next].points.first ?? shape.end : shape.end
                state.stepIndex = currentStep
                state.nextInstructionDistanceMeters = Int(ceil(WalkingMath.distance(fix.point, target)))
            }
            return state
        }
        guard fix.elapsedMilliseconds > lastTimestamp else { state.announcement = nil; state.movementBearingDegrees = nil; return state }
        lastTimestamp = fix.elapsedMilliseconds
        let previous = lastFix; lastFix = fix
        let bearing = movementBearing(fix)
        let elapsed = previous.map { Double(fix.elapsedMilliseconds - $0.elapsedMilliseconds) / 1_000 }
        let displacement = previous.map { WalkingMath.distance($0.point, fix.point) } ?? 0
        let accuracy = fix.accuracyMeters
        let catchUpSeconds = progressFix.map { Double(fix.elapsedMilliseconds - $0.elapsedMilliseconds) / 1_000 } ?? 0
        let catchUpDistance = progressFix.map { WalkingMath.distance($0.point, fix.point) } ?? 0
        // Rejoin after a background gap only when movement from the last confirmed route fix is walkable.
        let catchingUp = bound && catchUpSeconds > 15 && catchUpSeconds <= 600 &&
            catchUpDistance <= catchUpSeconds * 3.5 + accuracy * 2
        if bound, let elapsed, elapsed > 15, !catchingUp {
            resetEvidence(); return uncertain("위치 갱신이 늦어 경로상의 위치를 다시 확인하고 있어요.", announceOnce: true)
        }
        let forward = !bound ? 25 : catchingUp
            ? catchUpSeconds * 3.5 + accuracy * 2
            : min(45, min(max(10, displacement + min(8, accuracy)), max(10, (elapsed ?? 1) * 3.5 + min(10, accuracy * 2))))
        let candidates = shape.projections(fix.point, lower: max(0, progress - 12), upper: min(shape.length, progress + forward))
        guard let closest = candidates.min(by: { a, b in
            let sa = a.distance + abs(a.progress - progress) * 0.12, sb = b.distance + abs(b.progress - progress) * 0.12
            return sa == sb ? a.progress < b.progress : sa < sb
        }) else { return uncertain(Self.invalidRoute) }
        let tooFarFromStart = !bound && WalkingMath.distance(fix.point, shape.start) > max(30, accuracy * 1.5)
        if closest.distance > max(20, accuracy * 1.5) || tooFarFromStart {
            arrivalCount = 0; arrivalSince = -1; recoveryCount = 0
            if offRouteCount == 0 { offRouteSince = fix.elapsedMilliseconds }; offRouteCount += 1
            let sustained = offRouteCount >= 3 && fix.elapsedMilliseconds - offRouteSince >= 2_000
            var announcement: String?
            if sustained && !offRouteWarningSpoken && (lastOffRouteWarning == nil || now - lastOffRouteWarning! >= 60_000) {
                announcement = Self.offRoute; offRouteWarningSpoken = true; lastOffRouteWarning = now
            }
            state.status = sustained || state.offRoute ? Self.offRoute : "경로와 현재 위치가 맞는지 확인하고 있어요."
            state.announcement = announcement; state.uncertain = true; state.offRoute = sustained || state.offRoute
            state.movementBearingDegrees = nil; state.instruction = nil; state.nextInstructionDistanceMeters = nil
            return state
        }
        if ambiguous(candidates, best: closest, accuracy: accuracy) {
            resetEvidence(); return uncertain("겹치는 경로에서 위치를 확인하고 있어요. 이동 방향을 단정하지 않아요.")
        }
        if bound && closest.progress < progress - max(6, min(10, accuracy)) {
            resetEvidence(); return uncertain("이전 경로 쪽으로 이동했을 수 있어요. 진행 방향을 다시 확인하고 있어요.")
        }
        offRouteCount = 0; offRouteSince = -1
        if state.offRoute { recoveryCount += 1; if recoveryCount < 2 { return uncertain("경로로 돌아왔는지 위치를 한 번 더 확인하고 있어요.") } }
        recoveryCount = 0; offRouteWarningSpoken = false; bound = true; progressFix = fix
        progress = min(shape.length, max(progress, closest.progress))
        let passMargin = max(3, min(7, accuracy * 0.5))
        while currentStep + 1 < shape.stepStarts.count && progress >= shape.stepStarts[currentStep + 1] + passMargin { currentStep += 1 }
        let remaining = max(0, shape.length - progress)
        let atEnd = accuracy <= 25 && progress >= shape.length - max(12, accuracy) &&
            WalkingMath.distance(fix.point, shape.end) <= max(15, accuracy)
        if atEnd {
            if arrivalCount == 0 { arrivalSince = fix.elapsedMilliseconds }; arrivalCount += 1
            if arrivalCount >= 2 && fix.elapsedMilliseconds - arrivalSince >= 1_000 {
                let distance = WalkingMath.distance(fix.point, destination), near = distance <= 30.000001
                let message = near ? "지도상 목적지 부근에 도착했어요. 실제 입구를 확인해 주세요." :
                    "지도 경로 끝에 도착했어요. 등록된 목적지는 여기서 직선거리로 약 \(WalkingMath.roundedDistance(distance))미터 떨어져 있을 수 있어요. 실제 입구를 지도로 확인해 주세요."
                state = WalkingGuidanceState(stepIndex: route.steps.count - 1, remainingDistanceMeters: 0, nextInstructionDistanceMeters: 0,
                    status: message, announcement: message, arrived: near, routeEndReached: !near, uncertain: false, progressMeters: progress)
                return state
            }
        } else { arrivalCount = 0; arrivalSince = -1 }
        let upcoming = ((currentStep + 1)..<route.steps.count).first { cueGuidance($0) != nil || labels[$0] != nil }
        let cueDistance = upcoming.map { max(0, shape.stepStarts[$0] - progress) } ?? remaining
        let instruction = upcoming.map(self.instruction) ?? "목적지 부근까지 남은 경로를 지도에서 확인해 주세요."
        var announcement: String?
        if accuracy <= 25 && announcedSteps.isEmpty {
            announcedSteps.insert(currentStep)
            let initial = progress - shape.stepStarts[currentStep] <= passMargin ? self.instruction(currentStep) : "다음 경로 지점을 지도에서 확인해 주세요."
            announcement = "도보 안내를 시작해요. " + initial
        } else if accuracy <= 25, let upcoming, cueDistance <= 25, announcedSteps.insert(upcoming).inserted {
            announcement = cueDistance >= 5 ? "경로를 따라 약 \(WalkingMath.roundedDistance(cueDistance))미터 뒤 지점이에요. " + instruction : "다음 경로 지점의 안내예요. " + instruction
        }
        if accuracy <= 25 { announcedSteps.insert(currentStep) }
        state = WalkingGuidanceState(stepIndex: currentStep, remainingDistanceMeters: Int(ceil(remaining)), nextInstructionDistanceMeters: Int(ceil(cueDistance)),
            instruction: accuracy <= 25 ? instruction : nil,
            status: accuracy > 25 ? "위치를 확인하고 있어요." :
                (bearing == nil ? "이동 방향을 확인하고 있어요." : "안내 중이에요."),
            announcement: announcement, uncertain: accuracy > 25, movementBearingDegrees: accuracy <= 25 ? bearing : nil, progressMeters: progress)
        return state
    }
    private func instruction(_ index: Int) -> String {
        let landmark = labels[index].map { "지도상 \($0) 부근이에요. " } ?? ""
        return landmark + (cueGuidance(index).map { "경로 안내: " + $0 } ?? "이 경로 지점은 화면의 지도로 확인해 주세요.")
    }
    private func cueGuidance(_ index: Int) -> String? {
        guard let text = WalkingSpeechText.guidance(route.steps[index].guidance), !WalkingSpeechText.matches("도착|목적지\\s*(?:입니다|예요)", text) else { return nil }; return text
    }
    private func movementBearing(_ fix: WalkingFix) -> Double? {
        guard let anchor = motionAnchor, fix.elapsedMilliseconds - anchor.elapsedMilliseconds <= 15_000 else { motionAnchor = fix; return nil }
        let displacement = WalkingMath.distance(anchor.point, fix.point)
        guard displacement >= max(8, (anchor.accuracyMeters + fix.accuracyMeters) * 2) else { return nil }
        let seconds = Double(fix.elapsedMilliseconds - anchor.elapsedMilliseconds) / 1_000; motionAnchor = fix
        guard seconds > 0, (0.3...3.5).contains(displacement / seconds) else { return nil }
        return WalkingMath.bearing(anchor.point, fix.point)
    }
    private func ambiguous(_ candidates: [WalkingProjection], best: WalkingProjection, accuracy: Double) -> Bool {
        candidates.contains { other in
            abs(other.progress - best.progress) >= max(8, accuracy) &&
            (abs(other.segmentIndex - best.segmentIndex) > 1 || abs(WalkingMath.longitude(other.bearing - best.bearing)) > 135) &&
            other.distance <= best.distance + accuracy && other.distance <= max(12, accuracy * 1.5)
        }
    }
    private func resetEvidence() { offRouteCount = 0; offRouteSince = -1; recoveryCount = 0; arrivalCount = 0; arrivalSince = -1; motionAnchor = nil }
    private func uncertain(_ message: String, announceOnce: Bool = false) -> WalkingGuidanceState {
        state.announcement = announceOnce && !uncertaintySpoken ? message : nil
        if state.announcement != nil { uncertaintySpoken = true }
        state.status = message; state.uncertain = true; state.movementBearingDegrees = nil; state.instruction = nil; state.nextInstructionDistanceMeters = nil
        return state
    }
    static let invalidRoute = "경로의 실제 선형을 확인하지 못했어요. 지도를 확인해 주세요."
    static let inaccurateFix = "위치가 불확실해요. 지도를 확인해 주세요."
    static let offRoute = "경로를 벗어났을 수 있어요. 지도를 확인해 주세요."
}

public enum WalkingFixFreshness {
    public static func isFresh(_ fix: WalkingFix, nowMilliseconds now: Int64) -> Bool {
        fix.elapsedMilliseconds >= 0 && now >= fix.elapsedMilliseconds && now - fix.elapsedMilliseconds <= 10_000
    }
    public static func shouldReplace(_ previous: WalkingFix?, candidate: WalkingFix, nowMilliseconds now: Int64) -> Bool {
        guard isFresh(candidate, nowMilliseconds: now) else { return false }
        guard let previous else { return true }
        guard candidate.elapsedMilliseconds > previous.elapsedMilliseconds else { return false }
        if isFresh(previous, nowMilliseconds: now), now - previous.elapsedMilliseconds <= 5_000,
           (0.01...25).contains(previous.accuracyMeters),
           (!candidate.accuracyMeters.isFinite || candidate.accuracyMeters > max(25, previous.accuracyMeters * 2)) { return false }
        guard candidate.accuracyMeters.isFinite, candidate.accuracyMeters > 0,
              candidate.accuracyMeters <= 35, previous.accuracyMeters <= 35,
              isFresh(previous, nowMilliseconds: now) else { return true }
        return plausibleMovement(previous, candidate)
    }
    public static func shouldDisplay(_ previous: WalkingFix?, candidate: WalkingFix, nowMilliseconds now: Int64) -> Bool {
        guard isFresh(candidate, nowMilliseconds: now), candidate.accuracyMeters.isFinite,
              candidate.accuracyMeters > 0, candidate.accuracyMeters <= 35 else { return false }
        guard let previous else { return true }
        guard candidate.elapsedMilliseconds > previous.elapsedMilliseconds else { return false }
        return !isFresh(previous, nowMilliseconds: now) || plausibleMovement(previous, candidate)
    }
    private static func plausibleMovement(_ previous: WalkingFix, _ candidate: WalkingFix) -> Bool {
        let elapsed = Double(candidate.elapsedMilliseconds - previous.elapsedMilliseconds) / 1_000
        let allowance = max(12, elapsed * 5 + min(12, max(previous.accuracyMeters, candidate.accuracyMeters) * 0.5))
        return WalkOnRouteGeometry.distance(previous.point, candidate.point) <= allowance
    }
}
