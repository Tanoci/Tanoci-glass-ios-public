import Foundation
import Security
import Combine
import UIKit
import TanosiCore

/// Matches Android's separate encrypted local map/search key. Never publishes
/// credentials, synchronizes them, or reads Android's stored configuration.
@MainActor final class KakaoMapSettings: ObservableObject {
    static let shared = KakaoMapSettings()
    @Published private(set) var configured = false
    @Published private(set) var revision = UUID()
    @Published private(set) var message: String?
    private let service = "com.tanoci.local-kakao-map"
    private let account = "rest-key"
    private init() { configured = (try? read()) != nil }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false]
    }
    func save(_ raw: String) {
        do {
            let value = try KakaoStaticMapPolicy.key(raw)
            let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
            var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw KakaoMapFailure.missingKey }
            configured = true; revision = UUID(); message = "지도 연결 설정을 저장했어요."
        } catch { message = "지도 연결 설정을 저장하지 못했어요. 키 형식과 기기 잠금 상태를 확인해 주세요." }
    }
    func clear() {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { message = "지도 연결 설정을 삭제하지 못했어요."; return }
        configured = false; revision = UUID(); message = "지도 연결 설정을 삭제했어요."
    }
    func credential(foregroundOnly: Bool = true) throws -> (key: String, revision: UUID) {
        if foregroundOnly, UIApplication.shared.applicationState != .active { throw CancellationError() }
        let key = try read()
        // A background process launch may initialize while Keychain is locked.
        // Refresh the presence state on the next successful foreground read.
        configured = true; return (key, revision)
    }
    func require(_ ticket: UUID, foregroundOnly: Bool = true) throws {
        if foregroundOnly, UIApplication.shared.applicationState != .active { throw CancellationError() }
        guard configured, revision == ticket else { throw KakaoMapFailure.missingKey }
    }
    private func read() throws -> String {
        var request = query
        request[kSecReturnData as String] = true; request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count <= 512, let value = String(data: data, encoding: .utf8) else { throw KakaoMapFailure.missingKey }
        return try KakaoStaticMapPolicy.key(value)
    }
}
