import Foundation

@MainActor public protocol WalkingLocationTracking: AnyObject {
    func start(onFix: @escaping @MainActor (WalkingFix) -> Void,
               onFailure: @escaping @MainActor (NavigationFailure) -> Void) throws
    func validate() throws
    func stop()
}
@MainActor public protocol WalkingSpeaking: AnyObject {
    var onFailure: (@MainActor () -> Void)? { get set }
    /// Replaces older pending speech. Completion follows physical release, not enqueue.
    func speakLatest(_ text: String, completion: @escaping @MainActor () -> Void)
func prepareLatest(_ text: String)
func speakPreparedLatest(_ text: String, completion: @escaping @MainActor () -> Void)
    func stop()
    /// Returns only after output and its shared-resource lease have been retired.
    func close() async
}
public extension WalkingSpeaking {
func prepareLatest(_ text: String) {}
func speakPreparedLatest(_ text: String, completion: @escaping @MainActor () -> Void) {
speakLatest(text, completion: completion)
}
}
public enum WalkingSessionPhase: Equatable, Sendable { case idle, running, arriving, stopping, finished }
public enum WalkingControlAction: String, Sendable {
    case stop = "tanoci.walking.stop"
    case toggleMute = "tanoci.walking.toggleMute"
    case repeatInstruction = "tanoci.walking.repeat"
}

/// One explicit walk, held in memory only. Platform callbacks and speech completion
/// belong to this instance; closing it permanently invalidates their authority.
@MainActor public final class WalkingGuidanceSession {
    public let id = UUID()
    public let route: NavigationRoute
    public let destination: PlaceCandidate
    public let origin: NavigationPoint?
    public private(set) var phase: WalkingSessionPhase = .idle
    public private(set) var guidance: WalkingGuidanceState
    public private(set) var lastFix: WalkingFix?
    /// Map position stays stable while coarse fixes still reach guidance safety checks.
    public private(set) var displayFix: WalkingFix?
    public var displayPoint: NavigationPoint? {
        guard let displayFix, WalkingFixFreshness.isFresh(displayFix, nowMilliseconds: now()) else { return nil }
        return displayFix.point
    }
    public private(set) var muted = false
    public private(set) var message: String?
    public private(set) var landmarks: [Int: PlaceCandidate] = [:]
    public private(set) var landmarkStatus: String?
    public var onChange: (@MainActor () -> Void)?
    private let engine: WalkingGuidanceEngine
    private let location: any WalkingLocationTracking
    private let speaker: any WalkingSpeaking
    private let initialBriefingSpeaker: (any WalkingSpeaking)?
    private let now: @MainActor () -> Int64
    private let enrichment: WalkingLandmarkEnrichment?
private var enrichmentStarted = false
    private var startedAt: Int64 = 0
    private var arrivedAt: Int64?
    private var audioFailed = false
    private var briefingInProgress = false
    private var routeBriefingStarted = false
private var routeBriefingRetried = false
private var pendingAnnouncement: String?
    private var preparedRouteBriefing: String?
    private var safety = WalkingSpeechSafetyPolicy()
    private var revision = UUID()
    private var watchdog: Task<Void, Never>?
    private var arrivalDeadline: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    public init(route: NavigationRoute, destination: PlaceCandidate, origin: NavigationPoint? = nil,
                location: any WalkingLocationTracking, speaker: any WalkingSpeaking,
                initialBriefingSpeaker: (any WalkingSpeaking)? = nil,
                landmarkSearch: (any NavigationLandmarkSearching)? = nil,
                now: @escaping @MainActor () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) }) {
        self.route = route; self.destination = destination; self.origin = origin; self.location = location; self.speaker = speaker
        self.initialBriefingSpeaker = initialBriefingSpeaker; self.now = now
        engine = WalkingGuidanceEngine(route: route, destination: destination); guidance = engine.state
        enrichment = landmarkSearch.map { WalkingLandmarkEnrichment(provider: $0) }
    }
