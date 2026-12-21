import Foundation
public enum CNEntityType { case contacts }
public enum CNAuthorizationStatus { case notDetermined, restricted, denied, authorized, limited, future }
@MainActor public final class CNContactStore {
    public static var status = CNAuthorizationStatus.notDetermined
    public static var instances: [CNContactStore] = []
    public var completion: (@Sendable (Bool, Error?) -> Void)?
    public var prompts = 0
    public init() { Self.instances.append(self) }
    public static func authorizationStatus(for type: CNEntityType) -> CNAuthorizationStatus { status }
    public func requestAccess(for type: CNEntityType, completionHandler: @escaping @Sendable (Bool, Error?) -> Void) {
        prompts += 1; completion = completionHandler
    }
    // No contact data, fetch, call or message API exists in this fixture.
}
