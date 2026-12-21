import Foundation
import XCTest
import TanosiCore
import CRPSmartGlasses
@testable import StoredMediaDriverHarness

@MainActor final class StoredMediaDriverTests: XCTestCase {
    func testWakePhysicalReconnectClearsQuarantineButKeepsOldCallbackRetired() async throws {
        let (d,root,target)=try await fixture();defer{close(d,root)};let id=UUID();var values:[Bool]=[]
        try d.readVoiceWake(target:target,request:id){if let v=try? $0.get(){values.append(v)}};let old=sdk.wakeHandler;d.cancelVoiceWake(request:id)
        sdk.currentCRPDiscovery?.remotePeripheral.state = .disconnected;sdk.delegate?.didState(.disconnected)
        try await until{d.controlSnapshot().target == nil}
        sdk.currentCRPDiscovery?.remotePeripheral.state = .connected;sdk.delegate?.didState(.connected)
        // Peripheral.state changes before the delegated MainActor event. Await
        // its new connection generation, not merely the raw connected property.
        try await until{d.controlSnapshot().target != nil && d.controlSnapshot().target != target};let next=try XCTUnwrap(d.controlSnapshot().target);XCTAssertNotEqual(next,target)
        try d.readVoiceWake(target:next,request:UUID()){if let v=try? $0.get(){values.append(v)}}
        old?(.init(type:.TypeOn));for _ in 0..<30 {await Task.yield()};XCTAssertTrue(values.isEmpty)
        sdk.wakeHandler?(.init(type:.TypeOff));try await until{values.count==1};XCTAssertEqual(values,[false])
    }
    func testWakeDriverRequiresCapabilityReadBeforeOptionalWrite() async throws {
        let (d,root,target)=try await fixture();defer{close(d,root)}
        XCTAssertThrowsError(try d.writeVoiceWake(target:target,enabled:true))
        var actual:Bool?;try d.readVoiceWake(target:target,request:UUID()){actual=try? $0.get()}
        XCTAssertTrue(sdk.wakeWrites.isEmpty);sdk.wakeHandler?(.init(type:.TypeOff));try await until{actual != nil}
        XCTAssertEqual(actual,false);try d.writeVoiceWake(target:target,enabled:true);XCTAssertEqual(sdk.wakeWrites,[.TypeOn])
        XCTAssertTrue(d.conversationCaptureAvailable)
    }
    func testWakeDriverMapsOnAndOffWithoutStartingCaptureOrMedia() async throws {
        let (d,root,target)=try await fixture();defer{close(d,root)};var values:[Bool]=[]
        try d.readVoiceWake(target:target,request:UUID()){if let value=try? $0.get(){values.append(value)}}
        sdk.wakeHandler?(.init(type:.TypeOn));try await until{values.count==1}
        try d.writeVoiceWake(target:target,enabled:false);XCTAssertEqual(sdk.wakeWrites,[.TypeOff])
        try d.readVoiceWake(target:target,request:UUID()){if let value=try? $0.get(){values.append(value)}}
        sdk.wakeHandler?(.init(type:.TypeOff));try await until{values.count==2};XCTAssertEqual(values,[true,false])
        XCTAssertTrue(sdk.photos.isEmpty);XCTAssertTrue(sdk.videos.isEmpty);XCTAssertEqual(sdk.fileEnters,0);XCTAssertEqual(sdk.liveEnters,0)
    }
    func testWakeUnansweredCallbackSlotCannotBeReplacedOrReusedAfterCancellation() async throws {
        let (d,root,target)=try await fixture();defer{close(d,root)};let id=UUID();var completions=0
        try d.readVoiceWake(target:target,request:id){_ in completions+=1};let late=sdk.wakeHandler
        XCTAssertThrowsError(try d.readVoiceWake(target:target,request:UUID()){_ in})
        d.cancelVoiceWake(request:UUID());XCTAssertThrowsError(try d.writeVoiceWake(target:target,enabled:false))
        d.cancelVoiceWake(request:id);late?(.init(type:.TypeOn));for _ in 0..<30 {await Task.yield()}
        XCTAssertEqual(completions,0);XCTAssertThrowsError(try d.readVoiceWake(target:target,request:UUID()){_ in}){XCTAssertEqual($0 as? GlassesVoiceWakeFailure,.reconnectRequired)}
        XCTAssertThrowsError(try d.writeVoiceWake(target:target,enabled:false));XCTAssertTrue(sdk.wakeWrites.isEmpty)
    }
    func testWakeLateDuplicateReadCannotCompleteFollowingQuery() async throws {
        let (d,root,target)=try await fixture();defer{close(d,root)};var values:[Bool]=[]
        try d.readVoiceWake(target:target,request:UUID()){if let value=try? $0.get(){values.append(value)}};let old=sdk.wakeHandler
        old?(.init(type:.TypeOn));try await until{values.count==1}
        try d.readVoiceWake(target:target,request:UUID()){if let value=try? $0.get(){values.append(value)}}
        old?(.init(type:.TypeOff));for _ in 0..<30 {await Task.yield()};XCTAssertEqual(values,[true])
        sdk.wakeHandler?(.init(type:.TypeOff));try await until{values.count==2}
    }
    func testWakeUnknownRawStateDoesNotPermitWrite() async throws {
        let (d,root,target)=try await fixture();defer{close(d,root)};var failure:GlassesVoiceWakeFailure?
        try d.readVoiceWake(target:target,request:UUID()){if case .failure(let value)=$0 {failure=value}}
        sdk.wakeHandler?(.init(type:.unknown));try await until{failure != nil};XCTAssertEqual(failure,.read)
        XCTAssertThrowsError(try d.writeVoiceWake(target:target,enabled:true));XCTAssertTrue(sdk.wakeWrites.isEmpty)
    }
    func testWakeSuspendRejectsOldTargetAndDelayedSDKCallback() async throws {
        let (d,root,target)=try await fixture();defer{close(d,root)};var results:[Result<Bool,GlassesVoiceWakeFailure>]=[]
        try d.readVoiceWake(target:target,request:UUID()){results.append($0)};let late=sdk.wakeHandler;d.suspend()
        late?(.init(type:.TypeOn));for _ in 0..<30 {await Task.yield()};XCTAssertEqual(results.count,1)
        if case .failure(let error)=results[0] {XCTAssertEqual(error,.disconnected)}else{XCTFail("Unverified success")}
        XCTAssertThrowsError(try d.writeVoiceWake(target:target,enabled:false));XCTAssertFalse(d.isVoiceWakeTargetCurrent(target))
    }
    func testActualWakeControllerProbesWritesAndVerifiesThroughVendorDriver() async throws {
        let (d,root,target)=try await fixture();defer{close(d,root)};var scheduled:[(UInt64,@MainActor()->Void)]=[]
        let c=GlassesVoiceWakeController(port:d,load:{_ in false},save:{_,_ in},schedule:{scheduled.append(($0,$1))})
        c.setTarget(target);XCTAssertTrue(sdk.wakeWrites.isEmpty);sdk.wakeHandler?(.init(type:.TypeOn))
        try await until{sdk.wakeWrites.count==1};XCTAssertEqual(sdk.wakeWrites,[.TypeOff]);XCTAssertNil(c.state.actual)
        try XCTUnwrap(scheduled.first{$0.0==500}).1();sdk.wakeHandler?(.init(type:.TypeOff))
        try await until{!c.state.busy};XCTAssertEqual(c.state.actual,false);XCTAssertNil(c.state.error)
    }
    func testActualWakeSilentProbeTimesOutWithoutChangingFirmwareAndRetryQuarantines() async throws {
        let (d,root,target)=try await fixture();defer{close(d,root)};var scheduled:[@MainActor()->Void]=[]
        let c=GlassesVoiceWakeController(port:d,load:{_ in false},save:{_,_ in},schedule:{_,action in scheduled.append(action)})
        c.setTarget(target);let late=sdk.wakeHandler;try XCTUnwrap(scheduled.first)();XCTAssertFalse(c.state.busy)
        XCTAssertNil(c.state.actual);XCTAssertTrue(sdk.wakeWrites.isEmpty);c.restore()
        XCTAssertEqual(c.state.error,GlassesVoiceWakeFailure.reconnectRequired.message)
        late?(.init(type:.TypeOn));for _ in 0..<30 {await Task.yield()};XCTAssertNil(c.state.actual);XCTAssertTrue(sdk.wakeWrites.isEmpty)
    }
    private var sdk: CRPSmartGlassesSDK { .sharedInstance }
    private func until(_ check: () -> Bool) async throws {
        for _ in 0..<20_000 { if check() { return }; await Task.yield() }
        XCTFail("mock callback did not arrive"); throw VoiceFailure.timeout
    }
    private func fixture() async throws -> (VendorGlassesDriver, URL, GlassesControlTarget) {
        sdk.reset()
        sdk.wakeHandler=nil;sdk.wakeWrites=[]
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let driver = VendorGlassesDriver(scratchDocuments: root)
        driver.activate { _ in }
        try await until { driver.controlSnapshot().target != nil }
        XCTAssertTrue(driver.conversationCaptureAvailable)
        return (driver, root, driver.controlSnapshot().target!)
    }
    private func close(_ driver: VendorGlassesDriver, _ root: URL) { driver.suspend(); try? FileManager.default.removeItem(at: root) }
    private func start(_ driver: VendorGlassesDriver, _ target: GlassesControlTarget) async throws {
        let reads = sdk.statusReads
        let work = Task { try await driver.storedControl(target: target, action: .startRecording, settings: .init()) }
        try await until { sdk.statusReads > reads }; sdk.sendStatus()
        try await until { sdk.configHandler != nil }; sdk.answerConfig()
        let result = try await work.value; XCTAssertEqual(result, .requested)
        XCTAssertFalse(driver.conversationCaptureAvailable)
    }
    func testDriverNormalPhotoSendsOnlyNormalModeAndKeepsMediaReservation() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let work = Task { try await d.storedControl(target: target, action: .photo, settings: .init()) }
        try await until { sdk.statusReads > 0 }; XCTAssertTrue(sdk.photos.isEmpty); sdk.sendStatus()
        let result = try await work.value; XCTAssertEqual(result, .requested)
        XCTAssertEqual(sdk.photos.count, 1); XCTAssertEqual(sdk.photos[0].mode, .modeNormal); XCTAssertTrue(sdk.photos[0].param.isEmpty)
        XCTAssertTrue(sdk.videos.isEmpty); XCTAssertEqual(sdk.fileEnters, 0); XCTAssertEqual(sdk.liveEnters, 0)
        let duplicate = try await d.storedControl(target: target, action: .photo, settings: .init())
        XCTAssertEqual(duplicate, .busy)
        XCTAssertFalse(d.conversationCaptureAvailable)
        XCTAssertThrowsError(try d.openCapture(receive: { _ in }))
        XCTAssertThrowsError(try d.openFileLink(device: target.device, owner: UUID(), ssid: "12345678", password: "12345678", receive: { _ in }))
        XCTAssertThrowsError(try d.openLiveLink(device: target.device, owner: UUID(), ssid: "12345678", password: "12345678", receive: { _ in }))
        XCTAssertThrowsError(try d.mediaSettings(device: target.device, request: UUID(), desired: nil, complete: { _ in }))
    }
    func testDriverVideoStartWritesAndReadsExactSavedSettingsBeforeStart() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let work = Task { try await d.storedControl(target: target, action: .startRecording, settings: .init(seconds: 180, fps: 24)) }
        try await until { sdk.statusReads > 0 }; sdk.sendStatus()
        try await until { sdk.configHandler != nil }
        XCTAssertEqual(sdk.configs.last?.fps, 24); XCTAssertEqual(sdk.configs.last?.maxDuration, 180); XCTAssertTrue(sdk.videos.isEmpty)
        sdk.delegate?.receiveActionResult(actionResult: .init(0)); for _ in 0..<10 { await Task.yield() }; XCTAssertTrue(sdk.videos.isEmpty)
        sdk.answerConfig(fps: 24, seconds: 180)
        let result = try await work.value; XCTAssertEqual(result, .requested)
        XCTAssertFalse(d.conversationCaptureAvailable)
        XCTAssertEqual(sdk.videos.count, 1); XCTAssertEqual(sdk.videos[0].action, .startRecord)
        XCTAssertEqual(sdk.videos[0].config.fps, 24); XCTAssertEqual(sdk.videos[0].config.maxDuration, 180)
    }
    func testDriverMismatchedReadbackCannotStartRecording() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let work = Task { try await d.storedControl(target: target, action: .startRecording, settings: .init(seconds: 60, fps: 24)) }
        try await until { sdk.statusReads > 0 }; sdk.sendStatus(); try await until { sdk.configHandler != nil }; sdk.answerConfig()
        let result = try await work.value; XCTAssertEqual(result, .settingsUnavailable); XCTAssertTrue(sdk.videos.isEmpty)
    }
    func testDriverExplicitStopUsesSDKZeroConfigAndRetiresOnIdleObservation() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        try await start(d, target)
        let result = try await d.storedControl(target: target, action: .stopRecording, settings: .init())
        XCTAssertEqual(result, .requested); XCTAssertEqual(sdk.videos.count, 2)
        XCTAssertEqual(sdk.videos[1].action, .stopRecord); XCTAssertEqual(sdk.videos[1].config.fps, 0); XCTAssertEqual(sdk.videos[1].config.maxDuration, 0)
        sdk.sendStatus(); for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(d.conversationCaptureAvailable)
        let owner = try d.openCapture(receive: { _ in }); XCTAssertFalse(d.conversationCaptureAvailable)
        d.closeCapture(owner: owner, stopObserved: true); XCTAssertTrue(d.conversationCaptureAvailable)
    }
    func testDriverPrivacyLockBlocksPhotoAndStartButAllowsExplicitStop() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        d.setCameraPrivacyLocked(true)
        for action in [GlassesControlAction.photo, .startRecording] {
            let result = try await d.storedControl(target: target, action: action, settings: .init()); XCTAssertEqual(result, .privacyLocked)
        }
        XCTAssertTrue(sdk.photos.isEmpty); XCTAssertTrue(sdk.configs.isEmpty)
        let result = try await d.storedControl(target: target, action: .stopRecording, settings: .init()); XCTAssertEqual(result, .requested)
        XCTAssertEqual(sdk.videos.first?.action, .stopRecord)
    }
    func testDriverPrivacyLockDuringConfigCannotStartFromLateCallback() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let work = Task { try await d.storedControl(target: target, action: .startRecording, settings: .init()) }
        try await until { sdk.statusReads > 0 }; sdk.sendStatus(); try await until { sdk.configHandler != nil }
        d.setCameraPrivacyLocked(true); sdk.answerConfig()
        let result = try await work.value; XCTAssertNotEqual(result, .requested)
        for _ in 0..<50 { await Task.yield() }; XCTAssertTrue(sdk.videos.isEmpty)
    }
    func testDriverPrivacyLockStopsOnlyItsOwnedRecording() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        try await start(d, target); d.setCameraPrivacyLocked(true)
        XCTAssertEqual(sdk.videos.count, 2); XCTAssertEqual(sdk.videos.last?.action, .stopRecord)
        d.setCameraPrivacyLocked(true); XCTAssertEqual(sdk.videos.count, 2)
    }
    func testDriverStaleConnectionTokenCannotIssueCommands() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let stale = GlassesControlTarget(device: target.device, connection: UUID())
        let result = try await d.storedControl(target: stale, action: .photo, settings: .init())
        XCTAssertEqual(result, .disconnected); XCTAssertEqual(sdk.statusReads, 0); XCTAssertTrue(sdk.photos.isEmpty)
    }
    func testDriverSuspendInvalidatesSamePeripheralConfirmation() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        d.suspend(); d.activate { _ in }; try await until { d.controlSnapshot().target != nil }
        XCTAssertEqual(d.controlSnapshot().target?.device, target.device); XCTAssertNotEqual(d.controlSnapshot().target, target)
        let result = try await d.storedControl(target: target, action: .photo, settings: .init()); XCTAssertEqual(result, .disconnected)
    }
    func testDriverCancelledConfigurationDoesNotStartAndBlocksCallbackSlotReuse() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let work = Task { try await d.storedControl(target: target, action: .startRecording, settings: .init()) }
        try await until { sdk.statusReads > 0 }; sdk.sendStatus(); try await until { sdk.configHandler != nil }
        work.cancel(); do { _ = try await work.value; XCTFail() } catch is CancellationError {}
        sdk.answerConfig(); for _ in 0..<50 { await Task.yield() }; XCTAssertTrue(sdk.videos.isEmpty)
        let retry = try await d.storedControl(target: target, action: .photo, settings: .init()); XCTAssertEqual(retry, .busy)
        XCTAssertThrowsError(try d.mediaSettings(device: target.device, request: UUID(), desired: nil, complete: { _ in }))
    }
    func testDriverQueuedConfigurationCannotStartAfterImmediateTaskCancellation() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let work = Task { try await d.storedControl(target: target, action: .startRecording, settings: .init()) }
        try await until { sdk.statusReads > 0 }; sdk.sendStatus(); try await until { sdk.configHandler != nil }
        // Queue the config callback first, then cancel without yielding the actor.
        sdk.answerConfig(); work.cancel()
        do { _ = try await work.value; XCTFail() } catch is CancellationError {}
        for _ in 0..<50 { await Task.yield() }; XCTAssertTrue(sdk.videos.isEmpty)
    }
    func testDriverExplicitStopCancelsUnfinishedStartAndDropsLateConfiguration() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let start = Task { try await d.storedControl(target: target, action: .startRecording, settings: .init()) }
        try await until { sdk.statusReads > 0 }; sdk.sendStatus(); try await until { sdk.configHandler != nil }
        let stop = try await d.storedControl(target: target, action: .stopRecording, settings: .init())
        XCTAssertEqual(stop, .requested); let old = try await start.value; XCTAssertEqual(old, .outcomeUnknown)
        sdk.answerConfig(); for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(sdk.videos.count, 1); XCTAssertEqual(sdk.videos.first?.action, .stopRecord)
    }
    func testDriverExistingTranslationOwnerBlocksStoredPhoto() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let owner = try d.openCapture(receive: { _ in })
        let result = try await d.storedControl(target: target, action: .photo, settings: .init())
        XCTAssertEqual(result, .busy); XCTAssertTrue(sdk.photos.isEmpty); d.closeCapture(owner: owner, stopObserved: true)
    }
    func testDriverBusyFirmwareRejectsPhotoBeforeCommand() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let work = Task { try await d.storedControl(target: target, action: .photo, settings: .init()) }
        try await until { sdk.statusReads > 0 }; sdk.sendStatus(otherBusy: true)
        let result = try await work.value; XCTAssertEqual(result, .busy); XCTAssertTrue(sdk.photos.isEmpty)
    }
    func testDriverSnapshotUsesObservedStatusAndDisconnectDropsIt() async throws {
        let (d, root, _) = try await fixture(); defer { close(d, root) }
        XCTAssertNil(d.controlSnapshot().recording)
        sdk.sendStatus(recording: true); try await until { d.controlSnapshot().recording == true }
        sdk.currentCRPDiscovery?.remotePeripheral.state = .disconnected; sdk.delegate?.didState(.disconnected)
        try await until { d.controlSnapshot().target == nil }; XCTAssertNil(d.controlSnapshot().recording); XCTAssertNil(d.controlSnapshot().batteryPercent)
    }
    func testDriverPhotoIdleAfterSettleReleasesOtherSDKOwners() async throws {
        let (d, root, target) = try await fixture(); defer { close(d, root) }
        let work = Task { try await d.storedControl(target: target, action: .photo, settings: .init()) }
        try await until { sdk.statusReads > 0 }; sdk.sendStatus(); _ = try await work.value
        sdk.sendStatus(); for _ in 0..<50 { await Task.yield() }
        XCTAssertFalse(d.conversationCaptureAvailable)
        XCTAssertThrowsError(try d.openCapture(receive: { _ in }))
        try await Task.sleep(nanoseconds: 2_100_000_000); sdk.sendStatus(); for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(d.conversationCaptureAvailable)
        let owner = try d.openCapture(receive: { _ in }); XCTAssertFalse(d.conversationCaptureAvailable)
        d.closeCapture(owner: owner, stopObserved: true); XCTAssertTrue(d.conversationCaptureAvailable)
        XCTAssertEqual(sdk.photos.count, 1)
    }
    private func visual(_ driver: VendorGlassesDriver, _ target: GlassesControlTarget) async throws -> Task<Data,Error> {
        let reads = sdk.statusReads, count = sdk.photos.count
        let work = Task { try await driver.visualPhoto(target:target) }
        try await until { sdk.statusReads > reads }; sdk.sendStatus()
        try await until { sdk.photos.count > count }; return work
    }
    private func photoFailure(_ task: Task<Data,Error>, _ expected: GlassesVisualPhotoFailure) async {
        do { _ = try await task.value; XCTFail("photo unexpectedly returned") } catch { XCTAssertEqual(error as? GlassesVisualPhotoFailure,expected) }
    }
    func testVisualDriverUsesAIPhotoAndRetiresOnLaterIdle() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let work = try await visual(d,target), image = Data([0xff,0xd8,0xff,0xd9])
        XCTAssertEqual(sdk.photos.last?.mode,.modeAirecognition); XCTAssertTrue(sdk.photos.last!.param.isEmpty)
        sdk.delegate?.receiveAirecognitionImageData(data:image); let result = try await work.value; XCTAssertEqual(result,image)
        XCTAssertFalse(d.conversationCaptureAvailable)
        XCTAssertThrowsError(try d.openCapture(receive:{_ in}))
        try await Task.sleep(nanoseconds:2_100_000_000); sdk.sendStatus(); for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(d.conversationCaptureAvailable)
        let owner = try d.openCapture(receive:{_ in}); XCTAssertFalse(d.conversationCaptureAvailable)
        d.closeCapture(owner:owner,stopObserved:true); XCTAssertTrue(d.conversationCaptureAvailable)
        XCTAssertEqual(sdk.photos.count,1); XCTAssertEqual(sdk.fileEnters,0); XCTAssertEqual(sdk.liveEnters,0)
    }
    func testVisualDriverRejectsBusyFirmwareBeforeCapture() async throws {
        for recording in [true,false] {
            let (d,root,target) = try await fixture(); defer { close(d,root) }
            let work = Task { try await d.visualPhoto(target:target) }
            try await until { sdk.statusReads > 0 }; sdk.sendStatus(recording:recording,otherBusy:!recording)
            await photoFailure(work,.busy); XCTAssertTrue(sdk.photos.isEmpty)
        }
    }
    func testVisualDriverWrongTargetAndPrivacyLockPerformNoIO() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let wrong = GlassesControlTarget(device:target.device,connection:UUID())
        await photoFailure(Task { try await d.visualPhoto(target:wrong) },.disconnected)
        d.setCameraPrivacyLocked(true); await photoFailure(Task { try await d.visualPhoto(target:target) },.privacyLocked)
        XCTAssertEqual(sdk.statusReads,0); XCTAssertTrue(sdk.photos.isEmpty)
    }
    func testVisualDriverCancellationBeforeStatusPreventsPhotoAndAllowsLaterRequest() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let work = Task { try await d.visualPhoto(target:target) }
        try await until { sdk.statusReads > 0 }; sdk.sendStatus(); work.cancel()
        do { _ = try await work.value; XCTFail("cancelled capture returned") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        XCTAssertTrue(sdk.photos.isEmpty)
        let next = try await visual(d,target); sdk.delegate?.receiveAirecognitionImageData(data:Data([1,2,3,4])); _ = try await next.value
        XCTAssertEqual(sdk.photos.count,1)
    }
    func testVisualDriverCancellationAfterCommandQuarantinesAndIgnoresLateImage() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let work = try await visual(d,target); work.cancel()
        do { _ = try await work.value; XCTFail("cancelled image returned") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        sdk.delegate?.receiveAirecognitionImageData(data:Data([1,2,3,4])); sdk.sendStatus()
        await photoFailure(Task { try await d.visualPhoto(target:target) },.reconnectRequired)
        let stored = try await d.storedControl(target:target,action:.photo,settings:.init()); XCTAssertEqual(stored,.busy)
        XCTAssertThrowsError(try d.openFileLink(device:target.device,owner:UUID(),ssid:"12345678",password:"12345678",receive:{_ in}))
        XCTAssertEqual(sdk.photos.count,1)
    }
    func testVisualDriverQueuedImageCannotBeatSynchronousCancellation() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let work = try await visual(d,target)
        sdk.delegate?.receiveAirecognitionImageData(data:Data([1,2,3,4])); work.cancel()
        do { _ = try await work.value; XCTFail("queued image returned after cancellation") } catch is CancellationError {} catch { XCTFail("wrong cancellation") }
        await photoFailure(Task { try await d.visualPhoto(target:target) },.reconnectRequired)
    }
    func testVisualDriverPrivacyLockCancelsPendingImageAndCannotResurrectIt() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let work = try await visual(d,target); d.setCameraPrivacyLocked(true)
        sdk.delegate?.receiveAirecognitionImageData(data:Data([1,2,3,4])); await photoFailure(work,.privacyLocked)
        d.setCameraPrivacyLocked(false); await photoFailure(Task { try await d.visualPhoto(target:target) },.reconnectRequired)
        XCTAssertEqual(sdk.photos.count,1)
    }
    func testVisualDriverDisconnectInvalidatesPendingAndOldQueuedImage() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let work = try await visual(d,target)
        sdk.currentCRPDiscovery?.remotePeripheral.state = .disconnected; sdk.delegate?.didState(.disconnected)
        sdk.delegate?.receiveAirecognitionImageData(data:Data([1,2,3,4])); await photoFailure(work,.disconnected)
        XCTAssertNil(d.controlSnapshot().target)
        sdk.currentCRPDiscovery?.remotePeripheral.state = .connected; sdk.delegate?.didState(.connected)
        try await until { d.controlSnapshot().target != nil }; let fresh = d.controlSnapshot().target!
        XCTAssertNotEqual(fresh.connection,target.connection)
        let next = try await visual(d,fresh); sdk.delegate?.receiveAirecognitionImageData(data:Data([5,6,7,8]))
        let value = try await next.value; XCTAssertEqual(value,Data([5,6,7,8]))
    }
    func testVisualDriverMalformedImageFailsAndKeepsReservationUntilIdle() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let work = try await visual(d,target); sdk.delegate?.receiveAirecognitionImageData(data:Data())
        await photoFailure(work,.invalidImage)
        XCTAssertFalse(d.conversationCaptureAvailable)
        XCTAssertThrowsError(try d.openCapture(receive:{_ in}))
        try await Task.sleep(nanoseconds:2_100_000_000); sdk.sendStatus(); for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(d.conversationCaptureAvailable)
        let owner = try d.openCapture(receive:{_ in}); XCTAssertFalse(d.conversationCaptureAvailable)
        d.closeCapture(owner:owner,stopObserved:true); XCTAssertTrue(d.conversationCaptureAvailable)
    }
    func testVisualDriverExistingTranslationOrStoredOwnerBlocksAIPhoto() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let owner = try d.openCapture(receive:{_ in})
        await photoFailure(Task { try await d.visualPhoto(target:target) },.busy); d.closeCapture(owner:owner,stopObserved:true)
        let stored = Task { try await d.storedControl(target:target,action:.photo,settings:.init()) }
        try await until { sdk.statusReads > 0 }; sdk.sendStatus(); _ = try await stored.value
        await photoFailure(Task { try await d.visualPhoto(target:target) },.busy)
        XCTAssertEqual(sdk.photos.count,1); XCTAssertEqual(sdk.photos.first?.mode,.modeNormal)
    }
    func testVisualDriverSecondRequestCannotReplaceFirst() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let first = try await visual(d,target)
        await photoFailure(Task { try await d.visualPhoto(target:target) },.busy)
        sdk.delegate?.receiveAirecognitionImageData(data:Data([1,2,3,4])); _ = try await first.value
        await photoFailure(Task { try await d.visualPhoto(target:target) },.busy); XCTAssertEqual(sdk.photos.count,1)
    }
    func testVisualDriverUnsolicitedImageIsNotCachedForNextRequest() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        sdk.delegate?.receiveAirecognitionImageData(data:Data([1,2,3,4]))
        let work = try await visual(d,target); sdk.delegate?.receiveAirecognitionImageData(data:Data([5,6,7,8]))
        let result = try await work.value; XCTAssertEqual(result,Data([5,6,7,8]))
    }
    func testVisualDriverResumeWithoutPhysicalDisconnectDoesNotClearQuarantine() async throws {
        let (d,root,target) = try await fixture(); defer { close(d,root) }
        let work = try await visual(d,target), oldDelegate = sdk.delegate
        d.suspend(); await photoFailure(work,.disconnected); d.activate {_ in}
        try await until { d.controlSnapshot().target != nil }
        oldDelegate?.receiveAirecognitionImageData(data:Data([1,2,3,4]))
        await photoFailure(Task { try await d.visualPhoto(target:d.controlSnapshot().target!) },.reconnectRequired)
        XCTAssertEqual(sdk.photos.count,1)
    }
    func testVisualRelayCopiesBorrowedBytesAndAcceptsOnlyOnePayload() async throws {
        let relay = VendorVisualPhotoRelay(), id = UUID(), lifetime = UUID(); var values: [Data] = []
        relay.arm(owner:id,lifetime:lifetime) { owner,data,_,_ in XCTAssertEqual(owner,id); if let data { values.append(data) } }
        let bytes = UnsafeMutableRawPointer.allocate(byteCount:4,alignment:1); defer { bytes.deallocate() }
        bytes.initializeMemory(as:UInt8.self,repeating:7,count:4)
        let borrowed = Data(bytesNoCopy:bytes,count:4,deallocator:.none)
        relay.push(borrowed,lifetime:lifetime); for index in 0..<4 { bytes.assumingMemoryBound(to:UInt8.self)[index] = 0 }
        relay.push(Data([1,2,3,4]),lifetime:lifetime); try await until { values.count == 1 }
        XCTAssertEqual(values,[Data(repeating:7,count:4)])
    }
    func testVisualRelayDeliversHardwarePhotoOnceAndPrefersRequestedCapture() async throws {
        let relay = VendorVisualPhotoRelay(), lifetime = UUID(), observer = UUID(), request = UUID()
        var hardwarePhotos: [Data] = [], requestedPhotos: [Data] = []
        relay.observe(owner:observer,lifetime:lifetime) { _,data,_,_ in if let data { hardwarePhotos.append(data) } }
        relay.push(Data([1,2,3,4]),lifetime:lifetime)
        try await until { hardwarePhotos.count == 1 }
        relay.observe(owner:observer,lifetime:lifetime) { _,data,_,_ in if let data { hardwarePhotos.append(data) } }
        relay.arm(owner:request,lifetime:lifetime) { _,data,_,_ in if let data { requestedPhotos.append(data) } }
        relay.push(Data([5,6,7,8]),lifetime:lifetime)
        try await until { requestedPhotos.count == 1 }
        XCTAssertEqual(hardwarePhotos,[Data([1,2,3,4])])
        XCTAssertEqual(requestedPhotos,[Data([5,6,7,8])])
    }
