import Foundation
public enum Backend:Equatable,Sendable{case gpu,cpu(threadCount:Int? = nil)}
public struct EngineConfig:Sendable {
    public let modelPath:String,backend:Backend,visionBackend:Backend?,audioBackend:Backend?,cacheDir:String?
    public init(modelPath:String,backend:Backend,visionBackend:Backend?=nil,audioBackend:Backend?=nil,cacheDir:String?=nil)throws{
        self.modelPath=modelPath;self.backend=backend;self.visionBackend=visionBackend;self.audioBackend=audioBackend;self.cacheDir=cacheDir
    }
}
public enum Content:Equatable,Sendable{case imageData(Data),text(String)}
public struct Message:Sendable {
    public let contents:[Content]
    public var toolCalls:[String]=[]
    public init(_ text:String){contents=[.text(text)]}
    public init(contents:[Content]){self.contents=contents}
    public var toString:String{contents.compactMap {if case .text(let text)=$0{return text};return nil}.joined(separator:" ")}
}
public struct ConversationConfig:Sendable {
    public let systemMessage:Message?,automaticToolCalling:Bool
    public init(systemMessage:Message?=nil,automaticToolCalling:Bool=true){self.systemMessage=systemMessage;self.automaticToolCalling=automaticToolCalling}
}
public final class GemmaMockState {
    public var configs:[EngineConfig]=[],conversations:[ConversationConfig]=[],messages:[Message]=[],paths:[String]=[]
    public var failGPU=false,failCPU=false,initialized=true,failGeneration=false,toolCall=false,holdInit=false,holdGeneration=false
    public var output="사진에 꽃이 보여요.",cancels=0
    fileprivate var initWaiter:CheckedContinuation<Void,Never>?,generationWaiter:CheckedContinuation<Void,Never>?
    public var initializing:Bool{initWaiter != nil}
    public var generating:Bool{generationWaiter != nil}
}
public enum GemmaMock {
    private static let lock=NSRecursiveLock()
    private static var state=GemmaMockState()
    @discardableResult public static func access<T>(_ body:(GemmaMockState)->T)->T{lock.lock();defer{lock.unlock()};return body(state)}
    public static func reset(){access{s in precondition(!s.initializing && !s.generating)};lock.lock();state=GemmaMockState();lock.unlock()}
    public static func finishInit(){let waiter=access{s in let w=s.initWaiter;s.initWaiter=nil;return w};waiter?.resume()}
    public static func finishGeneration(){let waiter=access{s in let w=s.generationWaiter;s.generationWaiter=nil;return w};waiter?.resume()}
}
private struct MockFailure:Error{}
public actor Engine {
    let config:EngineConfig
    private var ready=false
    public init(engineConfig:EngineConfig){config=engineConfig;GemmaMock.access {$0.configs.append(engineConfig)}}
    public func initialize() async throws {
        if GemmaMock.access({$0.holdInit}){await withCheckedContinuation{waiter in GemmaMock.access{$0.initWaiter=waiter}}}
        if GemmaMock.access({config.backend == .gpu ? $0.failGPU : $0.failCPU}){throw MockFailure()}
        ready=GemmaMock.access {$0.initialized}
    }
    public func isInitialized()->Bool{ready}
    public func createConversation(with config:ConversationConfig) throws ->Conversation{
        GemmaMock.access {$0.conversations.append(config)};return Conversation(engine:self,path:self.config.modelPath)
    }
}
public final class Conversation:Sendable {
    let engine:Engine,path:String
    init(engine:Engine,path:String){self.engine=engine;self.path=path}
    public func sendMessage(_ message:Message) async throws ->Message {
        GemmaMock.access {$0.messages.append(message);$0.paths.append(path)}
        if GemmaMock.access({$0.holdGeneration}){await withCheckedContinuation{waiter in GemmaMock.access{$0.generationWaiter=waiter}}}
        if GemmaMock.access({$0.failGeneration}){throw MockFailure()}
        return GemmaMock.access {s in var result=Message(s.output);if s.toolCall{result.toolCalls=["unexpected"]};return result}
    }
    public func cancel()throws{GemmaMock.access {$0.cancels+=1}}
}
