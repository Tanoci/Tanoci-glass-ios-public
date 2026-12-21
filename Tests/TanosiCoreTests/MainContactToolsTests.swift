import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainContactToolsTests:XCTestCase {
    private func contact(_ n:Int=0) -> ContactPhone {.init(identifier:"native-\(n)",name:"김테스트\(n)",number:"010-1234-\(n)",label:"휴대전화")}
    private func call(_ id:String="c",name:String="김") throws -> OmniToolCall {.init(responseID:"r",callID:id,name:"find_contacts",arguments:try OmniProtocol.json(["name":name]))}
    private func input(_ id:String="u") -> OmniToolInput {.init(itemID:id,transcript:"김 연락처 찾아줘")}
    private func body(_ outputs:[OmniToolOutput]) throws -> [String:Any] {try JSONSerialization.jsonObject(with:Data(outputs[0].json.utf8)) as! [String:Any]}
    private func ready(_ c:DeviceActionConfirmation) async throws -> UUID {
        for _ in 0..<10_000 {if let id=c.state?.id{return id};await Task.yield()};throw VoiceFailure.timeout
    }
    func testContactSearchDisclosesTransferAndReturnsEightReferencesWithoutNumbers() async throws {
        var order:[String]=[];let c=DeviceActionConfirmation(available:{true}),refs=ContactReferenceStore()
        let tools=try MainContactTools(confirmation:c,references:refs,available:{true},prepareAccess:{order.append("permission")},search:{name in XCTAssertEqual(name,"김");order.append("search");return (0..<10).map{self.contact($0)}})
        let task=Task{try await tools.execute(calls:[call()],input:input())};let id=try await ready(c)
        XCTAssertEqual(order,["permission"]);XCTAssertTrue(c.state?.description.contains("Qwen") == true);XCTAssertEqual(c.state?.details.last?.value,"김")
        c.confirm(id:id);let outputs=try await task.value,result=try body(outputs)
        let rows=(result["result"] as! [String:Any])["contacts"] as! [[String:String]]
        XCTAssertEqual(rows.count,8);XCTAssertEqual(Set(rows[0].keys),["contact_ref","name","phone_type"])
        XCTAssertFalse(outputs[0].json.contains("010-"));XCTAssertFalse(outputs[0].json.contains("native-"))
        XCTAssertEqual(refs.resolve(rows[0]["contact_ref"]!),contact())
        XCTAssertTrue((result["message"] as! String).contains("이름을 더 구체적으로"));XCTAssertFalse((result["message"] as! String).contains("김테스트3"))
    }
    func testContactCancelledConfirmationNeverQueriesOrCreatesReferences() async throws {
        let c=DeviceActionConfirmation(available:{true}),refs=ContactReferenceStore()
        let tools=try MainContactTools(confirmation:c,references:refs,available:{true},prepareAccess:{},search:{_ in XCTFail();return []})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.cancel(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["status"] as? String,"cancelled");XCTAssertNil(result["result"])
    }
    func testContactSameUtteranceCannotRetryAfterCancellation() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainContactTools(confirmation:c,references:.init(),available:{true},prepareAccess:{},search:{_ in XCTFail();return []})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.cancel(id:try await ready(c));_=try await task.value
        let result=try body(await tools.execute(calls:[call("new")],input:input()));XCTAssertEqual(result["status"] as? String,"duplicate")
    }
    func testContactDeniedPermissionClearsOldReferencesAndDoesNotShowConfirmation() async throws {
        let c=DeviceActionConfirmation(available:{true}),refs=ContactReferenceStore(),old=contact()
        let ref=try refs.register([old])[0].0
        let tools=try MainContactTools(confirmation:c,references:refs,available:{true},prepareAccess:{throw ContactAccessFailure.permissionDenied},search:{_ in XCTFail();return []})
        let result=try body(await tools.execute(calls:[call()],input:input()));XCTAssertEqual(result["status"] as? String,"permission_denied")
        XCTAssertNil(refs.resolve(ref));XCTAssertNil(c.state)
    }
    func testContactResetDuringReadDropsLateDataAndRetainsBusyOwner() async throws {
        var resume:CheckedContinuation<[ContactPhone],Never>?
        let c=DeviceActionConfirmation(available:{true}),refs=ContactReferenceStore()
        let tools=try MainContactTools(confirmation:c,references:refs,available:{true},prepareAccess:{},search:{_ in await withCheckedContinuation{resume=$0}})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.confirm(id:try await ready(c))
        for _ in 0..<10_000 {if resume != nil {break};await Task.yield()};XCTAssertNotNil(resume)
        tools.reset();let result=try body(await tools.execute(calls:[call("new")],input:input("new")));XCTAssertEqual(result["status"] as? String,"busy")
        resume?.resume(returning:[contact()]);do{_=try await task.value;XCTFail()}catch is CancellationError{}
        XCTAssertNil(c.state)
    }
    func testContactMalformedNamesAndArgumentsDoNotRequestAccess() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainContactTools(confirmation:c,references:.init(),available:{true},prepareAccess:{XCTFail()},search:{_ in XCTFail();return []})
        for name in [""," ","김%","김_","a\0b",String(repeating:"😀",count:41)] {
            let result=try body(await tools.execute(calls:[call(name:name)],input:input()));XCTAssertEqual(result["status"] as? String,"invalid_request")
        }
        let malformed=OmniToolCall(responseID:"r",callID:"c",name:"find_contacts",arguments:#"{"name":"김","name":"이"}"#)
        let result=try body(await tools.execute(calls:[malformed],input:input()));XCTAssertEqual(result["status"] as? String,"invalid_request");XCTAssertNil(c.state)
    }
    func testContactSearchFailureIsNotNoMatchingContacts() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainContactTools(confirmation:c,references:.init(),available:{true},prepareAccess:{},search:{_ in throw VoiceFailure.network})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.confirm(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["status"] as? String,"failed");XCTAssertNil(result["result"])
    }
    func testContactEmptySearchHasHonestEmptyReceipt() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainContactTools(confirmation:c,references:.init(),available:{true},prepareAccess:{},search:{_ in []})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.confirm(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["message"] as? String,"일치하는 연락처가 없어요.")
        XCTAssertEqual(((result["result"] as! [String:Any])["contacts"] as! [[String:String]]).count,0)
    }
    func testContactLimitedAccessDoesNotClaimToSearchWholeAddressBook() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainContactTools(confirmation:c,references:.init(),available:{true},prepareAccess:{},search:{_ in []},limitedAccess:{true})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.confirm(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["message"] as? String,"허용된 연락처에서 일치하는 연락처가 없어요.")
        XCTAssertEqual((result["result"] as! [String:Any])["access_scope"] as? String,"limited")
    }
    func testContactReferenceStoreEvictsOldestAtSixtyFour() async throws {
        let refs=ContactReferenceStore();let first=try refs.register([contact()])[0].0
        var latest=""
        for n in 1...64 {latest=try refs.register([contact(n)])[0].0}
        XCTAssertNil(refs.resolve(first));XCTAssertEqual(refs.resolve(latest),contact(64))
        XCTAssertNotNil(latest.range(of:#"\Acontact_[a-f0-9]{32}\z"#,options:.regularExpression))
    }
    func testContactSameNativeIdentityAndDigitsDeduplicateButDifferentPeopleDoNot() async throws {
        let refs=ContactReferenceStore(),a=contact()
        let repeated=ContactPhone(identifier:a.identifier,name:a.name,number:"01012340",label:"회사")
        let other=ContactPhone(identifier:"other",name:"동명이인",number:a.number,label:a.label)
        let result=try refs.register([a,repeated,other]);XCTAssertEqual(result.count,2);XCTAssertEqual(result[0].1,a)
    }
    func testContactInvalidBatchDoesNotPartiallyRegisterOrEvictExistingRefs() async throws {
        let refs=ContactReferenceStore(),existing=try refs.register([contact()])[0].0
        XCTAssertThrowsError(try refs.register([contact(1),.init(identifier:"bad",name:"x",number:"",label:"")]))
        XCTAssertThrowsError(try refs.register((0..<51).map{contact($0)}));XCTAssertEqual(refs.resolve(existing),contact())
    }
    func testContactSessionResetClearsEveryPrivateNumber() async throws {
        let refs=ContactReferenceStore(),existing=try refs.register([contact()])[0].0
        let tools=try MainContactTools(confirmation:.init(available:{true}),references:refs,available:{true},prepareAccess:{},search:{_ in []})
        tools.reset();XCTAssertNil(refs.resolve(existing))
    }
    func testContactForegroundLossAfterReadCannotPublishPrivateData() async throws {
        var active=true;let c=DeviceActionConfirmation(available:{true})
        let tools=try MainContactTools(confirmation:c,references:.init(),available:{active},prepareAccess:{},search:{_ in active=false;return [self.contact()]})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.confirm(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["status"] as? String,"foreground_required");XCTAssertNil(result["result"])
    }
    func testContactMixedToolBatchCannotPromptOrRead() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainContactTools(confirmation:c,references:.init(),available:{true},prepareAccess:{XCTFail()},search:{_ in XCTFail();return []})
        let router=try ConversationToolRouter(executors:[tools],instructions:"test",singleCallToolNames:["find_contacts"])
        let result=try await router.execute(calls:[call(),call("other")],input:input());XCTAssertEqual(result.count,2);XCTAssertNil(c.state)
        XCTAssertEqual(router.configuration.receiptToolNames,["find_contacts"])
    }
}
