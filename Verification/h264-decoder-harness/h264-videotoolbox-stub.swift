import Foundation
@_exported import CoreMedia
@_exported import CoreVideo
public struct VTDecodeInfoFlags: OptionSet {
    public var rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public init() { rawValue = 0 }
    public static let frameDropped = Self(rawValue: 2)
}
public struct VTDecodeFrameFlags: OptionSet {
    public var rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
}
public final class VTDecompressionSession { public var invalidated = false; public init() {} }
public enum MockCodec {
    private static let lock = NSLock()
    private static var creates = 0; private static var decodes = 0; private static var invalidates = 0
    private static var fail = false; private static var missing = false; private static var dropped = false
    private static var blocker: DispatchSemaphore?
    public static func reset(fail: Bool = false, missing: Bool = false, dropped: Bool = false, blocker: DispatchSemaphore? = nil) {
        lock.lock(); defer { lock.unlock() }; creates = 0; decodes = 0; invalidates = 0
        self.fail = fail; self.missing = missing; self.dropped = dropped; self.blocker = blocker
    }
    public static func counts() -> (creates: Int, decodes: Int, invalidates: Int) {
        lock.lock(); defer { lock.unlock() }; return (creates, decodes, invalidates)
    }
    static func created() { lock.lock(); creates += 1; lock.unlock() }
    static func retired() { lock.lock(); invalidates += 1; lock.unlock() }
    static func run() -> (Bool, Bool, Bool) {
        lock.lock(); decodes += 1; let state = (fail, missing, dropped); let hold = blocker; lock.unlock()
        hold?.wait(); return state
    }
}
public func VTDecompressionSessionCreate(allocator: Int?, formatDescription: CMFormatDescription,
    decoderSpecification: CFDictionary?, imageBufferAttributes: CFDictionary?, outputCallback: UnsafeRawPointer?,
    decompressionSessionOut: UnsafeMutablePointer<VTDecompressionSession?>) -> OSStatus {
    precondition(outputCallback == nil); MockCodec.created(); decompressionSessionOut.pointee = VTDecompressionSession(); return noErr
}
public func VTDecompressionSessionInvalidate(_ session: VTDecompressionSession) {
    precondition(!session.invalidated); session.invalidated = true; MockCodec.retired()
}
public func VTDecompressionSessionDecodeFrame(_ session: VTDecompressionSession, sampleBuffer: CMSampleBuffer,
    flags: VTDecodeFrameFlags, infoFlagsOut: UnsafeMutablePointer<VTDecodeInfoFlags>?,
    outputHandler: @escaping (OSStatus, VTDecodeInfoFlags, CVImageBuffer?, CMTime, CMTime) -> Void) -> OSStatus {
    precondition(flags.isEmpty && !session.invalidated)
    let state = MockCodec.run()
    if state.0 { return -1 }
    if state.1 { return noErr }
    if state.2 { infoFlagsOut?.pointee = .frameDropped; return noErr }
    outputHandler(noErr, [], CVPixelBuffer(), sampleBuffer.time, .invalid); return noErr
}
