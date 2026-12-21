import XCTest
@testable import TanosiCore

@MainActor final class MainConversationCaptureTests: XCTestCase {
    @MainActor private final class Selection {
        var states: [MainConversationInputLink], pauses = 0
        init(_ states: [MainConversationInputLink]) { self.states = states }
        func read() -> MainConversationInputLink { states[min(pauses,states.count-1)] }
        func pause() { pauses += 1 }
        func select() async throws -> MainConversationInputLink {
            try await MainConversationInputSelection.select(read:{self.read()},pause:{ await self.pause() })
        }
    }
    @MainActor private final class SelectionGate {
        var held: CheckedContinuation<Void,Never>?
        func wait() async { await withCheckedContinuation { held = $0 } }
    }
    private final class Port: GlassesCapturePort {
        var callback: (@MainActor (GlassesCaptureEvent)->Void)?
        var commands: [GlassesCaptureCommand] = [], closes: [Bool] = []
        func openCapture(receive: @escaping @MainActor (GlassesCaptureEvent)->Void) throws -> UUID { callback=receive;return UUID() }
        func sendCapture(_ command: GlassesCaptureCommand,owner: UUID) throws { commands.append(command) }
        func closeCapture(owner: UUID,stopObserved: Bool) { closes.append(stopObserved) }
    }
    private final class Capture: TranslationGlassesInput {
        var initial = [Data([1,0])], starts = 0, stops = 0
        var holdStart = false, holdStop = false, releaseStartOnStop = true, throwStart = false
        var startWaiter: CheckedContinuation<Void,Never>?, stopWaiter: CheckedContinuation<Void,Never>?
        var receive: (@MainActor (Data)->Void)?, fail: (@MainActor (VoiceFailure)->Void)?
        func start(onPCM: @escaping @MainActor (Data)->Void,onFailure: @escaping @MainActor (VoiceFailure)->Void) async throws {
            starts += 1; receive = onPCM; fail = onFailure
            for data in initial { onPCM(data) }
            if holdStart { await withCheckedContinuation { startWaiter = $0 } }
            if throwStart { throw VoiceFailure.audioUnavailable }
        }
        func stop() async {
            stops += 1
            if holdStop { await withCheckedContinuation { stopWaiter = $0 } }
            if releaseStartOnStop { endStart() }
        }
        func endStart() { let waiter = startWaiter; startWaiter = nil; waiter?.resume() }
        func endStop() { let waiter = stopWaiter; stopWaiter = nil; waiter?.resume() }
    }
    @MainActor private final class Rig {
        let id = UUID(), activities = ActivityCoordinator()
        var linked: UUID?, captures: [Capture] = [], frames: [Data] = [], errors: [VoiceFailure] = []
        var configure: ((Capture)->Void)?
        lazy var input = MainConversationGlassesInput(activities:activities,currentTarget:{[unowned self] in linked},makeCapture:{[unowned self] in
            let capture = Capture(); configure?(capture); captures.append(capture); return capture
        })
        init() { linked = id }
        func start() async throws { try await input.start(target:id,onPCM:{[unowned self] in frames.append($0)},onFailure:{[unowned self] in errors.append($0)}) }
        func mediaAvailable() throws { let lease = try activities.acquire(.camera,resources:[.glassesMedia]); activities.release(lease) }
    }
    private func wait(_ ready: ()->Bool) async {
        for _ in 0..<2000 { if ready() {return};await Task.yield() };XCTFail("Missing checkpoint")
    }
    func testInputInitiallyPhoneDoesNotWaitOrInspectLaterGlasses() async throws {
        let selection = Selection([.phone,.glasses(UUID())]);let result = try await selection.select()
        XCTAssertEqual(result,.phone);XCTAssertEqual(selection.pauses,0)
    }
    func testInputInitiallyConnectedUsesExactGlassesImmediately() async throws {
        let id=UUID(),selection=Selection([.glasses(id),.phone]);let result=try await selection.select()
        XCTAssertEqual(result,.glasses(id));XCTAssertEqual(selection.pauses,0)
    }
    func testInputPendingConnectionWaitsUntilExactDeviceReady() async throws {
        let id=UUID(),selection=Selection([.connecting,.connecting,.glasses(id)])
        let result=try await selection.select();XCTAssertEqual(result,.glasses(id));XCTAssertEqual(selection.pauses,2)
    }
    func testInputConnectionFailureNeverFallsBackToPhone() async {
        let selection=Selection([.connecting,.phone])
        do {_ = try await selection.select();XCTFail("No phone fallback")} catch {XCTAssertEqual(error as? MainConversationInputFailure,.glassesNotReady)}
        XCTAssertEqual(selection.pauses,1)
    }
    func testInputPendingWaitHasThirtyPollLimit() async {
        let selection=Selection([.connecting])
        do {_ = try await selection.select();XCTFail("Expected deadline")} catch {XCTAssertEqual(error as? MainConversationInputFailure,.glassesNotReady)}
        XCTAssertEqual(selection.pauses,30)
    }
    func testInputSelectionCancellationDoesNotAcceptNewlyConnectedDevice() async {
        let gate=SelectionGate();var reads=0
        let selection=Task {try await MainConversationInputSelection.select(read:{reads += 1;return .connecting},pause:{await gate.wait()})}
        await wait{gate.held != nil};selection.cancel();gate.held?.resume();gate.held=nil
        do {_ = try await selection.value;XCTFail("Expected cancellation")} catch {XCTAssertTrue(error is CancellationError)}
        XCTAssertEqual(reads,1)
    }
    func testInputOwnerWaitsForStartAndFlushesBoundedInitialPCMOnlyAfterReady() async throws {
        let rig=Rig();rig.configure={$0.holdStart=true}
        let opening=Task {try await rig.start()};await wait{rig.captures.first?.startWaiter != nil}
        XCTAssertEqual(rig.input.phase,.starting);XCTAssertTrue(rig.input.ownsMedia);XCTAssertTrue(rig.frames.isEmpty)
        rig.captures[0].endStart();try await opening.value
        XCTAssertEqual(rig.input.phase,.active);XCTAssertEqual(rig.frames,[Data([1,0])])
        await rig.input.stop();try rig.mediaAvailable()
    }
    func testInputOwnerRejectsStartWithoutPCMReceipt() async {
        let rig=Rig();rig.configure={$0.initial=[]}
        do {try await rig.start();XCTFail("No frame proof")} catch {}
        XCTAssertEqual(rig.input.phase,.closed);XCTAssertEqual(rig.captures[0].stops,1);XCTAssertTrue(rig.frames.isEmpty)
    }
    func testInputOwnerDoesNotStealExistingMediaLease() async throws {
        let rig=Rig(),other=try rig.activities.acquire(.gallery,resources:[.glassesMedia])
        do {try await rig.start();XCTFail("Busy")} catch {XCTAssertEqual(error as? VoiceFailure,.busy)}
        XCTAssertTrue(rig.captures.isEmpty);XCTAssertTrue(rig.activities.owns(other))
        rig.activities.release(other);try await rig.start();await rig.input.stop()
    }
    func testSuppressedInputIsDroppedAndNeverReplayed() async throws {
        let rig=Rig();rig.input.suppress(true);try await rig.start()
        rig.captures[0].receive?(Data([2,0]));XCTAssertTrue(rig.frames.isEmpty)
        rig.input.suppress(false);XCTAssertTrue(rig.frames.isEmpty)
        rig.captures[0].receive?(Data([3,0]));XCTAssertEqual(rig.frames,[Data([3,0])]);await rig.input.stop()
    }
    func testSuspendRetainsMediaUntilTransportStopAndThenAllowsToolOwnership() async throws {
        let rig=Rig();try await rig.start();let capture=rig.captures[0];capture.holdStop=true
        let pause=Task {await rig.input.suspend()};await wait{capture.stopWaiter != nil}
        XCTAssertEqual(rig.input.phase,.suspending);XCTAssertThrowsError(try rig.mediaAvailable())
        capture.receive?(Data([8,0]));XCTAssertEqual(rig.frames.count,1)
        capture.endStop();await pause.value;XCTAssertEqual(rig.input.phase,.suspended);try rig.mediaAvailable()
        await rig.input.stop()
    }
    func testResumeUsesFreshCaptureAndIgnoresOldPCMAndFailure() async throws {
        let rig=Rig();try await rig.start();let old=rig.captures[0]
        await rig.input.suspend();try await rig.input.resume();XCTAssertEqual(rig.captures.count,2)
        old.receive?(Data([8,0]));old.fail?(.network)
        XCTAssertEqual(rig.frames,[Data([1,0]),Data([1,0])]);XCTAssertTrue(rig.errors.isEmpty);XCTAssertEqual(rig.input.phase,.active)
        await rig.input.stop()
    }
    func testStoppingSuspendedOwnerPreventsLaterResume() async throws {
        let rig=Rig();try await rig.start();await rig.input.suspend();await rig.input.stop()
        do {try await rig.input.resume();XCTFail("Closed")} catch {XCTAssertEqual(error as? VoiceFailure,.busy)}
        XCTAssertEqual(rig.captures.count,1);XCTAssertNil(rig.input.target)
    }
    func testCancelledStopCallerStillWaitsForTransportBarrier() async throws {
        let rig=Rig();try await rig.start();rig.captures[0].holdStop=true;var closed=false
        let stopping=Task {await rig.input.stop();closed=true};await wait{rig.captures[0].stopWaiter != nil};stopping.cancel()
        for _ in 0..<50 {await Task.yield()}
        XCTAssertFalse(closed);XCTAssertTrue(rig.input.ownsMedia)
        rig.captures[0].endStop();await stopping.value;XCTAssertTrue(closed);try rig.mediaAvailable()
    }
    func testStopAlsoWaitsForUncooperativeStartToUnwind() async throws {
        let rig=Rig();rig.configure={$0.holdStart=true;$0.releaseStartOnStop=false}
        let opening=Task {try await rig.start()};await wait{rig.captures.first?.startWaiter != nil}
        let stopping=Task {await rig.input.stop()};await wait{rig.captures[0].stops==1}
        XCTAssertTrue(rig.input.ownsMedia);XCTAssertEqual(rig.input.phase,.closing)
        rig.captures[0].endStart();await stopping.value
        do {try await opening.value;XCTFail("Stopped")} catch {}
        XCTAssertTrue(rig.frames.isEmpty);try rig.mediaAvailable()
    }
    func testLinkChangeSealsInputAndReportsFailureOnce() async throws {
        let rig=Rig();try await rig.start();rig.linked=UUID()
        rig.captures[0].receive?(Data([4,0]));rig.captures[0].fail?(.network)
        await rig.input.stop();XCTAssertEqual(rig.errors,[.interrupted]);XCTAssertEqual(rig.frames.count,1)
    }
    func testMalformedPCMClosesOwnerWithoutDeliveringInvalidData() async throws {
        for invalid in [Data(),Data([1]),Data(repeating:0,count:3202)] {
            let rig=Rig();try await rig.start();rig.captures[0].receive?(invalid);await rig.input.stop()
            XCTAssertEqual(rig.errors,[.audioUnavailable]);XCTAssertEqual(rig.frames.count,1)
        }
    }
    func testPCMBeforeStartCompletionHasByteBudget() async {
        let rig=Rig();rig.configure={$0.initial=Array(repeating:Data(repeating:0,count:3200),count:11)}
        do {try await rig.start();XCTFail("Overflow")} catch {}
        XCTAssertEqual(rig.errors,[.overloaded]);XCTAssertTrue(rig.frames.isEmpty);XCTAssertEqual(rig.input.phase,.closed)
    }
    func testCancellingStartActivelyStopsCaptureAndRetainsLeaseUntilItReturns() async {
        let rig=Rig();rig.configure={$0.holdStart=true;$0.holdStop=true}
        let opening=Task {try await rig.start()};await wait{rig.captures.first?.startWaiter != nil};opening.cancel()
        await wait{rig.captures[0].stopWaiter != nil};XCTAssertTrue(rig.input.ownsMedia)
        rig.captures[0].endStop()
        do {try await opening.value;XCTFail("Cancelled")} catch {XCTAssertTrue(error is CancellationError)}
        XCTAssertEqual(rig.input.phase,.closed);XCTAssertTrue(rig.frames.isEmpty)
    }
    func testSuspendingDuringStartDoesNotClosePausedOwner() async throws {
        let rig=Rig();rig.configure={$0.holdStart=true}
        let opening=Task {try await rig.start()};await wait{rig.captures.first?.startWaiter != nil}
        await rig.input.suspend();do {try await opening.value;XCTFail("Suspended startup")} catch {}
        XCTAssertEqual(rig.input.phase,.suspended);rig.configure=nil
        try await rig.input.resume();XCTAssertEqual(rig.input.phase,.active);await rig.input.stop()
    }
    func testResumeRefusesDifferentConnectedDeviceWithoutNewCapture() async throws {
        let rig=Rig();try await rig.start();await rig.input.suspend();rig.linked=UUID()
        do {try await rig.input.resume();XCTFail("Must not follow new device")} catch {XCTAssertEqual(error as? VoiceFailure,.interrupted)}
        XCTAssertEqual(rig.input.phase,.closed);XCTAssertEqual(rig.captures.count,1)
    }
    func testConcurrentSuspendAndStopShareCaptureBarrierAndCloseWins() async throws {
        let rig=Rig();try await rig.start();rig.captures[0].holdStop=true
        let pause=Task {await rig.input.suspend()};await wait{rig.captures[0].stopWaiter != nil}
        let close=Task {await rig.input.stop()};await wait{rig.input.phase == .closing}
        XCTAssertEqual(rig.captures[0].stops,1);rig.captures[0].endStop();await pause.value;await close.value
        XCTAssertEqual(rig.input.phase,.closed);XCTAssertEqual(rig.captures[0].stops,1)
    }
    func testRealDNSCaptureConnectsReadyPCMAndToolSuspensionStopReceipt() async throws {
        let port=Port(),activities=ActivityCoordinator(),id=UUID();var now:Int64=0,frames:[Data]=[]
        let capture=GlassesTranslationCapture(port:port,clock:{now})
        let input=MainConversationGlassesInput(activities:activities,currentTarget:{id},makeCapture:{capture})
        let start=Task {try await input.start(target:id,onPCM:{frames.append($0)},onFailure:{_ in XCTFail("Unexpected failure")})}
        await wait{port.commands == [.stop]};XCTAssertTrue(frames.isEmpty)
        port.callback?(.state(5));now=300;capture.advance();XCTAssertEqual(port.commands,[.stop,.start])
        port.callback?(.state(3));port.callback?(.pcm(index:0,data:Data([5,0])));try await start.value
        XCTAssertEqual(frames,[Data([5,0])]);XCTAssertTrue(input.ownsMedia)
        let pause=Task {await input.suspend()};await wait{port.commands == [.stop,.start,.stop]}
        XCTAssertTrue(input.ownsMedia);port.callback?(.state(5));now=600;capture.advance();await pause.value
        XCTAssertEqual(port.closes,[true]);XCTAssertEqual(input.phase,.suspended)
        let toolLease=try activities.acquire(.camera,resources:[.glassesMedia]);activities.release(toolLease)
        port.callback?(.pcm(index:1,data:Data([6,0])));XCTAssertEqual(frames.count,1);await input.stop()
    }
}
