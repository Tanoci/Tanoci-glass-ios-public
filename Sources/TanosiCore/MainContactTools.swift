import Foundation

public enum ContactAccessFailure:Error,Sendable {case permissionDenied,foregroundRequired,unavailable}
public struct ContactPhone:Sendable,Equatable {
    public let identifier:String,name:String,number:String,label:String
    public init(identifier:String,name:String,number:String,label:String) {self.identifier=identifier;self.name=name;self.number=number;self.label=label}
    var valid:Bool {!identifier.isEmpty && identifier.utf8.count<=512 && !name.isEmpty && name.utf16.count<=2_000 && !number.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && number.utf16.count<=256 && label.utf16.count<=2_000 && ![identifier,name,number,label].contains(where:{$0.contains("\0")})}
    var key:String {identifier+"|"+String(String.UnicodeScalarView(number.unicodeScalars.filter{CharacterSet.decimalDigits.contains($0)}))}
}
/// Phone numbers are retained only here, never included in provider tool JSON.
/// A consumer must recheck permission and re-resolve the native contact before use.
@MainActor public final class ContactReferenceStore {
    private var rows:[(String,ContactPhone)]=[]
    public init() {}
    public func clear() {rows=[]}
    public func resolve(_ reference:String) -> ContactPhone? {rows.first{$0.0==reference}?.1}
    func register(_ contacts:[ContactPhone]) throws -> [(String,ContactPhone)] {
        guard contacts.count<=50,contacts.allSatisfy(\.valid) else {throw ContactAccessFailure.unavailable}
        var seen=Set<String>()
        let selected=contacts.filter{seen.insert($0.key).inserted}.prefix(8)
        let added=selected.map{("contact_"+UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased(),$0)}
        rows.append(contentsOf:added);if rows.count>64 {rows.removeFirst(rows.count-64)}
        return added
    }
}

