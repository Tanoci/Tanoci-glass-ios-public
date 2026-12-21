import XCTest
@testable import TanosiCore

final class ConversationSessionTests: XCTestCase {
    @MainActor private func ready(_ fake: FakeRealtimeTransport) {
        fake.emit(.sessionUpdated); fake.emit(.inputReady); fake.emit(.outputReady)
    }
    @MainActor func testReadinessRequiresAllThreeSignalsExactlyOnce() async {
        let fake = FakeRealtimeTransport(); let session = ConversationSession(transport: fake)
        session.start(); session.start()
        XCTAssertEqual(fake.startCount, 1)
        fake.emit(.sessionUpdated); fake.emit(.inputReady)
        XCTAssertEqual(session.state, .preparing)
        fake.emit(.outputReady); ready(fake)
        XCTAssertEqual(session.state, .ready)
        XCTAssertEqual(session.readyCount, 1)
        session.stop()
    }
    @MainActor func testCancelWhilePreparingBlocksLateReadyAndAudio() async {
        let fake = FakeRealtimeTransport(); let session = ConversationSession(transport: fake)
        session.start(); session.stop(); ready(fake)
        fake.emit(.responseStarted("r1")); fake.emit(.audio(responseID: "r1", byteCount: 3_200))
        XCTAssertEqual(session.state, .idle)
        XCTAssertEqual(session.readyCount, 0)
        XCTAssertEqual(session.acceptedAudioBytes, 0)
    }
    @MainActor func testPreviousSessionCannotAffectRestart() async {
        let fake = FakeRealtimeTransport(); let session = ConversationSession(transport: fake)
        session.start(); session.stop(); session.start()
        fake.emit(.sessionUpdated, session: 0); fake.emit(.inputReady, session: 0); fake.emit(.outputReady, session: 0)
        XCTAssertEqual(session.state, .preparing)
        ready(fake); XCTAssertEqual(session.state, .ready)
        session.stop()
    }
    @MainActor func testCancelledAndCompletedResponsesAreNotReplayed() async {
        let fake = FakeRealtimeTransport(); let session = ConversationSession(transport: fake)
        session.start(); ready(fake)
        fake.emit(.responseStarted("r1")); fake.emit(.audio(responseID: "r1", byteCount: 3_200))
        fake.emit(.responseCancelled("r1")); fake.emit(.audio(responseID: "r1", byteCount: 3_200))
        fake.emit(.responseStarted("r1"))
        XCTAssertEqual(session.state, .ready)
        fake.emit(.responseStarted("r2")); fake.emit(.responseFinished("r1"))
        XCTAssertEqual(session.state, .responding)
        fake.emit(.responseFinished("r2")); fake.emit(.responseStarted("r2"))
        XCTAssertEqual(session.state, .ready)
        XCTAssertEqual(session.acceptedAudioBytes, 3_200)
        session.stop()
    }
    @MainActor func testAudioBeforeReadinessAndMalformedFramesRejected() async {
        let fake = FakeRealtimeTransport(); let session = ConversationSession(transport: fake)
        session.start(); fake.emit(.responseStarted("early")); fake.emit(.audio(responseID: "early", byteCount: 2))
        ready(fake); fake.emit(.responseStarted("r1"))
        for count in [-2, 0, 3, 48_002] { fake.emit(.audio(responseID: "r1", byteCount: count)) }
        fake.emit(.audio(responseID: "unknown", byteCount: 2))
        XCTAssertEqual(session.acceptedAudioBytes, 0)
        session.stop()
    }
    @MainActor func testProviderFailureStopsAndFencesTransport() async {
        let fake = FakeRealtimeTransport(); let session = ConversationSession(transport: fake)
        session.start(); ready(fake); fake.emit(.failed); ready(fake)
        XCTAssertEqual(session.state, .failed)
        XCTAssertEqual(fake.stopCount, 1)
        session.stop()
    }
}
