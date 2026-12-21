import XCTest
@testable import TanosiCore

final class LiveStreamTargetTests: XCTestCase {
    private final class Memory: LiveStreamEndpointPersisting, LiveStreamKeyPersisting {
        var endpoint: LiveStreamEndpointSelection = .defaultServer
        var key: String?
        var locked = false
        var endpointFailure = false
        func loadEndpoint() throws -> LiveStreamEndpointSelection {
            if endpointFailure { throw LiveStreamTargetFailure.storageUnavailable }; return endpoint
        }
        func saveEndpoint(_ value: LiveStreamEndpointSelection) throws {
            if endpointFailure { throw LiveStreamTargetFailure.storageUnavailable }; endpoint = value
        }
        func readKey() throws -> String? { if locked { throw LiveStreamTargetFailure.storageUnavailable }; return key }
        func writeKey(_ value: String) throws { if locked { throw LiveStreamTargetFailure.storageUnavailable }; key = value }
        func deleteKey() throws { if locked { throw LiveStreamTargetFailure.storageUnavailable }; key = nil }
        var store: LiveStreamTargetStore { LiveStreamTargetStore(endpoints: self, keys: self) }
    }
    func testLiveTargetOfficialEndpointCanonicalization() {
        for raw in ["rtmps://a.rtmps.youtube.com/live2", " RTMPS://A.RTMPS.YOUTUBE.COM:443/live2/\n"] {
            XCTAssertEqual(LiveStreamTargetPolicy.normalizeIngest(raw), LiveStreamTargetPolicy.defaultIngest)
        }
    }
    func testLiveTargetCustomApplicationPreservesCaseAndPort() {
        XCTAssertEqual(LiveStreamTargetPolicy.normalizeIngest("rtmps://STREAM.example:8443/Live_1/"), "rtmps://stream.example:8443/Live_1")
        XCTAssertEqual(LiveStreamTargetPolicy.normalizeIngest("rtmps://127.0.0.1/app"), "rtmps://127.0.0.1/app")
        XCTAssertEqual(LiveStreamTargetPolicy.normalizeIngest("rtmps://[::1]:443/app"), "rtmps://[::1]:443/app")
        XCTAssertEqual(LiveStreamTargetPolicy.normalizeIngest("rtmps://[::ffff:192.0.2.1]/app"), "rtmps://[::ffff:192.0.2.1]/app")
    }
    func testLiveTargetRejectsCredentialAndURLInjection() {
        for raw in ["rtmp://host/app", "https://host/app", "rtmps://user@host/app", "rtmps://user:pass@host/app", "rtmps://host/app?key=x", "rtmps://host/app#x", "rtmps://host/app/key", "rtmps://host/app%2Fkey", "rtmps://host/app\\key", "rtmps://host/ap p", "rtmps://host/app\nkey"] {
            XCTAssertNil(LiveStreamTargetPolicy.normalizeIngest(raw), raw)
        }
    }
    func testLiveTargetRejectsMalformedHostsAndPorts() {
        for raw in ["rtmps://host./app", "rtmps://-host/app", "rtmps://ho_st/app", "rtmps://ho..st/app", "rtmps://host:0/app", "rtmps://host:65536/app", "rtmps://host:/app", "rtmps://host:-1/app", "rtmps://host:word/app", "rtmps://[no]/app", "rtmps://[:::]/app", "rtmps://[fe80::1%25en0]/app", "rtmps:///app"] {
            XCTAssertNil(LiveStreamTargetPolicy.normalizeIngest(raw), raw)
        }
        for authority in ["host:9999999999999999999999", "[1:2:3:4:5:6:7]", "[1:2:3:4:5:6:7:8:9]", "[1::2::3]", "[12345::]", "[::ffff:999.0.0.1]", "[::ffff:01.0.0.1]", "[1:2:3:4:5:6:7:8::]"] {
            XCTAssertNil(LiveStreamTargetPolicy.normalizeIngest("rtmps://" + authority + "/app"))
        }
    }
    func testLiveTargetRejectsEmptyDotAndExtraPaths() {
        for path in ["", "/", "/.", "/..", "/app//", "/app/../other", "/%2e", "/앱"] {
            XCTAssertNil(LiveStreamTargetPolicy.normalizeIngest("rtmps://host" + path))
        }
    }
    func testLiveTargetKeyIsBoundedSingleSegment() {
        XCTAssertEqual(LiveStreamTargetPolicy.normalizeKey(" key_1-2.~ \n"), "key_1-2.~")
        XCTAssertNotNil(LiveStreamTargetPolicy.normalizeKey(String(repeating: "a", count: 512)))
        for key in ["", ".", "..", "a/b", "a?b", "a#b", "a%b", "a b", "a\nb", "비밀", String(repeating: "a", count: 513)] {
            XCTAssertNil(LiveStreamTargetPolicy.normalizeKey(key))
        }
    }
    func testLiveTargetPublishComposesExactlyTwoSegments() {
        XCTAssertEqual(LiveStreamTargetPolicy.publishURL(ingest: "rtmps://host/app/", key: " test-key ")?.absoluteString, "rtmps://host/app/test-key")
        XCTAssertNil(LiveStreamTargetPolicy.publishURL(ingest: "rtmp://host/app", key: "test"))
        XCTAssertNil(LiveStreamTargetPolicy.publishURL(ingest: "rtmps://host/app", key: "../other"))
    }
    func testLiveTargetEmptyInputPreservesKeyAndResetsOfficialServer() throws {
        let memory = Memory(); try memory.store.save(ingest: "rtmps://host/app", enteredKey: " first-key ")
        try memory.store.save(ingest: " \n", enteredKey: " ")
        let target = try memory.store.resolve()
        XCTAssertEqual(target.ingest, LiveStreamTargetPolicy.defaultIngest); XCTAssertEqual(target.streamKey, "first-key")
    }
    func testLiveTargetInvalidSaveDisablesPreviouslyValidServerAfterReopen() throws {
        let memory = Memory(); try memory.store.save(ingest: "rtmps://host/app", enteredKey: "test")
        XCTAssertThrowsError(try memory.store.save(ingest: "rtmp://host/app", enteredKey: ""))
        XCTAssertTrue(memory.store.snapshot().endpointInvalid); XCTAssertTrue(memory.store.snapshot().hasKey)
        XCTAssertThrowsError(try memory.store.resolve()) { XCTAssertEqual($0 as? LiveStreamTargetFailure, .invalidEndpoint) }
        try memory.store.save(ingest: "rtmps://new/app", enteredKey: "")
        XCTAssertEqual(try memory.store.resolve().ingest, "rtmps://new/app")
    }
    func testLiveTargetExplicitDeleteAndMissingKey() throws {
        let memory = Memory(); memory.key = "test"; try memory.store.clearKey(); try memory.store.clearKey()
        XCTAssertFalse(memory.store.snapshot().hasKey)
        XCTAssertThrowsError(try memory.store.resolve()) { XCTAssertEqual($0 as? LiveStreamTargetFailure, .missingKey) }
    }
    func testLiveTargetLockedStoreNeverLooksPublishableOrDeletesOldKey() {
        let memory = Memory(); memory.key = "test"; memory.locked = true
        XCTAssertTrue(memory.store.snapshot().storageUnavailable); XCTAssertFalse(memory.store.snapshot().hasKey)
        XCTAssertThrowsError(try memory.store.save(ingest: "", enteredKey: "replacement"))
        XCTAssertThrowsError(try memory.store.clearKey()); XCTAssertThrowsError(try memory.store.resolve())
        XCTAssertEqual(memory.key, "test")
        memory.locked = false; XCTAssertTrue(memory.store.snapshot().hasKey)
    }
    func testLiveTargetInvalidKeyCannotReplaceStoredKey() throws {
        let memory = Memory(); memory.key = "test"
        XCTAssertThrowsError(try memory.store.save(ingest: "", enteredKey: "bad/key"))
        XCTAssertEqual(try memory.store.resolve().streamKey, "test")
    }
    func testLiveTargetCorruptStoredValuesFailClosed() {
        let memory = Memory(); memory.endpoint = .custom("rtmp://host/app"); memory.key = "test"
        XCTAssertTrue(memory.store.snapshot().endpointInvalid); XCTAssertThrowsError(try memory.store.resolve())
        memory.endpoint = .defaultServer; memory.key = "bad/key"
        XCTAssertFalse(memory.store.snapshot().hasKey); XCTAssertThrowsError(try memory.store.resolve())
        memory.endpointFailure = true
        XCTAssertTrue(memory.store.snapshot().storageUnavailable)
        XCTAssertThrowsError(try memory.store.save(ingest: "", enteredKey: "new"))
    }
    func testLiveTargetEndpointPersistenceNeverContainsStreamKey() throws {
        let memory = Memory(); try memory.store.save(ingest: "rtmps://host/app", enteredKey: "secret-test-value")
        let data = try JSONEncoder().encode(memory.endpoint)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret-test-value"))
        XCTAssertEqual(try JSONDecoder().decode(LiveStreamEndpointSelection.self, from: data), memory.endpoint)
        XCTAssertEqual(String(describing: try memory.store.resolve()), "LivePublishTarget(<redacted>)")
        XCTAssertEqual(String(reflecting: try memory.store.resolve()), "LivePublishTarget(<redacted>)")
    }
}
