import XCTest
@testable import TanosiCore

final class ServiceContractTests: XCTestCase {
    private let now: Int64 = 1_791_264_000
    private func ai(expiry: Int64, token: String = "st-fixture_only_1234", workspace: String = "ws-test1234") -> Data {
        try! JSONSerialization.data(withJSONObject: ["token": token, "workspaceId": workspace, "expiresAt": expiry])
    }
    func testValidAIContractAndPinnedDestination() throws {
        let access = try AITemporaryAccess.parse(ai(expiry: now + 60), now: .init(now))
        XCTAssertEqual(access.webSocketURL.host, "ws-test1234.ap-southeast-1.maas.aliyuncs.com")
        XCTAssertTrue(try access.authorization(for: access.webSocketURL, now: .init(now)).hasPrefix("Bearer st-"))
        XCTAssertEqual(access.chatCompletionsURL.absoluteString,
                       "https://ws-test1234.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1/chat/completions")
        XCTAssertTrue(try access.authorization(for: access.chatCompletionsURL, now: .init(now)).hasPrefix("Bearer st-"))
    }
    func testAIExpiryBoundaries() throws {
        for delta: Int64 in [-1, 0, 15, 91] {
            XCTAssertThrowsError(try AITemporaryAccess.parse(ai(expiry: now + delta), now: .init(now)))
        }
        for delta: Int64 in [16, 90] {
            XCTAssertNoThrow(try AITemporaryAccess.parse(ai(expiry: now + delta), now: .init(now)))
        }
    }
    func testMillisecondsCannotBecomeAISeconds() {
        XCTAssertThrowsError(try AITemporaryAccess.parse(ai(expiry: (now + 60) * 1_000), now: .init(now)))
    }
    func testInvalidWorkspaceAndCrossServiceCredential() {
        for workspace in ["ws-test1234.evil.test", "ws-test1234@evil.test", "ws-test1234\n", "WS-test1234"] {
            XCTAssertThrowsError(try AITemporaryAccess.parse(ai(expiry: now + 60, workspace: workspace), now: .init(now)))
        }
        XCTAssertThrowsError(try AITemporaryAccess.parse(ai(expiry: now + 60, token: "s1.fixture_1234567890"), now: .init(now)))
    }
    func testCredentialCannotBeAttachedToOtherDestinationOrAfterExpiry() throws {
        let access = try AITemporaryAccess.parse(ai(expiry: now + 60), now: .init(now))
        for url in ["wss://evil.test/", "https://ws-test1234.ap-southeast-1.maas.aliyuncs.com/",
                    access.webSocketURL.absoluteString + "&extra=1",
                    "https://ws-test1234.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1/embeddings",
                    "https://evil.test/compatible-mode/v1/chat/completions"] {
            XCTAssertThrowsError(try access.authorization(for: URL(string: url)!, now: .init(now)))
        }
        XCTAssertThrowsError(try access.authorization(for: access.webSocketURL, now: .init(now + 45)))
    }
    func testCredentialDescriptionsRedactBearer() throws {
        let access = try AITemporaryAccess.parse(ai(expiry: now + 60), now: .init(now))
        XCTAssertFalse(String(describing: access).contains("fixture_only"))
        XCTAssertFalse(String(reflecting: access).contains("fixture_only"))
    }
    func testOversizedAndMalformedResponsesRejected() {
        XCTAssertThrowsError(try AITemporaryAccess.parse(Data(repeating: 32, count: 8_193), now: .init(now)))
        XCTAssertThrowsError(try AITemporaryAccess.parse(Data("{}".utf8), now: .init(now)))
        let data = Data("{\"token\":\"st-fixture_only_1234\",\"workspaceId\":\"ws-test1234\",\"expiresAt\":\"1791264060\"}".utf8)
        XCTAssertThrowsError(try AITemporaryAccess.parse(data, now: .init(now)))
    }
    func testBrokerVersionMustBeExplicitlyMapped() throws {
        let id = "00000000-0000-4000-8000-0000000000ab"
        XCTAssertThrowsError(try ServiceContract.brokerRequest(installationID: id, approvedVersion: nil))
        XCTAssertThrowsError(try ServiceContract.brokerRequest(installationID: id, approvedVersion: 1))
        XCTAssertThrowsError(try ServiceContract.brokerRequest(installationID: id.uppercased(), approvedVersion: 2_026_100_212))
        let data = try ServiceContract.brokerRequest(installationID: id, approvedVersion: 2_026_100_212)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["installationId", "versionCode"])
        XCTAssertLessThanOrEqual(data.count, 1_024)
    }
    func testCorpusUsesMillisecondsAndOwnCredential() throws {
        let milliseconds = now * 1_000
        func lease(_ expiry: Int64, token: String = "s1.fixture_only_123456") -> Data {
            try! JSONSerialization.data(withJSONObject: ["token": token, "expiresAt": expiry])
        }
        XCTAssertNoThrow(try CorpusLease.parse(lease(milliseconds + 600_000), now: .init(milliseconds)))
        for expiry in [now + 60, milliseconds + 5_000, milliseconds + 900_001] {
            XCTAssertThrowsError(try CorpusLease.parse(lease(expiry), now: .init(milliseconds)))
        }
        XCTAssertThrowsError(try CorpusLease.parse(lease(milliseconds + 60_000, token: "hp2_fixture_only"), now: .init(milliseconds)))
    }
    func testPCMContract() {
        XCTAssertEqual(ServiceContract.inputBytesPer100ms, ServiceContract.inputSampleRate / 10 * 2)
        XCTAssertEqual(ServiceContract.outputSampleRate, 24_000)
    }
}
