public let kCVPixelFormatType_32BGRA: UInt32 = 111
public let kCVPixelBufferPixelFormatTypeKey = "pixelFormat"
public let kCVPixelBufferIOSurfacePropertiesKey = "surface"
public let kCVPixelBufferMetalCompatibilityKey = "metal"
public final class CVPixelBuffer: @unchecked Sendable {
    public let width: Int; public let height: Int; public let format: UInt32
    public init(width: Int = 1920, height: Int = 1080, format: UInt32 = kCVPixelFormatType_32BGRA) {
        self.width = width; self.height = height; self.format = format
    }
}
public typealias CVImageBuffer = CVPixelBuffer
public func CVPixelBufferGetWidth(_ value: CVPixelBuffer) -> Int { value.width }
public func CVPixelBufferGetHeight(_ value: CVPixelBuffer) -> Int { value.height }
public func CVPixelBufferGetPixelFormatType(_ value: CVPixelBuffer) -> UInt32 { value.format }
