import Foundation

/// Same top-level EOF boundary check as Android ImportedVideoFiles. This proves
/// container completeness only; AVFoundation must still validate video tracks.
public enum CompleteMediaContainer {
    public static func validateISOFile(_ url: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let end = try input.seekToEnd()
        guard end >= 16, end <= UInt64(CaptureFormat.mp4.maximumBytes) else { throw CaptureStoreFailure.invalidMedia }
        var offset: UInt64 = 0
        var movie = false, media = false
        var boxes = 0
        while offset < end {
            try Task.checkCancellation()
            boxes += 1
            guard boxes <= 100_000, end - offset >= 8 else { throw CaptureStoreFailure.invalidMedia }
            try input.seek(toOffset: offset)
            let header = try read(input, count: 8)
            let shortSize = integer(header.prefix(4))
            let type = Array(header.suffix(4))
            let size: UInt64
            var headerSize: UInt64 = 8
            if shortSize == 0 { size = end - offset }
            else if shortSize == 1 {
                guard end - offset >= 16 else { throw CaptureStoreFailure.invalidMedia }
                headerSize = 16; size = integer(try read(input, count: 8))
            } else { size = shortSize }
            guard size >= headerSize, size <= end - offset else { throw CaptureStoreFailure.invalidMedia }
            if type == Array("moov".utf8) { movie = true }
            if type == Array("mdat".utf8), size > headerSize { media = true }
            offset += size
        }
        guard movie, media, offset == end else { throw CaptureStoreFailure.invalidMedia }
    }
    private static func integer<T: Sequence>(_ bytes: T) -> UInt64 where T.Element == UInt8 {
        bytes.reduce(0) { ($0 << 8) | UInt64($1) }
    }
    private static func read(_ input: FileHandle, count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let chunk = try input.read(upToCount: count - data.count), !chunk.isEmpty else { throw CaptureStoreFailure.invalidMedia }
            data.append(chunk)
        }
        return data
    }
}
