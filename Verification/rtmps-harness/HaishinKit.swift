import Foundation
public let kHaishinKitIdentifier="HaishinKit"
public struct VideoCodecSettings:Sendable {
    public let bitRate:Int
    public init(videoSize:CGSize,bitRate:Int,profileLevel:String,maxKeyFrameIntervalDuration:Double,allowFrameReordering:Bool,expectedFrameRate:Double){
        self.bitRate=bitRate;precondition(videoSize.width==1280 && videoSize.height==720 && !allowFrameReordering && expectedFrameRate==30)
    }
}
public struct AudioCodecSettings:Sendable {
    public enum Format:Sendable {case aac}
public init(bitRate:Int,sampleRate:Double,format:Format){precondition(bitRate==128000 && sampleRate==44100)}
}
public struct NetworkMonitorReport:Sendable {
    public let currentBytesOutPerSecond:Int;public let currentQueueBytesOut:Int
    public init(rate:Int,queue:Int){currentBytesOutPerSecond=rate;currentQueueBytesOut=queue}
}
public enum NetworkMonitorEvent:Sendable {case status(NetworkMonitorReport),publishInsufficientBWOccured(NetworkMonitorReport),reset}
public protocol StreamConvertible:Sendable {}
public protocol StreamBitRateStrategy:Sendable {
    var mamimumVideoBitRate:Int {get};var mamimumAudioBitRate:Int {get}
    func adjustBitrate(_ event:NetworkMonitorEvent,stream:some StreamConvertible) async
}
