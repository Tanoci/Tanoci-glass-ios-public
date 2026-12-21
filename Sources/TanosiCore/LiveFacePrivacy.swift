import Foundation

/// Top-left normalized coordinates. The ID is an ephemeral tracker token,
/// never a face embedding, recognized person, or persistent identity.
public struct LiveDetectedFace: Equatable, Sendable {
    public let left: Double, top: Double, right: Double, bottom: Double
    public let trackingID: Int?
    public let movement: Double
    public init(left: Double, top: Double, right: Double, bottom: Double, trackingID: Int? = nil, movement: Double = 0) {
        self.left = left; self.top = top; self.right = right; self.bottom = bottom
        self.trackingID = trackingID; self.movement = movement
    }
    public var centerX: Double { (left + right) / 2 }
    public var centerY: Double { (top + bottom) / 2 }
    public var area: Double { max(0, right - left) * max(0, bottom - top) }
    public var valid: Bool {
        [left, top, right, bottom, movement].allSatisfy(\.isFinite) && movement >= 0 &&
        left >= 0 && top >= 0 && right <= 1 && bottom <= 1 && right > left && bottom > top
    }
    public var padded: Self {
        let motion = min(movement * 1.5, 0.15)
        let x = (right - left) * 0.25 + motion, y = (bottom - top) * 0.25 + motion
        return Self(left: max(0, left - x), top: max(0, top - y), right: min(1, right + x), bottom: min(1, bottom + y), trackingID: trackingID, movement: movement)
    }
    public func intersectionOverUnion(_ other: Self) -> Double {
        let intersection = max(0, min(right, other.right) - max(left, other.left)) * max(0, min(bottom, other.bottom) - max(top, other.top))
        let union = area + other.area - intersection
        return union > 0 ? intersection / union : 0
    }
}

public struct LivePrivacyPlan: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case allFaces, awaitingPresenter, presenterLocked, detectionUnhealthy, reacquisitionRequired, invalidGeometry, tooManyFaces }
    public let blockFrame: Bool
    public let blurred: [LiveDetectedFace]
    public let phase: Phase
    public let presenterID: Int?
    static func blocked(_ phase: Phase) -> Self { Self(blockFrame: true, blurred: [], phase: phase, presenterID: nil) }
}

/// Ports Android PresenterTrackLock, PresenterAutoLockPolicy, KeepOnlyPrivacyPolicy
/// and FaceBlurSelector constants. Only the two customer-visible choices are
/// represented. Selection/loss never silently changes the visible presenter.
public struct LiveFacePrivacyPolicy: Sendable {
    public static let maximumRegions = 8
    public static let staleSeconds: TimeInterval = 1.5
    public private(set) var mode: BroadcastPrivacy
    public private(set) var presenterID: Int?
    public private(set) var needsReacquisition = false
    public private(set) var stableSamples = 0
    private var candidateID: Int?
    private var previousPresenter: LiveDetectedFace?
    private var lastObservation: TimeInterval?
    private var lastSuccess: TimeInterval?
    private var cached: LivePrivacyPlan = .blocked(.detectionUnhealthy)
    public init(mode: BroadcastPrivacy = .centerPresenter) { self.mode = mode }

