import Foundation
import XCTest
@testable import TanosiCore

private final class SupportTestClock: @unchecked Sendable {
    private let lock = NSLock(); private var value: Int64 = 1_000_000
    func now() -> Int64 {lock.lock();defer{lock.unlock()};return value}
    func set(_ next:Int64) {lock.lock();value=next;lock.unlock()}
}
final class SupportDiagnosticsTests: XCTestCase {
    private func environment() -> SupportEnvironment {.init(appVersion:"0.6.0",build:"12",osVersion:"26.0",deviceFamily:.phone,glassesConnected:true)}
    private func report(_ events:[SupportEvent] = []) -> BugReportSnapshot {.init(capturedAt:1_000_000,events:events,environment:environment())}
    private func json(_ data:Data) throws -> [String:Any] {try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])}
    func testDiagnosticsRejectsFreeTextSecretsAddressesIDsAndErrorMessages() throws {
        let values = BugReportPolicy.telemetry("question=SECRET_USER_TEXT token=sk-secret contact=01012345678 latitude=37.5 url=https://private.test error=secret_failure ok=true sources=3")
        XCTAssertEqual(values,["ok":1,"sources":3])
        let text = String(decoding:try report([.init(at:1_000_000,area:.search,values:values)]).render(description:"manual description"),as:UTF8.self)
        for secret in ["SECRET_USER_TEXT","sk-secret","01012345678","37.5","private.test","secret_failure"] {XCTAssertFalse(text.contains(secret))}
    }
    func testNumericMetadataClampsAndRejectsOverflowOrNonIntegers() {
        XCTAssertEqual(BugReportPolicy.telemetry("turn=-20 bytes=20000000 queue=9223372036854775808 count=1.5 elapsedMs=12"),["turn":-1,"bytes":10_000_000,"elapsedMs":12])
    }
    func testProviderDiagnosticRangesDoNotConfuseHTTPWithExecution() {
        XCTAssertEqual(BugReportPolicy.telemetry("brokerHttpStatus=403 providerHttpStatus=0 pplDiagnosticCode=7 pplStageCode=1"),["brokerHttpStatus":403,"providerHttpStatus":0,"pplDiagnosticCode":7,"pplStageCode":1])
        XCTAssertTrue(BugReportPolicy.telemetry("brokerHttpStatus=99 providerHttpStatus=600 pplDiagnosticCode=11 pplStageCode=-1").isEmpty)
    }
    func testOnlyExactBooleanLiteralsAreKept() {
        XCTAssertEqual(BugReportPolicy.telemetry("ok=true executed=false foreground=TRUE enabled=1 audioBlocked=false"),["ok":1,"executed":0,"audioBlocked":0])
    }
    func testKnownRoutesLanesToolsAndReasonsBecomeStableNumericCodes() {
        XCTAssertEqual(BugReportPolicy.telemetry("lane=partner route=GLASSES input=phone outputSelected=glasses tool=public_search reason=permission_denied"),["laneCode":2,"routeCode":2,"inputCode":1,"outputSelectedCode":2,"toolCode":1,"reasonCode":14])
        XCTAssertTrue(BugReportPolicy.telemetry("lane=private route=headset tool=upload reason=password").isEmpty)
    }
    func testMarkerDictionaryOrderMatchesAndroidRatherThanTextOrder() {
        XCTAssertEqual(BugReportPolicy.telemetry("completed sessionStop") ["markerCode"],3)
        XCTAssertNil(BugReportPolicy.telemetry("not_completed question=ready")["markerCode"])
        XCTAssertEqual(BugReportPolicy.telemetry("admission_retired") ["markerCode"],22)
    }
    func testDiagnosticInputBoundIsUTF16AndNeverParsesTail() {
        XCTAssertTrue(BugReportPolicy.telemetry(String(repeating:"😀",count:2_048)+" ok=true").isEmpty)
        XCTAssertEqual(BugReportPolicy.telemetry("ok=true "+String(repeating:"x",count:5_000)),["ok":1])
    }
    func testTamperedStoredKeysCannotEscapeAllowlist() throws {
        let input = Data(#"[{"at":1000000,"area":"SEARCH","values":{"password":1234,"ok":7,"reasonCode":99,"brokerHttpStatus":99,"sources":2}}]"#.utf8)
        let values = BugReportPolicy.decode(input,now:1_000_000)
        XCTAssertEqual(values.count,1);XCTAssertEqual(values[0].values,["sources":2])
    }
    func testStoredEventsRejectFutureExpiredCorruptAndOversizeData() throws {
        let events = [399_999,400_000,1_000_000,1_000_001].map {SupportEvent(at:Int64($0),area:.app,values:["event":1])}
        XCTAssertEqual(BugReportPolicy.decode(try BugReportPolicy.encode(events),now:1_000_000).map(\.at),[400_000,1_000_000])
        XCTAssertTrue(BugReportPolicy.decode(Data("bad".utf8),now:1_000_000).isEmpty)
        XCTAssertTrue(BugReportPolicy.decode(Data(repeating:32,count:262_145),now:1_000_000).isEmpty)
        XCTAssertFalse(BugReportPolicy.recent(0,now:Int64.min))
    }
    func testPersistedEventBytesAreBoundedAndKeepNewestBlock() throws {
        let fields = Dictionary(uniqueKeysWithValues:BugReportPolicy.numericKeys.map {($0,Int64(10_000_000))})
        let events = (0..<2_000).map {SupportEvent(at:Int64($0),area:.search,values:fields)}
        let data = try BugReportPolicy.encode(events), decoded = BugReportPolicy.decode(data,now:2_000)
        XCTAssertLessThanOrEqual(data.count,262_144);XCTAssertLessThanOrEqual(decoded.count,1_024);XCTAssertEqual(decoded.last?.at,1_999)
    }
    func testRingRetiresExpiredAndFutureEventsAfterClockChanges() {
        let clock = SupportTestClock(), ring = SupportRing(now:clock.now)
        ring.record(.app,"event=1");let revision = ring.snapshot().revision
        clock.set(1_600_001);XCTAssertTrue(ring.snapshot().events.isEmpty);XCTAssertGreaterThan(ring.snapshot().revision,revision)
        ring.record(.app,"event=2");clock.set(1_600_000);XCTAssertTrue(ring.snapshot().events.isEmpty)
    }
    func testRingBoundsConcurrentWritersAndRejectsEmptyMetadata() {
        let ring = SupportRing(now:{1_000_000})
        DispatchQueue.concurrentPerform(iterations:2_048) {ring.record(.audio,"count=\($0)")}
        ring.record(.app,"secret=not-retained")
        XCTAssertEqual(ring.snapshot().events.count,1_024);XCTAssertTrue(ring.snapshot().events.allSatisfy{$0.values.count == 1})
    }
    func testRestoreMergesEarlierCheckpointWithCurrentSessionAndTrims() throws {
        let ring = SupportRing(now:{1_000_000});ring.record(.app,"event=2")
        try ring.restore(BugReportPolicy.encode([.init(at:999_999,area:.app,values:["event":1])]))
        XCTAssertEqual(ring.snapshot().events.map{$0.values["event"]},[1,2])
    }
    func testReportFreezesEntryTimeEventsWithoutFollowingRingChanges() throws {
        let ring = SupportRing(now:{1_000_000});ring.record(.app,"event=1")
        let frozen = report(ring.snapshot().events);ring.record(.app,"event=2")
        let result = try json(frozen.render(description:"user"));XCTAssertEqual((result["events"] as? [Any])?.count,1)
        XCTAssertEqual(result["capturedAt"] as? Int,1_000_000);XCTAssertEqual(frozen.events.count,1)
    }
    func testDescriptionIsOnlyUserSuppliedTextAndBoundedTo1000UTF16() throws {
        let result = try json(report().render(description:String(repeating:"😀",count:600)))
        XCTAssertEqual((result["description"] as? String)?.utf16.count,1_000)
        XCTAssertTrue(result["previousCrash"] is NSNull);XCTAssertTrue((result["coverage"] as? String)?.contains("not captured") == true)
    }
    func testEnvironmentNeverAcceptsArbitraryDeviceNameOrBuildSecret() throws {
        let env = SupportEnvironment(appVersion:"token=secret",build:UUID().uuidString,osVersion:"26.1",deviceFamily:.phone,glassesConnected:nil)
        let result = try json(BugReportSnapshot(capturedAt:1_000_000,events:[],environment:env).render(description:""))
        let value = try XCTUnwrap(result["environment"] as? [String:Any])
        XCTAssertEqual(value["appVersion"] as? String,"unknown");XCTAssertEqual(value["build"] as? String,"unknown");XCTAssertEqual(value["osVersion"] as? String,"26.1")
        XCTAssertTrue(value["glassesConnected"] is NSNull);XCTAssertNil(value["deviceID"])
    }
}

