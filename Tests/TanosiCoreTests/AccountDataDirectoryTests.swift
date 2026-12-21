import XCTest
@testable import TanosiCore

final class AccountDataDirectoryTests: XCTestCase {
    func testLegacyOwnerKeepsExistingDirectoryAndOtherAccountsAreIsolated() {
        let root = URL(fileURLWithPath: "/tmp/Tanosi", isDirectory: true)

        let ownerDirectory = AccountDataDirectory.url(for: "google-uid", legacyOwnerID: "google-uid", root: root)
        let appleDirectory = AccountDataDirectory.url(for: "apple/uid", legacyOwnerID: "google-uid", root: root)
        let otherDirectory = AccountDataDirectory.url(for: "other-uid", legacyOwnerID: "google-uid", root: root)

        XCTAssertEqual(ownerDirectory, root)
        XCTAssertNotEqual(appleDirectory, root)
        XCTAssertNotEqual(appleDirectory, otherDirectory)
        XCTAssertTrue(appleDirectory.path.hasPrefix(root.appendingPathComponent("Accounts").path))
    }

    func testUnownedDeviceKeepsLegacyDirectoryForFirstAccount() {
        let root = URL(fileURLWithPath: "/tmp/Tanosi", isDirectory: true)

        XCTAssertEqual(AccountDataDirectory.url(for: "first-uid", legacyOwnerID: nil, root: root), root)
        XCTAssertEqual(AccountDataDirectory.url(for: nil, legacyOwnerID: "first-uid", root: root), root)
    }

    func testExplicitAccountDirectoriesNeverShareTheLegacyRoot() {
        let root = URL(fileURLWithPath: "/tmp/Tanosi", isDirectory: true)
        let apple = AccountDataDirectory.isolatedURL(for: "apple-uid", root: root)
        let google = AccountDataDirectory.isolatedURL(for: "google-uid", root: root)
        XCTAssertNotEqual(apple, root)
        XCTAssertNotEqual(google, root)
        XCTAssertNotEqual(apple, google)
    }
}
