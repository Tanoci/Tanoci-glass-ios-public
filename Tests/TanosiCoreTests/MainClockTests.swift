import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainClockTests: XCTestCase {
    private func call(_ id: String = "c", kind: String = "timer", value: String = "300", label: String = "타노시 타이머") throws -> OmniToolCall {
        .init(responseID:"r",callID:id,name:"set_clock",arguments:try OmniProtocol.json(["kind":kind,"value":value,"label":label]))
    }
    private func input(_ id: String = "u", _ text: String = "5분 타이머 맞춰줘") -> OmniToolInput { .init(itemID:id,transcript:text) }
    private func json(_ outputs: [OmniToolOutput]) throws -> [String:Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with:Data(XCTUnwrap(outputs.first).json.utf8)) as? [String:Any])
    }
    private func status(_ outputs: [OmniToolOutput], _ expected: String) throws { XCTAssertEqual(try json(outputs)["status"] as? String,expected) }
    private func make(_ confirmation: DeviceActionConfirmation,
                      prepare: @escaping @MainActor () async throws -> Void = {},
                      schedule: @escaping @MainActor (ClockRequest) async throws -> ClockScheduleOutcome = { _ in .scheduled }) throws -> MainClockTools {
        try .init(confirmation:confirmation,available:{true},prepare:prepare,schedule:schedule,cancel:{})
    }
    private func approve(_ confirmation: DeviceActionConfirmation) async throws {
        for _ in 0..<100 { if confirmation.state != nil { break }; await Task.yield() }
        confirmation.confirm(id:try XCTUnwrap(confirmation.state?.id))
    }
    func testClockRequestAcceptsOnlyCanonicalBoundedDurationsAndWallTimes() async {
        for seconds in ["1","300","86400"] { XCTAssertEqual(ClockRequest(kind:"timer",value:seconds,label:"타노시 타이머")?.seconds,Int(seconds)) }
        for value in ["0","86401","99999","0001","+1","1.0","1e2"," 1","1\n"] { XCTAssertNil(ClockRequest(kind:"timer",value:value,label:"타노시 타이머"),value) }
        for value in ["00:00","07:30","23:59"] { XCTAssertNotNil(ClockRequest(kind:"alarm",value:value,label:"타노시 알람")) }
        for value in ["+0 00:00","+1 07:30","+2 23:59"] { XCTAssertNotNil(ClockRequest(kind:"alarm",value:value,label:"타노시 알람"),value) }
        for value in ["+3 07:00","+1 7:00","+1  07:00","1 07:00","+1 24:00","+1","+1 07:00 "] { XCTAssertNil(ClockRequest(kind:"alarm",value:value,label:"타노시 알람"),value) }
        let tomorrow = ClockRequest(kind:"alarm",value:"+1 06:30",label:"타노시 알람")
        XCTAssertEqual(tomorrow?.dayOffset,1); XCTAssertEqual(tomorrow?.hour,6); XCTAssertEqual(tomorrow?.minute,30); XCTAssertEqual(tomorrow?.description,"내일 06:30 알람")
        XCTAssertNil(ClockRequest(kind:"alarm",value:"07:00",label:"타노시 알람")?.dayOffset)
        for value in ["7:00","24:00","12:60","12:00Z","12:00:00"] { XCTAssertNil(ClockRequest(kind:"alarm",value:value,label:"타노시 알람")) }
        XCTAssertNil(ClockRequest(kind:"timer",value:"1",label:"x\0")); XCTAssertNil(ClockRequest(kind:"alarm",value:"07:00",label:String(repeating:"a",count:81)))
    }
    func testClockParserRejectsExtraDuplicateNumericAndMissingParameters() async {
        for args in ["{}","{\"kind\":\"timer\",\"value\":300,\"label\":\"타노시 타이머\"}",
                     "{\"kind\":\"timer\",\"value\":\"1\",\"label\":\"x\",\"repeat\":\"daily\"}",
                     "{\"kind\":\"timer\",\"value\":\"1\",\"value\":\"2\",\"label\":\"x\"}"] { XCTAssertNil(ClockRequest(arguments:args)) }
    }
    func testClockDeclarationProtectsExactAppReceipt() async throws {
        let t = try make(.init(available:{true})); XCTAssertEqual(t.configuration.names,["set_clock"]); XCTAssertEqual(t.configuration.receiptToolNames,["set_clock"])
    }
    func testClockOriginalIntentRejectsAlteredTimeLabelAndQuotedNegativeOrRecurringRequest() async throws {
        let t = try make(.init(available:{true}),prepare:{XCTFail("permission called")})
        for (call,input) in [(try call(value:"600"),input()),
            (try call(),input("u","5분 타이머 맞춰줘라는 말을 번역해줘")),(try call(),input("u","5분 타이머 하지 마")),
            (try call(kind:"alarm",value:"07:00",label:"타노시 알람"),input("u","매일 오전 7시 알람 맞춰줘"))] {
            try status(await t.execute(calls:[call],input:input),"explicit_action_required")
        }
    }
    func testClockSuccessCommitsExactDurationOnlyAfterPhoneConfirmation() async throws {
        let c = DeviceActionConfirmation(available:{true}); var requests:[ClockRequest] = []
        let t = try make(c,schedule:{requests.append($0);return .scheduled})
        let task = Task { try await t.execute(calls:[call()],input:input()) }; await Task.yield(); XCTAssertTrue(requests.isEmpty)
        try await approve(c); let result = try json(await task.value)
        XCTAssertEqual(requests.map(\.seconds),[300]); XCTAssertEqual(result["status"] as? String,"completed")
        XCTAssertTrue((result["message"] as? String)?.hasPrefix("5분 타이머를 맞췄어요.") == true)
    }
    func testClockAlarmUsesConfirmedLocalHourMinuteAndDefaultLabel() async throws {
        let c = DeviceActionConfirmation(available:{true}); var received:ClockRequest?
        let t = try make(c,schedule:{received = $0;return .scheduled})
        let task = Task { try await t.execute(calls:[call(kind:"alarm",value:"07:30",label:"타노시 알람")],input:input("u","오전 7시 30분 알람 맞춰줘")) }
        try await approve(c); _ = try await task.value; XCTAssertEqual(received?.hour,7); XCTAssertEqual(received?.minute,30); XCTAssertEqual(received?.label,"타노시 알람")
    }
    func testClockTomorrowAlarmCarriesDayOffsetAndSpokenName() async throws {
        let c = DeviceActionConfirmation(available:{true}); var received:ClockRequest?
        let t = try make(c,schedule:{received = $0;return .scheduled})
        let task = Task { try await t.execute(calls:[call(kind:"alarm",value:"+1 07:30",label:"모델이 지은 이름")],input:input("u","내일 오전 7시 30분 약 먹기 알람 맞춰줘")) }
        try await approve(c); let result = try json(await task.value)
        XCTAssertEqual(received?.dayOffset,1); XCTAssertEqual(received?.hour,7); XCTAssertEqual(received?.minute,30); XCTAssertEqual(received?.label,"약 먹기 알람")
        XCTAssertTrue((result["message"] as? String)?.hasPrefix("내일 07:30 알람을 예약했어요.") == true)
    }
    func testClockRelativeAlarmIsOneCountdownAndWrongDayOrValueIsRejected() async throws {
        let c = DeviceActionConfirmation(available:{true}); var received:ClockRequest?
        let t = try make(c,schedule:{received = $0;return .scheduled})
        let task = Task { try await t.execute(calls:[call(kind:"timer",value:"1800",label:"타노시 알람")],input:input("u","30분 뒤에 알람 맞춰줘")) }
        try await approve(c); _ = try await task.value
        XCTAssertEqual(received?.seconds,1800); XCTAssertEqual(received?.label,"타노시 알람")
        let strict = try make(.init(available:{true}),prepare:{XCTFail("permission called")})
        for (callValue,text) in [(try call(kind:"alarm",value:"07:00",label:"타노시 알람"),"내일 오전 7시 알람 맞춰줘"),
                                 (try call(kind:"alarm",value:"+2 07:00",label:"타노시 알람"),"내일 오전 7시 알람 맞춰줘"),
                                 (try call(kind:"timer",value:"900",label:"타노시 알람"),"30분 뒤에 알람 맞춰줘")] {
            try status(await strict.execute(calls:[callValue],input:input("u2",text)),"explicit_action_required")
        }
    }
    func testClockPastTimeFailureNeverClaimsScheduling() async throws {
        let c = DeviceActionConfirmation(available:{true})
        let t = try make(c,schedule:{_ in throw ClockFailure.pastTime})
        let task = Task { try await t.execute(calls:[call(kind:"alarm",value:"+0 07:00",label:"타노시 알람")],input:input("u","오늘 오전 7시 알람 맞춰줘")) }
        try await approve(c); try status(await task.value,"past_time")
    }
    func testClockBatchParsesOnlyDistinctBoundedAlarmLists() {
        XCTAssertEqual(ClockBatch.requests(arguments:#"{"kind":"alarm","value":"07:00;+1 08:00","label":"타노시 알람"}"#)?.map(\.value),["07:00","+1 08:00"])
        XCTAssertEqual(ClockBatch.requests(arguments:#"{"kind":"alarm","value":"07:00","label":"타노시 알람"}"#)?.count,1)
        for value in ["07:00;07:00","07:00;","07:00;7:00","07:00;08:00;09:00;10:00;11:00;12:00",";07:00","07:00;;08:00"] {
            XCTAssertNil(ClockBatch.requests(arguments:"{\"kind\":\"alarm\",\"value\":\"\(value)\",\"label\":\"타노시 알람\"}"),value)
        }
        XCTAssertNil(ClockBatch.requests(arguments:#"{"kind":"timer","value":"300;600","label":"타노시 타이머"}"#))
    }
    func testClockSeveralAlarmsAreConfirmedOnceThenScheduledInOrder() async throws {
        let c = DeviceActionConfirmation(available:{true}); var received:[String] = []
        let t = try make(c,schedule:{received.append($0.value);return .scheduled})
        let task = Task { try await t.execute(calls:[call(kind:"alarm",value:"07:00;08:00",label:"x")],input:input("u","오전 7시랑 8시 알람 맞춰줘")) }
        try await approve(c); let result = try json(await task.value)
        XCTAssertEqual(received,["07:00","08:00"]); XCTAssertEqual(result["status"] as? String,"completed")
        XCTAssertTrue((result["message"] as? String)?.contains("알람 2개를 예약했어요") == true)
    }
    func testClockSeveralAlarmsStopAtFirstFailureAndReportHowManyWereAccepted() async throws {
        let c = DeviceActionConfirmation(available:{true}); var received:[String] = []
        let t = try make(c,schedule:{ request in
            received.append(request.value)
            if received.count == 2 { throw ClockFailure.pastTime }
            return .scheduled
        })
        let task = Task { try await t.execute(calls:[call(kind:"alarm",value:"+0 07:00;+0 08:00;+0 09:00",label:"x")],input:input("u","오늘 오전 7시랑 8시랑 9시 알람 맞춰줘")) }
        try await approve(c); let result = try json(await task.value)
        XCTAssertEqual(received.count,2); XCTAssertEqual(result["status"] as? String,"past_time")
        XCTAssertTrue((result["message"] as? String)?.contains("3개 중 앞의 1개는 예약했어요") == true)
    }
    func testClockSeveralAlarmsRejectChangedOrExtraTimes() async throws {
        let t = try make(.init(available:{true}),prepare:{XCTFail("permission called")})
        for (index,value) in ["07:00;09:00","07:00","07:00;08:00;09:00"].enumerated() {
            try status(await t.execute(calls:[call("c\(index)",kind:"alarm",value:value,label:"x")],input:input("u\(index)","오전 7시랑 8시 알람 맞춰줘")),"explicit_action_required")
        }
    }
    func testClockUserCancellationNeverSchedules() async throws {
        let c = DeviceActionConfirmation(available:{true}), t = try make(c,schedule:{_ in XCTFail();return .scheduled})
        let task = Task { try await t.execute(calls:[call()],input:input()) }
        for _ in 0..<100 { if c.state != nil {break};await Task.yield() }; c.cancel(id:try XCTUnwrap(c.state?.id))
        try status(await task.value,"cancelled")
    }
    func testClockUnsupportedOrDeniedPermissionNeverShowsCommitConfirmation() async throws {
        for failure in [ClockFailure.unsupported,.permissionDenied] {
            let c = DeviceActionConfirmation(available:{true}), t = try make(c,prepare:{throw failure},schedule:{_ in XCTFail();return .scheduled})
            let result = try json(await t.execute(calls:[call()],input:input())); XCTAssertEqual(result["ok"] as? Bool,false); XCTAssertNil(c.state)
        }
    }
    func testClockUncertainCommitNeverRetriesOrClaimsCancellation() async throws {
        let c = DeviceActionConfirmation(available:{true}); var count = 0
        let t = try make(c,schedule:{_ in count += 1;return .unknown})
        let task = Task { try await t.execute(calls:[call()],input:input()) };try await approve(c)
        try status(await task.value,"outcome_unknown")
        try status(await t.execute(calls:[call("second")],input:input()),"duplicate"); XCTAssertEqual(count,1)
    }
    func testClockThrownCommitErrorIsUnknownNotFailedBeforeWrite() async throws {
        let c = DeviceActionConfirmation(available:{true}), t = try make(c,schedule:{_ in throw URLError(.networkConnectionLost)})
        let task = Task { try await t.execute(calls:[call()],input:input()) };try await approve(c)
        try status(await task.value,"outcome_unknown")
    }
    func testClockDuplicateCallCannotUseAnotherUtterance() async throws {
        let c = DeviceActionConfirmation(available:{true}), t = try make(c)
        let task = Task { try await t.execute(calls:[call()],input:input()) };try await approve(c);_ = try await task.value
        try status(await t.execute(calls:[call()],input:input("new")),"duplicate")
    }
    func testClockResetDropsLateCommitAndKeepsPhysicalOwnerBusy() async throws {
        let c = DeviceActionConfirmation(available:{true});var wait:CheckedContinuation<ClockScheduleOutcome,Never>?, cancels=0
        let t = try MainClockTools(confirmation:c,available:{true},prepare:{},schedule:{_ in await withCheckedContinuation {wait=$0}},cancel:{cancels += 1})
        let task = Task { try await t.execute(calls:[call()],input:input()) };try await approve(c)
        while wait == nil {await Task.yield()};t.reset()
        try status(await t.execute(calls:[call("new")],input:input("new")),"busy")
        wait?.resume(returning:.scheduled);do {_ = try await task.value;XCTFail()} catch is CancellationError {} catch {XCTFail("wrong error")};XCTAssertEqual(cancels,1)
    }
    func testClockForegroundLossDuringPermissionCannotSchedule() async throws {
        var active=true;let c = DeviceActionConfirmation(available:{active})
        let t = try MainClockTools(confirmation:c,available:{active},prepare:{active=false},schedule:{_ in XCTFail();return .scheduled},cancel:{})
        do {_ = try await t.execute(calls:[call()],input:input());XCTFail()} catch is CancellationError {} catch {XCTFail("wrong error")};XCTAssertNil(c.state)
    }
    func testClockCancellationReachesPhysicalScheduler() async throws {
        let c = DeviceActionConfirmation(available:{true});var started=false,retired=false
        let t = try make(c,schedule:{_ in started=true;defer{retired=true};try await Task.sleep(nanoseconds:5_000_000_000);return .scheduled})
        let task = Task { try await t.execute(calls:[call()],input:input()) };try await approve(c);while !started {await Task.yield()};task.cancel()
        do {_ = try await task.value;XCTFail()} catch is CancellationError {} catch {XCTFail("wrong error")};XCTAssertTrue(retired)
    }
    func testClockRejectsInvalidBatchAndIdentityBeforePreparing() async throws {
        let t = try make(.init(available:{true}),prepare:{XCTFail()})
        for (calls,input) in [([try call(),try call("other")],input()),([try call("")],input()),([try call()],input(""))] {
            do {_ = try await t.execute(calls:calls,input:input);XCTFail()} catch {XCTAssertEqual(error as? VoiceFailure,.invalidProtocol)}
        }
    }
    func testClockToolUsesAndroidSixtyFiveSecondDeviceBudget() async throws {
        var life = ConversationLiveness();life.observe(.toolCalls(responseID:"r",calls:[try call()]),now:1_000)
        XCTAssertNil(life.poll(now:65_999));XCTAssertEqual(life.poll(now:66_000),.responseIdle)
        XCTAssertEqual(MainToolEvidence.required("5분 타이머 맞춰줘",declared:["set_clock"]),"set_clock")
    }
}
