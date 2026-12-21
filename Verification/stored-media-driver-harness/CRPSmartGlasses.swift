import Foundation
import CoreBluetooth
public enum CRPVoiceCtrlType:Int {case TypeOn=0,TypeOff=1,unknown=2}
public struct CRPVoiceWakeUp {public var type:CRPVoiceCtrlType;public init(type:CRPVoiceCtrlType){self.type=type}}
public enum CRPState: Int { case disconnected, connected, syncSuccess, unbind }
public enum CRPBluetoothState: Int { case poweredOn, poweredOff, unauthorized, unsupported, unknown }
public enum CRPOTAState { case idle }
public enum CRPACKError { case failed }
public enum CRPScanError { case none }
public enum CRPAudioAction: Int { case start = 3, stop = 5 }
public struct CRPAudioCtrl { public var action: CRPAudioAction; public init(action: CRPAudioAction) { self.action = action } }
public struct CRPActionResult { public var code: UInt32; public init(_ code: UInt32) { self.code = code } }
public struct CRPFileUrlBase { public var urlBase: String }
public struct CRPFileCount { public var pictureCount: UInt32; public init(pictureCount: UInt32) { self.pictureCount = pictureCount } }
public struct CRPVideoConfig { public var fps: UInt32, maxDuration: UInt32; public init(fps: UInt32, maxDuration: UInt32) { self.fps = fps; self.maxDuration = maxDuration } }
public enum CRPVideoAction { case startRecord, stopRecord }
public struct CRPVideoRecord { public var action: CRPVideoAction, config: CRPVideoConfig; public init(action: CRPVideoAction, config: CRPVideoConfig) { self.action = action; self.config = config } }
public enum CRPPhotoMode { case modeNormal, modeAirecognition, modeContinuous }
public struct CRPTakePhoto { public var mode: CRPPhotoMode, param: Data; public init(mode: CRPPhotoMode, param: Data) { self.mode = mode; self.param = param } }
public enum CRPWifiMode { case startAp }
public struct CRPWifiCtrl { public init(mode: CRPWifiMode, ssid: String, password: String, channel: Int) {} }
public struct CRPBattery { public var lvl: UInt32 = 70; public var charging = false; public init() {} }
public struct CRPVersion { public var ver = "mock"; public init() {} }
public struct CRPRunningStatus {
    public var takePicture = false, aiVisual = false, audioRecording = false, videoRecording = false
    public var fileSync = false, livingMode = false, simuInterpretation = false, aiDialogue = false, slaveOta = false, jieliOta = false
    public init() {}
}
public final class CRPDiscovery {
    public var localName: String? = "M08E mock"
    public var remotePeripheral = CBPeripheral()
    public var RSSI = -40
    public init() {}
}
public protocol CRPManagerDelegate: AnyObject {
    func didState(_ state: CRPState)
    func didBluetoothState(_ state: CRPBluetoothState)
    func receiveOTA(state: CRPOTAState)
    func receiveAudioState(_ state: CRPAudioCtrl)
    func receiveAudioData(frameIndex: Int, data: Data)
    func receiveTranslateAudioData(frameIndex: Int, data: Data)
    func receiveActionResult(actionResult: CRPActionResult)
    func receiveFileBaseUrl(fileUrlBase: CRPFileUrlBase)
    func receiveAirecognitionImageData(data: Data)
    func receiveACKError(errorCode: CRPACKError)
    func receiveRunningStatus(status: CRPRunningStatus)
    func receiveSDKLog(_ logStr: String)
}
public final class CRPSmartGlassesSDK {
    public static let sharedInstance = CRPSmartGlassesSDK()
    public weak var delegate: (any CRPManagerDelegate)?
    public var currentCRPDiscovery: CRPDiscovery?
    public var showLog = true
    public var photos: [CRPTakePhoto] = [], videos: [CRPVideoRecord] = [], configs: [CRPVideoConfig] = []
    public var statusReads = 0, fileEnters = 0, liveEnters = 0
public var pictureCount: UInt32 = 0
    public var configHandler: ((CRPVideoConfig) -> Void)?
    public var wakeHandler:((CRPVoiceWakeUp)->Void)?,wakeWrites:[CRPVoiceCtrlType]=[]
    public func readVoiceWakeupState(handler:@escaping(CRPVoiceWakeUp)->Void){wakeHandler=handler}
    public func setVoiceWakeup(state:CRPVoiceWakeUp){wakeWrites.append(state.type)}
public func reset() { currentCRPDiscovery = CRPDiscovery(); delegate = nil; photos = []; videos = []; configs = []; statusReads = 0; fileEnters = 0; liveEnters = 0; pictureCount = 0; configHandler = nil }
    public func sendStatus(recording: Bool = false, otherBusy: Bool = false, takingPhoto: Bool = false) {
        var status = CRPRunningStatus(); status.videoRecording = recording; status.aiVisual = otherBusy; status.takePicture = takingPhoto
        delegate?.receiveRunningStatus(status: status)
    }
    public func answerConfig(fps: UInt32 = 30, seconds: UInt32 = 600) { let callback = configHandler; configHandler = nil; callback?(.init(fps: fps, maxDuration: seconds)) }
    public func readRunningStatus() { statusReads += 1 }
public func getFileCount(_ handler: @escaping (CRPFileCount) -> Void) { handler(.init(pictureCount: pictureCount)) }
    public func setTakePhoto(takePhoto: CRPTakePhoto) { photos.append(takePhoto) }
    public func setVideoRecord(video: CRPVideoRecord) { videos.append(video) }
    public func setVideoConfig(videoConfig: CRPVideoConfig) { configs.append(videoConfig) }
    public func getVideoConfig(handler: @escaping (CRPVideoConfig) -> Void) { configHandler = handler }
    public func getBattery(handler: @escaping (CRPBattery) -> Void) { handler(.init()) }
    public func getJLSoftver(handler: @escaping (CRPVersion) -> Void) { handler(.init()) }
    public func getQZSoftver(handler: @escaping (CRPVersion) -> Void) { handler(.init()) }
    public func scan(_ seconds: Int, progressHandler: @escaping ([CRPDiscovery]) -> Void, completionHandler: @escaping ([CRPDiscovery]?, CRPScanError) -> Void) { progressHandler([]); completionHandler([], .none) }
    public func interruptScan() {}
    public func connect(_ discovery: CRPDiscovery) { currentCRPDiscovery = discovery; delegate?.didState(.connected) }
    public func setFileSyncModeEnter(wifiCtrl: CRPWifiCtrl) { fileEnters += 1 }
    public func setFileSyncModeExit() {}
    public func setLiveStreamEnter(wifiCtrl: CRPWifiCtrl) { liveEnters += 1 }
    public func setLiveStreamExit() {}
    public func setAudioCtrl(model: CRPAudioCtrl) {}
}
