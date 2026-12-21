import Foundation

public enum AccountDataDirectory {
    public static func isolatedURL(for accountID: String, root: URL) -> URL {
        let folder = Data(accountID.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return root.appendingPathComponent("Accounts", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
    }

    public static func url(for accountID: String?, legacyOwnerID: String?, root: URL) -> URL {
        guard let accountID, let legacyOwnerID, accountID != legacyOwnerID else { return root }
        return isolatedURL(for: accountID, root: root)
    }
}