@MainActor public final class MainContactTools:ConversationToolExecuting {
    public let configuration:OmniToolConfiguration
    private let confirmation:DeviceActionConfirmation,references:ContactReferenceStore
    private let available:@MainActor () -> Bool
    private let prepareAccess:@MainActor () async throws -> Void
    private let search:@MainActor (String) async throws -> [ContactPhone]
    private let limitedAccess:@MainActor () -> Bool
    private var epoch=UUID(),busy=false,calls=Set<String>(),fingerprints=Set<String>()
    public init(confirmation:DeviceActionConfirmation,references:ContactReferenceStore,available:@escaping @MainActor () -> Bool,
                prepareAccess:@escaping @MainActor () async throws -> Void,search:@escaping @MainActor (String) async throws -> [ContactPhone],limitedAccess:@escaping @MainActor () -> Bool={false}) throws {
        self.confirmation=confirmation;self.references=references;self.available=available;self.prepareAccess=prepareAccess;self.search=search;self.limitedAccess=limitedAccess
        let declaration:[String:Any]=["type":"function","function":["name":"find_contacts","description":"휴대폰 확인 후 이름과 임시 contact_ref를 반환합니다. 번호를 추측하지 마세요.",
            "parameters":["type":"object","properties":["name":["type":"string","description":"사용자가 말한 연락처 이름"]],"required":["name"],"additionalProperties":false]]]
        configuration=try .init(declarations:JSONSerialization.data(withJSONObject:[declaration]),instructions:"연락처 검색은 휴대폰 확인 후 수행합니다. 반환한 임시 contact_ref만 사용하고 번호나 대상을 추측하지 마세요. 결과 message만 그대로 읽으세요.",receiptToolNames:["find_contacts"])
    }
    public func reset() {epoch=UUID();calls=[];fingerprints=[];references.clear();confirmation.cancelSession()}
    public func execute(calls batch:[OmniToolCall],input:OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation();guard batch.count==1,let call=batch.first else {throw VoiceFailure.invalidProtocol}
        func output(_ value:DeviceActionResult) throws -> [OmniToolOutput] {[.init(callID:call.callID,json:try value.json())]}
        guard call.name=="find_contacts",let args=StrictToolStringObject.parse(call.arguments,maximumUTF16:6_000),Set(args.keys)==["name"],
              let name=args["name"]?.trimmingCharacters(in:.whitespacesAndNewlines),!name.isEmpty,name.utf16.count<=80,!name.contains("\0"),!name.contains("%"),!name.contains("_") else {
            return try output(.init("invalid_request","항목이나 값을 확인한 뒤 다시 요청해 주세요."))
        }
        guard !input.itemID.isEmpty,!input.transcript.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,input.transcript.utf16.count<=4_000 else {
            return try output(.init("unconfirmed_input","사용자의 요청을 확인하지 못해 실행하지 않았어요."))
        }
        guard !busy else {return try output(.init("busy","다른 기기 요청을 처리하고 있어요."))}
        let fingerprint=try OmniProtocol.json(["turn":input.itemID,"name":name])
        guard !calls.contains(call.callID),!fingerprints.contains(fingerprint) else {return try output(.init("duplicate","같은 발화의 같은 요청은 한 번만 처리해요."))}
        guard calls.count<256 else {return try output(.init("session_limit","기기 작업 한도에 도달했어요. 앱을 다시 열어 주세요."))}
        calls.insert(call.callID);fingerprints.insert(fingerprint);busy=true;let ticket=epoch;defer{busy=false}
        func current() throws {try Task.checkCancellation();guard epoch==ticket else {throw CancellationError()}}
        var resultRows:[[String:String]]?
        var limited=false
        do {
            guard available() else {throw ContactAccessFailure.foregroundRequired}
            try await prepareAccess();try current()
            guard available() else {throw ContactAccessFailure.foregroundRequired}
            let result=try await confirmation.run(title:"연락처 검색",spoken:input.transcript,sharesPrivateData:true,details:[.init("찾을 이름",name,sensitive:true)]) { [search,available,references,limitedAccess] in
                try current();guard available() else {return Self.failure(.foregroundRequired)}
                do {
                    let found=try await search(name);try current()
                    guard available() else {return Self.failure(.foregroundRequired)}
                    let registered=try references.register(found)
                    limited=limitedAccess()
                    resultRows=registered.map{["contact_ref":$0.0,"name":MeetingMemoryContext.prefix($0.1.name,units:80),"phone_type":MeetingMemoryContext.prefix($0.1.label,units:40)]}
                    let names=registered.prefix(3).map{MeetingMemoryContext.prefix($0.1.name,units:15)+" "+MeetingMemoryContext.prefix($0.1.label,units:8)}.joined(separator:", ")
                    let message=registered.isEmpty ? "일치하는 연락처가 없어요." : "일치하는 연락처는 \(names)\(registered.count>3 ? " 등이에요. 이름을 더 구체적으로 알려 주세요." : "예요. 어느 연락처를 사용할까요?")"
                    return .init("completed",(limited ? "허용된 연락처에서 " : "")+message)
                } catch is CancellationError {throw CancellationError()}
                catch let error as ContactAccessFailure {if case .permissionDenied=error {references.clear()};return Self.failure(error)}
                catch {return Self.failure(.unavailable)}
            }
            try current()
            if result.status=="completed",let resultRows {return [.init(callID:call.callID,json:try OmniProtocol.json(["ok":true,"status":result.status,"message":result.message,"result":["contacts":resultRows,"access_scope":limited ? "limited" : "full"]]))]}
            return try output(result)
        } catch is CancellationError {throw CancellationError()}
        catch let error as ContactAccessFailure {try current();if case .permissionDenied=error {references.clear()};return try output(Self.failure(error))}
        catch {try current();return try output(Self.failure(.unavailable))}
    }
    private static func failure(_ value:ContactAccessFailure) -> DeviceActionResult {
        switch value {
        case .permissionDenied:return .init("permission_denied","필요한 앱 권한이 없어 실행하지 않았어요. 설정에서 권한을 확인해 주세요.")
        case .foregroundRequired:return .init("foreground_required","앱의 AI 대화 화면을 열고 다시 요청해 주세요.")
        case .unavailable:return .init("failed","연락처를 조회하지 못했어요. 기기 연락처 상태를 확인해 주세요.")
        }
    }
}
