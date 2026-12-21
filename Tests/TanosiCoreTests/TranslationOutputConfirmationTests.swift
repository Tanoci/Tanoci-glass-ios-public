import XCTest
@testable import TanosiCore

final class TranslationOutputConfirmationTests: XCTestCase {
    private let glasses = UUID()
    private func selected() -> TranslationOutputConfirmation {
        var value = TranslationOutputConfirmation()
        value.observe(glassesID: glasses, outputUID: "A2DP-1", name: "안경", a2dp: true)
        return value
    }
    func testOutputSameNameAndSelectedBluetoothWithoutConfirmationNeverGrantsIdentity() {
        var value = selected(); XCTAssertNotNil(value.candidate)
        XCTAssertNil(value.consume(glassesID: glasses, currentOutputUID: "A2DP-1")); XCTAssertNil(value.candidate)
    }
    func testOutputConfirmationIsOneUseAndReturnsOnlyExactSystemUID() throws {
        var value = selected(); let shown = try XCTUnwrap(value.candidate)
        XCTAssertTrue(value.confirm(shown.id))
        XCTAssertEqual(value.consume(glassesID: glasses, currentOutputUID: "A2DP-1"), "A2DP-1")
        XCTAssertNil(value.consume(glassesID: glasses, currentOutputUID: "A2DP-1")); XCTAssertFalse(value.confirm(shown.id))
    }
    func testOutputRouteChangedWhileConfirmationButtonVisibleRejectsStaleButton() throws {
        var value = selected(); let shown = try XCTUnwrap(value.candidate)
        value.observe(glassesID: glasses, outputUID: "A2DP-2", name: "안경", a2dp: true)
        XCTAssertFalse(value.confirm(shown.id)); XCTAssertNil(value.consume(glassesID: glasses, currentOutputUID: "A2DP-2"))
    }
    func testOutputRouteDisappearingAndReturningInvalidatesPriorConfirmation() throws {
        var value = selected(); let shown = try XCTUnwrap(value.candidate); XCTAssertTrue(value.confirm(shown.id))
        value.observe(glassesID: glasses, outputUID: nil, name: "", a2dp: false)
        value.observe(glassesID: glasses, outputUID: "A2DP-1", name: "안경", a2dp: true)
        XCTAssertNotEqual(value.candidate?.id, shown.id)
        XCTAssertNil(value.consume(glassesID: glasses, currentOutputUID: "A2DP-1"))
    }
    func testOutputBLEReplacementAndLateRouteMismatchCannotConsumeConfirmation() throws {
        var value = selected(); XCTAssertTrue(value.confirm(try XCTUnwrap(value.candidate).id))
        XCTAssertNil(value.consume(glassesID: UUID(), currentOutputUID: "A2DP-1"))
        value = selected(); XCTAssertTrue(value.confirm(try XCTUnwrap(value.candidate).id))
        XCTAssertNil(value.consume(glassesID: glasses, currentOutputUID: "A2DP-2")); XCTAssertNil(value.candidate)
    }
    func testOutputUnchangedObservationDoesNotEraseUserConfirmation() throws {
        var value = selected(); let shown = try XCTUnwrap(value.candidate); XCTAssertTrue(value.confirm(shown.id))
        value.observe(glassesID: glasses, outputUID: "A2DP-1", name: "안경", a2dp: true)
        XCTAssertEqual(value.candidate?.id, shown.id)
        XCTAssertEqual(value.consume(glassesID: glasses, currentOutputUID: "A2DP-1"), "A2DP-1")
    }
    func testOutputIneligiblePortMissingBLEAndOversizedIdentityClearSelection() {
        var value = selected()
        value.observe(glassesID: glasses, outputUID: "A2DP-1", name: "안경", a2dp: false); XCTAssertNil(value.candidate)
        value.observe(glassesID: nil, outputUID: "A2DP-1", name: "안경", a2dp: true); XCTAssertNil(value.candidate)
        value.observe(glassesID: glasses, outputUID: String(repeating: "x", count: 1_025), name: "안경", a2dp: true); XCTAssertNil(value.candidate)
    }
    func testOutputDisplayNameIsBoundedAndDoesNotChangeOpaqueUID() throws {
        var value = TranslationOutputConfirmation()
        value.observe(glassesID: glasses, outputUID: "opaque-port", name: "\n" + String(repeating: "안", count: 100) + "\t", a2dp: true)
        let shown = try XCTUnwrap(value.candidate); XCTAssertEqual(shown.name, String(repeating: "안", count: 80))
        XCTAssertEqual(shown.outputUID, "opaque-port"); value.clear(); XCTAssertFalse(value.confirm(shown.id))
    }
}
