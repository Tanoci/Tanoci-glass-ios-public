import Foundation

@MainActor public protocol NavigationLocating: AnyObject {
    func currentPoint() async throws -> NavigationPoint
    func cancel()
}
public protocol NavigationRouteProviding: Sendable {
    func routes(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode) async throws -> [NavigationRoute]
    func routes(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode,
                walkingMode: WalkingRouteMode) async throws -> [NavigationRoute]
}
public extension NavigationRouteProviding {
    func routes(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode,
                walkingMode: WalkingRouteMode) async throws -> [NavigationRoute] {
        guard mode != .walk || walkingMode == .broadFirst else { throw NavigationFailure.unavailable }
        return try await routes(origin: origin, destination: destination, mode: mode)
    }
}
public enum NavigationRoutePhase: Equatable, Sendable { case idle, locating, loading, ready, failed }

/// Explicit foreground preview request. Selection, consent and lifetime share one
/// epoch; even a non-cooperative platform/provider cannot publish a retired result.
@MainActor public final class NavigationRoutePlanner {
    public private(set) var phase: NavigationRoutePhase = .idle
    public private(set) var routes: [NavigationRoute] = []
    public private(set) var walkingRoutesByMode: [WalkingRouteMode: NavigationRoute] = [:]
    public private(set) var selectedWalkingMode: WalkingRouteMode?
    public private(set) var walkingModeFailures: [WalkingRouteMode: NavigationFailure] = [:]
    public private(set) var loadingWalkingMode: WalkingRouteMode?
    public private(set) var destination: PlaceCandidate?
    public private(set) var origin: NavigationPoint?
    public private(set) var mode: TravelMode = .walk
    public private(set) var failure: NavigationFailure?
    public var onChange: (@MainActor () -> Void)?
    private let location: any NavigationLocating
    private let provider: any NavigationRouteProviding
    private let consent: NavigationConsentGate
    private var revision = UUID()
    private var task: Task<Void, Never>?
    private var modeTask: Task<Void, Never>?
    private var walkingModeChosenByUser = false
    public init(location: any NavigationLocating, provider: any NavigationRouteProviding, consent: NavigationConsentGate) {
        self.location = location; self.provider = provider; self.consent = consent
    }
    public func preview(_ place: PlaceCandidate, mode: TravelMode, walkingMode: WalkingRouteMode = .broadFirst,
                        manualOrigin: NavigationPoint? = nil, allWalkingModes: Bool = false,
                        onReady: (@MainActor ([NavigationRoute]) -> Void)? = nil) {
        cancel(); destination = place; self.mode = mode
        let consentTicket: UUID
        do {
            guard consent.granted else { throw NavigationFailure.routeConsentRequired }
            consentTicket = try consent.ticket()
            _ = try NavigationPoint(latitude: place.latitude, longitude: place.longitude)
            _ = try NavigationInput.query(place.name)
        } catch { phase = .failed; failure = error as? NavigationFailure ?? .invalidInput; onChange?(); return }
        let ticket = revision; phase = manualOrigin == nil ? .locating : .loading; onChange?()
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try require(ticket, consentTicket)
                let point: NavigationPoint
                if let manualOrigin { point = manualOrigin }
                else { point = try await location.currentPoint() }
                try require(ticket, consentTicket)
                origin = point
                phase = .loading; onChange?()
                if mode == .walk && allWalkingModes {
                    let provider = self.provider
                    var found: [WalkingRouteMode: NavigationRoute] = [:]
                    var failures: [WalkingRouteMode: NavigationFailure] = [:]
                    // One Firebase callable at a time avoids competing route requests for the same user quota.
                    for choice in WalkingRouteMode.allCases {
                        try require(ticket, consentTicket)
                        loadingWalkingMode = choice
                        onChange?()
                        for attempt in 0..<2 {
                            do {
                                let result = try await provider.routes(origin: point, destination: place, mode: .walk, walkingMode: choice)
                                try require(ticket, consentTicket)
                                guard let route = result.first, route.mode == .walk else { throw NavigationFailure.noRoute }
                                found[choice] = route
                                walkingRoutesByMode[choice] = route
                                if phase != .ready {
                                    routes = [route]
                                    selectedWalkingMode = choice
                                    phase = .ready
                                    onChange?()
                                    if revision == ticket { onReady?(routes) }
                                } else { onChange?() }
                                break
                            } catch is CancellationError { throw CancellationError() }
                            catch {
                                let failure = error as? NavigationFailure ?? .network
                                if attempt == 0, [.timeout, .network, .rateLimit, .unavailable].contains(failure) {
                                    try await Task.sleep(for: .milliseconds(choice == .shortest ? 450 : 850))
                                    continue
                                }
                                failures[choice] = failure
                                walkingModeFailures[choice] = failure
                                onChange?()
                            }
                        }
                    }
                    loadingWalkingMode = nil
                    try require(ticket, consentTicket)
                    guard !found.isEmpty else { throw failures[walkingMode] ?? .noRoute }
                    walkingRoutesByMode = found
                    walkingModeFailures = failures
                    guard let selected = found[walkingMode] ?? WalkingRouteMode.allCases.compactMap({ found[$0] }).first else { throw NavigationFailure.noRoute }
                    if !walkingModeChosenByUser {
                        routes = [selected]
                        selectedWalkingMode = found[walkingMode] == nil
                            ? WalkingRouteMode.allCases.first(where: { found[$0] != nil }) : walkingMode
                    }
                } else {
                    let result = try await provider.routes(origin: point, destination: place, mode: mode, walkingMode: walkingMode)
                    try require(ticket, consentTicket)
                    guard !result.isEmpty else { throw NavigationFailure.noRoute }
                    guard result.count <= 3, result.allSatisfy({ $0.mode == mode }) else { throw NavigationFailure.invalidResponse }
                    routes = result
                    if mode == .walk, let first = result.first {
                        walkingRoutesByMode[walkingMode] = first
                        selectedWalkingMode = walkingMode
                    }
                }
                phase = .ready
            } catch is CancellationError { return }
            catch {
                guard revision == ticket else { return }
                loadingWalkingMode = nil
                failure = consent.granted ? (error as? NavigationFailure ?? .network) : .routeConsentRequired
                phase = .failed
            }
            guard revision == ticket else { return }; task = nil; onChange?()
            // A UI observer may cancel/reselect synchronously. Never hand its
            // retired route to an automatic guidance start after that callback.
            if revision == ticket, phase == .ready, !(mode == .walk && allWalkingModes) { onReady?(routes) }
        }
    }
    public func selectWalkingMode(_ mode: WalkingRouteMode) -> Bool {
        guard phase == .ready, let route = walkingRoutesByMode[mode] else { return false }
        routes = [route]; selectedWalkingMode = mode; walkingModeChosenByUser = true; onChange?(); return true
    }
    public func loadWalkingMode(_ choice: WalkingRouteMode, onReady: @escaping @MainActor () -> Void) -> Bool {
        guard phase == .ready, mode == .walk, walkingRoutesByMode[choice] == nil,
              loadingWalkingMode == nil, let origin, let destination,
              let consentTicket = try? consent.ticket() else { return false }
        let ticket = revision
        loadingWalkingMode = choice
        onChange?()
        modeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var result: [NavigationRoute] = []
                for attempt in 0..<2 {
                    do {
                        result = try await provider.routes(origin: origin, destination: destination,
                                                           mode: .walk, walkingMode: choice)
                        break
                    } catch let failure as NavigationFailure where attempt == 0 &&
                        [.timeout, .network, .rateLimit, .unavailable].contains(failure) {
                        try await Task.sleep(for: .milliseconds(850))
                    }
                }
                try require(ticket, consentTicket)
                guard let route = result.first, route.mode == .walk else { throw NavigationFailure.noRoute }
                walkingRoutesByMode[choice] = route
                walkingModeFailures.removeValue(forKey: choice)
                routes = [route]
                selectedWalkingMode = choice
                onReady()
            } catch is CancellationError {
                guard revision == ticket else { return }
                walkingModeFailures[choice] = .network
            } catch {
                guard revision == ticket else { return }
                walkingModeFailures[choice] = error as? NavigationFailure ?? .network
            }
            guard revision == ticket else { return }
            loadingWalkingMode = nil
            modeTask = nil
            onChange?()
        }
        return true
    }
    public func cancel() {
        revision = UUID(); task?.cancel(); task = nil; modeTask?.cancel(); modeTask = nil; location.cancel()
        walkingModeChosenByUser = false
        routes = []; walkingRoutesByMode = [:]; selectedWalkingMode = nil; walkingModeFailures = [:]; loadingWalkingMode = nil
        destination = nil; origin = nil; failure = nil; phase = .idle; onChange?()
    }
    private func require(_ ticket: UUID, _ consentTicket: UUID) throws {
        try Task.checkCancellation(); guard revision == ticket else { throw CancellationError() }
        try consent.require(consentTicket)
    }
}
