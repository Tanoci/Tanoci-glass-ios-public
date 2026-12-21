import Foundation
public class BGTask {
    public var expirationHandler: (() -> Void)?, completions: [Bool]=[]
    public init(){}
    public func setTaskCompleted(success: Bool){completions.append(success)}
}
public final class BGProcessingTask: BGTask {}
public final class BGProcessingTaskRequest {
    public let identifier: String
    public var requiresNetworkConnectivity=false,requiresExternalPower=true,earliestBeginDate:Date?
    public init(identifier:String){self.identifier=identifier}
}
@MainActor public final class BGTaskScheduler {
    public static let shared=BGTaskScheduler()
    public var handlers: [String:(BGTask)->Void]=[:],requests:[BGProcessingTaskRequest]=[]
    public var registrations=0,submits=0,failRegister=false,failSubmit=false,holdPending=false
    public var pendingWaiter: CheckedContinuation<Void,Never>?
    public func register(forTaskWithIdentifier id:String,using:DispatchQueue?,launchHandler:@escaping (BGTask)->Void)->Bool {
        registrations += 1;if failRegister{return false};handlers[id]=launchHandler;return true
    }
    public func pendingTaskRequests() async -> [BGProcessingTaskRequest] {
        let result=requests
        if holdPending {await withCheckedContinuation{pendingWaiter=$0}}
        return result
    }
    public func submit(_ request:BGProcessingTaskRequest)throws {
        submits += 1;if failSubmit {throw NSError(domain:"fixture",code:1)}
        requests.removeAll{$0.identifier==request.identifier};requests.append(request)
    }
    public func launch(_ id:String,_ task:BGTask){requests.removeAll{$0.identifier==id};handlers[id]?(task)}
    public func release(){holdPending=false;pendingWaiter?.resume();pendingWaiter=nil}
    public func reset(){handlers=[:];requests=[];registrations=0;submits=0;failRegister=false;failSubmit=false;holdPending=false;pendingWaiter=nil}
}
