import XCTest
@testable import TanosiCore

final class PhotoSpeechPlanTests: XCTestCase {
    func testSpeechPlanRejectsEmptyAndOversizedText() {
        for value in ["", " \n\t", String(repeating: "가", count: 32_769)] {
            XCTAssertThrowsError(try PhotoSpeechPlan(value))
        }
    }
    func testSpeechPlanPreservesBoundedUnicodeAndWhitespace() throws {
        let value = String(repeating: "가나다 😀\n", count: 4_000)
        let plan = try PhotoSpeechPlan(value)
        XCTAssertEqual(plan.chunks.joined(), value)
        XCTAssertTrue(plan.chunks.allSatisfy { !$0.isEmpty && $0.utf16.count <= 500 })
        XCTAssertFalse(plan.chunks.joined().contains("�"))
    }
    func testSpeechPlanSplitsAtNearbySentenceBoundary() throws {
        let sentence = String(repeating: "가", count: 299) + "."
        let plan = try PhotoSpeechPlan(sentence + String(repeating: "나", count: 400))
        XCTAssertEqual(plan.chunks, [sentence, String(repeating: "나", count: 400)])
    }
    func testSpeechPlanHandlesNoDelimiterAndSurrogateAtBoundary() throws {
        let value = String(repeating: "가", count: 499) + "😀" + String(repeating: "나", count: 499)
        let plan = try PhotoSpeechPlan(value)
        XCTAssertEqual(plan.chunks.map { $0.utf16.count }, [499, 500, 1])
        XCTAssertEqual(plan.chunks.joined(), value)
    }
}

@MainActor private final class PhotoSpeechFixture: PhotoSpeechPort {
    var plans: [PhotoSpeechPlan] = []
    var callbacks: [@MainActor () -> Void] = []
    var retirement: CheckedContinuation<Void, any Error>?
    var stopCalls = 0
    func play(_ plan: PhotoSpeechPlan, started: @escaping @MainActor () -> Void) async throws {
        plans.append(plan); callbacks.append(started)
        // Deliberately ignores task cancellation: models delayed physical cleanup.
        try await withCheckedThrowingContinuation { retirement = $0 }
    }
    func stop() { stopCalls += 1 }
    func finish(_ error: (any Error)? = nil) {
        let callback = retirement; retirement = nil
        if let error { callback?.resume(throwing: error) } else { callback?.resume() }
    }
}

