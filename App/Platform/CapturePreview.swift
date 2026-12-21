import Foundation
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
import TanosiCore

actor CapturePreview {
    static let shared = CapturePreview()
    private var cache: [String: Data] = [:]
    private var order: [String] = []
    private var bytes = 0
    func image(_ capture: ImportedCapture, file: URL, pixels: Int) async throws -> Data? {
        try Task.checkCancellation()
        guard capture.format.isPhoto || capture.format.isVideo else { return nil }
        let key = capture.sha256 + ":" + String(pixels)
        if let existing = cache[key] { return existing }
        let image: CGImage
        if capture.format.isPhoto {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let value = CGImageSourceCreateThumbnailAtIndex(source, 0,
                    [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                     kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
                throw CaptureStoreFailure.invalidMedia
            }
            image = value
        } else {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
            generator.appliesPreferredTrackTransform = true; generator.maximumSize = CGSize(width: pixels, height: pixels)
            defer { generator.cancelAllCGImageGeneration() }
            let seconds = min(1, Double(capture.durationMillis ?? 1_000) / 2_000)
            image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        }
        try Task.checkCancellation()
        let output = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { return nil }
        let data = Data(referencing: output)
        // Entries may finish out of order because AVFoundation loads asynchronously.
        if cache[key] == nil, data.count <= 2 * 1_024 * 1_024 {
            cache[key] = data; order.append(key); bytes += data.count
            while bytes > 16 * 1_024 * 1_024 || order.count > 128 {
                let oldest = order.removeFirst(); bytes -= cache.removeValue(forKey: oldest)?.count ?? 0
            }
        }
        return data
    }
}
