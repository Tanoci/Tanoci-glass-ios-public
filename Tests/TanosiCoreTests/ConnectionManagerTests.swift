import XCTest
@testable import TanosiCore

final class ConnectionManagerTests: XCTestCase {
    @MainActor func testDuplicateConnectHasOneOwner() async {
        let fake = FakeGlassesTransport(); let manager = ConnectionManager(transport: fake)
        manager.connect(); manager.connect()
        XCTAssertEqual(fake.connectCount, 1)
        fake.emit(.controlReady); manager.connect()
        XCTAssertEqual(fake.connectCount, 1)
        manager.disconnect()
    }
    @MainActor func testBLEDoesNotImplyAudioOrMedia() async {
        let fake = FakeGlassesTransport(); let manager = ConnectionManager(transport: fake)
        manager.connect(); fake.emit(.controlReady)
        XCTAssertEqual(manager.snapshot.control, .connected)
        XCTAssertEqual(manager.snapshot.audio, .disconnected)
        XCTAssertEqual(manager.snapshot.media, .disconnected)
        fake.emit(.audioReady)
        XCTAssertEqual(manager.snapshot.audio, .connected)
        XCTAssertEqual(manager.snapshot.media, .disconnected)
        manager.disconnect()
    }
    @MainActor func testLateAndOutOfOrderCallbacksCannotReconnect() async {
        let fake = FakeGlassesTransport(); let manager = ConnectionManager(transport: fake)
        manager.connect(); fake.emit(.audioReady)
        XCTAssertEqual(manager.snapshot.audio, .disconnected)
        manager.disconnect(); fake.emit(.controlReady)
        XCTAssertEqual(manager.snapshot.control, .disconnected)
        manager.connect(); fake.emit(.controlReady, attempt: 0)
        XCTAssertEqual(manager.snapshot.control, .connecting)
        fake.emit(.controlReady, attempt: 1)
        XCTAssertEqual(manager.snapshot.control, .connected)
        manager.disconnect()
    }
    @MainActor func testDisconnectClearsAllThreeLinks() async {
        let fake = FakeGlassesTransport(); let manager = ConnectionManager(transport: fake)
        manager.connect(); fake.emit(.controlReady); fake.emit(.audioReady); fake.emit(.mediaReady)
        fake.emit(.disconnected); fake.emit(.audioReady)
        XCTAssertEqual(manager.snapshot, ConnectionSnapshot())
    }
    @MainActor func testRetryBudgetIsFiniteAndFailureFencesCallbacks() async {
        let fake = FakeGlassesTransport(); let manager = ConnectionManager(transport: fake, maximumAttempts: 2)
        manager.connect(); fake.emit(.failed); fake.emit(.controlReady)
        XCTAssertEqual(manager.snapshot.control, .failed)
        manager.connect(); fake.emit(.failed); manager.connect()
        XCTAssertEqual(fake.connectCount, 2)
        manager.disconnect(); manager.connect()
        XCTAssertEqual(fake.connectCount, 3)
        manager.disconnect()
    }
    @MainActor func testMissingSDKCannotClaimConnected() async {
        let manager = ConnectionManager(transport: UnavailableGlassesTransport())
        manager.connect()
        XCTAssertEqual(manager.snapshot.control, .unsupported)
        XCTAssertEqual(manager.snapshot.audio, .disconnected)
    }
}
