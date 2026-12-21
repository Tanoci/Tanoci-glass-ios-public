public struct UIBackgroundTaskIdentifier: Equatable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let invalid = Self(rawValue: -1)
}
@MainActor public final class UIApplication {
    public static let shared = UIApplication()
    public var grant = true, expireImmediately = false
    public private(set) var starts = 0, ended: [Int] = []
    private var callbacks: [Int: @MainActor () -> Void] = [:]
    public func reset() { grant = true; expireImmediately = false; starts = 0; ended = []; callbacks = [:] }
    public func beginBackgroundTask(withName: String?, expirationHandler: (@MainActor () -> Void)?) -> UIBackgroundTaskIdentifier {
        guard grant else { return .invalid }
        starts += 1; let id = starts; callbacks[id] = expirationHandler
        if expireImmediately { expirationHandler?() }
        return UIBackgroundTaskIdentifier(rawValue: id)
    }
    public func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) { ended.append(identifier.rawValue) }
    public func expire(_ id: Int) { callbacks[id]?() }
}
