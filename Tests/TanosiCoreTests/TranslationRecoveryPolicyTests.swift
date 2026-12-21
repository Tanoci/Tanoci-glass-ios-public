import XCTest
@testable import TanosiCore

final class TranslationRecoveryPolicyTests: XCTestCase {
    func testRecoveryNetworkBackoffCapsAtThirtySeconds() {
        var policy = TranslationRecoveryPolicy()
        XCTAssertEqual((0..<9).map { _ in policy.nextDelayMilliseconds(.network, origin: .connection, healthyMilliseconds: 0) },
            [1_000, 2_000, 4_000, 8_000, 16_000, 30_000, 30_000, 30_000, 30_000])
    }
    func testRecoveryRateLimitDoesNotAdvanceExponentialCounter() {
        var policy = TranslationRecoveryPolicy()
        XCTAssertEqual(policy.nextDelayMilliseconds(.rateLimited, origin: .connection, healthyMilliseconds: 0), 60_000)
        XCTAssertEqual(policy.nextDelayMilliseconds(.timeout, origin: .connection, healthyMilliseconds: 0), 1_000)
    }
    func testRecoveryAuthenticationGetsOneRetryUntilHealthyReset() {
        var policy = TranslationRecoveryPolicy()
        XCTAssertEqual(policy.nextDelayMilliseconds(.accessDenied, origin: .connection, healthyMilliseconds: 0), 1_000)
        XCTAssertNil(policy.nextDelayMilliseconds(.accessDenied, origin: .connection, healthyMilliseconds: 59_999))
        XCTAssertEqual(policy.nextDelayMilliseconds(.accessDenied, origin: .connection, healthyMilliseconds: 60_000), 1_000)
    }
    func testRecoveryLocalFailuresShareThreeRetryBudget() {
        var policy = TranslationRecoveryPolicy()
        XCTAssertEqual(policy.nextDelayMilliseconds(.overloaded, origin: .connection, healthyMilliseconds: 0), 1_000)
        XCTAssertEqual(policy.nextDelayMilliseconds(.timeout, origin: .inputClock, healthyMilliseconds: 0), 1_000)
        XCTAssertEqual(policy.nextDelayMilliseconds(.audioUnavailable, origin: .inputClock, healthyMilliseconds: 0), 2_000)
        XCTAssertNil(policy.nextDelayMilliseconds(.timeout, origin: .inputClock, healthyMilliseconds: 0))
    }
    func testRecoveryAudioRouteInterruptionStopsAfterThreeAttemptsUntilHealthy() {
        var policy = TranslationRecoveryPolicy()
        XCTAssertEqual((0..<3).compactMap { _ in
            policy.nextDelayMilliseconds(.interrupted, origin: .audioRoute, healthyMilliseconds: 0)
        }, [1_000, 2_000, 4_000])
        XCTAssertNil(policy.nextDelayMilliseconds(.interrupted, origin: .audioRoute, healthyMilliseconds: 0))
        XCTAssertEqual(policy.nextDelayMilliseconds(.interrupted, origin: .audioRoute, healthyMilliseconds: 60_000), 1_000)
    }
    func testRecoveryStopsRepeatedGlassesCaptureFailuresUntilHealthy() {
        var policy = TranslationRecoveryPolicy()
        XCTAssertEqual((0..<3).compactMap { _ in
            policy.nextDelayMilliseconds(.interrupted, origin: .glassesCaptureStopQuiet, healthyMilliseconds: 0)
        }, [1_000, 2_000, 4_000])
        XCTAssertNil(policy.nextDelayMilliseconds(.interrupted, origin: .glassesCaptureStopQuiet, healthyMilliseconds: 0))
        XCTAssertEqual(policy.nextDelayMilliseconds(.timeout, origin: .glassesCapture, healthyMilliseconds: 60_000), 1_000)
        XCTAssertNil(policy.nextDelayMilliseconds(.network, origin: .glassesCapture, healthyMilliseconds: 0))
    }
    func testRecoveryBoundsOutputBackpressureAndKeepsConnectionBackoff() {
        var output = TranslationRecoveryPolicy()
        XCTAssertEqual((0..<3).compactMap { _ in
            output.nextDelayMilliseconds(.overloaded, origin: .output, healthyMilliseconds: 0)
        }, [1_000, 2_000, 4_000])
        XCTAssertNil(output.nextDelayMilliseconds(.overloaded, origin: .output, healthyMilliseconds: 0))
        var route = TranslationRecoveryPolicy()
        XCTAssertEqual(route.nextDelayMilliseconds(.overloaded, origin: .audioRoute, healthyMilliseconds: 0), 1_000)
        var connection = TranslationRecoveryPolicy()
        XCTAssertEqual((0..<5).compactMap { _ in
            connection.nextDelayMilliseconds(.overloaded, origin: .connection, healthyMilliseconds: 0)
        }, [1_000, 2_000, 4_000, 8_000, 16_000])
    }
    func testRecoveryDoesNotRetryPermanentOutputOrUnknownOriginFailures() {
        for origin: TranslationFailureOrigin? in [.output, nil] {
            var policy = TranslationRecoveryPolicy()
            for failure: VoiceFailure in [.network, .accessDenied, .rateLimited] {
                XCTAssertNil(policy.nextDelayMilliseconds(failure, origin: origin, healthyMilliseconds: 60_000))
            }
        }
        var output = TranslationRecoveryPolicy()
        XCTAssertNil(output.nextDelayMilliseconds(.network, origin: .output, healthyMilliseconds: 0))
        var audioRoute = TranslationRecoveryPolicy()
        XCTAssertNil(audioRoute.nextDelayMilliseconds(.network, origin: .audioRoute, healthyMilliseconds: 0))
    }
    func testRecoveryRebuildsSessionOnlyOnceAfterGlassesStartResponseTimeout() {
        // The translation capture has already resent its start inside the session.
        var start = TranslationRecoveryPolicy()
        XCTAssertEqual(start.nextDelayMilliseconds(.timeout, origin: .glassesCaptureStart, healthyMilliseconds: 0), 1_000)
        XCTAssertNil(start.nextDelayMilliseconds(.timeout, origin: .glassesCaptureStart, healthyMilliseconds: 0))
        XCTAssertEqual(start.nextDelayMilliseconds(.timeout, origin: .glassesCaptureStart, healthyMilliseconds: 60_000), 1_000)
        // Other glasses capture failures keep their three session rebuilds.
        var input = TranslationRecoveryPolicy()
        XCTAssertEqual((0..<3).compactMap { _ in
            input.nextDelayMilliseconds(.timeout, origin: .glassesCaptureInput, healthyMilliseconds: 0)
        }, [1_000, 2_000, 4_000])
        XCTAssertNil(input.nextDelayMilliseconds(.timeout, origin: .glassesCaptureInput, healthyMilliseconds: 0))
    }
    func testRecoveryConfigurationPermissionMalformedAndBusyAreTerminal() {
        var policy = TranslationRecoveryPolicy()
        for failure: VoiceFailure in [.configuration, .microphoneDenied, .invalidProtocol, .busy, .interrupted, .audioUnavailable] {
            XCTAssertNil(policy.nextDelayMilliseconds(failure, origin: .connection, healthyMilliseconds: 0))
        }
    }
}
