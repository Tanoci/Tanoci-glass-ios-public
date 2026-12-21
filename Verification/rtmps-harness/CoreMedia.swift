import Foundation
import CoreVideo
public typealias CFDictionary=[String:Any]
public let kCFAllocatorDefault:Int?=nil
public let noErr:Int32=0
public struct CMTime:Sendable {
    public let seconds:Double
    public init(value:Int64,timescale:Int32){seconds=Double(value)/Double(timescale)}
    public init(seconds:Double,preferredTimescale:Int32){self.seconds=seconds}
    public static let invalid=CMTime(value:0,timescale:0)
}
public struct CMSampleTimingInfo {
    public let presentationTimeStamp:CMTime
    public init(duration:CMTime,presentationTimeStamp:CMTime,decodeTimeStamp:CMTime){self.presentationTimeStamp=presentationTimeStamp}
}
public final class CMVideoFormatDescription {}
public final class CMSampleBuffer: @unchecked Sendable {
    public let imageID:Int?; public let time:Double
    public init(imageID:Int?,time:Double){self.imageID=imageID;self.time=time}
}
public func CMVideoFormatDescriptionCreateForImageBuffer(allocator:Int?,imageBuffer:CVPixelBuffer,formatDescriptionOut:UnsafeMutablePointer<CMVideoFormatDescription?>)->Int32 {
    formatDescriptionOut.pointee=CMVideoFormatDescription();return 0
}
public func CMSampleBufferCreateReadyWithImageBuffer(allocator:Int?,imageBuffer:CVPixelBuffer,formatDescription:CMVideoFormatDescription,sampleTiming:UnsafePointer<CMSampleTimingInfo>,sampleBufferOut:UnsafeMutablePointer<CMSampleBuffer?>)->Int32 {
    sampleBufferOut.pointee=CMSampleBuffer(imageID:imageBuffer.imageID,time:sampleTiming.pointee.presentationTimeStamp.seconds);return 0
}
