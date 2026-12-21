import Foundation
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
import TanosiCore
#if TANOSI_VENDOR_SDK && !targetEnvironment(simulator)
import CRPSmartGlasses
#endif

actor CaptureMediaInspector {
    struct Metadata: Sendable {
        let format: CaptureFormat
        let durationMillis: Int64?
        let playbackReady: Bool
    }
    func decodeAllwinnerVideo(_ source: URL, sourceName: String) async throws -> URL {
#if TANOSI_VENDOR_SDK && !targetEnvironment(simulator)
        try Task.checkCancellation()
        guard CaptureFormat(name: sourceName) == .allwinnerVideo,
              !sourceName.contains("/"), GlassesMediaIndex.isSafeName(sourceName) else {
            throw CaptureStoreFailure.invalidMedia
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tanoci-allwinner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete])
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent(sourceName)
        try FileManager.default.moveItem(at: source, to: input)
        let parsed: [URL] = await withCheckedContinuation { continuation in
            CRPSmartGlassesSDK.sharedInstance.analysisAllwinnerFile(url: input, outputDir: directory) {
                continuation.resume(returning: $0)
            }
        }
        try Task.checkCancellation()
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        guard let mp4 = parsed.first(where: { $0.pathExtension.lowercased() == "mp4" }),
              mp4.isFileURL, mp4.standardizedFileURL.deletingLastPathComponent() == root,
              mp4.resolvingSymlinksInPath().deletingLastPathComponent() == root,
              let attributes = try? FileManager.default.attributesOfItem(atPath: mp4.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              size.int64Value > 0, size.int64Value <= CaptureFormat.mp4.maximumBytes else {
            throw CaptureStoreFailure.invalidMedia
        }
        let accepted = try await CaptureLibrary.scratch.downloadURL()
        try FileManager.default.moveItem(at: mp4, to: accepted)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: accepted.path)
        return accepted
#else
        throw CaptureStoreFailure.invalidMedia
#endif
    }

    func inspect(_ file: URL, name: String) async throws -> Metadata {
        try Task.checkCancellation()
        guard let format = CaptureFormat(name: name),
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, Int64(size) <= format.maximumBytes else { throw CaptureStoreFailure.invalidMedia }
        if format.isPhoto {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
                  let type = CGImageSourceGetType(source) as String?,
                  UTType(filenameExtension: format.rawValue)?.identifier == type,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
                  width.doubleValue > 0, height.doubleValue > 0,
                  width.doubleValue * height.doubleValue <= 100_000_000,
                  CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 256,
                      kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil,
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw CaptureStoreFailure.invalidMedia }
            try Task.checkCancellation()
            return Metadata(format: format, durationMillis: nil, playbackReady: true)
        }
        if format.isVideo { try CompleteMediaContainer.validateISOFile(file) }
        // AVFoundation receives a correctly typed local filename without copying
        // a multi-GB body. This is a hard link to our completed temporary file.
        let typed = try await CaptureLibrary.scratch.inspectionLink(source: file, format: format)
        defer { try? FileManager.default.removeItem(at: typed) }
        let asset = AVURLAsset(url: typed)
        do {
            let playable = try await asset.load(.isPlayable)
            let duration = try await asset.load(.duration)
            let tracks = try await asset.loadTracks(withMediaType: format.isVideo ? .video : .audio)
            try Task.checkCancellation()
            let seconds = duration.seconds
            guard playable, !tracks.isEmpty, seconds.isFinite, seconds > 0,
                  seconds < Double(Int64.max) / 1_000 else {
                if format == .opus { return Metadata(format: format, durationMillis: nil, playbackReady: false) }
                throw CaptureStoreFailure.invalidMedia
            }
            return Metadata(format: format, durationMillis: max(1, Int64(seconds * 1_000)), playbackReady: true)
        } catch {
            try Task.checkCancellation()
            // Preserve vendor audio even when the OS cannot decode its Opus
            // container. Storage completion must not claim playable audio.
            if format == .opus { return Metadata(format: format, durationMillis: nil, playbackReady: false) }
            throw CaptureStoreFailure.invalidMedia
        }
    }
}
