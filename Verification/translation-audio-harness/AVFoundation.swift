import Foundation

// Deliberate framework double. It never records, renders or identifies hardware.
public enum MockAudioError: Error { case failed }
public typealias AVAudioFrameCount = UInt32
public struct AVAudioTime {}
public enum AVAudioCommonFormat { case pcmFormatInt16 }
public final class AVAudioFormat: Equatable {
    public let sampleRate: Double, channelCount: UInt32
    public init?(commonFormat: AVAudioCommonFormat, sampleRate: Double, channels: UInt32, interleaved: Bool) {
        self.sampleRate = sampleRate; channelCount = channels
    }
    public static func == (l: AVAudioFormat,r: AVAudioFormat) -> Bool { l.sampleRate == r.sampleRate && l.channelCount == r.channelCount }
}
public struct AudioBuffer { public var mData: UnsafeMutableRawPointer? = nil }
public struct AudioBufferList { public var mBuffers = AudioBuffer() }
public final class AVAudioPCMBuffer {
    public var frameLength: AVAudioFrameCount = 0
    private let storage = UnsafeMutablePointer<AudioBufferList>.allocate(capacity:1)
    public var audioBufferList: UnsafePointer<AudioBufferList> { UnsafePointer(storage) }
    public init?(pcmFormat: AVAudioFormat, frameCapacity: AVAudioFrameCount) { storage.initialize(to:AudioBufferList()) }
    deinit { storage.deinitialize(count:1); storage.deallocate() }
}
public enum AVAudioConverterInputStatus { case noDataNow, haveData }
public enum AVAudioConverterOutputStatus { case error, haveData }
public final class AVAudioConverter {
    public init?(from: AVAudioFormat,to: AVAudioFormat) {}
    public func convert(to: AVAudioPCMBuffer,error: UnsafeMutablePointer<NSError?>,
        withInputFrom: (AVAudioFrameCount,UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioPCMBuffer?) -> AVAudioConverterOutputStatus { .haveData }
}
public class AVAudioNode {
    public private(set) var hasTap = false
    public func outputFormat(forBus: Int) -> AVAudioFormat { AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:48000,channels:1,interleaved:true)! }
    public func installTap(onBus: Int,bufferSize: AVAudioFrameCount,format: AVAudioFormat?,block: @escaping (AVAudioPCMBuffer,AVAudioTime)->Void) { hasTap = true }
    public func removeTap(onBus: Int) { hasTap = false }
}
public final class AVAudioEngine: NSObject {
    public static var failStart = false
    public static var created: [AVAudioEngine] = []
    public let inputNode = AVAudioNode(), mainMixerNode = AVAudioNode()
    public private(set) var isRunning = false
    public override init() { super.init(); Self.created.append(self) }
    public func prepare() {}
    public func start() throws { if Self.failStart { throw MockAudioError.failed }; isRunning = true }
    public func stop() { isRunning = false }
    public static func reset() { created = []; failStart = false }
}
public extension Notification.Name { static let AVAudioEngineConfigurationChange = Notification.Name("mock.engine.change") }
public final class AVAudioSessionPortDescription {
    public let uid: String, portType: AVAudioSession.Port
    public init(uid: String,portType: AVAudioSession.Port) { self.uid = uid; self.portType = portType }
}
public final class AVAudioSessionRouteDescription {
    public var inputs: [AVAudioSessionPortDescription] = [], outputs: [AVAudioSessionPortDescription] = []
}
public final class AVAudioSession {
    public enum RecordPermission { case granted,denied,undetermined }
    public enum Port { case builtInMic,builtInSpeaker,bluetoothA2DP }
    public enum Category { case playAndRecord }
    public enum Mode { case `default` }
    public enum PortOverride { case speaker,none }
    public struct CategoryOptions: OptionSet { public let rawValue: Int; public init(rawValue: Int){self.rawValue=rawValue};public static let allowBluetoothA2DP = Self(rawValue:1) }
    public struct SetActiveOptions: OptionSet { public let rawValue: Int; public init(rawValue: Int){self.rawValue=rawValue};public static let notifyOthersOnDeactivation = Self(rawValue:1) }
    public static let routeChangeNotification = Notification.Name("mock.route.change"), interruptionNotification = Notification.Name("mock.interruption"), mediaServicesWereResetNotification = Notification.Name("mock.services.reset")
    private static let shared = AVAudioSession()
    public static func sharedInstance() -> AVAudioSession { shared }
    public var recordPermission: RecordPermission = .granted
    public var permissionReply: ((Bool)->Void)?
    public var holdPermission = false, failActivate = false, refuseDeactivation = false
    public var deactivationAttempts = 0, activationAttempts = 0
    public private(set) var active = false
    public var availableInputs: [AVAudioSessionPortDescription]?
    public let currentRoute = AVAudioSessionRouteDescription()
    public func requestRecordPermission(_ reply: @escaping (Bool)->Void) { if holdPermission {permissionReply=reply} else {reply(recordPermission == .granted)} }
    public func setCategory(_ category: Category,mode: Mode,options: CategoryOptions) throws {}
    public func setActive(_ value: Bool,options: SetActiveOptions = []) throws {
        if value { activationAttempts += 1; if failActivate {throw MockAudioError.failed} }
        else { deactivationAttempts += 1; if refuseDeactivation {throw MockAudioError.failed} }
        active = value
    }
    public func setPreferredInput(_ input: AVAudioSessionPortDescription) throws {currentRoute.inputs = [input]}
    public func overrideOutputAudioPort(_ output: PortOverride) throws {
        if output == .speaker {currentRoute.outputs = [.init(uid:"speaker",portType:.builtInSpeaker)]}
    }
    public func reset() {
        recordPermission = .granted; permissionReply = nil; holdPermission = false; failActivate = false; refuseDeactivation = false
        activationAttempts = 0; deactivationAttempts = 0; active = false
        availableInputs = [.init(uid:"phone",portType:.builtInMic)]
        currentRoute.inputs = availableInputs!; currentRoute.outputs = [.init(uid:"glasses",portType:.bluetoothA2DP)]
        AVAudioEngine.reset()
    }
}
