import XCTest
@testable import TanosiCore

final class ToolExecutionLedgerTests: XCTestCase {
    @MainActor func testExplicitIntentAndAuthorizationRequired() async {
        let ledger = ToolExecutionLedger()
        let key = ToolCallKey(generation: ledger.generation, responseID: "r1", callID: "c1")
        XCTAssertFalse(ledger.reserve(key, explicitRequest: false, authorized: true))
        XCTAssertFalse(ledger.reserve(key, explicitRequest: true, authorized: false))
        XCTAssertTrue(ledger.reserve(key, explicitRequest: true, authorized: true))
    }
    @MainActor func testDuplicateAndCrossResponseCallIDCannotExecuteAgain() async {
        let ledger = ToolExecutionLedger()
        let key = ToolCallKey(generation: ledger.generation, responseID: "r1", callID: "c1")
        XCTAssertTrue(ledger.reserve(key, explicitRequest: true, authorized: true))
        XCTAssertFalse(ledger.reserve(key, explicitRequest: true, authorized: true))
        let reused = ToolCallKey(generation: ledger.generation, responseID: "r2", callID: "c1")
        XCTAssertFalse(ledger.reserve(reused, explicitRequest: true, authorized: true))
    }
    @MainActor func testHandoffIsNotCompletionAndReceiptIsImmutable() async {
        let ledger = ToolExecutionLedger()
        let key = ToolCallKey(generation: ledger.generation, responseID: "r1", callID: "c1")
        _ = ledger.reserve(key, explicitRequest: true, authorized: true)
        ledger.settle(key, receipt: .systemHandoff); ledger.settle(key, receipt: .completed)
        XCTAssertEqual(ledger.receipt(for: key), .systemHandoff)
    }
    @MainActor func testOneFollowupAfterAllCallsAndResponseDone() async {
        let ledger = ToolExecutionLedger(); let generation = ledger.generation
        let a = ToolCallKey(generation: generation, responseID: "r1", callID: "c1")
        let b = ToolCallKey(generation: generation, responseID: "r1", callID: "c2")
        _ = ledger.reserve(a, explicitRequest: true, authorized: true)
        _ = ledger.reserve(b, explicitRequest: true, authorized: true)
        ledger.settle(a, receipt: .completed)
        XCTAssertFalse(ledger.takeFollowup(responseID: "r1", generation: generation))
        ledger.closeResponse("r1", generation: generation)
        XCTAssertFalse(ledger.takeFollowup(responseID: "r1", generation: generation))
        ledger.settle(b, receipt: .unsupported)
        XCTAssertTrue(ledger.takeFollowup(responseID: "r1", generation: generation))
        XCTAssertFalse(ledger.takeFollowup(responseID: "r1", generation: generation))
    }
    @MainActor func testResetFencesOldExecutionResults() async {
        let ledger = ToolExecutionLedger()
        let key = ToolCallKey(generation: ledger.generation, responseID: "r1", callID: "c1")
        _ = ledger.reserve(key, explicitRequest: true, authorized: true)
        ledger.reset(); ledger.settle(key, receipt: .completed)
        XCTAssertNil(ledger.receipt(for: key))
        XCTAssertFalse(ledger.reserve(key, explicitRequest: true, authorized: true))
        XCTAssertFalse(ledger.takeFollowup(responseID: "r1", generation: key.generation))
    }
}
