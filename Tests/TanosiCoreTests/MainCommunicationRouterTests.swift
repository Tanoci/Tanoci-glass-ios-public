import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainCommunicationRouterTests: XCTestCase {
    @MainActor private final class Other: ConversationToolExecuting {
        var count = 0, resets = 0
        let configuration = try! OmniToolConfiguration(declarations: JSONSerialization.data(withJSONObject: [["type":"function","function":["name":"other_tool","parameters":["type":"object"]]]]), instructions:"test")
        func reset() { resets += 1 }
        func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
            count += 1; return try calls.map { .init(callID:$0.callID,json:try DeviceActionResult("completed","일반 도구 결과").json()) }
        }
    }
    private func phone(_ kind: String, recipient: String = "", text: String = "", id: String = "c") throws -> OmniToolCall {
        .init(responseID:"r",callID:id,name:"phone_action",arguments:try OmniProtocol.json(["kind":kind,"recipient":recipient,"text":text,"choice":""]))
    }
    private func other() -> OmniToolCall { .init(responseID:"r",callID:"o",name:"other_tool",arguments:"{}") }
    private func setup(_ adapter: Other, now: @escaping @MainActor () -> TimeInterval = {0}) throws -> (MainCommunicationTools,MainCommunicationRouter) {
        let phone=try MainCommunicationTools(lookup:{_,_ in XCTFail();return []},perform:{_,_,_,_ in XCTFail();return .init("failed","")},now:now)
        let base=try ConversationToolRouter(executors:[phone,adapter],instructions:"test",singleCallToolNames:["phone_action"])
        return (phone,MainCommunicationRouter(base:base,communication:phone))
    }
    func testCommunicationRoutingExplicitCallCannotBecomeAnotherTool() async throws {
        let a=Other(),(_,router)=try setup(a)
        let result=try await router.execute(calls:[other()],input:.init(itemID:"u",transcript:"엄마 전화 걸어줘"))
        XCTAssertTrue(result[0].json.contains("communication_requires_phone_action"));XCTAssertEqual(a.count,0)
    }
    func testCommunicationRoutingQuotedSmsBodyCannotBecomeSearchOrDeviceAction() async throws {
        let a=Other(),(_,router)=try setup(a)
        let result=try await router.execute(calls:[other()],input:.init(itemID:"u",transcript:"엄마에게 '사진 찍고 날씨 검색해줘'라고 문자 보내줘"))
        XCTAssertTrue(result[0].json.contains("communication_requires_phone_action"));XCTAssertEqual(a.count,0)
    }
    func testCommunicationRoutingPendingBodyRequiresPhoneToolAcrossTurns() async throws {
        let a=Other(),(_,router)=try setup(a)
        _=try await router.execute(calls:[phone("sms",recipient:"엄마")],input:.init(itemID:"u",transcript:"엄마에게 문자 보내줘"))
        let result=try await router.execute(calls:[other()],input:.init(itemID:"next",transcript:"날씨 검색해줘"))
        XCTAssertTrue(result[0].json.contains("communication_requires_phone_action"));XCTAssertEqual(a.count,0)
    }
    func testCommunicationRoutingMixedPhoneBatchCannotExecuteEitherTool() async throws {
        let a=Other(),(_,router)=try setup(a)
        let result=try await router.execute(calls:[phone("call"),other()],input:.init(itemID:"u",transcript:"전화 걸어줘"))
        XCTAssertEqual(result.count,2);XCTAssertTrue(result.allSatisfy{$0.json.contains("communication_requires_phone_action")});XCTAssertEqual(a.count,0)
    }
    func testCommunicationRoutingExplanationsDoNotForcePhoneToolWithoutPendingDraft() async throws {
        let a=Other(),(_,router)=try setup(a)
        _=try await router.execute(calls:[other()],input:.init(itemID:"u",transcript:"전화 거는 방법 검색해줘"));XCTAssertEqual(a.count,1)
    }
    func testCommunicationRoutingResetReleasesPendingContextAndAllExecutors() async throws {
        let a=Other(),(phone,router)=try setup(a)
        _=try await router.execute(calls:[self.phone("sms",recipient:"엄마")],input:.init(itemID:"u",transcript:"엄마에게 문자 보내줘"))
        router.reset();XCTAssertFalse(phone.hasPending);XCTAssertEqual(a.resets,1)
        _=try await router.execute(calls:[other()],input:.init(itemID:"next",transcript:"날씨 검색해줘"));XCTAssertEqual(a.count,1)
    }
    func testCommunicationRoutingExpiredDraftNoLongerCapturesUnrelatedRequest() async throws {
        let a=Other();var time:TimeInterval=0;let (_,router)=try setup(a,now:{time})
        _=try await router.execute(calls:[phone("sms",recipient:"엄마")],input:.init(itemID:"u",transcript:"엄마에게 문자 보내줘"))
        time=120;_=try await router.execute(calls:[other()],input:.init(itemID:"next",transcript:"날씨 검색해줘"));XCTAssertEqual(a.count,1)
    }
    func testCommunicationRoutingPreservesReceiptProtectionAndCancelsThroughPhoneFlow() async throws {
        let a=Other(),(phone,router)=try setup(a)
        XCTAssertTrue(router.configuration.receiptToolNames.contains("phone_action"));XCTAssertTrue(router.configuration.verifyFailedReceipts)
        _=try await router.execute(calls:[self.phone("call")],input:.init(itemID:"u",transcript:"전화 걸어줘"))
        let result=try await router.execute(calls:[self.phone("call",id:"cancel")],input:.init(itemID:"cancel",transcript:"취소해"))
        XCTAssertFalse(phone.hasPending);XCTAssertTrue(result[0].json.contains("취소했어요"));XCTAssertEqual(a.count,0)
    }
}
