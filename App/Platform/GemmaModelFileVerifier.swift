import Foundation
import CryptoKit

enum GemmaModelFileVerifier {
    static func verify(_ artifact: GemmaModelArtifact, file: URL) throws {
        try Task.checkCancellation()
        guard file.isFileURL, file.lastPathComponent == artifact.filename else { throw GemmaModelFailure.invalidFile }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, Int64(size) == artifact.expectedBytes else { throw GemmaModelFailure.invalidFile }
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        var digest = SHA256(), total: Int64 = 0
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            try Task.checkCancellation()
            guard Int64(chunk.count) <= artifact.expectedBytes - total else { throw GemmaModelFailure.integrity }
            total += Int64(chunk.count); digest.update(data: chunk)
        }
        guard total == artifact.expectedBytes,
              digest.finalize().map({ String(format: "%02x", $0) }).joined() == artifact.sha256 else { throw GemmaModelFailure.integrity }
    }
}
