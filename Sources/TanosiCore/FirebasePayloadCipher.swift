import CryptoKit
import Foundation

public enum FirebasePayloadCipher {
    private static let fileHeader = Data("TANOSIF1".utf8)
    private static let chunkSize = 256 * 1_024

    public static func seal(_ data: Data, key: Data, authenticating context: Data) throws -> Data {
        guard key.count == 32, let box = try AES.GCM.seal(data, using: SymmetricKey(data: key), authenticating: context).combined else {
            throw CryptoKitError.authenticationFailure
        }
        return box
    }

    public static func open(_ data: Data, key: Data, authenticating context: Data) throws -> Data {
        guard key.count == 32 else { throw CryptoKitError.authenticationFailure }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: SymmetricKey(data: key), authenticating: context)
    }

    public static func sealFile(at source: URL, to destination: URL, key: Data, authenticating context: Data) throws {
        guard key.count == 32 else { throw CryptoKitError.authenticationFailure }
        let encryptionKey = SymmetricKey(data: key)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: fileHeader,
                                             attributes: [.protectionKey: FileProtectionType.complete]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.seekToEnd()
        var index: UInt64 = 0
        while true {
            let chunk = try input.read(upToCount: chunkSize) ?? Data()
            guard !chunk.isEmpty else { break }
            var authenticated = context
            authenticated.append(contentsOf: withUnsafeBytes(of: index.bigEndian, Array.init))
            guard let encrypted = try AES.GCM.seal(chunk, using: encryptionKey, authenticating: authenticated).combined else {
                throw CryptoKitError.authenticationFailure
            }
            var length = UInt32(encrypted.count).bigEndian
            // #399: write(_:)는 실패하면 Objective-C 예외로 앱을 끈다(잠금 중 `complete` 파일이면 EPERM). 오류로 받는다.
            try output.write(contentsOf: Data(bytes: &length, count: MemoryLayout<UInt32>.size))
            try output.write(contentsOf: encrypted)
            index += 1
        }
    }

    public static func openFile(at source: URL, to destination: URL, key: Data, authenticating context: Data) throws {
        guard key.count == 32 else { throw CryptoKitError.authenticationFailure }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard try readExactly(fileHeader.count, from: input) == fileHeader else { throw CryptoKitError.authenticationFailure }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil,
                                             attributes: [.protectionKey: FileProtectionType.complete]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let encryptionKey = SymmetricKey(data: key)
        var index: UInt64 = 0
        while true {
            let lengthData = try input.read(upToCount: MemoryLayout<UInt32>.size) ?? Data()
            if lengthData.isEmpty { break }
            guard lengthData.count == MemoryLayout<UInt32>.size else { throw CryptoKitError.authenticationFailure }
            let length = lengthData.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard length >= 28, length <= chunkSize + 28 else { throw CryptoKitError.authenticationFailure }
            let encrypted = try readExactly(Int(length), from: input)
            var authenticated = context
            authenticated.append(contentsOf: withUnsafeBytes(of: index.bigEndian, Array.init))
            let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: encryptionKey, authenticating: authenticated)
            try output.write(contentsOf: plaintext)
            index += 1
        }
    }

    private static func readExactly(_ count: Int, from handle: FileHandle) throws -> Data {
        var result = Data()
        while result.count < count {
            let part = try handle.read(upToCount: count - result.count) ?? Data()
            guard !part.isEmpty else { throw CryptoKitError.authenticationFailure }
            result.append(part)
        }
        return result
    }
}
