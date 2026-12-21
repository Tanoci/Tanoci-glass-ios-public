import XCTest
@testable import TanosiCore

final class H264RTPAssemblerTests: XCTestCase {
    private func packet(_ seq: UInt16, _ time: UInt32, _ bytes: [UInt8], marker: Bool = true, pt: UInt8 = 96, ssrc: UInt32 = 7) -> Data {
        var b: [UInt8] = [0x80, pt | (marker ? 128 : 0), UInt8(seq >> 8), UInt8(seq & 255)]
        for word in [time, ssrc] { b += [UInt8((word >> 24) & 255), UInt8((word >> 16) & 255), UInt8((word >> 8) & 255), UInt8(word & 255)] }
        return Data(b + bytes)
    }
    private func units(_ events: [H264RTPEvent]) -> [H264AccessUnit] {
        events.compactMap { if case .accessUnit(let unit) = $0 { return unit }; return nil }
    }
    private func ready() throws -> H264RTPAssembler {
        var a = try H264RTPAssembler(payloadType: 96)
        _ = try a.append(packet(0, 0, [0x67, 1]))
        return a
    }
    func testRTPHeaderCSRCAndExtensionAndPaddingAreRemoved() throws {
        var b = [UInt8](packet(0xffff, 0x87654321, []))
        b[0] = 0xb1
        b += [0, 0, 0, 9, 0xab, 0xcd, 0, 1, 4, 3, 2, 1, 0x65, 8, 0, 0, 3]
        let p = try RTPVideoPacket(data: Data(b))
        XCTAssertEqual(p.sequence, 65535); XCTAssertEqual(p.timestamp, 0x87654321)
        XCTAssertEqual(p.ssrc, 7); XCTAssertEqual(p.payload, Data([0x65, 8])); XCTAssertTrue(p.marker)
    }
    func testRTPRejectsTruncatedHeaderExtensionPaddingAndEmptyPayload() {
        var badVersion = packet(0, 0, [1]); badVersion[0] = 0x40
        var badCSRC = packet(0, 0, [1]); badCSRC[0] = 0x8f
        var badExtension = packet(0, 0, [0, 0, 0, 2, 1]); badExtension[0] = 0x90
        var badPadding = packet(0, 0, [1, 0]); badPadding[0] = 0xa0
        var fullPadding = packet(0, 0, [1, 2]); fullPadding[0] = 0xa0
        for d in [Data(), Data(repeating: 0, count: 11), packet(0, 0, []), badVersion, badCSRC, badExtension, badPadding, fullPadding] {
            XCTAssertThrowsError(try RTPVideoPacket(data: d))
        }
    }
    func testStartupDropsUnknownIDRTailAndWaitsForNextKeyframe() throws {
        var a = try H264RTPAssembler(payloadType: 96)
        XCTAssertTrue(try a.append(packet(0, 0, [0x65, 1])).isEmpty)
        XCTAssertTrue(try a.append(packet(1, 90, [0x61, 2])).isEmpty)
        XCTAssertTrue(a.awaitingKeyFrame)
        let u = units(try a.append(packet(2, 180, [0x65, 3])))
        XCTAssertEqual(u.count, 1); XCTAssertTrue(u[0].isKeyFrame); XCTAssertFalse(a.awaitingKeyFrame)
        XCTAssertEqual(units(try a.append(packet(3, 270, [0x61, 4]))).count, 1)
    }
    func testSingleNALProducesLengthPrefixedAVCSample() throws {
        var a = try ready()
        let u = units(try a.append(packet(1, 90, [0x65, 0xaa, 0xbb])))
        XCTAssertEqual(u.first?.avcc, Data([0, 0, 0, 3, 0x65, 0xaa, 0xbb]))
        XCTAssertEqual(u.first?.timestamp, 90)
    }
    func testSTAPAEmitsParameterSetsAndMultipleSlicesInOneAccessUnit() throws {
        var a = try ready()
        let e = try a.append(packet(1, 90, [0x78, 0, 2, 0x67, 1, 0, 2, 0x68, 2, 0, 2, 0x65, 3, 0, 2, 0x65, 4]))
        XCTAssertEqual(e.first, .parameterSets([Data([0x67, 1]), Data([0x68, 2])]))
        XCTAssertEqual(units(e).first?.nalUnits.count, 4)
    }
    func testFUAReassemblesAcrossSequenceAndTimestampWrap() throws {
        var a = try H264RTPAssembler(payloadType: 96)
        _ = try a.append(packet(65534, .max, [0x67, 1]))
        XCTAssertTrue(try a.append(packet(65535, 0, [0x7c, 0x85, 1, 2], marker: false)).isEmpty)
        XCTAssertTrue(try a.append(packet(0, 0, [0x7c, 0x05, 3], marker: false)).isEmpty)
        let u = units(try a.append(packet(1, 0, [0x7c, 0x45, 4])))
        XCTAssertEqual(u.first?.nalUnits, [Data([0x65, 1, 2, 3, 4])])
    }
    func testFUAAllowsEmptyPayloadAndIgnoresReservedBit() throws {
        var a = try ready()
        _ = try a.append(packet(1, 1, [0x7c, 0xa5], marker: false))
        let u = units(try a.append(packet(2, 1, [0x7c, 0x65, 9])))
        XCTAssertEqual(u.first?.nalUnits, [Data([0x65, 9])])
    }
    func testMissingFragmentInvalidatesAUAndRequiresNewIDR() throws {
        var a = try ready()
        _ = try a.append(packet(1, 1, [0x7c, 0x85, 1], marker: false))
        XCTAssertEqual(try a.append(packet(3, 1, [0x7c, 0x45, 3])), [.discontinuity])
        XCTAssertTrue(try a.append(packet(4, 2, [0x61, 1])).isEmpty)
        XCTAssertEqual(units(try a.append(packet(5, 3, [0x65, 1]))).count, 1)
    }
    func testDuplicateAndLatePacketsDoNotMutateAssembly() throws {
        var a = try ready()
        let start = packet(1, 1, [0x7c, 0x85, 1], marker: false)
        _ = try a.append(start)
        XCTAssertTrue(try a.append(start).isEmpty)
        XCTAssertTrue(try a.append(packet(65535, 0, [0x61, 0])).isEmpty)
        XCTAssertEqual(units(try a.append(packet(2, 1, [0x7c, 0x45, 2]))).first?.nalUnits, [Data([0x65, 1, 2])])
    }
    func testConflictingDuplicateAndNewSSRCFailUntilExplicitReset() throws {
        var a = try ready()
        XCTAssertThrowsError(try a.append(packet(0, 0, [0x67, 2])))
        XCTAssertThrowsError(try a.append(packet(1, 1, [0x65, 1], ssrc: 8)))
        a.reset()
        XCTAssertNoThrow(try a.append(packet(1, 1, [0x67, 1], ssrc: 8)))
        XCTAssertEqual(units(try a.append(packet(2, 2, [0x65, 1], ssrc: 8))).count, 1)
    }
    func testOtherPayloadTypeCannotAdvanceSequenceOrChangeSource() throws {
        var a = try ready()
        XCTAssertTrue(try a.append(packet(500, 8, [0xff], pt: 97, ssrc: 8)).isEmpty)
        XCTAssertEqual(units(try a.append(packet(1, 1, [0x65, 1]))).count, 1)
    }
    func testTimestampBoundaryFinishesUnmarkedAUAndPreservesRawPTS() throws {
        var a = try ready()
        _ = try a.append(packet(1, 100, [0x65, 1], marker: false))
        let e = try a.append(packet(2, 50, [0x61, 2]))
        XCTAssertEqual(units(e).map(\.timestamp), [100, 50])
    }
    func testUnfinishedFUAtNewTimestampSignalsDiscontinuity() throws {
        var a = try ready()
        _ = try a.append(packet(1, 1, [0x7c, 0x85, 1], marker: false))
        let e = try a.append(packet(2, 2, [0x65, 2]))
        XCTAssertEqual(e.first, .discontinuity); XCTAssertEqual(units(e).count, 1)
    }
    func testSTAPARejectsEmptyTruncatedZeroLengthAndNestedPackets() throws {
        for payload: [UInt8] in [[0x78], [0x78, 0], [0x78, 0, 0], [0x78, 0, 3, 0x65], [0x78, 0, 1, 0x78]] {
            var a = try ready(); XCTAssertThrowsError(try a.append(packet(1, 1, payload)))
        }
    }
    func testFUARejectsInvalidFlagsMarkerAndChangedHeader() throws {
        for payload: [UInt8] in [[0x7c], [0x7c, 0xc5, 1], [0x7c, 0x80, 1], [0x7c, 0x85, 1]] {
            var a = try ready(); XCTAssertThrowsError(try a.append(packet(1, 1, payload)))
        }
        var a = try ready()
        _ = try a.append(packet(1, 1, [0x7c, 0x85, 1], marker: false))
        XCTAssertThrowsError(try a.append(packet(2, 1, [0x5c, 0x45, 2]))) { XCTAssertEqual($0 as? GlassesStreamFailure, .malformedMessage) }
    }
    func testUnsupportedAndForbiddenNALTypesAreRejected() throws {
        for header: UInt8 in [0, 25, 26, 27, 29, 30, 31, 0xe5] {
            var a = try ready(); XCTAssertThrowsError(try a.append(packet(1, 1, [header, 1])))
        }
    }
    func testAccessUnitByteAndNALCountLimitsResetPartialState() throws {
        var a = try H264RTPAssembler(payloadType: 96, maximumAccessUnitBytes: 64)
        _ = try a.append(packet(0, 0, [0x67]))
        XCTAssertThrowsError(try a.append(packet(1, 1, [0x65] + Array(repeating: 1, count: 60))))
        XCTAssertTrue(a.awaitingKeyFrame)
        var b = try ready()
        for i in 1...256 { _ = try b.append(packet(UInt16(i), 1, [0x65], marker: false)) }
        XCTAssertThrowsError(try b.append(packet(257, 1, [0x65])))
    }
    func testTruncatedRTPAndFUAOverflowCannotLeakPreviousSlices() throws {
        var a = try H264RTPAssembler(payloadType: 96, maximumAccessUnitBytes: 64)
        _ = try a.append(packet(0, 0, [0x67]))
        _ = try a.append(packet(1, 1, [0x7c, 0x85] + Array(repeating: 1, count: 50), marker: false))
        XCTAssertThrowsError(try a.append(packet(2, 1, [0x7c, 0x45] + Array(repeating: 1, count: 20))))
        XCTAssertThrowsError(try a.append(Data([0])))
        XCTAssertTrue(try a.append(packet(3, 2, [0x65, 2])).isEmpty)
        XCTAssertEqual(units(try a.append(packet(4, 3, [0x65, 3]))).first?.nalUnits, [Data([0x65, 3])])
    }
}
