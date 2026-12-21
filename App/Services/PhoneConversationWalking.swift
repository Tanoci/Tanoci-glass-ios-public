import Foundation
import TanosiCore

/// Foreground conversation route owner. Screen navigation is not required, and
/// cancelling preparation never claims to stop a walk that already started.
@MainActor final class PhoneConversationWalking {
    private let location: any NavigationLocating, provider: any NavigationRouteProviding
    private let state: @MainActor () async throws -> MainLocationState
    private let consented: @MainActor () -> Bool, current: @MainActor () -> Bool
    private let retirePrevious: @MainActor () async throws -> Void
    private let progress: @MainActor (NavigationRoutePhase) -> Void
    private let prepared: @MainActor (ConversationWalkingStart) -> Void
    private let start: @MainActor (ConversationWalkingStart) -> Bool
    private let ready: @MainActor (ConversationWalkingStart) async throws -> Bool
    private let preparationMS: Int, readinessMS: Int
    private var job: Task<ConversationWalkingResult,Error>?, generation = UUID()
    var isBusy: Bool { job != nil }
    init(location: any NavigationLocating, provider: any NavigationRouteProviding,
         state: @escaping @MainActor () async throws -> MainLocationState,
         consented: @escaping @MainActor () -> Bool, current: @escaping @MainActor () -> Bool,
         retirePrevious: @escaping @MainActor () async throws -> Void,
         progress: @escaping @MainActor (NavigationRoutePhase) -> Void,
         prepared: @escaping @MainActor (ConversationWalkingStart) -> Void,
         start: @escaping @MainActor (ConversationWalkingStart) -> Bool,
         ready: @escaping @MainActor (ConversationWalkingStart) async throws -> Bool,
         preparationMS: Int = 22_000, readinessMS: Int = 1_500) {
        self.location = location; self.provider = provider; self.state = state; self.consented = consented; self.current = current
        self.retirePrevious = retirePrevious; self.progress = progress; self.prepared = prepared; self.start = start; self.ready = ready
        self.preparationMS = preparationMS; self.readinessMS = readinessMS
    }
    func cancel() { generation = UUID(); job?.cancel(); location.cancel() }
    func run(_ place: PlaceCandidate) async throws -> ConversationWalkingResult {
        try Task.checkCancellation()
        guard job == nil else { return .init(failure:.busy) }
        let ticket = generation
        let starter = try ConversationWalkingStarter(accessError:{ [self] in
            try require(ticket)
            guard consented() else { return .serverConsentRequired }
            let facts = try await state(); try require(ticket)
            if !facts.foreground { return .foregroundRequired }
            if facts.servicesEnabled == false { return .locationServicesDisabled }
            if facts.permission != .precise { return .preciseLocationRequired }
            return nil
        },prepare:{ [self] candidate in
            try require(ticket); try await retirePrevious(); try require(ticket)
            progress(.locating)
            let origin = try await location.currentPoint(); try require(ticket)
            progress(.loading)
            let routes: [NavigationRoute]
            do {
                routes = try await provider.routes(origin:origin,destination:candidate,mode:.walk,walkingMode:.broadFirst)
            } catch let failure as NavigationFailure where failure == .destinationUnavailable || failure == .noRoute {
                try require(ticket)
                do {
                    routes = try await provider.routes(origin:origin,destination:candidate,mode:.walk,walkingMode:.shortest)
                } catch {
                    try require(ticket)
                    if let next = error as? NavigationFailure,
                       next == .destinationUnavailable || next == .noRoute { throw failure }
                    throw error
                }
            }
            try require(ticket)
            guard (1...3).contains(routes.count), routes.allSatisfy({ $0.mode == .walk }), let route = routes.first else { throw NavigationFailure.noRoute }
            let value = ConversationWalkingStart(id:UUID(),destination:candidate,origin:origin,route:route)
            prepared(value); progress(.ready); return value
        },start:{ [self] value in
            guard !Task.isCancelled, generation == ticket, current(), consented() else { return false }
            return start(value)
        },ready:{ [self] value in try require(ticket); return try await ready(value) },preparationMS:preparationMS,readinessMS:readinessMS)
        let task = Task { try await starter.start(place) }; job = task
        defer { job = nil; location.cancel() }
        return try await withTaskCancellationHandler {
            let result = try await task.value; try require(ticket)
            if result.failure != nil { progress(.failed) }
            return result
        } onCancel: { task.cancel() }
    }
    private func require(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard generation == ticket, current() else { throw CancellationError() }
    }
}