public func start(initialGreetingAlreadySpoken: Bool = false, routeBriefingAlreadyPrepared: Bool = false,
                  initialBriefingAlreadyPlaying: Bool = false) {
        guard phase == .idle else { return }
        guard engine.isRouteUsable else { stop(message: engine.diagnostic.reason.message); return }
        let ticket = revision; startedAt = now(); phase = .running
        let handleSpeechFailure: @MainActor () -> Void = { [weak self] in
            guard let self, revision == ticket, phase == .running || phase == .arriving else { return }
            audioFailed = true; briefingInProgress = false
            message = "음성 안내를 재생하지 못했어요. 화면의 경로를 확인해 주세요."
            if phase == .arriving { stop() } else { onChange?() }
        }
        speaker.onFailure = handleSpeechFailure
 initialBriefingSpeaker?.onFailure = { [weak self] in
 guard let self, revision == ticket, phase == .running, briefingInProgress,
       routeBriefingStarted, !routeBriefingRetried else { handleSpeechFailure(); return }
 routeBriefingRetried = true
 initialBriefingSpeaker?.stop()
 speakRouteBriefing(ticket: ticket, prepared: false, retryOnPrimary: true)
 }
        briefingInProgress = true
routeBriefingStarted = initialBriefingAlreadyPlaying
        do {
            try location.start(onFix: { [weak self] fix in
                guard let self, revision == ticket, phase == .running else { return }; receive(fix)
            }, onFailure: { [weak self] failure in
                guard let self, revision == ticket, phase == .running else { return }; stop(message: failure.message)
            })
        } catch { stop(message: (error as? NavigationFailure ?? .locationUnavailable).message); return }
        guard phase == .running else { return }
        let briefing = WalkOnRouteBriefing.text(for: route, destinationName: destination.name, landmarks: landmarks)
        preparedRouteBriefing = briefing
if !routeBriefingAlreadyPrepared && !initialBriefingAlreadyPlaying { (initialBriefingSpeaker ?? speaker).prepareLatest(briefing) }
        if !initialGreetingAlreadySpoken {
            speakInitialBriefing(ticket: ticket)
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                guard let self, revision == ticket, phase == .running else { return }; checkFreshness()
            }
        }
        onChange?()
    }
    public func setMuted(_ value: Bool) {
        guard phase == .running || phase == .arriving else { return }
        muted = value
        if value { briefingInProgress = false; speaker.stop(); initialBriefingSpeaker?.stop(); if phase == .arriving { stop(); return } }
        onChange?()
    }
    public func repeatInstruction() {
guard phase == .running, !muted, !audioFailed, let fix = lastFix else { return }
        guard WalkingFixFreshness.isFresh(fix, nowMilliseconds: now()) else {
            guidance = engine.consume(fix, nowMilliseconds: now()); publish(allowSpeech: false); return
        }
guard !guidance.uncertain, !guidance.offRoute, let text = guidance.instruction else { return }
briefingInProgress = false
        speaker.speakLatest(text, completion: {})
    }
    public func stop(message: String? = nil) {
        guard phase != .finished, phase != .stopping else { return }
        if let message { self.message = message }
        revision = UUID(); briefingInProgress = false; phase = .stopping
        watchdog?.cancel(); watchdog = nil; arrivalDeadline?.cancel(); arrivalDeadline = nil
        enrichment?.cancel(); landmarkStatus = nil
        location.stop(); speaker.onFailure = nil; speaker.stop()
        initialBriefingSpeaker?.onFailure = nil; initialBriefingSpeaker?.stop()
        closing = Task { [self] in
            await speaker.close()
            await initialBriefingSpeaker?.close()
            phase = .finished; closing = nil; onChange?()
        }
        onChange?()
    }
    public func waitUntilStopped() async { await closing?.value }
    /// Notification actions are scoped to the original in-memory walk. They may
    /// never resurrect it, start a new route, or control a replacement session.
    @discardableResult public func handleControl(_ rawAction: String, sessionID: UUID) -> Bool {
        guard sessionID == id, phase == .running || phase == .arriving,
              let action = WalkingControlAction(rawValue: rawAction) else { return false }
        switch action {
        case .stop: stop()
        case .toggleMute: setMuted(!muted)
        case .repeatInstruction: repeatInstruction()
        }
        return true
    }
    /// Also used by deterministic tests; no fabricated fix is created on timeout.
    func checkFreshness() {
        if phase == .arriving {
            if let arrivedAt, now() - arrivedAt >= 12_000 { stop() }; return
        }
        guard phase == .running else { return }
        do { try location.validate() }
        catch { stop(message: (error as? NavigationFailure ?? .locationUnavailable).message); return }
        guard let fix = lastFix else {
            if now() - startedAt >= 60_000 { stop(message: "위치를 받지 못해 안내를 종료했어요. 위치 설정을 확인해 주세요.") }; return
        }
        if !WalkingFixFreshness.isFresh(fix, nowMilliseconds: now()) {
            guidance = engine.consume(fix, nowMilliseconds: now()); publish(allowSpeech: false)
        }
    }
    private func receive(_ fix: WalkingFix) {
        guard WalkingFixFreshness.shouldReplace(lastFix, candidate: fix, nowMilliseconds: now()) else { return }
        if WalkingFixFreshness.shouldDisplay(displayFix, candidate: fix, nowMilliseconds: now()) { displayFix = fix }
        lastFix = fix; guidance = engine.consume(fix, nowMilliseconds: now()); publish(allowSpeech: true)
        guard !enrichmentStarted, let enrichment,
              WalkingFixFreshness.isFresh(fix, nowMilliseconds: now()),
              fix.accuracyMeters.isFinite, fix.accuracyMeters > 0, fix.accuracyMeters <= 50 else { return }
        enrichmentStarted = true
        let searchTicket = revision
        landmarkStatus = "주변 건물·상호 확인 중"
        enrichment.start(route: route, currentLocation: fix.point, currentStepIndex: guidance.stepIndex ?? 0) { [weak self] landmarks in
            guard let self, searchTicket == self.revision, self.phase == .running else { return }
self.landmarks.merge(landmarks) { existing, _ in existing }
engine.updateLandmarks(self.landmarks); guidance = engine.state
            landmarkStatus = self.landmarks.isEmpty ? "주변 건물·상호 확인 중" : "현재 위치와 경로의 기준점을 안내에 반영했어요."
            onChange?()
        }
        onChange?()
    }