final class SupportReportStoreTests:XCTestCase {
    func testReadbackNeverFollowsSymbolicReport() async throws {
        let root=try folder();defer{try? FileManager.default.removeItem(at:root)}
        let target=root.appendingPathComponent("private.txt"),link=root.appendingPathComponent("TANOCI-bug-dead.txt")
        try Data("private".utf8).write(to:target);try FileManager.default.createSymbolicLink(at:link,withDestinationURL:target)
        XCTAssertThrowsError(try SupportReportStore.verify(link,expected:Data("private".utf8)))
        try await SupportReportStore(directory:root).cleanup(now:Date().addingTimeInterval(700_000))
        XCTAssertEqual(try Data(contentsOf:target),Data("private".utf8));XCTAssertTrue(FileManager.default.fileExists(atPath:link.path))
    }
    func testCheckpointNeverOverwritesSymbolicRecentTarget() async throws {
        let root=try folder();defer{try? FileManager.default.removeItem(at:root)}
        let target=root.appendingPathComponent("private.txt"),link=root.appendingPathComponent("recent.json")
        try Data("private".utf8).write(to:target);try FileManager.default.createSymbolicLink(at:link,withDestinationURL:target)
        do {try await SupportReportStore(directory:root).checkpoint([]);XCTFail("followed recent symlink")} catch {}
        XCTAssertEqual(try Data(contentsOf:target),Data("private".utf8))
    }
    func testSymbolicReportDirectoryCannotReceiveNewAttachments() async throws {
        let root=try folder();defer{try? FileManager.default.removeItem(at:root)}
        let target=root.appendingPathComponent("private"),link=root.appendingPathComponent("reports")
        try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true);try FileManager.default.createSymbolicLink(at:link,withDestinationURL:target)
        do {_ = try await SupportReportStore(directory:link).create(report(),description:"private");XCTFail("followed root symlink")} catch {}
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:target.path).isEmpty)
    }
    private func folder() throws -> URL {let url=FileManager.default.temporaryDirectory.appendingPathComponent("support-test-"+UUID().uuidString);try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true);return url}
    private func report() -> BugReportSnapshot {.init(capturedAt:1_000_000,events:[],environment:.init(appVersion:"0.6.0",build:"1",osVersion:"26",deviceFamily:.phone,glassesConnected:false))}
    func testReportFileIsVerifiedAndEveryExportIsImmutable() async throws {
        let root=try folder();defer{try? FileManager.default.removeItem(at:root)};let store=SupportReportStore(directory:root),report=report()
        let first=try await store.create(report,description:"first"),second=try await store.create(report,description:"edited")
        XCTAssertNotEqual(first,second);try SupportReportStore.verify(first,expected:report.render(description:"first"));try SupportReportStore.verify(second,expected:report.render(description:"edited"))
        XCTAssertTrue(first.lastPathComponent.hasPrefix("TANOCI-bug-"));XCTAssertEqual(first.pathExtension,"txt")
    }
    func testReadbackRejectsTruncationTrailingBytesAndAlteredData() async throws {
        let root=try folder();defer{try? FileManager.default.removeItem(at:root)};let file=root.appendingPathComponent("export.txt"),expected=Data("actual report".utf8)
        for data in [Data("actual".utf8),expected+Data([0]),Data("edited report".utf8)] {try data.write(to:file);XCTAssertThrowsError(try SupportReportStore.verify(file,expected:expected))}
    }
    func testReadbackRejectsOversizedFileAndDirectory() async throws {
        let root=try folder();defer{try? FileManager.default.removeItem(at:root)};let file=root.appendingPathComponent("huge.txt")
        try Data(repeating:32,count:524_289).write(to:file);XCTAssertThrowsError(try SupportReportStore.verify(file,expected:Data()))
        XCTAssertThrowsError(try SupportReportStore.verify(root,expected:Data()))
    }
    func testRecentCheckpointRestoresOnlySanitizedMetadata() async throws {
        let root=try folder();defer{try? FileManager.default.removeItem(at:root)};let store=SupportReportStore(directory:root)
        try await store.checkpoint([.init(at:1_000_000,area:.app,values:["event":1,"secret":42])])
        let data=try await store.restore();let values=BugReportPolicy.decode(try XCTUnwrap(data),now:1_000_000)
        XCTAssertEqual(values.first?.values,["event":1]);XCTAssertFalse(String(decoding:try XCTUnwrap(data),as:UTF8.self).contains("secret"))
    }
    func testCleanupKeepsTenReportsAndNeverTraversesOtherFiles() async throws {
        let root=try folder();defer{try? FileManager.default.removeItem(at:root)};let store=SupportReportStore(directory:root),unrelated=root.appendingPathComponent("user.txt"),nested=root.appendingPathComponent("nested")
        try Data("keep".utf8).write(to:unrelated);try FileManager.default.createDirectory(at:nested,withIntermediateDirectories:true)
        let child=nested.appendingPathComponent("TANOCI-bug-dead.txt");try Data("keep".utf8).write(to:child)
        for _ in 0..<12 {_ = try await store.create(report(),description:"test")}
        let files=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).filter{$0.lastPathComponent.hasPrefix("TANOCI-bug-")}
        XCTAssertEqual(files.count,10);XCTAssertEqual(try Data(contentsOf:unrelated),Data("keep".utf8));XCTAssertTrue(FileManager.default.fileExists(atPath:child.path))
    }
    func testCleanupExpiresSevenDayReportButKeepsOtherUserText() async throws {
        let root=try folder();defer{try? FileManager.default.removeItem(at:root)};let store=SupportReportStore(directory:root)
        let file=try await store.create(report(),description:"test"),old=Date().addingTimeInterval(-604_801)
        try FileManager.default.setAttributes([.modificationDate:old],ofItemAtPath:file.path)
        try await store.cleanup();XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
    }
}
