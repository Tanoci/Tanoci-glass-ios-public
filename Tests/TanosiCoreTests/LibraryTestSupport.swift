import Foundation
@testable import TanosiCore
#if canImport(CryptoKit)
import CryptoKit
#endif

enum LibraryTestSupport {
    static func store(_ directory: URL) -> LocalLibrary { LocalLibrary(directory: directory, digest: digest) }
    static func digest(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        // Non-cryptographic test double for the digest port on Windows. These
        // tests prove store behavior, not production SHA-256 or Apple protection.
        return (0..<4).map { lane in
            var value = UInt64(14_695_981_039_346_656_037) &+ UInt64(lane)
            for byte in data { value = (value ^ UInt64(byte)) &* 1_099_511_628_211 }
            return String(format: "%016llx", value)
        }.joined()
        #endif
    }
}
