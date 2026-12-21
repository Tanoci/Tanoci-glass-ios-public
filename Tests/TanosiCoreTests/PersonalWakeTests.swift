import Foundation
import XCTest
@testable import TanosiCore

final class PersonalWakeTests: XCTestCase {
    func testFourMatchingSamplesFormLocalProfile() throws {
        let sample = try PersonalWakeFeatures.extract(tone())
        let profile = try PersonalWakeProfile(samples: Array(repeating: sample, count: 4))
        XCTAssertTrue(profile.matches(sample))
        XCTAssertFalse(profile.matches(sample.map { $0.map { -$0 } }))
        XCTAssertFalse(profile.matches([]))
        XCTAssertThrowsError(try PersonalWakeProfile(samples: Array(repeating: sample, count: 3)))
    }

    func testSegmenterRequiresCalibrationAndQuietGap() {
        let segmenter = PersonalWakeSegmenter()
        let silence = Data(repeating: 0, count: 40 * 640)
        XCTAssertTrue(segmenter.append(silence).isEmpty)
        XCTAssertTrue(segmenter.calibrated)
        let speech = tone(duration: 0.5)
        XCTAssertTrue(segmenter.append(speech).isEmpty)
        XCTAssertEqual(segmenter.append(Data(repeating: 0, count: 18 * 640)).count, 1)
        XCTAssertTrue(segmenter.append(speech).isEmpty) // requires a new quiet gap
    }

    func testStoreKeepsProfilesSeparateAndDeletesOnlyCurrentAccount() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PersonalWakeStore(root: root)
        let sample = try PersonalWakeFeatures.extract(tone())
        let profile = try PersonalWakeProfile(samples: Array(repeating: sample, count: 4))
        try store.save(profile, accountID: "first")
        XCTAssertTrue(store.load(accountID: "first")?.matches(sample) == true)
        XCTAssertNil(store.load(accountID: "second"))
        let saved = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        try Data(repeating: 0, count: 256_001).write(to: saved)
        XCTAssertNil(store.load(accountID: "first"))
        try store.save(profile, accountID: "first")
        try store.save(profile, accountID: "second")
        try store.delete(accountID: "first")
        XCTAssertNil(store.load(accountID: "first"))
        XCTAssertTrue(store.load(accountID: "second")?.matches(sample) == true)
    }

    func testEnrollmentCompletesOnlyAfterFourSamples() throws {
        let sample = try PersonalWakeFeatures.extract(tone())
        let enrollment = PersonalWakeEnrollment()
        for count in 1...3 {
            XCTAssertNil(try enrollment.accept(sample))
            XCTAssertEqual(enrollment.count, count)
        }
        XCTAssertTrue(try XCTUnwrap(enrollment.accept(sample)).matches(sample))
    }

    private func tone(duration: Double = 0.5) -> Data {
        var data = Data()
        for index in 0..<Int(16_000 * duration) {
            let value = Int16((sin(Double(index) * 2 * .pi * 440 / 16_000) * 12_000).rounded())
            let bits = UInt16(bitPattern: value)
            data.append(UInt8(truncatingIfNeeded: bits))
            data.append(UInt8(truncatingIfNeeded: bits >> 8))
        }
        return data
    }
}
