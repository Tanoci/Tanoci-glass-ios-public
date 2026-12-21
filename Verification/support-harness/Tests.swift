import Foundation
import XCTest
import UIKit
import AVFoundation
import CoreLocation
import CoreBluetooth
import TanosiCore
@testable import SupportHarness

@MainActor final class SupportAdapterTests:XCTestCase {
    private func folder() throws->URL {let root=FileManager.default.temporaryDirectory.appendingPathComponent("support-app-"+UUID().uuidString);try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true);return root}
    private func fields(_ report:BugReportSnapshot) throws->[String:Any] {try XCTUnwrap(JSONSerialization.jsonObject(with:report.render(description:"manual")) as? [String:Any])}
    private func setup(){AVAudioSession.sharedInstance().recordPermission = .granted;AVCaptureDevice.status = .authorized;CLLocationManager.status = .authorizedWhenInUse;CBManager.authorization = .allowedAlways;UIDevice.current.systemVersion="26.1";UIDevice.current.userInterfaceIdiom = .phone;ScopeProbe.reset()}
    private func wait(_ condition:()->Bool) async throws {for _ in 0..<2_000 {if condition(){return};try await Task.sleep(nanoseconds:1_000_000)};XCTFail("diagnostic startup");throw SupportFileFailure.unavailable}
    func testEnvironmentReadsExistingFactsWithoutLocationOrPermissionOperations() async throws {
        setup();let root=try folder();defer{try? FileManager.default.removeItem(at:root)}
        let service=PhoneSupportDiagnostics(directory:root,ring:.init()),report=service.snapshot(glassesConnected:true),result=try fields(report)
        let environment=try XCTUnwrap(result["environment"] as? [String:Any])
        for key in ["microphone","camera","location","bluetooth"] {XCTAssertEqual(environment[key] as? String,"granted")}
        XCTAssertEqual(environment["deviceFamily"] as? String,"phone");XCTAssertEqual(environment["osVersion"] as? String,"26.1")
        XCTAssertEqual(environment["glassesConnected"] as? Bool,true);XCTAssertNil(environment["name"]);XCTAssertNil(environment["identifierForVendor"])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:root.path).isEmpty)
    }
    func testDeniedAndUndecidedPermissionsRemainDistinctWithoutPrompt() async throws {
        setup();let root=try folder();defer{try? FileManager.default.removeItem(at:root)}
        AVAudioSession.sharedInstance().recordPermission = .undetermined;AVCaptureDevice.status = .denied;CLLocationManager.status = .restricted;CBManager.authorization = .notDetermined
        let service=PhoneSupportDiagnostics(directory:root,ring:.init()),result=try fields(service.snapshot(glassesConnected:nil)),environment=try XCTUnwrap(result["environment"] as? [String:Any])
        XCTAssertEqual(environment["microphone"] as? String,"notDetermined");XCTAssertEqual(environment["camera"] as? String,"denied");XCTAssertEqual(environment["location"] as? String,"restricted");XCTAssertEqual(environment["bluetooth"] as? String,"notDetermined")
        XCTAssertTrue(environment["glassesConnected"] is NSNull)
    }
    func testAdapterEntrySnapshotDoesNotFollowNewEventsOrEnvironmentChanges() async throws {
        setup();let root=try folder();defer{try? FileManager.default.removeItem(at:root)}
        let ring=SupportRing(),service=PhoneSupportDiagnostics(directory:root,ring:ring);ring.record(.app,"event=1")
        let frozen=service.snapshot(glassesConnected:false);ring.record(.app,"event=2");UIDevice.current.systemVersion="27.0"
        let result=try fields(frozen);XCTAssertEqual((result["events"] as? [Any])?.count,1);XCTAssertEqual((result["environment"] as? [String:Any])?["osVersion"] as? String,"26.1")
    }
    func testStartRestoresCheckpointOnceAndFlushesOnlySanitizedEvents() async throws {
        setup();let root=try folder();defer{try? FileManager.default.removeItem(at:root)};let disk=SupportReportStore(directory:root)
        try await disk.checkpoint([.init(at:Int64(Date().timeIntervalSince1970*1_000),area:.search,values:["sources":2])])
        let ring=SupportRing(),service=PhoneSupportDiagnostics(directory:root,ring:ring);defer{service.stop()}
        service.start();service.start();try await wait{ring.snapshot().events.contains{$0.values["event"]==1}}
        XCTAssertEqual(ring.snapshot().events.filter{$0.values["event"]==1}.count,1);XCTAssertTrue(ring.snapshot().events.contains{$0.values["sources"]==2})
        ring.record(.conversation,"event=3 transcript=PRIVATE_SENTINEL")
        for _ in 0..<10 {await service.flush();try await Task.sleep(nanoseconds:2_000_000)}
        let bytes=try await disk.restore();XCTAssertFalse(String(decoding:try XCTUnwrap(bytes),as:UTF8.self).contains("PRIVATE_SENTINEL"))
        XCTAssertTrue(BugReportPolicy.decode(try XCTUnwrap(bytes),now:Int64(Date().timeIntervalSince1970*1_000)).contains{$0.values["event"]==3})
    }
    func testAdapterAttachmentIsFrozenAndReadbackMatchesDescription() async throws {
        setup();let root=try folder();defer{try? FileManager.default.removeItem(at:root)};let service=PhoneSupportDiagnostics(directory:root,ring:.init())
        let snapshot=service.snapshot(glassesConnected:false),first=try await service.attachment(snapshot,description:"first"),second=try await service.attachment(snapshot,description:"second")
        XCTAssertNotEqual(first.url,second.url);XCTAssertEqual(try Data(contentsOf:first.url),first.data)
        try await PhoneSupportDiagnostics.verifyExport(first.url,expected:first.data)
        XCTAssertEqual(ScopeProbe.count().0,1);XCTAssertEqual(ScopeProbe.count().1,1)
    }
    func testFailedExportReadbackReleasesSecurityScopeAndDoesNotClaimSaved() async throws {
        setup();let root=try folder();defer{try? FileManager.default.removeItem(at:root)};let url=root.appendingPathComponent("export.txt")
        try Data("wrong".utf8).write(to:url)
        do {try await PhoneSupportDiagnostics.verifyExport(url,expected:Data("expected".utf8));XCTFail("readback success")}catch{}
        XCTAssertEqual(ScopeProbe.count().0,1);XCTAssertEqual(ScopeProbe.count().1,1)
    }
    func testStopBeforeStartupCannotRestoreOrRecordIntoStoppedService() async throws {
        setup();let root=try folder();defer{try? FileManager.default.removeItem(at:root)};let ring=SupportRing(),service=PhoneSupportDiagnostics(directory:root,ring:ring)
        service.start();service.stop();try await Task.sleep(nanoseconds:30_000_000)
        XCTAssertTrue(ring.snapshot().events.isEmpty)
    }
}
