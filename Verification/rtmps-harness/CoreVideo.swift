import Foundation
public let kCVPixelFormatType_32BGRA:UInt32=111
public let kCVPixelBufferIOSurfacePropertiesKey="surface"
public let kCVPixelBufferCGImageCompatibilityKey="image"
public let kCVPixelBufferCGBitmapContextCompatibilityKey="bitmap"
public let kCVReturnSuccess:Int32=0
public final class CVPixelBuffer: @unchecked Sendable {
    public var imageID:Int?
    public init() {}
}
public func CVPixelBufferCreate(_ allocator:Int?,_ width:Int,_ height:Int,_ format:UInt32,_ attributes:[String:Any],_ output:UnsafeMutablePointer<CVPixelBuffer?>)->Int32 {
    precondition(width==1280 && height==720 && format==kCVPixelFormatType_32BGRA)
    output.pointee=CVPixelBuffer();return 0
}
