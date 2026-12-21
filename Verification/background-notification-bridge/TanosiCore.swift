import Foundation
public enum WalkingControlAction:String {case stop,toggleMute,repeatInstruction}
public enum WalkingPhase {case running,arriving,idle}
@MainActor public final class WalkingGuidanceSession {
    public let id=UUID();public var phase=WalkingPhase.running;public var controls:[String]=[]
    public init(){}
    public func handleControl(_ value:String,sessionID:UUID){if sessionID==id{controls.append(value);if value=="stop"{phase = .idle}}}
}
