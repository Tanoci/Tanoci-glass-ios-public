import Foundation
public typealias AVAudioFrameCount = UInt32
public enum AVAudioCommonFormat { case pcmFormatInt16 }
public final class AVAudioFormat: Equatable {
    public let sampleRate: Double
    public let channelCount: UInt32
    public init?(commonFormat: AVAudioCommonFormat, sampleRate: Double, channels: UInt32, interleaved: Bool) { self.sampleRate=sampleRate;channelCount=channels }
    public static func == (a: AVAudioFormat,b: AVAudioFormat) -> Bool { a.sampleRate==b.sampleRate && a.channelCount==b.channelCount }
}
public final class AVAudioPCMBuffer {
    public let format: AVAudioFormat
    public let frameCapacity: UInt32
    public var frameLength: UInt32 = 0
    private let samples: UnsafeMutablePointer<Int16>
    private let channels: UnsafeMutablePointer<UnsafeMutablePointer<Int16>>
    public var int16ChannelData: UnsafePointer<UnsafeMutablePointer<Int16>>? { UnsafePointer(channels) }
    public init?(pcmFormat: AVAudioFormat, frameCapacity: UInt32) {
        format=pcmFormat;self.frameCapacity=frameCapacity
        samples = .allocate(capacity:Int(frameCapacity));samples.initialize(repeating:123,count:Int(frameCapacity))
        channels = .allocate(capacity:1);channels.initialize(to:samples)
    }
    deinit { samples.deallocate();channels.deallocate() }
}
public final class AVAudioTime {
    public let hostTime: UInt64
    public let isHostTimeValid: Bool
    public init(seconds:Double,valid:Bool=true) { hostTime=UInt64(seconds*1_000_000_000);isHostTimeValid=valid }
    public static func seconds(forHostTime time:UInt64)->Double { Double(time)/1_000_000_000 }
}
public enum AVAudioConverterInputStatus { case noDataNow,haveData }
public enum AVAudioConverterOutputStatus { case error,haveData }
public final class AVAudioConverter {
    public static var fail = false
    public let input:AVAudioFormat
    public let output:AVAudioFormat
    public init?(from:AVAudioFormat,to:AVAudioFormat) { input=from;output=to }
    public func convert(to buffer:AVAudioPCMBuffer,error:UnsafeMutablePointer<NSError?>?,withInputFrom block:(UInt32,UnsafeMutablePointer<AVAudioConverterInputStatus>)->AVAudioPCMBuffer?) -> AVAudioConverterOutputStatus {
        if Self.fail { return .error }
        var state=AVAudioConverterInputStatus.noDataNow
        guard let source=block(1024,&state) else { return .error }
        buffer.frameLength=UInt32(Double(source.frameLength)*output.sampleRate/input.sampleRate)
        return .haveData
    }
}
public final class AVAudioSessionPortDescription {
    public let uid:String
    public let portName:String
    public let portType:AVAudioSession.Port
    public init(_ uid:String,_ name:String,_ type:AVAudioSession.Port) { self.uid=uid;portName=name;portType=type }
}
public struct AVAudioSessionRouteDescription {
    public var inputs:[AVAudioSessionPortDescription]
    public var outputs:[AVAudioSessionPortDescription]
}
public final class AVAudioSession {
    public init() {}
    public enum RecordPermission { case granted,denied,undetermined }
    public enum Port { case bluetoothHFP,builtInMic,builtInSpeaker }
    public enum Category { case playAndRecord }
    public enum Mode { case `default` }
    public struct CategoryOptions:OptionSet { public let rawValue:Int; public init(rawValue:Int){self.rawValue=rawValue}; public static let allowBluetooth=Self(rawValue:1) }
    public struct SetActiveOptions:OptionSet { public let rawValue:Int;public init(rawValue:Int){self.rawValue=rawValue};public static let notifyOthersOnDeactivation=Self(rawValue:1) }
    public enum PortOverride { case none }
    public static let routeChangeNotification=Notification.Name("route")
    public static let interruptionNotification=Notification.Name("interrupt")
    public static let mediaServicesWereResetNotification=Notification.Name("reset")
    public static var shared=AVAudioSession()
    public static func sharedInstance()->AVAudioSession { shared }
    public var recordPermission=RecordPermission.granted
    public var permissionReply:((Bool)->Void)?
    public var availableInputs:[AVAudioSessionPortDescription]?=[AVAudioSessionPortDescription("input","M08E",.bluetoothHFP)]
    public var currentRoute=AVAudioSessionRouteDescription(inputs:[],outputs:[])
    public var active=false, activations=0, deactivations=0, refuseDeactivation=false
    public func requestRecordPermission(_ reply:@escaping (Bool)->Void) { permissionReply=reply }
    public func setCategory(_ value:Category,mode:Mode,options:CategoryOptions) throws {}
    public func setPreferredSampleRate(_ value:Double) throws {}
    public func setPreferredIOBufferDuration(_ value:Double) throws {}
    public func setActive(_ value:Bool,options:SetActiveOptions=[]) throws {
        if !value && refuseDeactivation { throw NSError(domain:"test",code:1) }
        active=value;if value { activations+=1 } else { deactivations+=1 }
    }
    public func setPreferredInput(_ value:AVAudioSessionPortDescription) throws {
        currentRoute=AVAudioSessionRouteDescription(inputs:[value],outputs:[AVAudioSessionPortDescription("output",value.portName,.bluetoothHFP)])
    }
    public func overrideOutputAudioPort(_ value:PortOverride) throws {}
}
public final class AVAudioInputNode {
    public var format=AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false)!
    public var callback:((AVAudioPCMBuffer,AVAudioTime)->Void)?
    public func outputFormat(forBus:Int)->AVAudioFormat { format }
    public func installTap(onBus:Int,bufferSize:UInt32,format:AVAudioFormat?,block:@escaping (AVAudioPCMBuffer,AVAudioTime)->Void) { callback=block }
    public func removeTap(onBus:Int) { callback=nil }
    public func emit(frames:UInt32=320,valid:Bool=true) {
        let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:frames)!;buffer.frameLength=frames
        callback?(buffer,AVAudioTime(seconds:ProcessInfo.processInfo.systemUptime-Double(frames)/format.sampleRate,valid:valid))
    }
}
public final class AVAudioEngine:NSObject {
    public static var latest:AVAudioEngine?
    public let inputNode=AVAudioInputNode()
    public var isRunning=false
    public override init() { super.init();Self.latest=self }
    public func prepare() {}
    public func start() throws { isRunning=true }
    public func stop() { isRunning=false }
}
extension Notification.Name { public static let AVAudioEngineConfigurationChange=Self("engineChange") }
