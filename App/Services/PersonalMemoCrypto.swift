import Foundation
import CryptoKit
import Security
import TanosiCore

enum PersonalMemoCrypto {
    private static var query:[String:Any] { [kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:"com.tanoci.personal-context",kSecAttrAccount as String:"memo-aes-v1",kSecAttrSynchronizable as String:false] }
    private static let context=Data("TANOCI-MEMO-CONTEXT-V1".utf8)
    static func seal(_ data:Data,creating:Bool) throws -> Data {
        guard let combined=try AES.GCM.seal(data,using:key(create:creating),authenticating:context).combined else {throw PersonalMemoError.unavailable}
        return combined
    }
    static func open(_ data:Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined:data),using:key(create:false),authenticating:context)
    }
    private static func key(create:Bool) throws -> SymmetricKey {
        var request=query;request[kSecReturnData as String]=true;request[kSecMatchLimit as String]=kSecMatchLimitOne
        request[kSecUseAuthenticationUI as String]=kSecUseAuthenticationUIFail
        var result:CFTypeRef?;let status=SecItemCopyMatching(request as CFDictionary,&result)
        if status==errSecSuccess {
            guard let bytes=result as? Data,bytes.count==32 else {throw PersonalMemoError.unavailable}
            return SymmetricKey(data:bytes)
        }
        guard status==errSecItemNotFound,create else {throw PersonalMemoError.unavailable}
        let generated=SymmetricKey(size:.bits256),bytes=generated.withUnsafeBytes{Data($0)}
        var attributes=query;attributes[kSecValueData as String]=bytes
        attributes[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added=SecItemAdd(attributes as CFDictionary,nil)
        if added==errSecDuplicateItem {return try key(create:false)}
        guard added==errSecSuccess else {throw PersonalMemoError.unavailable}
        return generated
    }
}
