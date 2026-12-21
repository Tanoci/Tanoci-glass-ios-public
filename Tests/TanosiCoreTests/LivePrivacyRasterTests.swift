import XCTest
@testable import TanosiCore

final class LivePrivacyRasterTests: XCTestCase {
    private let whole = LiveDetectedFace(left: 0, top: 0, right: 1, bottom: 1)
    private func plan(_ regions: [LiveDetectedFace] = [], blocked: Bool = false) -> LivePrivacyPlan {
        LivePrivacyPlan(blockFrame: blocked, blurred: regions, phase: .allFaces, presenterID: nil)
    }
    private func pixels(_ width: Int, _ height: Int) -> [UInt8] {
        var result: [UInt8] = []
        for i in 0..<width * height {
            let blue: UInt8 = i % 2 == 0 ? 240 : 0
            result.append(contentsOf: [blue, UInt8((i * 31) % 256), UInt8((i * 13) % 256), 255])
        }
        return result
    }
    private func naive(_ input: [UInt8], width: Int, height: Int, radius: Int = 1) -> [UInt8] {
        var value = input
        for _ in 0..<3 {
            for horizontal in [true, false] {
                let previous = value
                for y in 0..<height { for x in 0..<width { for channel in 0..<3 {
                    var sum = 0
                    for offset in -radius...radius {
                        let sx = min(width - 1, max(0, x + (horizontal ? offset : 0)))
                        let sy = min(height - 1, max(0, y + (horizontal ? 0 : offset)))
                        sum += Int(previous[(sy * width + sx) * 4 + channel])
                    }
                    let divisor = radius * 2 + 1
                    value[(y * width + x) * 4 + channel] = UInt8((sum + divisor / 2) / divisor)
                } } }
            }
        }
        return value
    }
    func testLiveRasterIdentityOutsideMasks() throws {
        let input = pixels(7, 5)
        XCTAssertEqual(try LivePrivacyRaster.render(input, width: 7, height: 5, plan: plan()), input)
    }
    func testLiveRasterMatchesIndependentConvolution() throws {
        let input = pixels(7, 5)
        XCTAssertEqual(try LivePrivacyRaster.render(input, width: 7, height: 5, plan: plan([whole])), naive(input, width: 7, height: 5))
    }
    func testLiveRasterBlockedIsOpaqueBlack() throws {
        let result = try LivePrivacyRaster.render(pixels(7, 5), width: 7, height: 5, plan: plan(blocked: true))
        let expected: [UInt8] = (0..<35).flatMap { _ -> [UInt8] in [0, 0, 0, 255] }
        XCTAssertEqual(result, expected)
    }
    func testLiveRasterMaskUsesTopLeftAndRoundsOutwards() throws {
        let input = pixels(8, 8), blurred = naive(input, width: 8, height: 8)
        let mask = LiveDetectedFace(left: 0.01, top: 0.01, right: 0.24, bottom: 0.24)
        let result = try LivePrivacyRaster.render(input, width: 8, height: 8, plan: plan([mask]))
        for y in 0..<8 { for x in 0..<8 {
            let offset = (y * 8 + x) * 4
            XCTAssertEqual(Array(result[offset..<offset+4]), Array((x < 2 && y < 2 ? blurred : input)[offset..<offset+4]))
        } }
    }
    func testLiveRasterOverlappingMasksNeverCompound() throws {
        let input = pixels(9, 9), half = LiveDetectedFace(left: 0.3, top: 0.3, right: 0.7, bottom: 0.7)
        XCTAssertEqual(try LivePrivacyRaster.render(input, width: 9, height: 9, plan: plan([whole, half, whole])),
            try LivePrivacyRaster.render(input, width: 9, height: 9, plan: plan([whole])))
    }
    func testLiveRasterUniformColorPreservedAtEdges() throws {
        let input: [UInt8] = (0..<25).flatMap { _ -> [UInt8] in [31, 79, 131, 255] }
        XCTAssertEqual(try LivePrivacyRaster.render(input, width: 5, height: 5, plan: plan([whole])), input)
    }
    func testLiveRasterOneRowAndOneColumnClampEdges() throws {
        for (width, height) in [(1, 9), (9, 1), (1, 1)] {
            let input = pixels(width, height)
            XCTAssertEqual(try LivePrivacyRaster.render(input, width: width, height: height, plan: plan([whole])), naive(input, width: width, height: height))
        }
    }
    func testLiveRasterInvalidDimensionsRejectBeforeMultiplication() {
        for (width, height) in [(0, 1), (1, -1), (Int.max, Int.max), (1281, 1), (1, 1281)] {
            XCTAssertThrowsError(try LivePrivacyRaster.render([], width: width, height: height, plan: plan(blocked: true)))
        }
    }
    func testLiveRasterRejectsTruncatedOrPaddedInput() {
        for count in [0, 3, 5, 8] {
            XCTAssertThrowsError(try LivePrivacyRaster.render([UInt8](repeating: 0, count: count), width: 1, height: 1, plan: plan()))
        }
    }
    func testLiveRasterMalformedMaskNeverReturnsRawPixels() {
        for invalid in [LiveDetectedFace(left: .nan, top: 0, right: 1, bottom: 1),
                        LiveDetectedFace(left: -0.01, top: 0, right: 1, bottom: 1),
                        LiveDetectedFace(left: 0, top: 0, right: 0, bottom: 1)] {
            XCTAssertThrowsError(try LivePrivacyRaster.render(pixels(2, 2), width: 2, height: 2, plan: plan([invalid])))
        }
    }
    func testLiveRasterTooManyMasksRejected() {
        XCTAssertThrowsError(try LivePrivacyRaster.render(pixels(2, 2), width: 2, height: 2, plan: plan(Array(repeating: whole, count: 9))))
    }
    func testLiveRasterForcesOpaqueAlpha() throws {
        XCTAssertEqual(try LivePrivacyRaster.render([1, 2, 3, 0], width: 1, height: 1, plan: plan()), [1, 2, 3, 255])
    }
    func testLiveRasterPublicationWidthUsesFourteenPixelRadius() throws {
        let input = pixels(1280, 1)
        XCTAssertEqual(try LivePrivacyRaster.render(input, width: 1280, height: 1, plan: plan([whole])),
            naive(input, width: 1280, height: 1, radius: 14))
    }
}
