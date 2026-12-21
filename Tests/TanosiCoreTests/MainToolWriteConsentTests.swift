import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class MainToolWriteConsentTests:XCTestCase {
    private let today=Date(timeIntervalSince1970:1791417600) // 2026-10-08 UTC
    private let zone=TimeZone(secondsFromGMT:0)!
    private func memo(_ text:String="우유 사기",_ spoken:String="우유 사기 메모해줘")->Bool {
        MainToolWriteConsentPolicy.matches(tool:"save_note",arguments:["text":text],spoken:spoken)
    }
    private func calendar(_ spoken:String="내일 오후 3시 병원 일정 1시간 동안 등록해줘",title:String="병원",date:String="2026-10-09",time:String="15:00",duration:String="60",extra:[String:String]=[:])->Bool {
        MainToolWriteConsentPolicy.matches(tool:"create_calendar_event",arguments:["title":title,"date":date,"time":time,"duration_minutes":duration].merging(extra){_,b in b},spoken:spoken,today:today,timeZone:zone)
    }
    @MainActor private final class Preferences {
        var choices:[MainToolWriteConsent.Capability:Bool]=[:],revisions:[MainToolWriteConsent.Capability:UInt64]=[:],fail=false
        lazy var state=MainToolWriteConsent(readAllowed:{[self] in choices[$0] ?? false},readRevision:{[self] in revisions[$0] ?? 0},writeChoice:{[self] c,a,r in
            guard !fail else{return false};choices[c]=a;revisions[c]=r;return true
        })
        func grant()->MainToolWriteConsent.Lease? {state.capture(tool:"save_note",arguments:["text":"우유 사기"],spoken:"우유 사기 메모해줘")}
    }
    func testDefaultOffExplicitChoiceAndIndependentScopes() async {
        let p=Preferences();XCTAssertFalse(p.state.allowed(.memoWrite));XCTAssertNil(p.grant())
        XCTAssertTrue(p.state.choose(.memoWrite,allow:true));XCTAssertNotNil(p.grant());XCTAssertFalse(p.state.allowed(.calendarWrite))
    }
    func testOffOnAndRepeatedOnInvalidatePreviousLease() async throws {
        let p=Preferences();p.state.choose(.memoWrite,allow:true);let old=try XCTUnwrap(p.grant())
        p.state.choose(.calendarWrite,allow:true);XCTAssertTrue(p.state.isCurrent(old))
        p.state.choose(.memoWrite,allow:false);p.state.choose(.memoWrite,allow:true);XCTAssertFalse(p.state.isCurrent(old))
        let next=try XCTUnwrap(p.grant());p.state.choose(.memoWrite,allow:true);XCTAssertFalse(p.state.isCurrent(next))
    }
    func testFailedPersistenceAndRevisionOverflowNeverGrant() async {
        let p=Preferences();p.state.choose(.memoWrite,allow:true);p.fail=true
        XCTAssertFalse(p.state.choose(.memoWrite,allow:false));XCTAssertFalse(p.state.allowed(.memoWrite));XCTAssertNil(p.grant())
        p.fail=false;p.revisions[.memoWrite]=UInt64.max;XCTAssertFalse(p.state.choose(.memoWrite,allow:true))
    }
    func testOtherToolsReadPhoneAndOSPermissionsNeverReceiveCapability() async {
        for tool in ["phone_action","find_contacts","read_today_schedule","read_recent_notes","read_memory","set_clock","control_glasses"] {
            XCTAssertNil(MainToolWriteConsentPolicy.capability(tool:tool))
        }
    }
    func testMemoExactPayloadAndThreeSupportedGrammars() async {
        XCTAssertTrue(memo());XCTAssertTrue(memo("우유 사기","메모에 우유 사기 저장해줘"));XCTAssertTrue(memo("우유 사기","우유 사기 메모로 저장해줘"))
        XCTAssertFalse(memo("우유"));XCTAssertFalse(memo("돈 보내기"));XCTAssertFalse(memo("우유 사기","우유 사기"))
    }
    func testMemoPreservesSymbolsCaseDecimalsAndParticles() async {
        XCTAssertTrue(memo("1.5%","1.5% 메모해줘"));XCTAssertFalse(memo("15","1.5% 메모해줘"))
        XCTAssertFalse(memo("api","API 메모해줘"));XCTAssertFalse(memo("5C","-5°C 메모해줘"))
        XCTAssertTrue(memo("가을","가을 메모해줘"));XCTAssertFalse(memo("가","가을 메모해줘"))
        XCTAssertFalse(memo("가을","가을을 메모해줘"));XCTAssertTrue(memo("가을을","가을을 메모해줘"))
    }
    func testMemoBoundariesAmbiguousParsesAndRepeatedNounsRemainLiteral() async {
        XCTAssertFalse(memo("장","메모장 저장해줘"));XCTAssertFalse(memo("가을","가을메모해줘"))
        XCTAssertFalse(memo("우유","메모에 우유 기록해줘"));XCTAssertFalse(memo("메모에 우유","메모에 우유 기록해줘"))
        XCTAssertFalse(memo("우유","우유 기록 기록해줘"));XCTAssertTrue(memo("우유 기록","우유 기록 기록해줘"))
    }
    func testNegatedQuotedAlternativeRepeatedOrHypotheticalRequestNeverMatches() async {
        for text in ["우유 사기 메모하지 마","우유 사기 메모해줘를 번역해줘","만약 우유 사기 메모해줘","우유 사기 또는 빵 사기 메모해줘","매일 우유 사기 메모해줘","우유 사기 메모에 안 저장해줘"] {
            XCTAssertFalse(memo("우유 사기",text))
        }
    }
    func testCalendarRequiresEveryExactFieldAndExplicitDuration() async {
        XCTAssertTrue(calendar());XCTAssertFalse(calendar(title:"은행"));XCTAssertFalse(calendar(date:"2026-10-10"))
        XCTAssertFalse(calendar(time:"03:00"));XCTAssertFalse(calendar(duration:"120"))
        XCTAssertFalse(calendar("내일 오후 3시 병원 일정 등록해줘"));XCTAssertFalse(calendar("내일 3시 병원 일정 1시간 동안 등록해줘"))
    }
    func testCalendarExplicitDateHalfHourAndCompoundDuration() async {
        XCTAssertTrue(calendar("2026년 10월 9일 오후 3시 반 병원 일정 30분 동안 등록해줘",time:"15:30",duration:"30"))
        XCTAssertTrue(calendar("2026-10-09 15:00 병원 일정 1시간 동안 등록해줘"))
        XCTAssertTrue(calendar("내일 오후 3시 30분 병원 일정 1시간 30분 동안 등록해줘",time:"15:30",duration:"90"))
    }
    func testCalendarAdditionalDatesTimeHintsAndNumbersInTitleCannotHide() async {
        for hint in ["4시","30분","2시간","3초","2027년","3월","9일","2주","4개월","다음 주","이번 주","월요일","밤","오전","４시","٤시"] {
            XCTAssertFalse(calendar("내일 오후 3시 \(hint) 병원 일정 1시간 동안 등록해줘",title:"\(hint) 병원"),hint)
        }
        XCTAssertFalse(calendar("내일 모레 오후 3시 병원 일정 1시간 동안 등록해줘"))
    }
    func testCalendarSignedFractionalAndPartialDurationsRejected() async {
        for (text,value) in [("1.5시간","300"),("-1시간","60"),("+1시간","60"),("101시간","60"),("1시간 90분","150")] {
            XCTAssertFalse(calendar("내일 오후 3시 병원 일정 \(text) 동안 등록해줘",duration:value))
        }
        XCTAssertFalse(calendar("내일 오후 3시 병원 일정 1시간 동안 2시간 동안 등록해줘"))
    }
    func testCalendarAMPMAndTwentyFourHourClockWithoutGuessing() async {
        for (clock,time) in [("오전 12시","00:00"),("오후 12시","12:00"),("12:00","12:00")] {
            XCTAssertTrue(calendar("내일 \(clock) 병원 일정 1시간 동안 등록해줘",time:time))
        }
        XCTAssertFalse(calendar("내일 밤 12시 병원 일정 1시간 동안 등록해줘",time:"12:00"))
    }
    func testCalendarTitleLiteralExtraReminderAndInvalidValues() async {
        let spoken="내일 오후 3시 API 1.5% 점검 일정 1시간 동안 등록해줘"
        XCTAssertTrue(calendar(spoken,title:"API 1.5% 점검"));XCTAssertFalse(calendar(spoken,title:"API 15 점검"))
        XCTAssertFalse(calendar(extra:["reminder_minutes":"30"]));XCTAssertFalse(calendar(date:"2026-02-30"))
        XCTAssertFalse(calendar(time:"99:99"));XCTAssertFalse(calendar(duration:"0"));XCTAssertFalse(calendar(duration:"1441"))
    }
    func testConsentCancellationReachesSuspendedOwnedOperation() async throws {
        let p=Preferences();p.state.choose(.memoWrite,allow:true);let lease=try XCTUnwrap(p.grant())
        var release:CheckedContinuation<Void,Never>?,writes=0
        let task=Task {try await p.state.perform(lease) {await withCheckedContinuation{release=$0};try Task.checkCancellation();writes+=1;return true}}
        for _ in 0..<1000 where release==nil {await Task.yield()}
        XCTAssertNotNil(release);p.state.choose(.memoWrite,allow:false);p.state.choose(.memoWrite,allow:true)
        release?.resume();do {_ = try await task.value;XCTFail("revoked work")} catch is CancellationError {} catch {XCTFail("\(error)")}
        XCTAssertEqual(writes,0)
    }
    func testPreauthorizedConfirmationRetainsForegroundAndAvailabilityChecks() async throws {
        var available=false,called=false
        let confirmation=DeviceActionConfirmation(available:{available})
        let result=try await confirmation.run(title:"메모",spoken:"원문",sharesPrivateData:false,details:[],authorization:{true}) {called=true;return .init("completed","완료")}
        XCTAssertEqual(result.status,"foreground_required");XCTAssertFalse(called)
        available=true
        let denied=try await confirmation.run(title:"메모",spoken:"원문",sharesPrivateData:false,details:[],authorization:{false}) {called=true;return .init("completed","완료")}
        XCTAssertEqual(denied.status,"consent_changed");XCTAssertFalse(called)
    }
    func testPreauthorizedConfirmationRetainsBusyOwnerUntilActualExecutionEnds() async throws {
        let confirmation=DeviceActionConfirmation(available:{true});var release:CheckedContinuation<Void,Never>?
        let first=Task {try await confirmation.run(title:"메모",spoken:"원문",sharesPrivateData:false,details:[],authorization:{true}) {
            await withCheckedContinuation{release=$0};return .init("completed","완료")
        }}
        for _ in 0..<1000 where release==nil {await Task.yield()}
        confirmation.cancelSession()
        let second=try await confirmation.run(title:"다음",spoken:"원문",sharesPrivateData:false,details:[],authorization:{true}) {.init("completed","잘못된 중복")}
        XCTAssertEqual(second.status,"busy");release?.resume()
        do {_ = try await first.value;XCTFail("old session")} catch {}
        XCTAssertNil(confirmation.state)
    }
    @MainActor private final class Memos:PersonalMemoStoring {
        var saves=0
        var beforeSave:(() async->Void)?
        func save(_ text:String,at:Date) async throws {await beforeSave?();try Task.checkCancellation();saves+=1}
        func recent() async throws->[String] {[]}
    }
    private func noteCall(_ name:String="save_note") throws->OmniToolCall {
        .init(responseID:"r",callID:"c",name:name,arguments:try OmniProtocol.json(name=="save_note" ? ["text":"우유 사기"] : [:]))
    }
    private func eventCall() throws->OmniToolCall {
        .init(responseID:"r",callID:"c",name:"create_calendar_event",arguments:try OmniProtocol.json(["title":"병원","date":"2026-10-09","time":"15:00","duration_minutes":"60"]))
    }
    private func status(_ values:[OmniToolOutput]) throws->String? {(try JSONSerialization.jsonObject(with:Data(values[0].json.utf8)) as? [String:Any])?["status"] as? String}
    func testMatchingMemoOptInSavesOnceWithoutShowingConfirmation() async throws {
        let p=Preferences(),store=Memos(),confirmation=DeviceActionConfirmation(available:{true});p.state.choose(.memoWrite,allow:true)
        var shown=0;confirmation.onChange={if $0 != nil {shown+=1}}
        let tools=try MainMemoTools(confirmation:confirmation,store:store,available:{true},writeConsent:p.state)
        let result=try await tools.execute(calls:[noteCall()],input:.init(itemID:"u",transcript:"우유 사기 메모해줘"))
        XCTAssertEqual(try status(result),"completed");XCTAssertEqual(store.saves,1);XCTAssertEqual(shown,0)
        let duplicate=try await tools.execute(calls:[noteCall()],input:.init(itemID:"u",transcript:"우유 사기 메모해줘"))
        XCTAssertEqual(try status(duplicate),"duplicate");XCTAssertEqual(store.saves,1)
    }
    func testMismatchingMemoKeepsManualConfirmationDespiteOptIn() async throws {
        let p=Preferences(),store=Memos(),confirmation=DeviceActionConfirmation(available:{true});p.state.choose(.memoWrite,allow:true)
        let tools=try MainMemoTools(confirmation:confirmation,store:store,available:{true},writeConsent:p.state)
        let task=Task {try await tools.execute(calls:[noteCall()],input:.init(itemID:"u",transcript:"빵 사기 메모해줘"))}
        for _ in 0..<1000 where confirmation.state==nil {await Task.yield()}
        XCTAssertEqual(store.saves,0);confirmation.cancel(id:try XCTUnwrap(confirmation.state).id)
        let result=try await task.value;XCTAssertEqual(try status(result),"cancelled")
    }
    func testMemoRevocationCancelsSaveWaitingBeforeCommit() async throws {
        let p=Preferences(),store=Memos(),confirmation=DeviceActionConfirmation(available:{true});p.state.choose(.memoWrite,allow:true)
        var release:CheckedContinuation<Void,Never>?;store.beforeSave={await withCheckedContinuation{release=$0}}
        let tools=try MainMemoTools(confirmation:confirmation,store:store,available:{true},writeConsent:p.state)
        let task=Task {try await tools.execute(calls:[noteCall()],input:.init(itemID:"u",transcript:"우유 사기 메모해줘"))}
        for _ in 0..<1000 where release==nil {await Task.yield()}
        XCTAssertNotNil(release);p.state.choose(.memoWrite,allow:false);release?.resume()
        do {_ = try await task.value;XCTFail("revoked save")} catch {}
        XCTAssertEqual(store.saves,0);XCTAssertNil(confirmation.state)
    }
    func testMemoReadAlwaysRequiresItsOwnPrivateDataConfirmation() async throws {
        let p=Preferences(),store=Memos(),confirmation=DeviceActionConfirmation(available:{true});p.state.choose(.memoWrite,allow:true)
        let tools=try MainMemoTools(confirmation:confirmation,store:store,available:{true},writeConsent:p.state)
        let task=Task {try await tools.execute(calls:[noteCall("read_recent_notes")],input:.init(itemID:"u",transcript:"최근 메모 알려줘"))}
        for _ in 0..<1000 where confirmation.state==nil {await Task.yield()}
        confirmation.cancel(id:try XCTUnwrap(confirmation.state).id);let result=try await task.value
        XCTAssertEqual(try status(result),"cancelled");XCTAssertEqual(store.saves,0)
    }
    func testCalendarRevokedDuringOSPermissionWaitCannotUseReenabledGrant() async throws {
        let p=Preferences(),confirmation=DeviceActionConfirmation(available:{true});p.state.choose(.calendarWrite,allow:true)
        var release:CheckedContinuation<Void,Never>?,writes=0
        let tools=try MainCalendarCreateTools(confirmation:confirmation,available:{true},prepareAccess:{await withCheckedContinuation{release=$0}},
            save:{_ in writes+=1;return .saved},timeZone:{self.zone},now:{self.today},writeConsent:p.state)
        let task=Task {try await tools.execute(calls:[eventCall()],input:.init(itemID:"u",transcript:"내일 오후 3시 병원 일정 1시간 동안 등록해줘"))}
        for _ in 0..<1000 where release==nil {await Task.yield()}
        XCTAssertNotNil(release);p.state.choose(.calendarWrite,allow:false);p.state.choose(.calendarWrite,allow:true);release?.resume()
        let result=try await task.value;XCTAssertEqual(try status(result),"consent_changed");XCTAssertEqual(writes,0);XCTAssertNil(confirmation.state)
    }
    func testCalendarOptInStillRequiresOSPermissionAndForeground() async throws {
        let p=Preferences(),confirmation=DeviceActionConfirmation(available:{true});p.state.choose(.calendarWrite,allow:true)
        var writes=0
        let tools=try MainCalendarCreateTools(confirmation:confirmation,available:{true},prepareAccess:{throw TodayScheduleFailure.permissionDenied},
            save:{_ in writes+=1;return .saved},timeZone:{self.zone},now:{self.today},writeConsent:p.state)
        let result=try await tools.execute(calls:[eventCall()],input:.init(itemID:"u",transcript:"내일 오후 3시 병원 일정 1시간 동안 등록해줘"))
        XCTAssertEqual(try status(result),"permission_denied");XCTAssertEqual(writes,0);XCTAssertNil(confirmation.state)
    }
    func testMatchingCalendarOptInPreparesOSAccessAndSavesExactEventOnce() async throws {
        let p=Preferences(),confirmation=DeviceActionConfirmation(available:{true});p.state.choose(.calendarWrite,allow:true)
        var permissions=0,writes=0,shown=0
        confirmation.onChange={if $0 != nil {shown+=1}}
        let tools=try MainCalendarCreateTools(confirmation:confirmation,available:{true},prepareAccess:{permissions+=1},
            save:{event in
                XCTAssertEqual(event.title,"병원");XCTAssertEqual(event.dateText,"2026-10-09")
                XCTAssertEqual(event.timeText,"15:00");XCTAssertEqual(event.durationMinutes,60)
                writes+=1;return .saved
            },timeZone:{self.zone},now:{self.today},writeConsent:p.state)
        let input=OmniToolInput(itemID:"u",transcript:"내일 오후 3시 병원 일정 1시간 동안 등록해줘")
        let result=try await tools.execute(calls:[eventCall()],input:input)
        XCTAssertEqual(try status(result),"completed");XCTAssertEqual(permissions,1);XCTAssertEqual(writes,1);XCTAssertEqual(shown,0)
        let duplicate=try await tools.execute(calls:[eventCall()],input:input)
        XCTAssertEqual(try status(duplicate),"duplicate");XCTAssertEqual(writes,1)
    }
}
