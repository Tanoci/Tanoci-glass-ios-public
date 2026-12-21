import XCTest
@testable import TanosiCore

@MainActor private final class WakePort:GlassesVoiceWakePort {
    var current=GlassesControlTarget(device:UUID(),connection:UUID())
    var reads:[(UUID,@MainActor(Result<Bool,GlassesVoiceWakeFailure>)->Void)]=[]
    var writes:[Bool]=[],cancelled:[UUID]=[]
    var readFailure:GlassesVoiceWakeFailure?,writeFailure:GlassesVoiceWakeFailure?
    func isVoiceWakeTargetCurrent(_ target:GlassesControlTarget)->Bool {current==target}
    func readVoiceWake(target:GlassesControlTarget,request:UUID,complete:@escaping @MainActor(Result<Bool,GlassesVoiceWakeFailure>)->Void)throws {
        if let readFailure {throw readFailure};reads.append((request,complete))
    }
    func writeVoiceWake(target:GlassesControlTarget,enabled:Bool)throws {if let writeFailure {throw writeFailure};writes.append(enabled)}
    func cancelVoiceWake(request:UUID){cancelled.append(request)}
    func answer(_ value:Bool,_ index:Int?=nil){reads[index ?? (reads.count-1)].1(.success(value))}
}
@MainActor private final class WakeRig {
    let port=WakePort()
    var saved:[UUID:Bool]=[:],failLoad=false,failSave=false
    var clock:UInt64=0,scheduled:[(UInt64,@MainActor()->Void)]=[]
    lazy var controller=GlassesVoiceWakeController(port:port,load:{[unowned self] in if failLoad {throw GlassesVoiceWakeFailure.read};return saved[$0] ?? false},
        save:{[unowned self] in if failSave {throw GlassesVoiceWakeFailure.write};saved[$0]=$1},
        schedule:{[unowned self] delay,action in scheduled.append((clock+delay,action))})
    func start(){controller.setTarget(port.current)}
    func advance(_ milliseconds:UInt64){clock+=milliseconds;while let index=scheduled.indices.filter({scheduled[$0].0<=clock}).min(by:{scheduled[$0].0<scheduled[$1].0}){let action=scheduled.remove(at:index).1;action()}}
}
@MainActor final class GlassesVoiceWakeTests:XCTestCase {
    func testDefaultOffReadsBeforeAnyWrite() async {
        let r=WakeRig();r.start();XCTAssertFalse(r.controller.state.desired);XCTAssertTrue(r.controller.state.busy)
        XCTAssertEqual(r.port.reads.count,1);XCTAssertTrue(r.port.writes.isEmpty);r.port.answer(false)
        XCTAssertEqual(r.controller.state.actual,false);XCTAssertFalse(r.controller.state.busy);XCTAssertNil(r.controller.state.error)
    }
    func testUnsupportedSilentProbeNeverWritesAndTimesOutUnknown() async {
        let r=WakeRig();r.start();r.advance(7999);XCTAssertTrue(r.controller.state.busy);r.advance(1)
        XCTAssertFalse(r.controller.state.busy);XCTAssertNil(r.controller.state.actual);XCTAssertNotNil(r.controller.state.error)
        XCTAssertTrue(r.port.writes.isEmpty);XCTAssertEqual(r.port.cancelled,[r.port.reads[0].0])
        r.port.answer(true);XCTAssertNil(r.controller.state.actual)
    }
    func testMismatchWritesOnceAndVerifiesAfter500Milliseconds() async {
        let r=WakeRig();r.start();r.port.answer(true);XCTAssertEqual(r.port.writes,[false]);XCTAssertNil(r.controller.state.actual)
        r.advance(499);XCTAssertEqual(r.port.reads.count,1);r.advance(1);XCTAssertEqual(r.port.reads.count,2)
        r.port.answer(false);XCTAssertEqual(r.controller.state.actual,false);XCTAssertNil(r.controller.state.error)
    }
    func testThreeMismatchedReadbacksReportActualWithoutExtraWrites() async {
        let r=WakeRig();r.start();r.port.answer(true)
        for _ in 0..<3 {r.advance(500);r.port.answer(true)}
        XCTAssertEqual(r.port.reads.count,4);XCTAssertEqual(r.port.writes,[false]);XCTAssertEqual(r.controller.state.actual,true)
        XCTAssertFalse(r.controller.state.busy);XCTAssertNotNil(r.controller.state.error);r.advance(8000);XCTAssertEqual(r.controller.state.actual,true)
    }
    func testDuplicateProbeAndVerifyCallbacksCannotWriteOrFinishTwice() async {
        let r=WakeRig();r.start();r.port.answer(true,0);r.port.answer(true,0);XCTAssertEqual(r.port.writes,[false])
        r.advance(500);r.port.answer(true,0);XCTAssertTrue(r.controller.state.busy)
        r.port.answer(false,1);r.port.answer(true,1);XCTAssertEqual(r.controller.state.actual,false)
    }
    func testFailedOffStillPersistsIntentForReconnection() async {
        let r=WakeRig();r.saved[r.port.current.device]=true;r.start();r.port.answer(true)
        r.controller.apply(false);XCTAssertEqual(r.saved[r.port.current.device],false)
        r.port.writeFailure = .write;r.port.answer(true);XCTAssertNotNil(r.controller.state.error)
        r.controller.setTarget(nil);r.port.writeFailure=nil;r.port.current = .init(device:r.port.current.device,connection:UUID());r.start()
        XCTAssertFalse(r.controller.state.desired);r.port.answer(true);XCTAssertEqual(r.port.writes,[false])
    }
    func testLoadFailureDoesNotProbeOrChangeHardware() async {
        let r=WakeRig();r.failLoad=true;r.start();XCTAssertNotNil(r.controller.state.error);XCTAssertTrue(r.port.reads.isEmpty);XCTAssertTrue(r.port.writes.isEmpty)
    }
    func testSaveFailurePreservesVerifiedStateAndDoesNotProbe() async {
        let r=WakeRig();r.start();r.port.answer(false);r.failSave=true;r.controller.apply(true)
        XCTAssertFalse(r.controller.state.desired);XCTAssertEqual(r.controller.state.actual,false);XCTAssertEqual(r.port.reads.count,1);XCTAssertTrue(r.port.writes.isEmpty)
    }
    func testReadErrorAndWriteErrorAreNotReportedAsSuccess() async {
        let r=WakeRig();r.port.readFailure = .reconnectRequired;r.start();XCTAssertEqual(r.controller.state.error,GlassesVoiceWakeFailure.reconnectRequired.message)
        r.port.readFailure=nil;r.controller.restore();r.port.writeFailure = .write;r.port.answer(true)
        XCTAssertEqual(r.controller.state.error,GlassesVoiceWakeFailure.write.message);XCTAssertNil(r.controller.state.actual)
    }
    func testBusyApplyDoesNotPersistOrReplaceOwner() async {
        let r=WakeRig();r.start();r.controller.apply(true);r.controller.restore();XCTAssertTrue(r.saved.isEmpty);XCTAssertEqual(r.port.reads.count,1)
    }
    func testDisconnectCancelsPendingAndRetiresScheduledVerification() async {
        let r=WakeRig();r.start();let first=r.port.reads[0].0;r.controller.setTarget(nil)
        XCTAssertEqual(r.port.cancelled,[first]);r.port.answer(true);r.advance(8000)
        XCTAssertEqual(r.controller.state,GlassesVoiceWakeState());XCTAssertTrue(r.port.writes.isEmpty)
    }
    func testNewConnectionIgnoresOldReadAndOldDeadline() async {
        let r=WakeRig();r.start();r.advance(7000);let old=r.port.reads[0].1
        r.port.current = .init(device:r.port.current.device,connection:UUID());r.start();old(.success(true));r.advance(1000)
        XCTAssertTrue(r.controller.state.busy);XCTAssertTrue(r.port.writes.isEmpty);r.port.answer(false);XCTAssertNil(r.controller.state.error)
    }
    func testDevicePreferencesAreIndependent() async {
        let r=WakeRig();r.saved[r.port.current.device]=true;r.start();r.port.answer(true)
        r.port.current = .init(device:UUID(),connection:UUID());r.start();XCTAssertFalse(r.controller.state.desired)
    }
    func testReentrantUIResetAtBusyPublicationPreventsSDKCall() async {
        let r=WakeRig();r.controller.onChange={if r.controller.state.busy {r.controller.setTarget(nil)}};r.start()
        XCTAssertTrue(r.port.reads.isEmpty);XCTAssertNil(r.controller.target)
    }
    func testDelayedVerificationAfterResetDoesNotReadReplacementTarget() async {
        let r=WakeRig();r.start();r.port.answer(true);r.controller.setTarget(nil);r.advance(500)
        XCTAssertEqual(r.port.reads.count,1);XCTAssertEqual(r.controller.state,GlassesVoiceWakeState())
    }
    func testSameTargetRefreshDoesNotRepeatedlyProbeOrRestore() async {
        let r=WakeRig();r.start();r.port.answer(false);r.start();XCTAssertEqual(r.port.reads.count,1)
    }
}
