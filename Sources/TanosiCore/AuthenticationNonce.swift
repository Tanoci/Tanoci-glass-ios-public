import CryptoKit
import Foundation
import Security

public enum AuthenticationNonce {
    public static func make() throws -> String {
        let characters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var nonce = ""

        while nonce.count < 32 {
            var bytes = [UInt8](repeating: 0, count: 32)
            let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            guard status == errSecSuccess else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }

            for byte in bytes where nonce.count < 32 {
                if Int(byte) < characters.count { nonce.append(characters[Int(byte)]) }
            }
        }

        return nonce
    }

    public static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
