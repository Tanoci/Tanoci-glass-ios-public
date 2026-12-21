@_exported import Foundation
public protocol CNKeyDescriptor {}
extension String:CNKeyDescriptor {}
public let CNContactIdentifierKey="identifier",CNContactPhoneNumbersKey="phoneNumbers"
public enum CNEntityType {case contacts}
public enum CNAuthorizationStatus:Int {case notDetermined,restricted,denied,authorized,limited}
public extension Notification.Name {static let CNContactStoreDidChange=Notification.Name("CNContactStoreDidChange")}
public enum CNContactFormatterStyle {case fullName}
public enum CNContactFormatter {
    public static func descriptorForRequiredKeys(for style:CNContactFormatterStyle) -> any CNKeyDescriptor {"fullName"}
    public static func string(from contact:CNContact,style:CNContactFormatterStyle) -> String? {contact.name}
}
public final class CNPhoneNumber {public let stringValue:String;public init(_ value:String){stringValue=value}}
public final class CNLabeledValue<T> {
    public let value:T,label:String?
    public init(_ value:T,label:String?=nil){self.value=value;self.label=label}
    public static func localizedString(forLabel label:String) -> String {label}
}
public final class CNContact {
    public let identifier:String,name:String?,phoneNumbers:[CNLabeledValue<CNPhoneNumber>]
    public init(id:String,name:String?,phones:[CNLabeledValue<CNPhoneNumber>]){identifier=id;self.name=name;phoneNumbers=phones}
}
public final class CNContactFetchRequest {
    public let keysToFetch:[any CNKeyDescriptor]
    public var unifyResults=false
    public init(keysToFetch:[any CNKeyDescriptor]){self.keysToFetch=keysToFetch}
}
public final class CNContactStore {
    public static var status=CNAuthorizationStatus.authorized,requests=0,reads=0
    public static var rows:[CNContact]=[]
    public static var onRequest:(() async throws -> Bool)?
    public static var onRead:(() throws -> Void)?
    public static var lastRequest:CNContactFetchRequest?
    public init(){}
    public static func reset(){status = .authorized;requests=0;reads=0;rows=[];onRequest=nil;onRead=nil;lastRequest=nil}
    public static func authorizationStatus(for type:CNEntityType) -> CNAuthorizationStatus {status}
    public func requestAccess(for type:CNEntityType) async throws -> Bool {Self.requests+=1;return try await Self.onRequest?() ?? false}
    public func enumerateContacts(with request:CNContactFetchRequest,usingBlock block:(CNContact,UnsafeMutablePointer<ObjCBool>)->Void) throws {
        Self.reads+=1;Self.lastRequest=request;try Self.onRead?()
        var stop=ObjCBool(false)
        for row in Self.rows {block(row,&stop);if stop.boolValue {break}}
    }
}
