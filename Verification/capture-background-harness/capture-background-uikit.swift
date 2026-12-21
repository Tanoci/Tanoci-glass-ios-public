import Foundation
public struct UIBackgroundTaskIdentifier: Equatable {
    public let rawValue: Int
    public static let invalid = UIBackgroundTaskIdentifier(rawValue: -1)
}
@MainActor public final class UIApplication {
    public static let shared = UIApplication()
    public var grant = true
    public var expireSynchronously = false
    public var ended: [UIBackgroundTaskIdentifier] = []
    public var handlers: [@MainActor () -> Void] = []
    public func beginBackgroundTask(withName: String?, expirationHandler: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        handlers.append(expirationHandler)
        if expireSynchronously { expirationHandler() }
        return grant ? UIBackgroundTaskIdentifier(rawValue: handlers.count) : .invalid
    }
    public func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) { ended.append(identifier) }
    public func reset() { grant = true; expireSynchronously = false; ended = []; handlers = [] }
}