    /// An explicit same-mode selection is the Android "중앙 모델 다시 지정" action.
    public mutating func select(_ mode: BroadcastPrivacy) {
        self = Self(mode: mode)
    }
    public mutating func invalidateDetection() {
        candidateID = nil; stableSamples = 0; lastSuccess = nil
        cached = .blocked(.detectionUnhealthy)
    }
    /// A replacement decoder/tracker must not reuse an old stream's visible ID.
    public mutating func interruptTracking() {
        if presenterID != nil { needsReacquisition = true }
        previousPresenter = nil; invalidateDetection()
    }
    public mutating func plan(now: TimeInterval) -> LivePrivacyPlan {
        guard now.isFinite, now >= 0, let success = lastSuccess, now >= success,
              now - success <= Self.staleSeconds else {
            candidateID = nil; stableSamples = 0
            return .blocked(.detectionUnhealthy)
        }
        return cached
    }
    /// `observedAt` is a unique monotonic detection-completion timestamp.
    /// Repeated/stale callbacks cannot advance the three-sample lock.
    @discardableResult public mutating func update(_ faces: [LiveDetectedFace], observedAt: TimeInterval,
                                                  now: TimeInterval, heldFromPreviousFrame: Bool = false) -> LivePrivacyPlan {
        guard now.isFinite, observedAt.isFinite, observedAt >= 0, observedAt <= now else {
            invalidateDetection(); return cached
        }
        if let lastObservation, observedAt <= lastObservation { return plan(now: now) }
        if let lastSuccess, observedAt - lastSuccess > Self.staleSeconds { candidateID = nil; stableSamples = 0 }
        lastObservation = observedAt
        guard now - observedAt <= Self.staleSeconds, !(heldFromPreviousFrame && mode == .centerPresenter) else {
            invalidateDetection(); return cached
        }
        guard faces.count <= 32, faces.allSatisfy(\.valid) else {
            invalidateDetection(); cached = .blocked(.invalidGeometry); return cached
        }
        lastSuccess = observedAt
        if mode == .allFaces { return finish(faces, phase: .allFaces) }
        if needsReacquisition { cached = .blocked(.reacquisitionRequired); return cached }
        if let presenterID {
            let matches = faces.filter { $0.trackingID == presenterID }
            guard matches.count == 1, let previousPresenter, continuous(previousPresenter, matches[0]) else {
                needsReacquisition = true; self.previousPresenter = nil
                cached = .blocked(.reacquisitionRequired); return cached
            }
            self.previousPresenter = matches[0]
            return finish(faces.filter { $0.trackingID != presenterID }, phase: .presenterLocked)
        }
        guard let candidate = centerCandidate(faces), let id = candidate.trackingID else {
            candidateID = nil; stableSamples = 0
            return finish(faces, phase: .awaitingPresenter)
        }
        if candidateID == id { stableSamples = min(3, stableSamples + 1) }
        else { candidateID = id; stableSamples = 1 }
        guard stableSamples >= 3 else { return finish(faces, phase: .awaitingPresenter) }
        stableSamples = 0; candidateID = nil
        guard faces.filter({ $0.trackingID == id }).count == 1 else {
            needsReacquisition = true; cached = .blocked(.reacquisitionRequired); return cached
        }
        presenterID = id; previousPresenter = candidate
        return finish(faces.filter { $0.trackingID != id }, phase: .presenterLocked)
    }
    private mutating func finish(_ faces: [LiveDetectedFace], phase: LivePrivacyPlan.Phase) -> LivePrivacyPlan {
        guard faces.count <= Self.maximumRegions else { cached = .blocked(.tooManyFaces); return cached }
        cached = LivePrivacyPlan(blockFrame: false, blurred: faces.map(\.padded), phase: phase,
            presenterID: phase == .presenterLocked ? presenterID : nil)
        return cached
    }
    private func centerCandidate(_ faces: [LiveDetectedFace]) -> LiveDetectedFace? {
        let ranked = faces.filter { (0.25...0.75).contains($0.centerX) && (0.15...0.85).contains($0.centerY) && $0.area >= 0.02 }
            .map { ($0, hypot($0.centerX - 0.5, $0.centerY - 0.5)) }.sorted { $0.1 < $1.1 }
        guard let first = ranked.first else { return nil }
        if ranked.count > 1, ranked[1].1 - first.1 < 0.08 { return nil }
        return first.0
    }
    private func continuous(_ previous: LiveDetectedFace, _ current: LiveDetectedFace) -> Bool {
        let dx = current.centerX - previous.centerX, dy = current.centerY - previous.centerY
        return dx * dx + dy * dy <= 0.18 * 0.18 && previous.area > 0 && current.area > 0 &&
            min(previous.area, current.area) / max(previous.area, current.area) >= 0.45 && previous.intersectionOverUnion(current) >= 0.05
    }
}
