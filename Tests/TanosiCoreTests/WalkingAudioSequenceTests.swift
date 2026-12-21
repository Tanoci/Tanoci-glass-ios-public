import XCTest
import TanosiCore

final class WalkingAudioSequenceTests: XCTestCase {
    func testOpeningTailIsTrimmedBeforeBriefing() throws {
        var opening = Data([0xF4, 0x01]) // One audible 500-amplitude sample.
        opening.append(Data(repeating: 0, count: 24_000 * 2 * 6))
        let briefing = Data([0xBC, 0x02])

        let joined = try WalkingAudioSequence.join(opening: opening, briefing: briefing)

        XCTAssertEqual(joined.count, 2 + 2_400 * 2 + 2_400 + briefing.count)
        XCTAssertEqual(joined.prefix(2), opening.prefix(2))
        XCTAssertEqual(joined.suffix(2), briefing.suffix(2))
    }
}
