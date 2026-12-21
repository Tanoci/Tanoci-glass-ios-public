import XCTest
@testable import TanosiCore

final class ConsentGateTests: XCTestCase {
    private func context(_ namespace: String = "fixture-A", data: Int64 = 1, consent: Int64 = 1) -> PersonalizationContext {
        .init(namespace: namespace, authEpoch: 1, consentRevision: consent, dataEpoch: data)
    }
    @MainActor private func enable(_ gate: ConsentGate) {
        gate.optIn()
        XCTAssertTrue(gate.verify(status: context(), profile: context(), expiresAt: .init(60_000), now: .init(1_000), generation: gate.verificationGeneration))
    }
    @MainActor func testNoRequestBeforeConsentAndFreshVerification() async {
        let gate = ConsentGate()
        XCTAssertNil(gate.capture(now: .init(1_000)))
        gate.optIn(); XCTAssertNil(gate.capture(now: .init(1_000)))
        XCTAssertFalse(gate.verify(status: context(), profile: context("fixture-B"), expiresAt: .init(60_000), now: .init(1_000), generation: gate.verificationGeneration))
        XCTAssertNil(gate.capture(now: .init(1_000)))
    }
    @MainActor func testOffWinsOverInFlightVerificationAndResults() async throws {
        let gate = ConsentGate(); enable(gate)
        let ticket = try XCTUnwrap(gate.capture(now: .init(1_000)))
        let generation = gate.verificationGeneration
        gate.turnOff()
        XCTAssertFalse(gate.accepts(ticket, now: .init(1_000)))
        XCTAssertFalse(gate.verify(status: context(), profile: context(), expiresAt: .init(60_000), now: .init(1_000), generation: generation))
    }
    @MainActor func testRestartRequiresFreshStatusAndProfile() async throws {
        let gate = ConsentGate(); enable(gate)
        let ticket = try XCTUnwrap(gate.capture(now: .init(1_000)))
        gate.requireRestartVerification()
        XCTAssertNil(gate.capture(now: .init(1_000)))
        XCTAssertFalse(gate.accepts(ticket, now: .init(1_000)))
    }
    @MainActor func testExpiryAndNamespaceIsolation() async throws {
        let a = ConsentGate(); enable(a)
        let b = ConsentGate(); enable(b)
        let ticket = try XCTUnwrap(a.capture(now: .init(1_000)))
        XCTAssertFalse(b.accepts(ticket, now: .init(1_000)))
        XCTAssertFalse(a.accepts(ticket, now: .init(60_000)))
    }
    @MainActor func testDataEpochDoesNotCancelVoiceAuthorization() async throws {
        let gate = ConsentGate(); enable(gate)
        let ticket = try XCTUnwrap(gate.capture(now: .init(1_000)))
        XCTAssertTrue(gate.verify(status: context(data: 2), profile: context(data: 2), expiresAt: .init(60_000), now: .init(1_000), generation: gate.verificationGeneration))
        XCTAssertTrue(gate.accepts(ticket, now: .init(1_000)))
        XCTAssertTrue(gate.verify(status: context(consent: 2), profile: context(consent: 2), expiresAt: .init(60_000), now: .init(1_000), generation: gate.verificationGeneration))
        XCTAssertFalse(gate.accepts(ticket, now: .init(1_000)))
    }
    @MainActor func testReOptInCannotAcceptOldVerification() async {
        let gate = ConsentGate(); gate.optIn(); let old = gate.verificationGeneration
        gate.turnOff(); gate.optIn()
        XCTAssertFalse(gate.verify(status: context(), profile: context(), expiresAt: .init(60_000), now: .init(1_000), generation: old))
    }
    @MainActor func testFailedFreshVerificationInvalidatesPreviousAccess() async throws {
        let gate = ConsentGate(); enable(gate)
        let ticket = try XCTUnwrap(gate.capture(now: .init(1_000)))
        XCTAssertFalse(gate.verify(status: context(), profile: context("fixture-B"), expiresAt: .init(60_000), now: .init(1_000), generation: gate.verificationGeneration))
        XCTAssertFalse(gate.accepts(ticket, now: .init(1_000)))
        XCTAssertTrue(gate.needsVerification)
    }
}
