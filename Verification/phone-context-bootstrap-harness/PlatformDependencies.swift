import Foundation
import TanosiCore

// Explicit host substitutes for a controller test, not production keychain/encryption evidence.
@MainActor enum BootstrapPlatformProbe {
    static var root = FileManager.default.temporaryDirectory.appendingPathComponent("bootstrap-mock-\(UUID())")
    static var permissionCalls: [String] = []
    static var calendarError: Error?, contactError: Error?
}
@MainActor enum PhoneContextCrypto {
    static func makeStore() throws -> PhoneContextStore {
        PhoneContextStore(root: BootstrapPlatformProbe.root, seal: { data,_ in data }, open: { $0 })
    }
}
@MainActor final class PhoneTodaySchedule {
    func prepareAccess() async throws {
        BootstrapPlatformProbe.permissionCalls.append("calendar")
        if let error = BootstrapPlatformProbe.calendarError { throw error }
    }
}
@MainActor enum PhoneContactSearch {
    static func prepareAccess() async throws {
        BootstrapPlatformProbe.permissionCalls.append("contacts")
        if let error = BootstrapPlatformProbe.contactError { throw error }
    }
}
