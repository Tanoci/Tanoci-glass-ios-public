import CryptoKit
import Foundation

/// Account-scoped, device-only acoustic templates. Raw microphone audio is never written.
public struct PersonalWakeStore {
    private let root: URL

    public init(root: URL? = nil) throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        self.root = root ?? support.appendingPathComponent("PersonalWake", isDirectory: true)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var directory = self.root
        try directory.setResourceValues(values)
    }

    public func load(accountID: String) -> PersonalWakeProfile? {
        guard let url = url(for: accountID),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...256_000).contains(size),
              let data = try? Data(contentsOf: url), data.count == size,
              let profile = try? JSONDecoder().decode(PersonalWakeProfile.self, from: data),
              profile.isValid else { return nil }
        return profile
    }

    public func save(_ profile: PersonalWakeProfile, accountID: String) throws {
        guard profile.isValid, let url = url(for: accountID) else { throw PersonalWakeError.invalidSamples }
        let data = try JSONEncoder().encode(profile)
        guard data.count <= 256_000 else { throw PersonalWakeError.invalidSamples }
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    public func delete(accountID: String) throws {
        guard let url = url(for: accountID) else { return }
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private func url(for accountID: String) -> URL? {
        guard !accountID.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(digest + ".json")
    }
}
