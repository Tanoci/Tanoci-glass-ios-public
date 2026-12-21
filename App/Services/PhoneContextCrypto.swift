import Foundation
import CryptoKit
import Security
import TanosiCore

/// Separate key and authenticated domain from user-authored memos. Never synchronizes to iCloud.
enum PhoneContextCrypto {
    private static func query(accountKey: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.tanoci.personal-context",
         kSecAttrAccount as String: accountKey,
         kSecAttrSynchronizable as String: false]
    }
    private static let context = Data("TANOCI-PHONE-BOOTSTRAP-V1".utf8)
    @MainActor static func makeStore() throws -> PhoneContextStore {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { throw PhoneContextStoreError.unavailable }
        let profileStore = PhoneUserProfileStore.shared
        let accountKey = profileStore.accountScopedKey("phone-bootstrap-aes-v1")
        let accountRoot = profileStore.accountDataDirectory(root: support.appendingPathComponent("Tanosi", isDirectory: true))
        return PhoneContextStore(root: accountRoot.appendingPathComponent("PhoneContext", isDirectory: true),
            seal: { try seal($0, creating: $1, accountKey: accountKey) },
            open: { try open($0, accountKey: accountKey) })
    }
    private static func seal(_ data: Data, creating: Bool, accountKey: String) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key(create: creating, accountKey: accountKey), authenticating: context).combined else { throw PhoneContextStoreError.unavailable }
        return combined
    }
    private static func open(_ data: Data, accountKey: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key(create: false, accountKey: accountKey), authenticating: context)
    }
    private static func key(create: Bool, accountKey: String) throws -> SymmetricKey {
        var request = query(accountKey: accountKey)
        request[kSecReturnData as String] = true; request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecSuccess {
            guard let bytes = result as? Data, bytes.count == 32 else { throw PhoneContextStoreError.unavailable }
            return SymmetricKey(data: bytes)
        }
        guard status == errSecItemNotFound, create else { throw PhoneContextStoreError.unavailable }
        let generated = SymmetricKey(size: .bits256), bytes = generated.withUnsafeBytes { Data($0) }
        var attributes = query(accountKey: accountKey); attributes[kSecValueData as String] = bytes
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(attributes as CFDictionary, nil)
        if added == errSecDuplicateItem { return try key(create: false, accountKey: accountKey) }
        guard added == errSecSuccess else { throw PhoneContextStoreError.unavailable }
        return generated
    }
}
