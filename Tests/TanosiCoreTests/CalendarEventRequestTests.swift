import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class CalendarEventRequestTests:XCTestCase {
    private let korea=TimeZone(secondsFromGMT:32400)!
    private func args(_ values:[String:String]=[:]) throws -> String {
        try OmniProtocol.json(["title":"병원 예약","date":"2026-10-08","time":"13:30","duration_minutes":"60"].merging(values){_,new in new})
    }
    private func request(_ values:[String:String]=[:],zone:TimeZone?=nil) throws -> CalendarEventRequest? {CalendarEventRequest(arguments:try args(values),timeZone:zone ?? korea)}
    private func call(id:String="c",values:[String:String]=[:]) throws -> OmniToolCall {.init(responseID:"r",callID:id,name:"create_calendar_event",arguments:try args(values))}
    private func input(_ id:String="u") -> OmniToolInput {.init(itemID:id,transcript:"10월 8일 오후 1시 30분 병원 예약 한 시간 등록해줘")}
    private func body(_ values:[OmniToolOutput]) throws -> [String:Any] {try JSONSerialization.jsonObject(with:Data(values[0].json.utf8)) as! [String:Any]}
    private func ready(_ c:DeviceActionConfirmation) async throws -> UUID {
        for _ in 0..<10_000 {if let id=c.state?.id{return id};await Task.yield()};throw VoiceFailure.timeout
    }
    func testCalendarRequestResolvesKoreanTimeAndExactDuration() async throws {
        let value=try XCTUnwrap(request());let iso=ISO8601DateFormatter()
        XCTAssertEqual(iso.string(from:value.start),"2026-10-08T04:30:00Z")
        XCTAssertEqual(value.end.timeIntervalSince(value.start),3600);XCTAssertEqual(value.title,"병원 예약")
        XCTAssertEqual(value.details.map(\.label),["제목","날짜","시간","길이(분)"])
    }
    func testCalendarRequestRejectsInvalidDatesRatherThanNormalizingThem() async throws {
        for date in ["2026-02-29","2026-04-31","2026-13-01","2026-00-01","2026-01-00","2026-1-08","0000-01-01","tomorrow"] {XCTAssertNil(try request(["date":date]))}
        XCTAssertNotNil(try request(["date":"2028-02-29"]))
    }
    func testCalendarRequestRejectsAmbiguousOrOutOfBoundsFields() async throws {
        for time in ["24:00","13:60","1:30","13:30Z","13:30:60","13:30.5"] {XCTAssertNil(try request(["time":time]))}
        for duration in ["0","1441","-1","1.5","1e2"] {XCTAssertNil(try request(["duration_minutes":duration]))}
        XCTAssertNil(try request(["title":" "]));XCTAssertNil(try request(["title":String(repeating:"😀",count:81)]))
        XCTAssertNil(try request(["title":"a\0b"]))
    }
    func testCalendarRequestStrictJSONRejectsMissingDuplicateAndExtraKeys() async throws {
        for json in ["{}",#"{"title":"x","title":"y","date":"2026-10-08","time":"13:30","duration_minutes":"60"}"#,
                     #"{"title":"x","date":"2026-10-08","time":"13:30","duration_minutes":60}"#] {XCTAssertNil(CalendarEventRequest(arguments:json,timeZone:korea))}
        XCTAssertNil(try request(["location":"room"]))
    }
    func testCalendarRequestPreservesSecondsAndTruncatesSubMillisecondsLikeAndroid() async throws {
        let value=try XCTUnwrap(request(["time":"13:30:12.123456789"])),base=try XCTUnwrap(request())
        XCTAssertEqual(value.start.timeIntervalSince(base.start),12.123,accuracy:0.00001)
        XCTAssertEqual(value.timeText,"13:30:12.123456789")
    }
    func testCalendarRequestSpringGapShiftsByGapLikeJavaAtZone() async throws {
        let zone=TimeZone(identifier:"America/New_York")!
        let value=try XCTUnwrap(request(["date":"2026-03-08","time":"02:30"],zone:zone))
        XCTAssertEqual(ISO8601DateFormatter().string(from:value.start),"2026-03-08T07:30:00Z")
    }
    func testCalendarRequestRepeatedHourUsesFirstOccurrence() async throws {
        let zone=TimeZone(identifier:"America/New_York")!
        let value=try XCTUnwrap(request(["date":"2026-11-01","time":"01:30"],zone:zone))
        XCTAssertEqual(ISO8601DateFormatter().string(from:value.start),"2026-11-01T05:30:00Z")
    }
    func testCalendarRequestHalfHourGapAndSkippedDayMatchTransitionSize() async throws {
        var c=Calendar(identifier:.gregorian);c.timeZone=TimeZone(identifier:"Australia/Lord_Howe")!
        let half=try XCTUnwrap(request(["date":"2026-10-04","time":"02:15"],zone:c.timeZone))
        XCTAssertEqual(c.component(.hour,from:half.start),2);XCTAssertEqual(c.component(.minute,from:half.start),45)
        c.timeZone=TimeZone(identifier:"Pacific/Apia")!
        let skip=try XCTUnwrap(request(["date":"2011-12-30","time":"12:00"],zone:c.timeZone))
        XCTAssertEqual(c.component(.day,from:skip.start),31);XCTAssertEqual(c.component(.hour,from:skip.start),12)
    }
    func testCalendarCreateRequiresPermissionThenConfirmationThenSingleSave() async throws {
        var order:[String]=[],captured:CalendarEventRequest?
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarCreateTools(confirmation:c,available:{true},prepareAccess:{order.append("permission")},save:{captured=$0;order.append("save");return .saved},timeZone:{self.korea})
        let task=Task{try await tools.execute(calls:[call()],input:input())};let id=try await ready(c)
        XCTAssertEqual(order,["permission"]);XCTAssertEqual(c.state?.details.map(\.value),[input().transcript,"병원 예약","2026-10-08","13:30","60"])
        c.confirm(id:id);c.confirm(id:id);let result=try body(await task.value)
        XCTAssertEqual(order,["permission","save"]);XCTAssertNotNil(captured);XCTAssertEqual(result["status"] as? String,"completed")
        XCTAssertEqual(result["message"] as? String,"확인한 일정을 캘린더에 저장했어요.")
    }
    func testCalendarCreateCancelledConfirmationCannotSaveOrRetrySameEvent() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarCreateTools(confirmation:c,available:{true},prepareAccess:{},save:{_ in XCTFail();return .saved})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.cancel(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["status"] as? String,"cancelled")
        let duplicate=try body(await tools.execute(calls:[call(id:"new",values:["duration_minutes":"+060"])],input:input()))
        XCTAssertEqual(duplicate["status"] as? String,"duplicate")
    }
    func testCalendarCreateDeniedPermissionDoesNotDisplayConfirmation() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarCreateTools(confirmation:c,available:{true},prepareAccess:{throw TodayScheduleFailure.permissionDenied},save:{_ in XCTFail();return .saved})
        let result=try body(await tools.execute(calls:[call()],input:input()));XCTAssertEqual(result["status"] as? String,"permission_denied");XCTAssertNil(c.state)
    }
    func testCalendarCreateUnknownSaveIsNotCompletedOrRetried() async throws {
        var saves=0;let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarCreateTools(confirmation:c,available:{true},prepareAccess:{},save:{_ in saves+=1;return .unknown})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.confirm(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["status"] as? String,"outcome_unknown");XCTAssertEqual(result["ok"] as? Bool,false);XCTAssertEqual(saves,1)
    }
    func testCalendarCreateUnexpectedSaveExceptionDoesNotClaimNothingWasSaved() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarCreateTools(confirmation:c,available:{true},prepareAccess:{},save:{_ in throw VoiceFailure.network})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.confirm(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["status"] as? String,"outcome_unknown")
    }
    func testCalendarCreateResetDuringSaveRetainsOwnerAndDropsLateReceipt() async throws {
        var continuation:CheckedContinuation<CalendarEventSaveOutcome,Never>?
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarCreateTools(confirmation:c,available:{true},prepareAccess:{},save:{_ in await withCheckedContinuation{continuation=$0}})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.confirm(id:try await ready(c))
        for _ in 0..<10_000 {if continuation != nil {break};await Task.yield()};XCTAssertNotNil(continuation)
        tools.reset();let busy=try body(await tools.execute(calls:[call(id:"new")],input:input("new")));XCTAssertEqual(busy["status"] as? String,"busy")
        continuation?.resume(returning:.saved);do{_=try await task.value;XCTFail()}catch is CancellationError{}
    }
    func testCalendarCreateCapturesTimezoneBeforeConfirmation() async throws {
        var zone=korea,captured:CalendarEventRequest?;let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarCreateTools(confirmation:c,available:{true},prepareAccess:{},save:{captured=$0;return .saved},timeZone:{zone})
        let task=Task{try await tools.execute(calls:[call()],input:input())};let id=try await ready(c);zone=TimeZone(secondsFromGMT:0)!;c.confirm(id:id);_=try await task.value
        XCTAssertEqual(captured?.timeZone,korea)
    }
    func testCalendarCreateMixedBatchRejectedBeforePermissionOrConfirmation() async throws {
        let c=DeviceActionConfirmation(available:{true})
        let tools=try MainCalendarCreateTools(confirmation:c,available:{true},prepareAccess:{XCTFail()},save:{_ in XCTFail();return .saved})
        let router=try ConversationToolRouter(executors:[tools],instructions:"test",singleCallToolNames:["create_calendar_event"])
        let result=try await router.execute(calls:[call(),call(id:"other")],input:input());XCTAssertEqual(result.count,2);XCTAssertNil(c.state)
        XCTAssertEqual(router.configuration.receiptToolNames,["create_calendar_event"])
    }
}