func testVisualRelayRejectsWrongLifetimeAndStaleCancellation() async throws {
        let relay = VendorVisualPhotoRelay(), old = UUID(), current = UUID(), lifetime = UUID(); var count = 0
        relay.arm(owner:current,lifetime:lifetime) { id,_,_,_ in XCTAssertEqual(id,current); count += 1 }
        relay.disarm(owner:old); relay.push(Data([1,2,3,4]),lifetime:UUID())
        for _ in 0..<10 { await Task.yield() }; XCTAssertEqual(count,0)
        relay.push(Data([1,2,3,4]),lifetime:lifetime); try await until { count == 1 }
    }
func testCameraPhotoCountEdgeReportsOnlyNewStoredPhotos() {
var edge = CameraPhotoCountEdge()
XCTAssertFalse(edge.addedPhoto(4))
XCTAssertFalse(edge.addedPhoto(4))
XCTAssertTrue(edge.addedPhoto(5))
XCTAssertFalse(edge.addedPhoto(5))
XCTAssertFalse(edge.addedPhoto(3))
XCTAssertTrue(edge.addedPhoto(4))
 }
func testPhysicalShutterStatusStartsPhotoTransferWithoutAFileCountCallback() async throws {
    let (driver, root, target) = try await fixture(); defer { close(driver, root) }
    var events: [GlassesCameraEvent] = []
    let observer = try XCTUnwrap(driver.observeVisualPhotos(target: target) { events.append($0) })
    sdk.sendStatus(takingPhoto: false)
    try await until { sdk.statusReads > 0 }
    sdk.sendStatus(takingPhoto: true)
    try await until { events.count == 1 }
    sdk.sendStatus(takingPhoto: true)
    XCTAssertEqual(events.count, 1)
    try await Task.sleep(for: .seconds(5.1))
    XCTAssertEqual(events.count, 2)
    driver.stopObservingVisualPhotos(observer)
}
 func testVisualRelayOversizePayloadIsNotCopiedButReportsInvalidCount() async throws {
        let relay = VendorVisualPhotoRelay(), id = UUID(), lifetime = UUID(); var observed: Int?
        relay.arm(owner:id,lifetime:lifetime) { _,data,count,_ in XCTAssertNil(data); observed = count }
        relay.push(Data(repeating:0,count:12_000_001),lifetime:lifetime)
        try await until { observed != nil }; XCTAssertEqual(observed,12_000_001)
    }
}
