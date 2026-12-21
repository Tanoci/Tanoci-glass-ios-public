import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision
import CoreTransferable
import TanosiCore

enum PhotoProcessingError: Error { case unsupportedImage, tooLarge, couldNotEncode }

/// The system grants access only to the explicitly selected file. Inspect its
/// size before reading; no photo-library enumeration or blanket permission.
struct PickedPhoto: Transferable, Sendable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let size = try received.file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size > 0, size <= LocalLibrary.maximumPhotoBytes else { throw PhotoProcessingError.tooLarge }
            return PickedPhoto(data: try Data(contentsOf: received.file))
        }
    }
}

/// Decoding and Vision work stay off MainActor, serialized and cancellable at
/// operation boundaries. The imported copy is upright, <=2048px, with no EXIF.
actor LocalPhotoProcessor: TextRecognizing {
    func prepare(_ data: Data) throws -> Data {
        try Task.checkCancellation()
        guard data.count <= LocalLibrary.maximumPhotoBytes else { throw PhotoProcessingError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0,
              width.doubleValue * height.doubleValue <= 40_000_000 else { throw PhotoProcessingError.unsupportedImage }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PhotoProcessingError.unsupportedImage
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PhotoProcessingError.couldNotEncode
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PhotoProcessingError.couldNotEncode }
        try Task.checkCancellation()
        return Data(referencing: output)
    }
    func recognize(jpeg: Data) async throws -> String {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let supported = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = ["ko-KR", "en-US"].filter { supported.contains($0) }
        try VNImageRequestHandler(data: jpeg, options: [:]).perform([request])
        try Task.checkCancellation()
        return String((request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n").prefix(50_000))
    }

    /// 사진 번역(#373)용 인식. 줄마다 글과 위치(사진 픽셀, 왼쪽 위 원점)를 돌려준다. 기존 `recognize`는 그대로 둔다.
    func recognizeLines(jpeg: Data, languages: [String], automatic: Bool) async throws -> [RecognizedPhotoLine] {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw PhotoProcessingError.unsupportedImage }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = automatic
        let supported = try request.supportedRecognitionLanguages()
        let preferred = languages.filter { supported.contains($0) }
        if !preferred.isEmpty { request.recognitionLanguages = preferred }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        let width = Double(image.width), height = Double(image.height)
        return (request.results ?? []).prefix(300).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.3 else { return nil }
            let box = observation.boundingBox
            func point(_ value: CGPoint) -> PhotoTextPoint { PhotoTextPoint(x: Double(value.x), y: Double(value.y)) }
            // 비스듬히 찍은 줄은 기울어진 사각형이다. 네 꼭짓점으로 같은 기울기로 지우고 쓴다.
            let quad = PhotoTextQuad.fromVision(topLeft: point(observation.topLeft), topRight: point(observation.topRight),
                                                bottomLeft: point(observation.bottomLeft), bottomRight: point(observation.bottomRight),
                                                imageWidth: width, imageHeight: height)
            return RecognizedPhotoLine(text: candidate.string, box: .fromVision(
                x: Double(box.minX), y: Double(box.minY), width: Double(box.width), height: Double(box.height),
                imageWidth: width, imageHeight: height), quad: quad)
        }
    }
}
