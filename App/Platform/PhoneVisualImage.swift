import Foundation
import ImageIO
import UniformTypeIdentifiers
import TanosiCore

/// Ephemeral SDK-photo normalization for the isolated visual request. It does
/// not create a library record, write a file, or reuse a previously chosen photo.
actor PhoneVisualImage {
    func jpeg(_ data: Data) throws -> Data {
        try Task.checkCancellation()
        guard (4...12_000_000).contains(data.count),
              let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue.isFinite, height.doubleValue.isFinite,
              width.doubleValue == width.doubleValue.rounded(), height.doubleValue == height.doubleValue.rounded(),
              (1...16_000).contains(width.doubleValue), (1...16_000).contains(height.doubleValue) else { throw GlassesVisualPhotoFailure.invalidImage }
        let longest = max(width.intValue,height.intValue)
        var sample = 1
        while longest/sample > 1_024 { sample *= 2 }
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:max(1,longest/sample),
            kCGImageSourceShouldCacheImmediately:true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else { throw GlassesVisualPhotoFailure.invalidImage }
        try Task.checkCancellation()
        for quality in [0.85,0.65,0.45,0.30] {
            let bytes = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(bytes as CFMutableData,UTType.jpeg.identifier as CFString,1,nil) else { throw GlassesVisualPhotoFailure.invalidImage }
            // Re-encoding with only quality drops source EXIF/GPS metadata.
            CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw GlassesVisualPhotoFailure.invalidImage }
            try Task.checkCancellation()
            if (4...150_000).contains(bytes.length) { return Data(referencing:bytes) }
        }
        throw VisualAnalysisFailure.limit
    }
}
