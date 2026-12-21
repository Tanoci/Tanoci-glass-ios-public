import Contacts
import UIKit
import TanosiCore

@MainActor enum PhoneContactSearch {
    static var limitedAccess:Bool {
        if #available(iOS 18.0,*) {return CNContactStore.authorizationStatus(for:.contacts) == .limited}
        return false
    }
    nonisolated private static func permitted() -> Bool {
        let status=CNContactStore.authorizationStatus(for:.contacts)
        if status == .authorized {return true}
        if #available(iOS 18.0,*) {return status == .limited}
        return false
    }
    static func prepareAccess() async throws {
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else {throw ContactAccessFailure.foregroundRequired}
        if CNContactStore.authorizationStatus(for:.contacts) == .notDetermined {
            do {_=try await CNContactStore().requestAccess(for:.contacts)}
            catch {try Task.checkCancellation();throw ContactAccessFailure.unavailable}
            try Task.checkCancellation()
            for _ in 0..<40 {
                if UIApplication.shared.applicationState != .inactive {break}
                try await Task.sleep(nanoseconds:50_000_000)
            }
        }
        guard UIApplication.shared.applicationState == .active else {throw ContactAccessFailure.foregroundRequired}
        guard permitted() else {throw ContactAccessFailure.permissionDenied}
    }
    static func search(_ name:String,foregroundOnly:Bool=true) async throws -> [ContactPhone] {
        try Task.checkCancellation()
        guard !foregroundOnly || UIApplication.shared.applicationState == .active else {throw ContactAccessFailure.foregroundRequired}
        guard permitted() else {throw ContactAccessFailure.permissionDenied}
        let access=CNContactStore.authorizationStatus(for:.contacts).rawValue
        let version=ContactSearchReadVersion()
        let observer=NotificationCenter.default.addObserver(forName:.CNContactStoreDidChange,object:nil,queue:nil){_ in version.invalidate()}
        defer {NotificationCenter.default.removeObserver(observer)}
        let work=Task.detached(priority:.userInitiated){try fetch(name,access:access,version:version)}
        let rows=try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
        try Task.checkCancellation()
        guard !foregroundOnly || UIApplication.shared.applicationState == .active else {throw ContactAccessFailure.foregroundRequired}
        guard permitted() else {throw ContactAccessFailure.permissionDenied}
        guard CNContactStore.authorizationStatus(for:.contacts).rawValue==access,!version.changed else {throw ContactAccessFailure.unavailable}
        return rows
    }
    static func revalidate(_ selected:ContactPhone) async throws -> Bool {
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else {throw ContactAccessFailure.foregroundRequired}
        guard MainCommunicationTools.safeNumber(selected.number) else {return false}
        if selected.identifier == MainCommunicationTools.directNumberIdentifier {return true}
        // Fetch fresh accessible data. Equality includes the identity, displayed
        // name, complete number and label; do not silently substitute a new value.
        let fresh=try await search(selected.name)
        return fresh.contains(selected)
    }
    nonisolated private static func fetch(_ name:String,access:Int,version:ContactSearchReadVersion) throws -> [ContactPhone] {
        try Task.checkCancellation();guard permitted() else {throw ContactAccessFailure.permissionDenied}
        guard CNContactStore.authorizationStatus(for:.contacts).rawValue==access,!version.changed else {throw ContactAccessFailure.unavailable}
        let store=CNContactStore()
        let request=CNContactFetchRequest(keysToFetch:[CNContactFormatter.descriptorForRequiredKeys(for:.fullName),CNContactIdentifierKey as CNKeyDescriptor,CNContactPhoneNumbersKey as CNKeyDescriptor])
        request.unifyResults=true
        var rows:[ContactPhone]=[],count=0,overflow=false
        try store.enumerateContacts(with:request) { contact,stop in
            if Task.isCancelled || version.changed {stop.pointee=true;return}
            count+=1;guard count<=100_000 else {overflow=true;stop.pointee=true;return}
            let formatted=CNContactFormatter.string(from:contact,style:.fullName) ?? ""
            let display=formatted.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "이름 없음" : formatted
            guard display.range(of:name,options:.caseInsensitive) != nil else {return}
            for phone in contact.phoneNumbers {
                let number=phone.value.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !number.isEmpty else {continue}
                let label=phone.label.map{CNLabeledValue<CNPhoneNumber>.localizedString(forLabel:$0)} ?? "기타"
                rows.append(.init(identifier:contact.identifier,name:display,number:number,label:label))
                rows.sort {a,b in
                    let order=a.name.localizedCompare(b.name)
                    if order != .orderedSame {return order == .orderedAscending}
                    if a.identifier != b.identifier {return a.identifier<b.identifier}
                    return false
                }
                if rows.count>50 {rows.removeLast()}
            }
        }
        try Task.checkCancellation();guard permitted() else {throw ContactAccessFailure.permissionDenied}
        guard !overflow,!version.changed,CNContactStore.authorizationStatus(for:.contacts).rawValue==access else {throw ContactAccessFailure.unavailable}
        return rows
    }
}

private final class ContactSearchReadVersion:@unchecked Sendable {
    private let lock=NSLock()
    private var invalidated=false
    var changed:Bool {lock.lock();defer{lock.unlock()};return invalidated}
    func invalidate(){lock.lock();invalidated=true;lock.unlock()}
}
