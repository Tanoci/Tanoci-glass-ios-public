import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainCalendarToolsTests:XCTestCase {
    private var calendar:Calendar { var c=Calendar(identifier:.gregorian);c.timeZone=TimeZone(secondsFromGMT:32_400)!;return c }
    private var now:Date { Date(timeIntervalSince1970:1_791_334_800) }
    private func snapshot(_ rows:[TodayScheduleEvent]=[]) throws -> TodayScheduleSnapshot { try .init(events:rows,now:now,calendar:calendar) }
    private func call(_ id:String="c",args:String="{}") -> OmniToolCall { .init(responseID:"r",callID:id,name:"read_today_schedule",arguments:args) }
    private func input(_ id:String="u") -> OmniToolInput { .init(itemID:id,transcript:"오늘 일정 알려줘") }
    private func body(_ value:[OmniToolOutput]) throws -> [String:Any] { try JSONSerialization.jsonObject(with:Data(value[0].json.utf8)) as! [String:Any] }
    private func ready(_ c:DeviceActionConfirmation) async throws -> UUID {
        for _ in 0..<10_000 { if let id=c.state?.id { return id };await Task.yield() }
        XCTFail("missing confirmation");throw VoiceFailure.timeout
    }
    func testSchedulePermissionPrecedesPrivateConfirmationAndRead() async throws {
        var order:[String]=[]
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarTools(confirmation:c,available:{true},prepareAccess:{order.append("permission")},readToday:{order.append("read");return try self.snapshot()})
        let task=Task { try await tools.execute(calls:[call()],input:input()) }
        let id=try await ready(c);XCTAssertEqual(order,["permission"])
        XCTAssertEqual(c.state?.title,"오늘 일정 조회 내용을 확인해 주세요")
        XCTAssertTrue(c.state?.description.contains("Qwen") == true)
        c.confirm(id:id);let result=try body(await task.value)
        XCTAssertEqual(order,["permission","read"]);XCTAssertEqual(result["status"] as? String,"completed")
        XCTAssertEqual(result["message"] as? String,"오늘 등록된 일정이 없어요.")
    }
    func testScheduleCancellationDoesNotReadAndSameUtteranceCannotRetry() async throws {
        var reads=0
        let c=DeviceActionConfirmation(available:{true}),empty=try snapshot()
        let tools=try MainCalendarTools(confirmation:c,available:{true},prepareAccess:{},readToday:{reads+=1;return empty})
        let task=Task { try await tools.execute(calls:[call()],input:input()) };c.cancel(id:try await ready(c))
        let result=try body(await task.value);XCTAssertEqual(result["status"] as? String,"cancelled")
        let duplicate=try body(await tools.execute(calls:[call("other")],input:input()))
        XCTAssertEqual(duplicate["status"] as? String,"duplicate");XCTAssertEqual(reads,0)
    }
    func testScheduleDeniedPermissionDoesNotPresentOrQuery() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarTools(confirmation:c,available:{true},prepareAccess:{throw TodayScheduleFailure.permissionDenied},readToday:{XCTFail();return try self.snapshot()})
        let result=try body(await tools.execute(calls:[call()],input:input()))
        XCTAssertEqual(result["status"] as? String,"permission_denied");XCTAssertNil(c.state);XCTAssertNil(result["result"])
    }
    func testSchedulePermissionErrorIsNotReportedAsEmptyOrDenied() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarTools(confirmation:c,available:{true},prepareAccess:{throw VoiceFailure.network},readToday:{XCTFail();return try self.snapshot()})
        let result=try body(await tools.execute(calls:[call()],input:input()))
        XCTAssertEqual(result["status"] as? String,"failed");XCTAssertNil(result["result"])
    }
    func testScheduleRevokedPermissionAfterConfirmationDoesNotReturnData() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarTools(confirmation:c,available:{true},prepareAccess:{},readToday:{throw TodayScheduleFailure.permissionDenied})
        let task=Task { try await tools.execute(calls:[call()],input:input()) };c.confirm(id:try await ready(c))
        let result=try body(await task.value);XCTAssertEqual(result["status"] as? String,"permission_denied");XCTAssertNil(result["result"])
    }
    func testScheduleResetWhilePermissionPendingDropsLateResultAndRetainsOwner() async throws {
        var resume:CheckedContinuation<Void,Never>?
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarTools(confirmation:c,available:{true},prepareAccess:{await withCheckedContinuation{resume=$0}},readToday:{XCTFail();return try self.snapshot()})
        let task=Task { try await tools.execute(calls:[call()],input:input()) }
        while resume == nil { await Task.yield() }
        tools.reset()
        let busy=try body(await tools.execute(calls:[call("new")],input:input("new")))
        XCTAssertEqual(busy["status"] as? String,"busy")
        resume?.resume();do {_=try await task.value;XCTFail()} catch is CancellationError {}
        XCTAssertNil(c.state)
    }
    func testScheduleResetDuringReadDoesNotLeakCalendarData() async throws {
        var resume:CheckedContinuation<TodayScheduleSnapshot,Never>?
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarTools(confirmation:c,available:{true},prepareAccess:{},readToday:{await withCheckedContinuation{resume=$0}})
        let task=Task { try await tools.execute(calls:[call()],input:input()) };c.confirm(id:try await ready(c))
        while resume == nil { await Task.yield() };tools.reset();resume?.resume(returning:try snapshot())
        do {_=try await task.value;XCTFail()} catch is CancellationError {}
    }
    func testScheduleForegroundRequiredBeforePermissionAndAfterRead() async throws {
        var active=false,permissions=0
        let c=DeviceActionConfirmation(available:{active}),empty=try snapshot()
        let tools=try MainCalendarTools(confirmation:c,available:{active},prepareAccess:{permissions+=1},readToday:{active=false;return empty})
        let first=try body(await tools.execute(calls:[call()],input:input()));XCTAssertEqual(first["status"] as? String,"foreground_required");XCTAssertEqual(permissions,0)
        active=true;let task=Task { try await tools.execute(calls:[call("new")],input:input("new")) };c.confirm(id:try await ready(c))
        let second=try body(await task.value);XCTAssertEqual(second["status"] as? String,"foreground_required");XCTAssertNil(second["result"])
    }
    func testScheduleStrictArgumentsCannotOverrideDateOrInsertExtraFields() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarTools(confirmation:c,available:{true},prepareAccess:{XCTFail()},readToday:{XCTFail();return try self.snapshot()})
        for args in [#"{"date":"tomorrow"}"#,"[]","{} trailing",#"{"x":1}"#] {
            let result=try body(await tools.execute(calls:[call(args:args)],input:input()));XCTAssertEqual(result["status"] as? String,"invalid_request")
        }
        XCTAssertNil(c.state)
    }
    func testScheduleRouterMixedBatchCannotPromptOrRead() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarTools(confirmation:c,available:{true},prepareAccess:{XCTFail()},readToday:{XCTFail();return try self.snapshot()})
        let router=try ConversationToolRouter(executors:[tools],instructions:"test",singleCallToolNames:["read_today_schedule"])
        let results=try await router.execute(calls:[call(),call("second")],input:input())
        XCTAssertEqual(results.count,2);XCTAssertNil(c.state)
        XCTAssertEqual(router.configuration.receiptToolNames,["read_today_schedule"])
    }
    func testScheduleSnapshotSortsCapsTenAndSpeaksFirstThreeWithoutPrivateFields() async throws {
        let start=calendar.startOfDay(for:now)
        var rows:[TodayScheduleEvent]=[]
        for n in (0..<12).reversed() {
            let begins=start.addingTimeInterval(Double(n)*60)
            let ends=begins.addingTimeInterval(60)
            rows.append(TodayScheduleEvent(title:"일정 \(n)",start:begins,end:ends,allDay:n==0))
        }
        let value=try snapshot(rows);let result=try JSONSerialization.jsonObject(with:Data(value.json().utf8)) as! [String:Any]
        let events=(result["result"] as! [String:Any])["events"] as! [[String:Any]]
        XCTAssertEqual(value.count,12);XCTAssertEqual(events.count,10);XCTAssertEqual(events[0]["title"] as? String,"일정 0")
        XCTAssertEqual(Set(events[0].keys),["title","start","end","all_day"])
        XCTAssertTrue(value.message.contains("12건 중 처음 3건"));XCTAssertTrue(value.message.contains("종일 일정 0"));XCTAssertFalse(value.message.contains("일정 3"))
        XCTAssertTrue((events[0]["start"] as! String).hasSuffix("+09:00"))
    }
    func testScheduleSnapshotDayBoundariesAndOvernightEvents() async throws {
        let day=calendar.dateInterval(of:.day,for:now)!
        let rows=[TodayScheduleEvent(title:"어제 종료",start:day.start.addingTimeInterval(-3600),end:day.start,allDay:false),
                  .init(title:"진행 중",start:day.start.addingTimeInterval(-3600),end:day.start.addingTimeInterval(3600),allDay:false),
                  .init(title:"내일",start:day.end,end:day.end.addingTimeInterval(60),allDay:false),
                  .init(title:"순간 일정",start:day.start,end:day.start,allDay:false)]
        let value=try snapshot(rows);XCTAssertEqual(value.events.map(\.title),["진행 중","순간 일정"])
    }
    func testScheduleSnapshotUsesLocalDSTDayInsteadOfFixed24Hours() async throws {
        var c=Calendar(identifier:.gregorian);c.timeZone=TimeZone(identifier:"America/New_York")!
        let date=c.date(from:DateComponents(year:2026,month:3,day:8,hour:12))!,day=c.dateInterval(of:.day,for:date)!
        XCTAssertEqual(day.duration,23*3600)
        let value=try TodayScheduleSnapshot(events:[.init(title:"내일 자정",start:day.end,end:day.end.addingTimeInterval(60),allDay:false)],now:date,calendar:c)
        XCTAssertEqual(value.count,0)
    }
    func testScheduleSnapshotTitleLimitsDoNotSplitSurrogatesAndBlankTitleHasFallback() async throws {
        let value=try snapshot([.init(title:String(repeating:"😀",count:100),start:now,end:now,allDay:false),.init(title:"  ",start:now,end:now,allDay:false)])
        XCTAssertEqual(value.events[0].title.utf16.count,160);XCTAssertEqual(value.events[1].title,"제목 없는 일정")
        XCTAssertFalse(value.message.contains("�"))
    }
    func testScheduleSnapshotInvalidDatesAndExcessiveResultsAreNotEmptySuccess() async throws {
        XCTAssertThrowsError(try snapshot([.init(title:"잘못된 일정",start:now,end:now.addingTimeInterval(-1),allDay:false)]))
        XCTAssertThrowsError(try snapshot(Array(repeating:.init(title:"x",start:now,end:now,allDay:false),count:10_001)))
        XCTAssertThrowsError(try snapshot([.init(title:"x",start:Date(timeIntervalSince1970:.nan),end:now,allDay:false)]))
    }
}
