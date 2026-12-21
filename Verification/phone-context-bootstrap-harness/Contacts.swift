@_exported import Foundation
public enum CNAuthorizationStatus { case notDetermined, restricted, denied, authorized, limited }
public enum CNEntityType { case contacts }
public enum CNContactFormatterStyle { case fullName }
public protocol CNKeyDescriptor {}
extension String: CNKeyDescriptor {}
public extension Notification.Name { static let CNContactStoreDidChange = Notification.Name("CNContactStoreDidChange") }
public final class CNContact { public let name: String?; public init(_ name: String?) { self.name = name } }
public enum CNContactFormatter {
    public static func descriptorForRequiredKeys(for style: CNContactFormatterStyle) -> any CNKeyDescriptor { "name-only" }
    public static func string(from contact: CNContact, style: CNContactFormatterStyle) -> String? { contact.name }
}
public final class CNContactFetchRequest {
    public let keys: [any CNKeyDescriptor]
    public var unifyResults = false
    public init(keysToFetch: [any CNKeyDescriptor]) { keys = keysToFetch }
}
public final class CNContactStore {
    public static var status = CNAuthorizationStatus.authorized, reads = 0, visited = 0
    public static var rows: [CNContact] = [], request: CNContactFetchRequest?
    public static var onRead: (() throws -> Void)?, onRow: ((Int) -> Void)?
    public init() {}
    public static func authorizationStatus(for type: CNEntityType) -> CNAuthorizationStatus { status }
    public func enumerateContacts(with request: CNContactFetchRequest, usingBlock block: (CNContact, UnsafeMutablePointer<ObjCBool>) -> Void) throws {
        Self.reads += 1; Self.request = request; try Self.onRead?()
        for (index,row) in Self.rows.enumerated() {
            Self.onRow?(index); Self.visited += 1
            var stop = ObjCBool(false); block(row, &stop); if stop.boolValue { break }
        }
    }
    public static func reset() { status = .authorized; reads = 0; visited = 0; rows = []; request = nil; onRead = nil; onRow = nil }
    // No access request, phone numbers, notes, URLs, IDs or favorite APIs exist here.
}