public func receiveMapNearbyPlaces(_ places: [PlaceCandidate], searchedAt point: NavigationPoint) {
guard phase == .running, let fix = lastFix,
      WalkingMath.distance(fix.point, point) <= 100,
      route.steps.indices.contains(guidance.stepIndex ?? 0) else { return }
let index = guidance.stepIndex ?? 0
let anchor = NavigationLandmarkAnchor(stepIndex: index, point: fix.point, localPath: [fix.point])
guard let place = NavigationLandmarks.select([anchor], candidates: [index: places])[index] else { return }
guard landmarks[index] != place else { return }
landmarks[index] = place
engine.updateLandmarks(landmarks); guidance = engine.state
landmarkStatus = "현재 위치와 경로의 기준점을 안내에 반영했어요."
onChange?()
}
    private func publish(allowSpeech: Bool) {
let decision = safety.decide(guidance, allowDirections: allowSpeech, muted: muted || audioFailed)
        if decision.cancelCurrent && !briefingInProgress { speaker.stop() }
        if guidance.arrived || guidance.routeEndReached {
            briefingInProgress = false; speaker.stop()
            enrichment?.cancel(); landmarkStatus = nil
            phase = .arriving; arrivedAt = now(); location.stop(); watchdog?.cancel(); watchdog = nil
            guard !muted, !audioFailed, let text = guidance.announcement else { stop(); return }
            let ticket = revision
            arrivalDeadline = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
                guard let self, revision == ticket, phase == .arriving else { return }; stop()
            }
            speaker.speakLatest(text) { [weak self] in
                guard let self, revision == ticket, phase == .arriving else { return }; stop()
            }
} else if briefingInProgress, let announcement = guidance.announcement, decision.allowDirection {
    pendingAnnouncement = announcement
} else if !briefingInProgress, let warning = decision.warning {
            speaker.speakLatest(warning, completion: {})
        } else if !briefingInProgress, decision.allowDirection, let text = guidance.announcement {
            speaker.speakLatest(text, completion: {})
        }
        onChange?()
    }

    private func speakInitialBriefing(ticket: UUID) {
        speaker.speakPreparedLatest("안내를 시작합니다.") { [weak self] in
            guard let self, revision == ticket, phase == .running, !muted, !audioFailed,
                  briefingInProgress else { return }
            speakRouteBriefing(ticket: ticket, prepared: true)
        }
    }

    public func continueInitialBriefing() {
        guard phase == .running, briefingInProgress, !routeBriefingStarted, !muted, !audioFailed else { return }
        speakRouteBriefing(ticket: revision, prepared: true)
    }

    public func completeInitialBriefing() {
        guard phase == .running, briefingInProgress, routeBriefingStarted, !muted, !audioFailed else { return }
        briefingInProgress = false
        if let pendingAnnouncement {
            self.pendingAnnouncement = nil
            speaker.speakLatest(pendingAnnouncement, completion: {})
        } else if lastFix != nil { repeatInstruction() }
    }

    private func speakRouteBriefing(ticket: UUID, prepared: Bool = false, retryOnPrimary: Bool = false) {
        guard !routeBriefingStarted || retryOnPrimary else { return }
        routeBriefingStarted = true
        let text = prepared ? preparedRouteBriefing ?? WalkOnRouteBriefing.text(
            for: route, destinationName: destination.name, landmarks: landmarks) :
            WalkOnRouteBriefing.text(for: route, destinationName: destination.name, landmarks: landmarks)
        let completion: @MainActor () -> Void = { [weak self] in
            guard let self, revision == ticket, phase == .running, !muted, !audioFailed,
                  briefingInProgress else { return }
            briefingInProgress = false
if let pendingAnnouncement {
    self.pendingAnnouncement = nil
    speaker.speakLatest(pendingAnnouncement, completion: {})
} else if lastFix != nil { repeatInstruction() }
        }
        let output = retryOnPrimary ? speaker : initialBriefingSpeaker ?? speaker
        if prepared && !retryOnPrimary { output.speakPreparedLatest(text, completion: completion) }
        else { output.speakLatest(text, completion: completion) }
    }
}
