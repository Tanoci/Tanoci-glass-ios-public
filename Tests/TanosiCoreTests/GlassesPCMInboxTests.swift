import XCTest
@testable import TanosiCore

final class GlassesPCMInboxTests: XCTestCase {
    private let pcm = Data([0x00, 0x80, 0xff, 0x7f])
    func testPCMInboxPreservesDecodedBytesAndAcceptsArbitraryFirstIndex() {
        let q = GlassesPCMInbox(channel: .translation)
        XCTAssertTrue(q.push(channel: .translation, index: 82, data: pcm))
        XCTAssertFalse(q.push(channel: .translation, index: 83, data: pcm))
        let batch = q.drain(); XCTAssertNil(batch.failure)
        XCTAssertEqual(batch.frames.map(\.index), [82, 83]); XCTAssertEqual(batch.frames.first?.pcm16k, pcm)
    }
    func testPCMInboxWrongChannelDoesNotScheduleOrAffectSequence() {
        let q = GlassesPCMInbox(channel: .translation)
        XCTAssertFalse(q.push(channel: .dialogue, index: 0, data: pcm))
        XCTAssertTrue(q.push(channel: .translation, index: 1, data: pcm))
        XCTAssertFalse(q.push(channel: .dialogue, index: 70, data: pcm))
        XCTAssertNil(q.drain().failure)
        XCTAssertTrue(q.push(channel: .translation, index: 2, data: pcm)); XCTAssertNil(q.drain().failure)
    }
    func testPCMInboxOneScheduledDrainAndSequencePersistsAcrossDrain() {
        let q = GlassesPCMInbox(channel: .dialogue)
        XCTAssertTrue(q.push(channel: .dialogue, index: 4, data: pcm))
        XCTAssertEqual(q.drain().frames.count, 1)
        XCTAssertTrue(q.push(channel: .dialogue, index: 5, data: pcm)); XCTAssertEqual(q.drain().frames.count, 1)
        XCTAssertTrue(q.drain().frames.isEmpty)
    }
    func testPCMInboxMalformedFrameFailsClosedWithoutPartialDelivery() {
        for invalid in [Data(), Data([1]), Data(repeating: 0, count: 3_202)] {
            let q = GlassesPCMInbox(channel: .translation)
            _ = q.push(channel: .translation, index: 0, data: pcm)
            _ = q.push(channel: .translation, index: 1, data: invalid)
            let batch = q.drain(); XCTAssertEqual(batch.failure, .invalidFrame); XCTAssertTrue(batch.frames.isEmpty)
            XCTAssertFalse(q.push(channel: .translation, index: 2, data: pcm)); XCTAssertNil(q.drain().failure)
        }
    }
    func testPCMInboxNegativeIndexFailsBeforeAcceptingPCM() {
        let q = GlassesPCMInbox(channel: .translation)
        XCTAssertTrue(q.push(channel: .translation, index: -1, data: pcm)); XCTAssertEqual(q.drain().failure, .invalidFrame)
    }
    func testPCMInboxGapDuplicateAndResetCannotCompressOrReplayAudio() {
        for next in [0, 4, 7] {
            let q = GlassesPCMInbox(channel: .translation)
            _ = q.push(channel: .translation, index: 4, data: pcm); _ = q.drain()
            _ = q.push(channel: .translation, index: next, data: pcm)
            let batch = q.drain(); XCTAssertEqual(batch.failure, .discontinuity); XCTAssertTrue(batch.frames.isEmpty)
        }
    }
    func testPCMInboxIndexOverflowDoesNotTrap() {
        let q = GlassesPCMInbox(channel: .translation)
        _ = q.push(channel: .translation, index: Int.max, data: pcm); _ = q.drain()
        _ = q.push(channel: .translation, index: 0, data: pcm)
        XCTAssertEqual(q.drain().failure, .discontinuity)
    }
    func testPCMInboxByteBudgetIncludesEveryPendingFrame() {
        let q = GlassesPCMInbox(channel: .translation); let block = Data(repeating: 0, count: 3_200)
        for index in 0..<10 { _ = q.push(channel: .translation, index: index, data: block) }
        _ = q.push(channel: .translation, index: 10, data: pcm)
        let batch = q.drain(); XCTAssertEqual(batch.failure, .overflow); XCTAssertTrue(batch.frames.isEmpty)
    }
    func testPCMInboxSmallPacketsAlsoHaveCountBudget() {
        let q = GlassesPCMInbox(channel: .translation)
        for index in 0..<65 { _ = q.push(channel: .translation, index: index, data: pcm) }
        XCTAssertEqual(q.drain().failure, .overflow)
    }
    func testPCMInboxCloseDropsScheduledPCMAndRetiredInboxCannotReopen() {
        let old = GlassesPCMInbox(channel: .translation)
        _ = old.push(channel: .translation, index: 0, data: pcm); old.close(); old.close()
        XCTAssertTrue(old.drain().frames.isEmpty); XCTAssertFalse(old.push(channel: .translation, index: 1, data: pcm))
        let fresh = GlassesPCMInbox(channel: .translation)
        XCTAssertTrue(fresh.push(channel: .translation, index: 900, data: pcm)); XCTAssertEqual(fresh.drain().frames.count, 1)
    }
    func testPCMInboxDrainFreesByteAndPacketCapacity() {
        let q = GlassesPCMInbox(channel: .translation); let block = Data(repeating: 0, count: 3_200)
        for group in 0..<20 {
            for offset in 0..<10 { _ = q.push(channel: .translation, index: group * 10 + offset, data: block) }
            let batch = q.drain(); XCTAssertNil(batch.failure); XCTAssertEqual(batch.frames.count, 10)
        }
    }
}