@MainActor final class PhotoSpeechSessionTests: XCTestCase {
    private func until(_ predicate: @MainActor () -> Bool) async {
        for _ in 0..<400 {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(predicate())
    }
    func testSpeechStartsOnlyOnPhysicalStartAndFinishesAfterRetirement() async throws {
        let port = PhotoSpeechFixture(), activities = ActivityCoordinator()
        let session = PhotoSpeechSession(port: port, activities: activities)
        session.speak("답변"); await until { port.plans.count == 1 }
        XCTAssertEqual(session.phase, .waiting)
        XCTAssertThrowsError(try activities.acquire(.records, resources: [.speaker]))
        port.callbacks[0](); XCTAssertEqual(session.phase, .speaking)
        port.finish(); await until { session.phase == .finished }
        let lease = try activities.acquire(.records, resources: [.speaker]); activities.release(lease)
    }
    func testLatestPendingAnswerReplacesAllIntermediateRequestsWithoutOverlapping() async throws {
        let port = PhotoSpeechFixture(), activities = ActivityCoordinator()
        let session = PhotoSpeechSession(port: port, activities: activities)
        session.speak("처음"); await until { port.plans.count == 1 }
        for index in 0..<100 { session.speak("답변 \(index)") }
        XCTAssertEqual(port.plans.count, 1)
        XCTAssertThrowsError(try activities.acquire(.conversation, resources: [.speaker]))
        port.finish(); await until { port.plans.count == 2 }
        XCTAssertEqual(port.plans[1].chunks.joined(), "답변 99")
        port.callbacks[0](); XCTAssertEqual(session.phase, .waiting)
        port.callbacks[1](); XCTAssertEqual(session.phase, .speaking)
        port.finish(); await until { session.phase == .finished }
    }
    func testStopHoldsSpeakerUntilPhysicalRetirementAndIgnoresLateStart() async throws {
        let port = PhotoSpeechFixture(), activities = ActivityCoordinator()
        let session = PhotoSpeechSession(port: port, activities: activities)
        session.speak("답변"); await until { port.plans.count == 1 }
        session.stop(); port.callbacks[0]()
        XCTAssertEqual(session.phase, .stopping)
        XCTAssertThrowsError(try activities.acquire(.translation, resources: [.speaker]))
        port.finish(); await until { session.phase == .idle }
        XCTAssertNil(session.failure)
        let lease = try activities.acquire(.translation, resources: [.speaker]); activities.release(lease)
    }
    func testBusyOwnerIsNotReleasedAndNoOutputStarts() async throws {
        let port = PhotoSpeechFixture(), activities = ActivityCoordinator()
        let lease = try activities.acquire(.conversation, resources: [.microphone, .speaker])
        let session = PhotoSpeechSession(port: port, activities: activities, waitSeconds: 0)
        session.speak("답변"); await until { session.phase == .failed }
        XCTAssertEqual(session.failure, .busy); XCTAssertTrue(port.plans.isEmpty)
        XCTAssertTrue(activities.owns(lease)); activities.release(lease)
    }
    func testSharedSpeakerReadsWithoutTakingOtherFeaturesLease() async throws {
        let port = PhotoSpeechFixture(), activities = ActivityCoordinator()
        let lease = try activities.acquire(.conversation, resources: [.microphone, .speaker])
        let session = PhotoSpeechSession(port: port, activities: activities, waitSeconds: 5)
        session.allowsSharedSpeaker = true
        session.speak("번역문"); await until { port.plans.count == 1 }
        XCTAssertTrue(session.sharingSpeaker)
        XCTAssertTrue(activities.owns(lease))
        port.finish(); await until { session.phase == .finished }
        XCTAssertNil(session.failure)
        activities.release(lease)
    }
    func testWaitingAnswerAcquiresOnlyAfterOtherFeatureReleases() async throws {
        let port = PhotoSpeechFixture(), activities = ActivityCoordinator()
        let lease = try activities.acquire(.records, resources: [.speaker])
        let session = PhotoSpeechSession(port: port, activities: activities, waitSeconds: 1)
        session.speak("답변"); try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(port.plans.isEmpty); activities.release(lease)
        await until { port.plans.count == 1 }; port.finish(); await until { session.phase == .finished }
    }
    func testWalkingAdmissionDeclinesPhotoSpeechEvenBetweenCues() async {
        let port = PhotoSpeechFixture()
        let session = PhotoSpeechSession(port: port, activities: ActivityCoordinator(), allowsPlayback: { false })
        session.speak("답변"); await until { session.phase == .failed }
        XCTAssertEqual(session.failure, .busy); XCTAssertTrue(port.plans.isEmpty)
    }
    func testOutputFailureIsNotCompletionAndDoesNotLeakSpeakerLease() async throws {
        let port = PhotoSpeechFixture(), activities = ActivityCoordinator()
        let session = PhotoSpeechSession(port: port, activities: activities)
        session.speak("답변"); await until { port.plans.count == 1 }
        port.finish(PhotoSpeechFailure.interrupted); await until { session.phase == .failed }
        XCTAssertEqual(session.failure, .interrupted)
        let lease = try activities.acquire(.records, resources: [.speaker]); activities.release(lease)
    }
    func testStopBeforeWorkerStartsDiscardsPendingAnswer() async {
        let port = PhotoSpeechFixture()
        let tested = PhotoSpeechSession(port: port, activities: ActivityCoordinator())
        tested.speak("답변"); tested.stop(); await tested.close()
        XCTAssertEqual(tested.phase, .idle); XCTAssertTrue(port.plans.isEmpty)
    }
    func testInvalidReplacementStillCancelsPreviousOutputAndDoesNotPlay() async {
        let port = PhotoSpeechFixture(), sessionActivities = ActivityCoordinator()
        let session = PhotoSpeechSession(port: port, activities: sessionActivities)
        session.speak("답변"); await until { port.plans.count == 1 }
        session.speak(" "); XCTAssertEqual(session.failure, .invalidText)
        port.finish(); try? await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertEqual(session.phase, .failed); XCTAssertEqual(port.plans.count, 1)
        await session.close()
    }
}
