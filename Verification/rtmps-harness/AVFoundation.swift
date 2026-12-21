import Foundation
public enum AVAudioCommonFormat {case pcmFormatInt16}
public final class AVAudioFormat {
    public init?(commonFormat:AVAudioCommonFormat,sampleRate:Double,channels:UInt32,interleaved:Bool){precondition(sampleRate==16000 && channels==1 && !interleaved)}
}
public final class AVAudioPCMBuffer: @unchecked Sendable {
    public var frameLength:UInt32=0
    private let samples:UnsafeMutablePointer<Int16>
    private let channels:UnsafeMutablePointer<UnsafeMutablePointer<Int16>>
    public var int16ChannelData:UnsafePointer<UnsafeMutablePointer<Int16>>? {UnsafePointer(channels)}
    public var bytes:Data {Data(bytes:samples,count:Int(frameLength)*2)}
    public init?(pcmFormat:AVAudioFormat,frameCapacity:UInt32){
        samples = .allocate(capacity:Int(frameCapacity));samples.initialize(repeating:0,count:Int(frameCapacity))
        channels = .allocate(capacity:1);channels.initialize(to:samples)
    }
    deinit {samples.deallocate();channels.deallocate()}
}
public final class AVAudioTime: @unchecked Sendable {
    public let hostTime:UInt64; public let sampleTime:Int64
    public init(hostTime:UInt64,sampleTime:Int64,atRate:Double){self.hostTime=hostTime;self.sampleTime=sampleTime;precondition(atRate==16000)}
    public static func hostTime(forSeconds value:Double)->UInt64 {UInt64(value*1_000_000_000)}
    public var seconds:Double {Double(hostTime)/1_000_000_000}
}
