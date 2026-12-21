import Foundation
public typealias OSStatus = Int32
public typealias CFDictionary = [String: Any]
public let kCFAllocatorDefault: Int? = nil
public let noErr: OSStatus = 0
public let kCMBlockBufferNoErr: OSStatus = 0
public struct CMTime: Sendable {
    public let value: Int64; public let timescale: Int32
    public init(value: Int64, timescale: Int32) { self.value = value; self.timescale = timescale }
    public static let invalid = CMTime(value: 0, timescale: 0)
    public var isValid: Bool { timescale != 0 }
    public var isIndefinite: Bool { false }
}
public struct CMSampleTimingInfo {
    public let duration: CMTime; public let presentationTimeStamp: CMTime; public let decodeTimeStamp: CMTime
    public init(duration: CMTime, presentationTimeStamp: CMTime, decodeTimeStamp: CMTime) {
        self.duration = duration; self.presentationTimeStamp = presentationTimeStamp; self.decodeTimeStamp = decodeTimeStamp
    }
}
public struct CMVideoDimensions { public let width: Int32; public let height: Int32 }
public final class CMFormatDescription { public init() {} }
public typealias CMVideoFormatDescription = CMFormatDescription
public func CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: Int?, parameterSetCount: Int,
    parameterSetPointers: UnsafePointer<UnsafePointer<UInt8>>, parameterSetSizes: UnsafePointer<Int>,
    nalUnitHeaderLength: Int32, formatDescriptionOut: UnsafeMutablePointer<CMFormatDescription?>) -> OSStatus {
    precondition(parameterSetCount == 2 && nalUnitHeaderLength == 4)
    precondition(parameterSetPointers[0][0] & 31 == 7 && parameterSetPointers[1][0] & 31 == 8)
    precondition(parameterSetSizes[0] >= 2 && parameterSetSizes[1] >= 2)
    formatDescriptionOut.pointee = CMFormatDescription(); return noErr
}
public func CMVideoFormatDescriptionGetDimensions(_ value: CMFormatDescription) -> CMVideoDimensions { CMVideoDimensions(width: 1920, height: 1080) }
public final class CMBlockBuffer { public var bytes: Data; public init(_ size: Int) { bytes = Data(count: size) } }
public func CMBlockBufferCreateWithMemoryBlock(allocator: Int?, memoryBlock: UnsafeMutableRawPointer?, blockLength: Int,
    blockAllocator: Int?, customBlockSource: UnsafeRawPointer?, offsetToData: Int, dataLength: Int,
    flags: UInt32, blockBufferOut: UnsafeMutablePointer<CMBlockBuffer?>) -> OSStatus {
    blockBufferOut.pointee = CMBlockBuffer(blockLength); return noErr
}
public func CMBlockBufferReplaceDataBytes(with pointer: UnsafeRawPointer, blockBuffer: CMBlockBuffer,
    offsetIntoDestination: Int, dataLength: Int) -> OSStatus {
    blockBuffer.bytes = Data(bytes: pointer, count: dataLength); return noErr
}
public final class CMSampleBuffer { public let bytes: Data; public let time: CMTime
    public init(bytes: Data, time: CMTime) { self.bytes = bytes; self.time = time }
}
public func CMSampleBufferCreateReady(allocator: Int?, dataBuffer: CMBlockBuffer, formatDescription: CMFormatDescription,
    sampleCount: Int, sampleTimingEntryCount: Int, sampleTimingArray: UnsafePointer<CMSampleTimingInfo>,
    sampleSizeEntryCount: Int, sampleSizeArray: UnsafePointer<Int>, sampleBufferOut: UnsafeMutablePointer<CMSampleBuffer?>) -> OSStatus {
    precondition(sampleCount == 1 && sampleSizeArray[0] == dataBuffer.bytes.count)
    sampleBufferOut.pointee = CMSampleBuffer(bytes: dataBuffer.bytes, time: sampleTimingArray[0].presentationTimeStamp); return noErr
}
