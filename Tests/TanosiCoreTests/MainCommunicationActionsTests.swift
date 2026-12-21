import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainCommunicationActionsTests: XCTestCase {
    private let contact = ContactPhone(identifier: "native", name: "엄마", number: "01012345678", label: "휴대전화")
    private let direct = ContactPhone(identifier: MainCommunicationTools.directNumberIdentifier, name: "말씀하신 번호", number: "01012345678", label: "직접 입력")
    @MainActor private final class Harness {
        var active = true, supported = true, time: TimeInterval = 0
        var permissions = 0, reads = 0, validations = 0
        var rows: [ContactPhone] = [], valid = true
        lazy var confirmation = DeviceActionConfirmation(available: { [unowned self] in self.active })
        lazy var actions = MainCommunicationActions(confirmation: confirmation, available: { [unowned self] in self.active },
            prepareAccess: { [unowned self] in self.permissions += 1 }, search: { [unowned self] _ in self.reads += 1; return self.rows },
            revalidate: { [unowned self] _ in self.validations += 1; return self.valid },
            canPerform: { [unowned self] _ in self.supported }, now: { [unowned self] in self.time })
    }
    private func ready(_ c: DeviceActionConfirmation, excluding previous: UUID? = nil) async throws -> UUID {
        for _ in 0..<10_000 { if let id=c.state?.id,id != previous { return id }; await Task.yield() }; throw VoiceFailure.timeout
    }
    func testCommunicationLookupGetsPermissionThenPrivacyConsentBeforeReading() async throws {
        let h=Harness();h.rows=[contact]
        let task=Task {try await h.actions.lookup(name:"엄마",spoken:"엄마 전화 걸어줘")}
        let id=try await ready(h.confirmation)
        XCTAssertEqual(h.permissions,1);XCTAssertEqual(h.reads,0);XCTAssertTrue(h.confirmation.state!.description.contains("Qwen"))
        XCTAssertEqual(h.confirmation.state?.details.last?.value,"엄마")
        h.confirmation.confirm(id:id);let result=try await task.value;XCTAssertEqual(result,[contact]);XCTAssertNil(h.actions.takeConfirmed())
    }
    func testCommunicationLookupCancellationDoesNotQueryOrStage() async throws {
        let h=Harness();let task=Task {try await h.actions.lookup(name:"엄마",spoken:"엄마 전화 걸어줘")}
        h.confirmation.cancel(id:try await ready(h.confirmation));let result=try await task.value
        XCTAssertNil(result);XCTAssertEqual(h.reads,0);XCTAssertNil(h.actions.takeConfirmed())
    }
    func testCommunicationLookupFailureAndInvalidRowsAreNotEmptySuccess() async throws {
        let h=Harness();h.rows=[.init(identifier:"bad",name:"",number:"12345",label:"")]
        let task=Task {try await h.actions.lookup(name:"엄마",spoken:"엄마 전화 걸어줘")}
        h.confirmation.confirm(id:try await ready(h.confirmation));let result=try await task.value;XCTAssertNil(result)
        let denied=MainCommunicationActions(confirmation:h.confirmation,available:{true},prepareAccess:{throw ContactAccessFailure.permissionDenied},search:{_ in XCTFail();return []},revalidate:{_ in false},canPerform:{_ in true})
        do {_=try await denied.lookup(name:"엄마",spoken:"엄마 전화 걸어줘");XCTFail()} catch ContactAccessFailure.permissionDenied {}
    }
    func testCommunicationFinalConfirmationShowsExactTargetNumberBodyAndOnlyStages() async throws {
        let h=Harness();let task=Task {try await h.actions.perform(kind:"sms",contact:contact,body:"곧 도착해",spoken:"엄마에게 곧 도착해 문자 보내줘")}
        let id=try await ready(h.confirmation),details=h.confirmation.state!.details
        XCTAssertEqual(h.permissions,1);XCTAssertEqual(h.validations,1);XCTAssertEqual(details.first{$0.label=="대상"}?.value,"엄마")
        XCTAssertEqual(details.first{$0.label=="번호"}?.value,contact.number);XCTAssertEqual(details.last?.value,"곧 도착해")
        XCTAssertFalse(h.confirmation.state!.description.contains("Qwen"));XCTAssertNil(h.actions.takeConfirmed())
        h.confirmation.confirm(id:id);let result=try await task.value;XCTAssertEqual(result.status,"requested")
        XCTAssertTrue(result.message.contains("아직 전송하지"));XCTAssertEqual(h.validations,2)
        let request=try XCTUnwrap(h.actions.takeConfirmed());XCTAssertEqual(request.contact,contact);XCTAssertEqual(request.body,"곧 도착해");XCTAssertEqual(request.kind,"sms")
        XCTAssertNil(h.actions.takeConfirmed())
    }
    func testCommunicationDirectNumberStillConfirmsWithoutContactsPermission() async throws {
        let h=Harness();let task=Task {try await h.actions.perform(kind:"call",contact:direct,body:"",spoken:"01012345678 전화 걸어줘")}
        let id=try await ready(h.confirmation);XCTAssertEqual(h.permissions,0);XCTAssertEqual(h.validations,0)
        XCTAssertTrue(h.confirmation.state!.details.last!.value.contains("iOS에서 한 번 더"))
        h.confirmation.confirm(id:id);let result=try await task.value
        XCTAssertTrue(result.message.contains("아직 발신을 요청하지"));XCTAssertNotNil(h.actions.takeConfirmed());XCTAssertEqual(h.validations,0)
    }
    func testCommunicationChangedContactBeforeConfirmationShowsNoExecutableRequest() async throws {
        let h=Harness();h.valid=false
        let result=try await h.actions.perform(kind:"call",contact:contact,body:"",spoken:"엄마 전화 걸어줘")
        XCTAssertEqual(result.status,"contact_changed");XCTAssertNil(h.confirmation.state);XCTAssertNil(h.actions.takeConfirmed())
    }
    func testCommunicationChangedContactWhileUserConfirmsCannotStage() async throws {
        let h=Harness();let task=Task {try await h.actions.perform(kind:"call",contact:contact,body:"",spoken:"엄마 전화 걸어줘")}
        let id=try await ready(h.confirmation);h.valid=false;h.confirmation.confirm(id:id)
        let result=try await task.value;XCTAssertEqual(result.status,"contact_changed");XCTAssertEqual(h.validations,2);XCTAssertNil(h.actions.takeConfirmed())
    }
    func testCommunicationFinalCancellationNeverStagesOrLeavesExecutableDraft() async throws {
        let h=Harness();let task=Task {try await h.actions.perform(kind:"call",contact:contact,body:"",spoken:"엄마 전화 걸어줘")}
        h.confirmation.cancel(id:try await ready(h.confirmation));let result=try await task.value
        XCTAssertEqual(result.status,"cancelled");XCTAssertEqual(h.validations,1);XCTAssertNil(h.actions.takeConfirmed())
    }
    func testCommunicationUnsupportedAndBackgroundRequestsDoNotPrompt() async throws {
        let h=Harness();h.supported=false
        let unsupported=try await h.actions.perform(kind:"call",contact:contact,body:"",spoken:"엄마 전화 걸어줘")
        XCTAssertEqual(unsupported.status,"unavailable");XCTAssertEqual(h.permissions,0);XCTAssertNil(h.confirmation.state)
        h.active=false;let background=try await h.actions.perform(kind:"call",contact:contact,body:"",spoken:"엄마 전화 걸어줘")
        XCTAssertEqual(background.status,"foreground_required");XCTAssertNil(h.actions.takeConfirmed())
    }
    func testCommunicationCapabilityLossAtFinalConsentDoesNotStage() async throws {
        let h=Harness();let task=Task {try await h.actions.perform(kind:"sms",contact:direct,body:"안녕",spoken:"문자 보내줘")}
        let id=try await ready(h.confirmation);h.supported=false;h.confirmation.confirm(id:id)
        let result=try await task.value;XCTAssertEqual(result.status,"unavailable");XCTAssertNil(h.actions.takeConfirmed())
    }
    func testCommunicationStagedConsentExpiresAtTenSecondsAndRejectsClockRollback() async throws {
        for age:TimeInterval in [10,11,-1,.infinity,.nan] {
            let h=Harness();let task=Task {try await h.actions.perform(kind:"call",contact:direct,body:"",spoken:"전화 걸어줘")}
            h.confirmation.confirm(id:try await ready(h.confirmation));_=try await task.value;h.time=age
            XCTAssertNil(h.actions.takeConfirmed());h.time=0;XCTAssertNil(h.actions.takeConfirmed())
        }
    }
    func testCommunicationStagedRequestIsDiscardedAfterForegroundOrCapabilityLoss() async throws {
        for background in [true,false] {
            let h=Harness();let task=Task {try await h.actions.perform(kind:"call",contact:direct,body:"",spoken:"전화 걸어줘")}
            h.confirmation.confirm(id:try await ready(h.confirmation));_=try await task.value
            if background {h.active=false} else {h.supported=false};XCTAssertNil(h.actions.takeConfirmed())
            h.active=true;h.supported=true;XCTAssertNil(h.actions.takeConfirmed())
        }
    }
    func testCommunicationResetDuringRevalidationDropsLateResultAndHoldsOwner() async throws {
        let c=DeviceActionConfirmation(available:{true});var resume:CheckedContinuation<Bool,Never>?
        let actions=MainCommunicationActions(confirmation:c,available:{true},prepareAccess:{},search:{_ in []},revalidate:{_ in await withCheckedContinuation{resume=$0}},canPerform:{_ in true})
        let task=Task {try await actions.perform(kind:"call",contact:contact,body:"",spoken:"엄마 전화 걸어줘")}
        for _ in 0..<10_000 {if resume != nil {break};await Task.yield()};XCTAssertNotNil(resume)
        actions.reset();let busy=try await actions.perform(kind:"call",contact:direct,body:"",spoken:"전화 걸어줘")
        XCTAssertEqual(busy.status,"busy");resume?.resume(returning:true)
        do {_=try await task.value;XCTFail()} catch is CancellationError {};XCTAssertNil(c.state);XCTAssertNil(actions.takeConfirmed())
    }
    func testCommunicationSlowPostConsentRevalidationCannotExtendConsentLifetime() async throws {
        let c=DeviceActionConfirmation(available:{true});var time:TimeInterval=0,count=0
        let actions=MainCommunicationActions(confirmation:c,available:{true},prepareAccess:{},search:{_ in []},revalidate:{_ in count+=1;if count==2 {time=10};return true},canPerform:{_ in true},now:{time})
        let task=Task {try await actions.perform(kind:"call",contact:contact,body:"",spoken:"엄마 전화 걸어줘")}
        c.confirm(id:try await ready(c));let result=try await task.value
        XCTAssertEqual(result.status,"cancelled");XCTAssertNil(actions.takeConfirmed())
    }
    func testCommunicationInvalidFinalPayloadCannotPromptOrRequestPermission() async throws {
        let h=Harness()
        for (kind,body) in [("fax",""),("call","본문"),("sms"," "),("sms",String(repeating:"가",count:1001)),("sms","a\0b")] {
            let result=try await h.actions.perform(kind:kind,contact:contact,body:body,spoken:"엄마 전화 걸어줘")
            XCTAssertEqual(result.status,"invalid_request")
        }
        let unsafe=ContactPhone(identifier:"native",name:"엄마",number:"*123#",label:"")
        let result=try await h.actions.perform(kind:"call",contact:unsafe,body:"",spoken:"전화 걸어줘")
        XCTAssertEqual(result.status,"invalid_request");XCTAssertEqual(h.permissions,0);XCTAssertNil(h.confirmation.state)
    }
    func testCommunicationResetDropsAlreadyConfirmedStagedRequest() async throws {
        let h=Harness();let task=Task {try await h.actions.perform(kind:"call",contact:direct,body:"",spoken:"전화 걸어줘")}
        h.confirmation.confirm(id:try await ready(h.confirmation));_=try await task.value;h.actions.reset();XCTAssertNil(h.actions.takeConfirmed())
    }
    func testCommunicationToolAndConfirmationBridgeRequireBothIndependentConfirmations() async throws {
        let h=Harness();h.rows=[contact]
        let tools=try MainCommunicationTools(lookup:{try await h.actions.lookup(name:$0,spoken:$1)},
            perform:{try await h.actions.perform(kind:$0,contact:$1,body:$2,spoken:$3)},resetActions:{h.actions.reset()})
        let call=OmniToolCall(responseID:"r",callID:"c",name:"phone_action",arguments:try OmniProtocol.json(["kind":"sms","recipient":"엄마","text":"곧 도착해","choice":""]))
        let task=Task {try await tools.execute(calls:[call],input:.init(itemID:"u",transcript:"엄마에게 곧 도착해 문자 보내줘"))}
        let lookup=try await ready(h.confirmation);XCTAssertTrue(h.confirmation.state!.title.contains("연락처 검색"))
        h.confirmation.confirm(id:lookup)
        let final=try await ready(h.confirmation,excluding:lookup);XCTAssertTrue(h.confirmation.state!.title.contains("문자 작성"));XCTAssertNil(h.actions.takeConfirmed())
        h.confirmation.confirm(id:final);let outputs=try await task.value
        XCTAssertFalse(outputs[0].json.contains(contact.number));XCTAssertFalse(tools.hasPending)
        let request=try XCTUnwrap(h.actions.takeConfirmed());XCTAssertEqual(request.contact,contact);XCTAssertEqual(request.body,"곧 도착해")
    }
    func testCommunicationToolSessionResetAlsoCancelsNativeConfirmationBoundary() async throws {
        let h=Harness()
        let tools=try MainCommunicationTools(lookup:{try await h.actions.lookup(name:$0,spoken:$1)},
            perform:{try await h.actions.perform(kind:$0,contact:$1,body:$2,spoken:$3)},resetActions:{h.actions.reset()})
        let call=OmniToolCall(responseID:"r",callID:"c",name:"phone_action",arguments:try OmniProtocol.json(["kind":"call","recipient":"01012345678","text":"","choice":""]))
        let task=Task {try await tools.execute(calls:[call],input:.init(itemID:"u",transcript:"01012345678 전화 걸어줘"))}
        _=try await ready(h.confirmation);tools.reset()
        do {_=try await task.value;XCTFail()} catch is CancellationError {}
        XCTAssertNil(h.confirmation.state);XCTAssertNil(h.actions.takeConfirmed());XCTAssertFalse(tools.hasPending)
    }
}
