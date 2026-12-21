import Combine
import FirebaseAuth
import Foundation
import TanosiCore

@MainActor final class PhoneUserProfileStore: ObservableObject {
    static let shared = PhoneUserProfileStore()
    private static let deviceOwnerKey = "tanosi.device-data-owner.v1"

    @Published private(set) var profile: UserProfile?
    private let defaults: UserDefaults
    private var userID: String?
    var registeredDeviceDataOwnerID: String? { defaults.string(forKey: Self.deviceOwnerKey) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load(userID: String?) {
        self.userID = userID
        guard let userID,
              let data = defaults.data(forKey: key(for: userID)),
              let stored = try? JSONDecoder().decode(UserProfile.self, from: data) else {
            profile = nil
            return
        }
        profile = UserProfile(name: stored.name, interests: Set(stored.interests))
    }

    @discardableResult func save(_ value: UserProfile) -> Bool {
        guard let userID, Auth.auth().currentUser?.uid == userID,
              let data = try? JSONEncoder().encode(value) else { return false }
        defaults.set(data, forKey: key(for: userID))
        profile = value
        AccountStateBackup.schedule()
        return true
    }

    func storedProfile(userID: String) -> UserProfile? {
        defaults.data(forKey: key(for: userID)).flatMap { try? JSONDecoder().decode(UserProfile.self, from: $0) }
    }

    /// Writes a profile brought back from the cloud after a reinstall.
    func restore(_ value: UserProfile, userID: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key(for: userID))
        if self.userID == userID { profile = value }
    }

    var aiReference: String {
        guard Auth.auth().currentUser?.uid == userID else { return "" }
        return profile?.aiReference ?? ""
    }

    func remove(userID: String) {
        defaults.removeObject(forKey: key(for: userID))
        if self.userID == userID { load(userID: nil) }
    }

    func registerDeviceDataOwner(_ userID: String) {
        guard defaults.string(forKey: Self.deviceOwnerKey) == nil else { return }
        defaults.set(userID, forKey: Self.deviceOwnerKey)
        assert(defaults.string(forKey: Self.deviceOwnerKey) == userID)
    }

    func accountDataDirectory(root: URL, userID: String? = Auth.auth().currentUser?.uid) -> URL {
        if let userID { registerDeviceDataOwner(userID) }
        return AccountDataDirectory.url(
            for: userID,
            legacyOwnerID: defaults.string(forKey: Self.deviceOwnerKey),
            root: root
        )
    }

    func accountScopedKey(_ key: String, userID: String? = Auth.auth().currentUser?.uid) -> String {
        guard let userID else { return key }
        registerDeviceDataOwner(userID)
        guard defaults.string(forKey: Self.deviceOwnerKey) != userID else { return key }
        return "\(key).\(userID)"
    }

    /// The key `accountScopedKey` would return, without registering a device data owner.
    /// For reads that may run before the first sign-in state is handled.
    func peekAccountScopedKey(_ key: String, userID: String) -> String {
        let owner = defaults.string(forKey: Self.deviceOwnerKey)
        return owner == nil || owner == userID ? key : "\(key).\(userID)"
    }

    private func key(for userID: String) -> String { "tanosi.user-profile.v1.\(userID)" }
}
