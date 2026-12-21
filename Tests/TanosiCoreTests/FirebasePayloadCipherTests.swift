import CryptoKit
import Foundation
import XCTest
@testable import TanosiCore

final class FirebasePayloadCipherTests: XCTestCase {
    func testAuthenticatedPayloadRoundTripsAndRejectsWrongContext() throws {
        let key = Data(repeating: 7, count: 32), context = Data("record:123".utf8)
        let plaintext = Data("private transcript".utf8)
        let sealed = try FirebasePayloadCipher.seal(plaintext, key: key, authenticating: context)

        XCTAssertNotEqual(sealed, plaintext)
        XCTAssertEqual(try FirebasePayloadCipher.open(sealed, key: key, authenticating: context), plaintext)
        XCTAssertThrowsError(try FirebasePayloadCipher.open(sealed, key: key, authenticating: Data("record:456".utf8)))
    }

    func testFileEncryptionStreamsAndRoundTripsLargeContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.m4a")
        let encrypted = root.appendingPathComponent("encrypted.bin")
        let restored = root.appendingPathComponent("restored.m4a")
        let plaintext = Data((0..<700_000).map { UInt8($0 % 251) })
        try plaintext.write(to: source)
        let key = Data(repeating: 9, count: 32), context = Data("voiceMemo:123".utf8)

        try FirebasePayloadCipher.sealFile(at: source, to: encrypted, key: key, authenticating: context)
        XCTAssertNil(try Data(contentsOf: encrypted).range(of: plaintext.prefix(128)))
        try FirebasePayloadCipher.openFile(at: encrypted, to: restored, key: key, authenticating: context)
        XCTAssertEqual(try Data(contentsOf: restored), plaintext)
    }

    func testFileEncryptionRejectsCorruptedChunk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source"), encrypted = root.appendingPathComponent("encrypted"), restored = root.appendingPathComponent("restored")
        try Data(repeating: 1, count: 8).write(to: source)
        let key = Data(repeating: 3, count: 32), context = Data("photo:123".utf8)
        try FirebasePayloadCipher.sealFile(at: source, to: encrypted, key: key, authenticating: context)
        var bytes = try Data(contentsOf: encrypted); bytes[bytes.count - 1] ^= 0xFF
        try bytes.write(to: encrypted)
        XCTAssertThrowsError(try FirebasePayloadCipher.openFile(at: encrypted, to: restored, key: key, authenticating: context))
    }
}
