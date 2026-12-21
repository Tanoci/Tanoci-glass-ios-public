import XCTest
@testable import TanosiCore

final class AuthenticationNonceTests: XCTestCase {
    func testNonceShapeAndSHA256() throws {
        let nonce = try AuthenticationNonce.make()
        XCTAssertEqual(nonce.count, 32)
        XCTAssertTrue(nonce.allSatisfy("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._".contains))
        XCTAssertEqual(
            AuthenticationNonce.sha256("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
