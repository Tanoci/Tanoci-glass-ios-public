import Foundation

// Deliberate framework double. It never records, renders or identifies hardware.
public enum MockAudioError: Error { case failed }
public typealias AVAudioFrameCount = UInt32
public struct AVAudioTime { public init() {} }
public enum AVAudioCommonFormat { case pcmFormatInt16 }
public final class AVAudioFormat: Equatable {
    public let sampleRate: Double, channelCount: UInt32
    public init?(commonFormat: AVAudioCommonFormat, sampleRate: Double, channels: UInt32, interleaved: Bool) {
        self.sampleRate = sampleRate; channelCount = channels
    }
    public init?(standardFormatWithSampleRate rate: Double,channels: UInt32) {sampleRate=rate;channelCount=channels}
    public static func == (l: AVAudioFormat,r: AVAudioFormat) -> Bool { l.sampleRate == r.sampleRate && l.channelCount == r.channelCount }
}
public struct AudioBuffer { public var mData: UnsafeMutableRawPointer? = nil }
public struct AudioBufferList { public var mBuffers = AudioBuffer() }
public final class AVAudioPCMBuffer {
    public var frameLength: AVAudioFrameCount = 0
    public let format: AVAudioFormat
    private let storage = UnsafeMutablePointer<AudioBufferList>.allocate(capacity:1)
    public var fixturePCM: Data = Data()
    private var pcmStorage: UnsafeMutableRawPointer?
    public func setPCM(_ data: Data) {
        pcmStorage?.deallocate(); pcmStorage = .allocate(byteCount:max(1,data.count),alignment:2)
        data.withUnsafeBytes { if let base = $0.baseAddress { pcmStorage?.copyMemory(from:base,byteCount:data.count) } }
        storage.pointee.mBuffers.mData = pcmStorage; frameLength = UInt32(data.count/2)
    }
    private let samples: UnsafeMutablePointer<Float>
    private let channel: UnsafeMutablePointer<UnsafeMutablePointer<Float>>
    public var floatChannelData: UnsafePointer<UnsafeMutablePointer<Float>>? {UnsafePointer(channel)}
    public var audioBufferList: UnsafePointer<AudioBufferList> { UnsafePointer(storage) }
    public init?(pcmFormat: AVAudioFormat, frameCapacity: AVAudioFrameCount) {
        self.format = pcmFormat; storage.initialize(to:AudioBufferList())
        samples = .allocate(capacity:max(1,Int(frameCapacity)));samples.initialize(repeating:0,count:max(1,Int(frameCapacity)))
        channel = .allocate(capacity:1);channel.initialize(to:samples)
    }
    deinit { pcmStorage?.deallocate(); storage.deinitialize(count:1); storage.deallocate();channel.deinitialize(count:1);channel.deallocate();samples.deallocate() }
}
public enum AVAudioConverterInputStatus { case noDataNow, haveData }
public enum AVAudioConverterOutputStatus { case error, haveData }
public final class AVAudioConverter {
    public init?(from: AVAudioFormat,to: AVAudioFormat) {}
    public func convert(to: AVAudioPCMBuffer,error: UnsafeMutablePointer<NSError?>,
        withInputFrom: (AVAudioFrameCount,UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioPCMBuffer?) -> AVAudioConverterOutputStatus {
        var status = AVAudioConverterInputStatus.noDataNow
        guard let source = withInputFrom(1024,&status) else { return .error }
        // Controlled converter output; does not claim resampling correctness.
        to.setPCM(source.fixturePCM); return .haveData
    }
}
public class AVAudioNode {
    public private(set) var hasTap = false
    public var callback: ((AVAudioPCMBuffer,AVAudioTime)->Void)?
    public var sampleRate: Double = 48000, channels: UInt32 = 1
    public func outputFormat(forBus: Int) -> AVAudioFormat { AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:sampleRate,channels:channels,interleaved:true)! }
    public func installTap(onBus: Int,bufferSize: AVAudioFrameCount,format: AVAudioFormat?,block: @escaping (AVAudioPCMBuffer,AVAudioTime)->Void) { hasTap = true; callback = block }
    public func removeTap(onBus: Int) { hasTap = false; callback = nil }
}
public final class AVAudioEngine: NSObject {
    public static var failStart = false
    public static var created: [AVAudioEngine] = []
    public let inputNode = AVAudioNode(), mainMixerNode = AVAudioNode(), outputNode = AVAudioNode()
    public private(set) var isRunning = false
    public override init() { super.init(); Self.created.append(self) }
    public func attach(_ player: AVAudioPlayerNode) {}
    public func detach(_ player: AVAudioPlayerNode) {}
    public func disconnectNodeOutput(_ player: AVAudioPlayerNode) {}
    public func connect(_ player: AVAudioPlayerNode,to: AVAudioNode,format: AVAudioFormat?) {}
    public func prepare() {}
    public func start() throws { if Self.failStart { throw MockAudioError.failed }; isRunning = true }
    public func stop() { isRunning = false }
    public static func reset() { created = []; failStart = false }
}
public extension Notification.Name { static let AVAudioEngineConfigurationChange = Notification.Name("mock.engine.change") }
public final class AVAudioSessionPortDescription {
    public var portName: String { uid }
    public let uid: String, portType: AVAudioSession.Port
    public init(uid: String,portType: AVAudioSession.Port) { self.uid = uid; self.portType = portType }
}
public final class AVAudioSessionRouteDescription {
    public var inputs: [AVAudioSessionPortDescription] = [], outputs: [AVAudioSessionPortDescription] = []
}
public final class AVAudioSession {
    public enum RecordPermission { case granted,denied,undetermined }
    public enum Port { case builtInMic,builtInSpeaker,bluetoothA2DP }
    public enum Category { case playAndRecord,playback }
    public enum Mode { case `default`,voiceChat }
    public enum PortOverride { case speaker,none }
    public struct CategoryOptions: OptionSet { public let rawValue: Int; public init(rawValue: Int){self.rawValue=rawValue};public static let allowBluetoothA2DP = Self(rawValue:1); public static let defaultToSpeaker = Self(rawValue:2) }
    public struct SetActiveOptions: OptionSet { public let rawValue: Int; public init(rawValue: Int){self.rawValue=rawValue};public static let notifyOthersOnDeactivation = Self(rawValue:1) }
    public static let routeChangeNotification = Notification.Name("mock.route.change"), interruptionNotification = Notification.Name("mock.interruption"), mediaServicesWereResetNotification = Notification.Name("mock.services.reset")
    private static let shared = AVAudioSession()
    public static func sharedInstance() -> AVAudioSession { shared }
    public var categories: [Category] = [], modes: [Mode] = [], selectedOptions: [CategoryOptions] = [], overrides: [PortOverride] = [], permissionRequests=0
    public var ignorePreferredInput = false, ignoreSpeakerOverride = false
    public var recordPermission: RecordPermission = .granted
    public var permissionReply: ((Bool)->Void)?
    public var holdPermission = false, failActivate = false, refuseDeactivation = false
    public var deactivationAttempts = 0, activationAttempts = 0
    public private(set) var active = false
    public var availableInputs: [AVAudioSessionPortDescription]?
    public let currentRoute = AVAudioSessionRouteDescription()
    public func requestRecordPermission(_ reply: @escaping (Bool)->Void) { permissionRequests += 1; if holdPermission {permissionReply=reply} else {reply(recordPermission == .granted)} }
    public func setCategory(_ category: Category,mode: Mode,options: CategoryOptions = []) throws {categories.append(category);modes.append(mode);selectedOptions.append(options)}
    public func setActive(_ value: Bool,options: SetActiveOptions = []) throws {
        if value { activationAttempts += 1; if failActivate {throw MockAudioError.failed} }
        else { deactivationAttempts += 1; if refuseDeactivation {throw MockAudioError.failed} }
        active = value
    }
    public func setPreferredInput(_ input: AVAudioSessionPortDescription) throws {if !ignorePreferredInput {currentRoute.inputs = [input]}}
    public func overrideOutputAudioPort(_ output: PortOverride) throws {
        overrides.append(output)
        if output == .speaker && !ignoreSpeakerOverride {currentRoute.outputs = [.init(uid:"speaker",portType:.builtInSpeaker)]}
    }
    public func reset() {
        recordPermission = .granted; permissionReply = nil; holdPermission = false; failActivate = false; refuseDeactivation = false
        activationAttempts = 0; deactivationAttempts = 0; active = false
        availableInputs = [.init(uid:"phone",portType:.builtInMic)]
        currentRoute.inputs = availableInputs!; currentRoute.outputs = [.init(uid:"glasses",portType:.bluetoothA2DP)]
        AVAudioEngine.reset();AVAudioPlayerNode.created=[];categories=[];permissionRequests=0;modes=[];selectedOptions=[];overrides=[];ignorePreferredInput=false;ignoreSpeakerOverride=false
    }
}

public final class AVAudioPlayerNode {
    public var volume: Float = 1
    public enum AVAudioPlayerNodeCompletionCallbackType {case dataPlayedBack}
    public static var created: [AVAudioPlayerNode] = []
    public private(set) var isPlaying=false,stops=0
    public var buffers:[AVAudioPCMBuffer]=[],callbacks:[(AVAudioPlayerNodeCompletionCallbackType)->Void]=[]
    public init(){Self.created.append(self)}
    public func play(){isPlaying=true}
    public func stop(){isPlaying=false;stops+=1}
    public func scheduleBuffer(_ buffer:AVAudioPCMBuffer,completionCallbackType:AVAudioPlayerNodeCompletionCallbackType,
        completionHandler:@escaping (AVAudioPlayerNodeCompletionCallbackType)->Void){buffers.append(buffer);callbacks.append(completionHandler)}
    public func complete(_ index:Int){callbacks[index](.dataPlayedBack)}
}

