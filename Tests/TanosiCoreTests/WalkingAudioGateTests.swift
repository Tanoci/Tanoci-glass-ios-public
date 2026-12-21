import Foundation
import XCTest
@testable import TanosiCore

final class WalkingAudioGateTests: XCTestCase {
    func testConversationQuietWindowExpiresAfterOneMinute() {
        let window = ConversationCueQuietWindow(startedAt: 10)
        XCTAssertFalse(window.hasBeenQuiet(for: 60, at: 69.9))
        XCTAssertTrue(window.hasBeenQuiet(for: 60, at: 70))
        XCTAssertFalse(window.hasBeenQuiet(for: 60, at: 70, since: 65))
        XCTAssertTrue(window.hasBeenQuiet(for: 60, at: 125, since: 65))
    }
    @MainActor func testWalkingAudioStandaloneOwnsOnlySpeakerUntilExactRelease() async throws {
        let activities = ActivityCoordinator(), gate = WalkingAudioGate(activities: ActivityCoordinator())
        // Exercise the actual shared owner, not a separate model of ownership.
        let shared = WalkingAudioGate(activities: activities)
        let cue = try XCTUnwrap(shared.reserve())
        XCTAssertFalse(cue.usesConversationSession); XCTAssertTrue(shared.busy)
        XCTAssertThrowsError(try activities.acquire(.translation, resources: [.speaker]))
        let microphone = try activities.acquire(.records, resources: [.microphone])
        let foreign = try XCTUnwrap(gate.reserve())
        shared.release(foreign); XCTAssertTrue(shared.busy)
        shared.release(cue); XCTAssertFalse(shared.busy)
        XCTAssertTrue(activities.owns(microphone))
        XCTAssertNoThrow(try activities.acquire(.navigation, resources: [.speaker]))
        gate.release(foreign)
    }
    @MainActor func testWalkingAudioConversationBorrowsWithoutReleasingMicrophoneOrSpeaker() async throws {
        let activities = ActivityCoordinator(), owner = UUID()
        let gate = WalkingAudioGate(activities: activities)
        let lease = try activities.acquire(.conversation, resources: [.microphone, .speaker])
        var retired = 0
        gate.attach(owner: owner, lease: lease, reserve: { true }, release: { retired += 1 })
        let cue = try XCTUnwrap(gate.reserve())
        XCTAssertTrue(cue.usesConversationSession); XCTAssertTrue(activities.owns(lease))
        XCTAssertThrowsError(try activities.acquire(.translation, resources: [.speaker]))
        XCTAssertThrowsError(try activities.acquire(.records, resources: [.microphone]))
        XCTAssertNil(gate.reserve()); XCTAssertEqual(retired, 0)
        gate.release(cue); gate.release(cue)
        XCTAssertEqual(retired, 1); XCTAssertTrue(activities.owns(lease))
    }
    @MainActor func testWalkingAudioBusyConversationDoesNotFallBackOrStealResources() async throws {
        let activities = ActivityCoordinator(), gateOwner = UUID()
        let gate = WalkingAudioGate(activities: activities)
        let lease = try activities.acquire(.conversation, resources: [.microphone, .speaker])
        gate.attach(owner: gateOwner, lease: lease, reserve: { false }, release: { XCTFail("not reserved") })
        XCTAssertNil(gate.reserve()); XCTAssertFalse(gate.busy); XCTAssertTrue(activities.owns(lease))
    }
    @MainActor func testWalkingAudioDetachedCueRetiresOriginalOwnerExactlyOnce() async throws {
        let activities = ActivityCoordinator(), firstOwner = UUID(), nextOwner = UUID()
        let gate = WalkingAudioGate(activities: activities)
        let lease = try activities.acquire(.conversation, resources: [.microphone, .speaker])
        var old = 0, next = 0
        gate.attach(owner: firstOwner, lease: lease, reserve: { true }, release: { old += 1 })
        let first = try XCTUnwrap(gate.reserve())
        gate.detach(owner: firstOwner)
        gate.attach(owner: nextOwner, lease: lease, reserve: { true }, release: { next += 1 })
        gate.detach(owner: firstOwner)
        gate.release(first); XCTAssertEqual(old, 1); XCTAssertEqual(next, 0)
        let second = try XCTUnwrap(gate.reserve())
        gate.release(first); XCTAssertTrue(gate.busy); XCTAssertEqual(next, 0)
        gate.release(second); XCTAssertEqual(next, 1)
    }
    @MainActor func testWalkingAudioCannotBorrowTranslationOrIncompleteLease() async throws {
        for feature in [AppFeature.translation, .conversation] {
            let activities = ActivityCoordinator(), gateOwner = UUID()
            let gate = WalkingAudioGate(activities: activities)
            let resources: Set<SharedResource> = feature == .conversation ? [.speaker] : [.microphone, .speaker]
            let lease = try activities.acquire(feature, resources: resources)
            gate.attach(owner: gateOwner, lease: lease, reserve: { XCTFail("invalid participant"); return true }, release: {})
            XCTAssertNil(gate.reserve())
        }
    }
    @MainActor func testWalkingAudioStaleParentNeverBorrowsReplacement() async throws {
        let activities = ActivityCoordinator(), gate = WalkingAudioGate(activities: ActivityCoordinator())
        let shared = WalkingAudioGate(activities: activities)
        let old = try activities.acquire(.conversation, resources: [.microphone, .speaker])
        shared.attach(owner: UUID(), lease: old, reserve: { XCTFail("stale parent"); return true }, release: {})
        activities.release(old)
        let next = try activities.acquire(.translation, resources: [.microphone, .speaker])
        XCTAssertNil(shared.reserve()); XCTAssertTrue(activities.owns(next)); XCTAssertFalse(gate.busy)
    }
    @MainActor func testWalkingAudioReentrantReservationCannotAcquireTwice() async throws {
        let activities = ActivityCoordinator()
        let gate = WalkingAudioGate(activities: activities)
        let lease = try activities.acquire(.conversation, resources: [.microphone, .speaker])
        gate.attach(owner: UUID(), lease: lease, reserve: { XCTAssertNil(gate.reserve()); return true }, release: {})
        let cue = try XCTUnwrap(gate.reserve()); gate.release(cue)
    }
    @MainActor func testWalkingAudioParentDetachedDuringReservationRollsBack() async throws {
        let activities = ActivityCoordinator(), owner = UUID()
        let gate = WalkingAudioGate(activities: activities)
        let lease = try activities.acquire(.conversation, resources: [.microphone, .speaker])
        var retired = 0
        gate.attach(owner: owner, lease: lease, reserve: { gate.detach(owner: owner); return true }, release: { retired += 1 })
        XCTAssertNil(gate.reserve()); XCTAssertFalse(gate.busy); XCTAssertEqual(retired, 1)
    }
    func testWalkingCueWaitsSevenHundredMillisecondsAfterStartAndEnergy() {
        var window = ConversationCueQuietWindow(startedAt: 10)
        XCTAssertFalse(window.allowsCue(at: 10.69, turnInProgress: false, playing: false))
        XCTAssertTrue(window.allowsCue(at: 10.71, turnInProgress: false, playing: false))
        window.observe(Data([0, 128]), at: 11) // Int16.min must not overflow.
        XCTAssertFalse(window.allowsCue(at: 11.69, turnInProgress: false, playing: false))
        XCTAssertTrue(window.allowsCue(at: 11.71, turnInProgress: false, playing: false))
    }
    func testWalkingCueEnergyUsesMeanSquareAndStrictThreshold() {
        var window = ConversationCueQuietWindow(startedAt: 0)
        window.observe(Data([88, 2]), at: 2) // Exactly 600: not voice.
        XCTAssertTrue(window.allowsCue(at: 2, turnInProgress: false, playing: false))
        window.observe(Data([89, 2]), at: 2) // 601.
        XCTAssertFalse(window.allowsCue(at: 2, turnInProgress: false, playing: false))
        window.observe(Data([89, 2, 0, 0]), at: 3) // Half quiet: below mean threshold.
        XCTAssertTrue(window.allowsCue(at: 3, turnInProgress: false, playing: false))
    }
    func testWalkingCueRejectsBusyTurnPlaybackAndInvalidClock() {
        let window = ConversationCueQuietWindow(startedAt: 10)
        XCTAssertFalse(window.allowsCue(at: 20, turnInProgress: true, playing: false))
        XCTAssertFalse(window.allowsCue(at: 20, turnInProgress: false, playing: true))
        for now in [Double.nan, .infinity, -.infinity, 9] {
            XCTAssertFalse(window.allowsCue(at: now, turnInProgress: false, playing: false))
        }
        XCTAssertFalse(ConversationCueQuietWindow(startedAt: .nan).allowsCue(at: 20, turnInProgress: false, playing: false))
    }
    func testWalkingCueMalformedPCMDoesNotPoisonClock() {
        var window = ConversationCueQuietWindow(startedAt: 0)
        for pcm in [Data(), Data([255]), Data(repeating: 127, count: 3_202)] { window.observe(pcm, at: 2) }
        window.observe(Data([255, 127]), at: .nan)
        XCTAssertTrue(window.allowsCue(at: 2, turnInProgress: false, playing: false))
    }
}
