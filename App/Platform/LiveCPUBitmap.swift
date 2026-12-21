@preconcurrency import CoreGraphics
@preconcurrency import CoreVideo
import Foundation
import TanosiCore

/// Explicit CPU bitmap storage. No CIContext/Metal work is submitted here.
enum LiveCPUBitmap {
    static let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
    static func image(_ bytes: Data, width: Int, height: Int, stride: Int) throws -> CGImage {
        guard width > 0, height > 0, width <= 4096, height <= 4096,
              stride >= width * 4, stride <= 32768, bytes.count == stride * height,
              let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw GlassesStreamFailure.malformedMessage
        }
        return image
    }
    static func copy(_ pixel: CVPixelBuffer) throws -> CGImage {
        guard CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else { throw GlassesStreamFailure.malformedMessage }
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        let width = CVPixelBufferGetWidth(pixel), height = CVPixelBufferGetHeight(pixel), stride = CVPixelBufferGetBytesPerRow(pixel)
        guard width > 0, width <= 4096, height > 0, height <= 4096, stride >= width * 4, stride <= 32768,
              let address = CVPixelBufferGetBaseAddress(pixel) else { throw GlassesStreamFailure.tooLarge }
        // Own the provider bytes before unlocking the decoder's buffer.
        return try image(Data(bytes: address, count: stride * height), width: width, height: height, stride: stride)
    }
    static func resized(_ image: CGImage, maximum: Int) throws -> (bytes: [UInt8], width: Int, height: Int) {
        guard maximum > 0, maximum <= 1280, image.width > 0, image.height > 0 else { throw GlassesStreamFailure.tooLarge }
        let scale = min(1, Double(maximum) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { throw GlassesStreamFailure.tooLarge }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return (bytes, width, height)
    }
    static func resizedImage(_ image: CGImage, maximum: Int) throws -> CGImage {
        let raster = try resized(image, maximum: maximum)
        return try self.image(Data(raster.bytes), width: raster.width, height: raster.height, stride: raster.width * 4)
    }
    static func draw(_ image: CGImage?, into pixel: CVPixelBuffer) throws {
        guard CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { throw GlassesStreamFailure.malformedMessage }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        let width = CVPixelBufferGetWidth(pixel), height = CVPixelBufferGetHeight(pixel)
        guard let address = CVPixelBufferGetBaseAddress(pixel),
              let context = CGContext(data: address, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else {
            throw GlassesStreamFailure.tooLarge
        }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let image {
            guard image.width > 0, image.height > 0, image.width <= 1280, image.height <= 1280 else { throw GlassesStreamFailure.tooLarge }
            let scale = min(CGFloat(width) / CGFloat(image.width), CGFloat(height) / CGFloat(image.height))
            let fittedWidth = CGFloat(image.width) * scale, fittedHeight = CGFloat(image.height) * scale
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: (CGFloat(width) - fittedWidth) / 2, y: (CGFloat(height) - fittedHeight) / 2,
                width: fittedWidth, height: fittedHeight))
        }
    }
}
