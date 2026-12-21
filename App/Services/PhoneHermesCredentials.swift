import Foundation
import Security
import TanosiCore

/// Installation-local Keychain state. No access group or iCloud synchronization;
/// the footprint survives profile deletion so onboarding cannot silently enroll.
@MainActor final class PhoneHermesCredentials: HermesCredentialStoring {
    private enum Failure: Error { case unavailable }
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.tanoci.hermes-personalization",
         kSecAttrAccount as String:account,kSecAttrSynchronizable as String:false]
    }
    func readRecord() throws -> Data? { try read("record-v1") }
    func writeRecord(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 65_536 else { throw Failure.unavailable }
        try write(data,account:"record-v1")
    }
    func removeRecord() throws {
        let status = SecItemDelete(query("record-v1") as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
    }
    func hasFootprint() throws -> Bool {
        guard let value = try read("enrollment-footprint-v1") else { return false }
        guard value == Data([1]) else { throw Failure.unavailable }; return true
    }
    func markFootprint() throws { try write(Data([1]),account:"enrollment-footprint-v1") }
    private func read(_ account: String) throws -> Data? {
        var request = query(account); request[kSecReturnData as String] = true; request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?; let status = SecItemCopyMatching(request as CFDictionary,&result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, data.count <= 65_536 else { throw Failure.unavailable }; return data
    }
    private func write(_ data: Data, account: String) throws {
        let attributes: [String: Any] = [kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let updated = SecItemUpdate(query(account) as CFDictionary,attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw Failure.unavailable }
        var creation = query(account); creation.merge(attributes) { _,new in new }
        let added = SecItemAdd(creation as CFDictionary,nil)
        if added == errSecDuplicateItem {
            guard SecItemUpdate(query(account) as CFDictionary,attributes as CFDictionary) == errSecSuccess else { throw Failure.unavailable }
        } else if added != errSecSuccess { throw Failure.unavailable }
    }
}
