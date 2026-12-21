import Foundation
import XCTest
import CoreLocation
import UIKit
import TanosiCore
@testable import ConversationWalkingHarness

@MainActor private final class Fix: NavigationLocating {
    var calls = 0, cancels = 0
    var read: (() async throws -> NavigationPoint)?
    func currentPoint() async throws -> NavigationPoint { calls += 1; return try await read?() ?? NavigationPoint(latitude:37.5,longitude:127.1) }
    func cancel() { cancels += 1 }
}
@MainActor private final class Routes: NavigationRouteProviding {
    var calls = 0
    var requestedModes: [WalkingRouteMode] = []
    var broadRouteUnavailable = false
    var cancelShortest = false
    var shortestFailure: NavigationFailure?
    var read: (() async throws -> [NavigationRoute])?
    func routes(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode) async throws -> [NavigationRoute] {
        calls += 1; XCTAssertEqual(mode,.walk); XCTAssertEqual(destination,NavigationFixtures.place)
        return try await read?() ?? NavigationFixtures.routes()
    }
    func routes(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode,
                walkingMode: WalkingRouteMode) async throws -> [NavigationRoute] {
        requestedModes.append(walkingMode)
        if broadRouteUnavailable && walkingMode == .broadFirst { throw NavigationFailure.destinationUnavailable }
        if cancelShortest && walkingMode == .shortest { throw CancellationError() }
        if walkingMode == .shortest, let shortestFailure { throw shortestFailure }
        return try await routes(origin: origin, destination: destination, mode: mode)
    }
}
@MainActor private final class State {
    let fix = Fix(), routes = Routes()
    var consent = true, current = true, foreground = true, services = true, permission = MainLocationState.Permission.precise
    var retired = 0, starts = 0, phases: [NavigationRoutePhase] = [], prepared: ConversationWalkingStart?
    var retire: (() async throws -> Void)?, readiness: (() async throws -> Bool)?
    func controller(milliseconds: Int = 1000) -> PhoneConversationWalking {
        .init(location:fix,provider:routes,state:{ [self] in .init(permission:permission,servicesEnabled:services,foreground:foreground,backgroundGranted:false,sessionReady:false,canRequestPermission:false) },
            consented:{ self.consent },current:{ self.current },retirePrevious:{ self.retired += 1; try await self.retire?() },
            progress:{ self.phases.append($0) },prepared:{ self.prepared = $0 },start:{ _ in self.starts += 1; return true },
            ready:{ _ in try await self.readiness?() ?? true },preparationMS:milliseconds,readinessMS:20)
    }
}
@MainActor final class ConversationWalkingTests: XCTestCase {
    private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<2000 { if predicate() { return }; try await Task.sleep(nanoseconds:1_000_000) }
        XCTFail("callback not ready"); throw CLError(.network)
    }
    private func cancelled<T>(_ task: Task<T,Error>) async {
        do { _ = try await task.value; XCTFail("cancelled work returned") } catch is CancellationError {} catch { XCTFail("wrong cancellation: \(error)") }
    }
    func testControllerUsesActualFixAndRouteWithoutScreenNavigation() async throws {
        let state = State(), controller = state.controller()
        let result = try await controller.run(NavigationFixtures.place)
        XCTAssertTrue(result.guidanceStarted); XCTAssertEqual(state.retired,1); XCTAssertEqual(state.fix.calls,1)
        XCTAssertEqual(state.routes.calls,1); XCTAssertEqual(state.starts,1); XCTAssertEqual(state.phases,[.locating,.loading,.ready])
        XCTAssertEqual(state.prepared?.destination,NavigationFixtures.place); XCTAssertEqual(state.prepared?.origin.latitude,37.5)
        XCTAssertFalse(controller.isBusy); XCTAssertEqual(state.fix.cancels,1)
    }
    func testFallsBackToShortestWhenRecommendedRouteCannotReachDestination() async throws {
        let state = State()
        state.routes.broadRouteUnavailable = true
        let result = try await state.controller().run(NavigationFixtures.place)
        XCTAssertTrue(result.guidanceStarted)
        XCTAssertEqual(state.routes.requestedModes, [.broadFirst, .shortest])
    }
    func testFallbackCancellationDoesNotBecomeDestinationFailure() async throws {
        let state = State()
        state.routes.broadRouteUnavailable = true
        state.routes.cancelShortest = true
        do {
            _ = try await state.controller().run(NavigationFixtures.place)
            XCTFail("Cancelled fallback returned a route")
        } catch is CancellationError {
            XCTAssertEqual(state.routes.requestedModes, [.broadFirst, .shortest])
        }
    }
    func testFallbackReportsNewServiceError() async throws {
        let state = State()
        state.routes.broadRouteUnavailable = true
        state.routes.shortestFailure = .rateLimit
        let result = try await state.controller().run(NavigationFixtures.place)
        XCTAssertEqual(result.failure, .preparationFailed)
        XCTAssertEqual(result.detail, NavigationFailure.rateLimit.message)
    }
    func testPreflightFailuresNeverRetireOrLocate() async throws {
        for failure in [ConversationWalkingFailure.serverConsentRequired,.foregroundRequired,.preciseLocationRequired,.locationServicesDisabled] {
            let state = State()
            switch failure { case .serverConsentRequired:state.consent=false; case .foregroundRequired:state.foreground=false
            case .preciseLocationRequired:state.permission = .approximate; default:state.services=false }
            let result = try await state.controller().run(NavigationFixtures.place)
            XCTAssertEqual(result.failure,failure); XCTAssertEqual(state.retired,0); XCTAssertEqual(state.fix.calls,0); XCTAssertEqual(state.starts,0)
        }
    }
    func testPreviousAudioRetiresBeforeNewFixAndDeadlineCancelsWaiting() async throws {
        let state = State(); var cancelled = false
        state.retire = { do { try await Task.sleep(nanoseconds:10_000_000_000) } catch { cancelled=true; throw error } }
        let result = try await state.controller(milliseconds:20).run(NavigationFixtures.place)
        XCTAssertEqual(result.failure,.preparationTimeout); XCTAssertTrue(cancelled); XCTAssertEqual(state.fix.calls,0); XCTAssertEqual(state.starts,0)
    }
    func testLateProviderCannotStartAndOwnerRemainsBusyUntilRetired() async throws {
        let state = State(); var continuation: CheckedContinuation<[NavigationRoute],Error>?
        state.routes.read = { try await withCheckedThrowingContinuation { continuation = $0 } }
        let controller = state.controller(), task = Task { try await controller.run(NavigationFixtures.place) }
        try await wait { continuation != nil }; controller.cancel()
        let busy = try await controller.run(NavigationFixtures.place); XCTAssertEqual(busy.failure,.busy)
        continuation?.resume(returning:try NavigationFixtures.routes()); await cancelled(task)
        XCTAssertEqual(state.starts,0); XCTAssertNil(state.prepared); XCTAssertFalse(controller.isBusy)
    }
    func testConsentRevokedDuringProviderCannotStart() async throws {
        let state = State(); state.routes.read = { state.consent=false; return try NavigationFixtures.routes() }
        let result = try await state.controller().run(NavigationFixtures.place)
        XCTAssertEqual(result.failure,.serverConsentRequired); XCTAssertEqual(state.starts,0)
    }
    func testInvalidOrEmptyProviderRoutesFailWithoutStart() async throws {
        for routes in [[],try NavigationFixtures.routes(.transit)] {
            let state = State(); state.routes.read = { routes }
            let result = try await state.controller().run(NavigationFixtures.place)
            XCTAssertEqual(result.failure,.preparationFailed); XCTAssertEqual(state.starts,0); XCTAssertNil(state.prepared)
        }
    }
    func testReadinessTimeoutIsRequestedButNotStartedAndDoesNotRetry() async throws {
        let state = State(); state.readiness = { try await Task.sleep(nanoseconds:10_000_000_000); return true }
        let result = try await state.controller().run(NavigationFixtures.place)
        XCTAssertNil(result.failure); XCTAssertTrue(result.startRequested); XCTAssertFalse(result.guidanceStarted); XCTAssertEqual(state.starts,1)
    }
    func testCancelAfterStartKeepsAcceptedStartWithoutReturningLateSuccess() async throws {
        let state = State(); var waiting = false
        state.readiness = { waiting=true; try await Task.sleep(nanoseconds:10_000_000_000); return true }
        let controller = state.controller(), task = Task { try await controller.run(NavigationFixtures.place) }
        try await wait { waiting }; task.cancel(); await cancelled(task)
        XCTAssertEqual(state.starts,1); XCTAssertFalse(controller.isBusy)
    }
    private func setup(_ status: CLAuthorizationStatus = .authorizedWhenInUse, accuracy: CLAccuracyAuthorization = .fullAccuracy) {
        CLLocationManager.instances=[]; CLLocationManager.status=status; CLLocationManager.accuracy=accuracy
        UIApplication.shared.applicationState = .active
    }
    func testConversationLocationNeverPromptsForMissingPermission() async throws {
        for status in [CLAuthorizationStatus.notDetermined,.denied,.restricted] {
            setup(status); let location = NavigationLocation(requestsPermission:false)
            do { _ = try await location.currentPoint(); XCTFail("missing permission accepted") } catch { XCTAssertEqual(error as? NavigationFailure,.locationDenied) }
            let manager = try XCTUnwrap(CLLocationManager.instances.last); XCTAssertEqual(manager.prompts,0); XCTAssertEqual(manager.starts,0); XCTAssertNil(manager.delegate)
        }
    }
    func testManualLocationStillPromptsThenReadsFreshFix() async throws {
        setup(.notDetermined); let location = NavigationLocation(), task = Task { try await location.currentPoint() }
        try await wait { CLLocationManager.instances.last?.prompts == 1 }; let manager = CLLocationManager.instances.last!
        manager.authorize(.authorizedWhenInUse); XCTAssertEqual(manager.starts,1)
        manager.send([.init(latitude:37.5,longitude:127.1)]); let point = try await task.value
        XCTAssertEqual(point.latitude,37.5); XCTAssertNil(manager.delegate)
    }
    func testConversationLocationRejectsReducedAccuracyWithoutPrompt() async throws {
        setup(accuracy:.reducedAccuracy)
        do { _ = try await NavigationLocation(requestsPermission:false).currentPoint(); XCTFail("coarse permission accepted") }
        catch { XCTAssertEqual(error as? NavigationFailure,.locationImprecise) }
        XCTAssertEqual(CLLocationManager.instances.last?.prompts,0); XCTAssertEqual(CLLocationManager.instances.last?.starts,0)
    }
    func testLocationRechecksForegroundPermissionAndAccuracyAtFix() async throws {
        for failure in [NavigationFailure.locationUnavailable,.locationDenied,.locationImprecise] {
            setup(); let location = NavigationLocation(requestsPermission:false), task = Task { try await location.currentPoint() }
            try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
            switch failure { case .locationUnavailable:UIApplication.shared.applicationState = .background
            case .locationDenied:manager.authorizationStatus = .denied; default:manager.accuracyAuthorization = .reducedAccuracy }
            manager.send([.init()])
            do { _ = try await task.value; XCTFail("revoked state accepted") } catch { XCTAssertEqual(error as? NavigationFailure,failure) }
            XCTAssertNil(manager.delegate)
        }
    }
    func testLocationCancellationFencesOldManager() async throws {
        setup(); let location = NavigationLocation(requestsPermission:false), first = Task { try await location.currentPoint() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let old = CLLocationManager.instances.last!
        first.cancel(); await cancelled(first)
        let second = Task { try await location.currentPoint() }
        try await wait { CLLocationManager.instances.count == 2 && CLLocationManager.instances.last?.starts == 1 }
        location.locationManager(old,didUpdateLocations:[.init(latitude:36)])
        CLLocationManager.instances.last!.send([.init(latitude:37.5)]); let point = try await second.value
        XCTAssertEqual(point.latitude,37.5); XCTAssertNil(old.delegate)
    }
    func testLocationIgnoresInvalidFixesAndChoosesNewestAcceptableFix() async throws {
        setup(); let location = NavigationLocation(requestsPermission:false), task = Task { try await location.currentPoint() }
        try await wait { CLLocationManager.instances.last?.starts == 1 }; let manager = CLLocationManager.instances.last!
        manager.send([.init(accuracy:1000),.init(age:1000),.init(latitude:91)])
        XCTAssertNotNil(manager.delegate)
        manager.send([.init(latitude:37.6,age:1),.init(latitude:37.4,age:10)])
        let point = try await task.value; XCTAssertEqual(point.latitude,37.6)
    }
}
