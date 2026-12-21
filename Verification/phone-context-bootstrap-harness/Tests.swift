import XCTest
import UIKit
import EventKit
import Contacts
import TanosiCore
@testable import PhoneContextBootstrapHarness

@MainActor private final class Probe {
    var calls: [String] = [], count = 0, plans: [PhoneContextRelationPlan] = [], available = true
    var prepared: (() async throws -> Void)?, readHook: (() async throws -> Void)?, saveHook: (() async throws -> Void)?
    var countHook: (() throws -> Void)?, clearHook: (() async throws -> Void)?
    var input = PhoneContextReadSnapshot(events: Array(repeating: .init(title:"요가",startMS:1000),count:3),contacts:[.init(displayName:"엄마")],skippedSources:[],limitedContacts:false)
    func model(timeout: UInt64 = 45_000_000_000) -> PhoneContextBootstrapController {
        .init(dependencies:.init(prepare:{ self.calls.append("prepare");try await self.prepared?() },
            read:{ _ in self.calls.append("read");try await self.readHook?();return self.input },
            count:{ self.calls.append("count");try self.countHook?();return self.count },
            apply:{ plans,_ in self.calls.append("save");self.plans=plans;try await self.saveHook?();self.count=plans.count;return plans.count },
            clear:{ self.calls.append("clear");try await self.clearHook?();self.count=0 },
            available:{self.available},now:{Date(timeIntervalSince1970:1)},timeZone:{TimeZone(secondsFromGMT:0)!}),timeoutNanoseconds:timeout)
    }
}
@MainActor final class PhoneContextBootstrapTests: XCTestCase {
    func waitUntil(_ check: @escaping @MainActor () -> Bool) async {
        for _ in 0..<2000 { if check() { return };try? await Task.sleep(nanoseconds:1_000_000) }
        XCTFail("Operation did not settle")
    }
    func testRefreshOnlyReadsStoredCount() async {
        let p=Probe();p.count=7;let m=p.model();m.refresh();await waitUntil{!m.busy}
        XCTAssertEqual(p.calls,["count"]);XCTAssertEqual(m.activeRelationCount,7);XCTAssertNil(m.summary)
    }
    func testBuildOrdersPermissionsReadDerivationSaveAndReceipt() async {
        let p=Probe(),m=p.model();m.start();await waitUntil{!m.busy}
        XCTAssertEqual(p.calls,["prepare","read","save","count"])
        XCTAssertEqual(p.plans.map(\.predicate),[.participatedIn,.family]);XCTAssertEqual(m.activeRelationCount,2)
        XCTAssertEqual(m.summary?.calendarEvents,3);XCTAssertEqual(m.summary?.contacts,1);XCTAssertEqual(m.summary?.written,2)
    }
    func testPartialPermissionSummaryAndLimitedAccessAreRetained() async {
        let p=Probe();p.input = .init(events:[],contacts:[.init(displayName:"엄마")],skippedSources:["캘린더 권한 없음"],limitedContacts:true)
        let m=p.model();m.start();await waitUntil{!m.busy}
        XCTAssertEqual(m.summary?.written,1);XCTAssertEqual(m.summary?.skipped,["캘린더 권한 없음"]);XCTAssertEqual(m.summary?.limitedContacts,true)
    }
    func testPermissionPreparationFailureDoesNotReadOrSave() async {
        let p=Probe();p.prepared = {throw PhoneContextReadError.foregroundRequired};let m=p.model()
        m.start();await waitUntil{!m.busy};XCTAssertEqual(p.calls,["prepare"]);XCTAssertNotNil(m.message)
    }
    func testReaderFailureDoesNotSavePartialData() async {
        let p=Probe();p.readHook = {throw PhoneContextReadError.changed};let m=p.model()
        m.start();await waitUntil{!m.busy};XCTAssertEqual(p.calls,["prepare","read"]);XCTAssertNil(m.summary)
    }
    func testSaveFailureUsesUncertainReceiptWording() async {
        let p=Probe();p.saveHook = {throw PhoneContextStoreError.unavailable};let m=p.model()
        m.start();await waitUntil{!m.busy};XCTAssertTrue(m.message?.contains("저장 결과") == true);XCTAssertNil(m.summary)
    }
    func testPostCommitCountFailurePreservesWrittenSummary() async {
        let p=Probe();p.countHook = {throw PhoneContextStoreError.unavailable};let m=p.model()
        m.start();await waitUntil{!m.busy};XCTAssertEqual(m.summary?.written,2);XCTAssertNil(m.activeRelationCount)
        XCTAssertTrue(m.message?.contains("저장 후") == true)
    }
    func testDuplicateBuildRefreshAndDeleteCannotOverlap() async {
        let p=Probe();var gate:CheckedContinuation<Void,Never>?
        p.prepared = {await withCheckedContinuation{gate=$0}};let m=p.model();m.start()
        await waitUntil{gate != nil};m.start();m.refresh();m.clear();XCTAssertEqual(p.calls,["prepare"])
        gate?.resume();await waitUntil{!m.busy};XCTAssertEqual(p.calls,["prepare","read","save","count"])
    }
    func testCancelledReaderRetainsPhysicalOwnerAndRejectsLateData() async {
        let p=Probe();var gate:CheckedContinuation<Void,Never>?
        p.readHook = {await withCheckedContinuation{gate=$0}};let m=p.model();m.start();await waitUntil{gate != nil}
        m.cancel();XCTAssertTrue(m.busy);XCTAssertEqual(m.phase,.stopping);m.start();m.clear()
        gate?.resume();await waitUntil{!m.busy};XCTAssertEqual(p.calls,["prepare","read"]);XCTAssertNil(m.summary)
    }
    func testCancelDuringCommitSuppressesStaleSuccessButRefreshFindsActualData() async {
        let p=Probe();var gate:CheckedContinuation<Void,Never>?
        p.saveHook = {await withCheckedContinuation{gate=$0}};let m=p.model();m.start();await waitUntil{gate != nil}
        m.cancel();m.start();XCTAssertTrue(m.busy);gate?.resume();await waitUntil{!m.busy}
        XCTAssertNil(m.summary);XCTAssertEqual(p.count,2);m.refresh();await waitUntil{!m.busy};XCTAssertEqual(m.activeRelationCount,2)
    }
    func testTimeoutRetainsPhysicalOwnerUntilPermissionReturns() async {
        let p=Probe();var gate:CheckedContinuation<Void,Never>?
        p.prepared = {await withCheckedContinuation{gate=$0}};let m=p.model(timeout:50_000_000);m.start()
        await waitUntil{m.phase == .stopping};XCTAssertTrue(m.busy);XCTAssertNotNil(m.message);m.start()
        gate?.resume();await waitUntil{!m.busy};XCTAssertEqual(p.calls,["prepare"])
    }
    func testSuccessfulDeleteClearsCountAndOldSummary() async {
        let p=Probe(),m=p.model();m.start();await waitUntil{!m.busy};m.clear();await waitUntil{!m.busy}
        XCTAssertEqual(m.activeRelationCount,0);XCTAssertNil(m.summary);XCTAssertEqual(p.calls.last,"clear")
    }
    func testDeleteFailureNeverDisplaysZeroAsSuccess() async {
        let p=Probe();p.count=9;p.clearHook = {throw PhoneContextStoreError.unsafePath};let m=p.model()
        m.refresh();await waitUntil{!m.busy};m.clear();await waitUntil{!m.busy}
        XCTAssertNil(m.activeRelationCount);XCTAssertEqual(p.count,9);XCTAssertTrue(m.message?.contains("삭제하지 못") == true)
    }
    func testUnavailableScreenCannotStartAnyWork() async {
        let p=Probe();p.available=false;let m=p.model();m.start();m.refresh();m.clear()
        XCTAssertFalse(m.busy);XCTAssertTrue(p.calls.isEmpty)
    }
    func testForegroundLossAfterReadPreventsSave() async {
        let p=Probe();p.readHook = {p.available=false};let m=p.model();m.start();await waitUntil{!m.busy}
        XCTAssertEqual(p.calls,["prepare","read"]);XCTAssertNil(m.summary)
    }
    func testLiveFactoryAttemptsOptionalPermissionsInOrderAndSkipsDeniedSources() async throws {
        UIApplication.shared.applicationState = .active;EKEventStore.reset();CNContactStore.reset()
        EKEventStore.status = .denied;CNContactStore.status = .denied
        BootstrapPlatformProbe.root=FileManager.default.temporaryDirectory.appendingPathComponent("bootstrap-factory-\(UUID())")
        let root=BootstrapPlatformProbe.root;defer{try? FileManager.default.removeItem(at:root)}
        BootstrapPlatformProbe.permissionCalls=[];BootstrapPlatformProbe.calendarError=PhoneContextReadError.changed;BootstrapPlatformProbe.contactError=PhoneContextReadError.changed
        let m=try PhoneContextBootstrapController.live();m.start();await waitUntil{!m.busy}
        XCTAssertEqual(BootstrapPlatformProbe.permissionCalls,["calendar","contacts"]);XCTAssertEqual(m.summary?.written,0)
        XCTAssertEqual(m.summary?.skipped,["캘린더 권한 없음","연락처 권한 없음"])
    }
    func testLivePermissionCancellationCannotProceedToContactsOrRead() async throws {
        UIApplication.shared.applicationState = .active;EKEventStore.reset();CNContactStore.reset()
        BootstrapPlatformProbe.permissionCalls=[];BootstrapPlatformProbe.calendarError=CancellationError();BootstrapPlatformProbe.contactError=nil
        let m=try PhoneContextBootstrapController.live();m.start();await waitUntil{!m.busy}
        XCTAssertEqual(BootstrapPlatformProbe.permissionCalls,["calendar"]);XCTAssertEqual(EKEventStore.reads,0);XCTAssertNil(m.summary)
    }
}
