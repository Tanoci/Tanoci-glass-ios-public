import Foundation
import TanosiCore

struct ProtectedLiveFrame {
    let plan:LivePrivacyPlan
    let sourceReceivedAt:Double
    init(open:Bool,time:Double) {
        var policy=LiveFacePrivacyPolicy(mode:.allFaces)
        plan = open ? policy.update([],observedAt:time,now:time) : policy.plan(now:time)
        sourceReceivedAt=time
    }
}
@MainActor final class GlassesProtectedLiveSource {
    enum Event { case frame(ProtectedLiveFrame),blocked,failed(GlassesStreamFailure) }
    let receive:@MainActor(Event)->Void
    var waiter:CheckedContinuation<Void,Error>?
    var closeWaiter:CheckedContinuation<Bool,Never>?
    var closes=0,selections=0,starts=0,refreshes=0
    var confirmed=true,holdClose=false
    var closing:Task<Bool,Never>?
    init(receive:@escaping @MainActor(Event)->Void) { self.receive=receive }
    func start(device:UUID) async throws { starts+=1;try await withCheckedThrowingContinuation { waiter=$0 } }
    func ready() { let value=waiter;waiter=nil;value?.resume() }
    func fail() { receive(.failed(.lostStream));let value=waiter;waiter=nil;value?.resume(throwing:GlassesStreamFailure.lostStream) }
    func failStartup(_ error: Error) { let value=waiter;waiter=nil;value?.resume(throwing:error) }
    func select(_ mode:BroadcastPrivacy) { selections+=1;receive(.blocked) }
    func refreshPrivacy(){refreshes+=1;receive(.blocked)}
    func close() async -> Bool {
        if let closing {return await closing.value}
        closes+=1;let value=waiter;waiter=nil;value?.resume(throwing:CancellationError())
        let task=Task { [self] in
            if holdClose {return await withCheckedContinuation {closeWaiter=$0}}
            return confirmed
        };closing=task;return await task.value
    }
    func releaseClose() { let value=closeWaiter;closeWaiter=nil;value?.resume(returning:confirmed) }
}
@MainActor final class GlassesLiveAudio {
    enum Event { case pcm(LiveHFPPacket),failed(LiveHFPFailure) }
    var receive:(@MainActor(Event)->Void)?
    var waiter:CheckedContinuation<Void,Error>?
    var closes=0
    var holdClose=false
    var closeWaiter:CheckedContinuation<Void,Never>?
    var closing:Task<Void,Never>?
    init(activities:ActivityCoordinator) {}
    func start(receive:@escaping @MainActor(Event)->Void) async throws {
        self.receive=receive;try await withCheckedThrowingContinuation { waiter=$0 }
    }
    func pcm(_ time:Double) {
        var packetizer=LiveHFPPacketizer()
        let packet=try! packetizer.append(LiveCapturedPCM(data:Data(repeating:0,count:640),capturedAt:time),now:time)[0]
        receive?(.pcm(packet));let value=waiter;waiter=nil;value?.resume()
    }
    func fail(_ error:LiveHFPFailure) {receive?(.failed(error));let value=waiter;waiter=nil;value?.resume(throwing:error)}
    func close() async {
        if let closing {await closing.value;return}
        closes+=1;let value=waiter;waiter=nil;value?.resume(throwing:CancellationError())
        closing=Task {if self.holdClose {await withCheckedContinuation {self.closeWaiter=$0}}}
        await closing?.value
    }
    func releaseClose(){let value=closeWaiter;closeWaiter=nil;value?.resume()}
}
enum LivePublishFailure:Error,Equatable {
    case connection,overloaded,media,invalidTarget,rejected,stopped
    var retryable:Bool {self == .connection || self == .overloaded}
    var message:String {self == .rejected ? "서버가 연결을 거절했어요." : "송출 오류"}
}
@MainActor final class LiveRTMPSPublisher {
    enum Event { case accepted,bitrate(Int),failed(LivePublishFailure) }
    var receive:(@MainActor(Event)->Void)?
    var starts=0,closes=0,blocks=0,frames=0,packets=0
    var recovery:[Bool]=[]
    var autoAck=true,holdStart=false
    var holdClose=false
    var closeWaiter:CheckedContinuation<Void,Never>?
    var closing:Task<Void,Never>?
    var targetKey:String?
    var startError:LivePublishFailure?
    var waiter:CheckedContinuation<Void,Error>?
    func start(target:LivePublishTarget,receive:@escaping @MainActor(Event)->Void) async throws {
        starts+=1;self.receive=receive;targetKey=target.streamKey
        if let startError {throw startError}
        if holdStart { try await withCheckedThrowingContinuation { waiter=$0 } }
        if autoAck { receive(.accepted) }
    }
    func video(_ frame:ProtectedLiveFrame) { frames+=1 }
    func blockVideo() { blocks+=1 }
    func pcm(_ packet:LiveHFPPacket) { packets+=1 }
    func setAudioRecovery(_ enabled:Bool){recovery.append(enabled)}
    func close() async {
        if let closing {await closing.value;return}
        closes+=1;let value=waiter;waiter=nil;value?.resume(throwing:CancellationError())
        closing=Task {if self.holdClose {await withCheckedContinuation {self.closeWaiter=$0}}}
        await closing?.value
    }
    func releaseClose(){let value=closeWaiter;closeWaiter=nil;value?.resume()}
}
@MainActor final class LiveStreamSettings {
    static let shared=LiveStreamSettings()
    func resolve() throws -> LivePublishTarget { throw LiveStreamTargetFailure.missingKey }
}
