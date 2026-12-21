import XCTest
@testable import TanosiCore

final class CompleteMediaContainerTests: XCTestCase {
    private func box(_ type: String, bytes: [UInt8] = [], length: UInt64? = nil, extended: Bool = false) -> Data {
        let count = length ?? UInt64(bytes.count + (extended ? 16 : 8))
        var data = Data((0..<4).reversed().map { UInt8(truncatingIfNeeded: (extended ? 1 : count) >> ($0 * 8)) })
        data.append(contentsOf: type.utf8)
        if extended { data.append(contentsOf: (0..<8).reversed().map { UInt8(truncatingIfNeeded: count >> ($0 * 8)) }) }
        data.append(contentsOf: bytes); return data
    }
    private func validate(_ data: Data) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try CompleteMediaContainer.validateISOFile(file)
    }
    func testContainerAcceptsWholeTopLevelBoxesInEitherMetadataOrder() throws {
        try validate(box("ftyp", bytes: [1, 2, 3, 4]) + box("moov") + box("mdat", bytes: [9, 8, 7]))
        try validate(box("mdat", bytes: [9, 8, 7]) + box("moov"))
    }
    func testContainerRejectsTruncatedFastStartPayloadEvenWithReadableMetadata() {
        XCTAssertThrowsError(try validate(box("moov") + box("mdat", bytes: [9, 8, 7], length: 100)))
    }
    func testContainerRequiresMovieAndNonemptyMedia() {
        XCTAssertThrowsError(try validate(box("moov") + box("mdat")))
        XCTAssertThrowsError(try validate(box("free") + box("mdat", bytes: [1])))
        XCTAssertThrowsError(try validate(box("moov") + box("free")))
    }
    func testContainerSupportsExtendedAndEndOfFileBoxSizes() throws {
        try validate(box("moov", extended: true) + box("mdat", bytes: [1], extended: true))
        try validate(box("moov") + box("mdat", bytes: [1], length: 0))
    }
    func testContainerRejectsSmallOverflowingOrPartialExtendedHeaders() {
        XCTAssertThrowsError(try validate(box("moov", length: 7) + box("mdat", bytes: [1])))
        XCTAssertThrowsError(try validate(box("moov", length: UInt64.max, extended: true) + box("mdat", bytes: [1])))
        XCTAssertThrowsError(try validate(box("moov") + box("mdat", length: 1)))
        XCTAssertThrowsError(try validate(box("moov") + box("mdat", length: 8, extended: true)))
    }
    func testContainerRejectsTrailingIncompleteHeaderAndDoesNotAssumeExtensionMeansComplete() {
        XCTAssertThrowsError(try validate(box("moov") + box("mdat", bytes: [1]) + Data([0, 1, 2])))
        XCTAssertThrowsError(try validate(Data("fake movie payload".utf8)))
        XCTAssertThrowsError(try validate(Data()))
    }
}
