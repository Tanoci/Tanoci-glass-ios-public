import Foundation

enum GemmaInstallFailure: Error, Equatable {
    case busy, invalidFile, invalidResponse, incomplete, oversized, corrupt, existingInvalidModel
}

struct GemmaDownloadResponse: Sendable {
    let status: Int
    let contentLength: Int64?
    let contentRange: String?
    let contentEncoding: String?

    /// Returns the file offset to write. A server ignoring Range must restart
    /// the file, never append a whole response to the previous partial model.
    func writeOffset(requested: Int64, expected: Int64) throws -> Int64 {
        guard requested >= 0, requested < expected,
              contentEncoding == nil || contentEncoding?.lowercased() == "identity" else {
            throw GemmaInstallFailure.invalidResponse
        }
        let offset: Int64
        switch status {
        case 200:
            guard contentRange == nil else { throw GemmaInstallFailure.invalidResponse }
            offset = 0
        case 206:
            guard contentRange == "bytes \(requested)-\(expected - 1)/\(expected)" else {
                throw GemmaInstallFailure.invalidResponse
            }
            offset = requested
        default: throw GemmaInstallFailure.invalidResponse
        }
        guard contentLength == nil || contentLength == expected - offset else { throw GemmaInstallFailure.invalidResponse }
        return offset
    }
}

protocol GemmaModelFetching: Sendable {
    /// Must not return until response/chunk callbacks have stopped. Cancellation
    /// must stop the real request, not merely retire an awaiting continuation.
    func fetch(_ artifact: GemmaModelArtifact, offset: Int64,
               response: @escaping @Sendable (GemmaDownloadResponse) throws -> Void,
               chunk: @escaping @Sendable (Data) throws -> Void) async throws
}

enum GemmaInstallProgress: Sendable, Equatable {
    case copying(Int64), verifying
}

protocol GemmaModelStoring: Sendable {
    func installedFile(_ kind: GemmaModelKind) async throws -> URL?
    func partialBytes(_ kind: GemmaModelKind) async throws -> Int64
    func download(_ kind: GemmaModelKind, using transport: any GemmaModelFetching,
                  progress: @escaping @Sendable (GemmaInstallProgress) -> Void) async throws -> URL
    func importFile(_ kind: GemmaModelKind, source: URL,
                    progress: @escaping @Sendable (GemmaInstallProgress) -> Void) async throws -> URL
    func discardPartial(_ kind: GemmaModelKind) async throws
    func delete(_ kind: GemmaModelKind) async throws
}

/// App-private immutable model installation. A file is published only after
/// exact size/hash verification. The runtime must be unloaded before delete.
actor GemmaModelStore: GemmaModelStoring {
    private let root: URL
    private let catalog: @Sendable (GemmaModelKind) -> GemmaModelArtifact
    private let verify: @Sendable (GemmaModelArtifact, URL) throws -> Void
    private var busy = false

    init(root: URL? = nil,
         catalog: @escaping @Sendable (GemmaModelKind) -> GemmaModelArtifact = { GemmaModelArtifact.model($0) },
         verify: @escaping @Sendable (GemmaModelArtifact, URL) throws -> Void = { try GemmaModelFileVerifier.verify($0, file: $1) }) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tanosi/GemmaModels", isDirectory: true)
        self.catalog = catalog; self.verify = verify
    }

    func installedFile(_ kind: GemmaModelKind) throws -> URL? {
        let artifact = catalog(kind), file = root.appendingPathComponent(artifact.filename)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard try regularSize(file) == artifact.expectedBytes else { throw GemmaInstallFailure.existingInvalidModel }
        // Size is only a presence hint. Every load rechecks SHA-256 in runtime.
        return file
    }

    func partialBytes(_ kind: GemmaModelKind) throws -> Int64 {
        let file = partial(catalog(kind))
        return FileManager.default.fileExists(atPath: file.path) ? try regularSize(file) : 0
    }

    func download(_ kind: GemmaModelKind, using transport: any GemmaModelFetching,
                  progress: @escaping @Sendable (GemmaInstallProgress) -> Void = { _ in }) async throws -> URL {
        try Task.checkCancellation(); guard !busy else { throw GemmaInstallFailure.busy }
        busy = true; defer { busy = false }
        let artifact = catalog(kind)
        try prepare(artifact)
        if let existing = try verifiedExisting(artifact) { return existing }
        let file = partial(artifact)
        var offset = try partialBytes(kind)
        if offset > artifact.expectedBytes { try removeRegular(file); offset = 0 }
        if offset < artifact.expectedBytes {
            let sink = try GemmaModelDownloadSink(file: file, expected: artifact.expectedBytes, offset: offset, progress: progress)
            do {
                try await transport.fetch(artifact, offset: offset,
                    response: { try sink.receive($0) }, chunk: { try sink.append($0) })
                try sink.finish()
            } catch { sink.close(); try Task.checkCancellation(); throw error }
        }
        try Task.checkCancellation()
        return try publish(artifact, progress: progress)
    }

    func importFile(_ kind: GemmaModelKind, source: URL,
                    progress: @escaping @Sendable (GemmaInstallProgress) -> Void = { _ in }) throws -> URL {
        try Task.checkCancellation(); guard !busy else { throw GemmaInstallFailure.busy }
        busy = true; defer { busy = false }
        let artifact = catalog(kind)
        guard source.isFileURL, try regularSize(source) == artifact.expectedBytes else { throw GemmaInstallFailure.invalidFile }
        try prepare(artifact)
        if let existing = try verifiedExisting(artifact) { return existing }
        let file = partial(artifact)
        guard source.standardizedFileURL != file.standardizedFileURL else { throw GemmaInstallFailure.invalidFile }
        if FileManager.default.fileExists(atPath: file.path) { try removeRegular(file) }
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw GemmaInstallFailure.invalidFile }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: file)
        do {
            var count: Int64 = 0, lastReport: Int64 = 0
            while let data = try input.read(upToCount: 65_536), !data.isEmpty {
                try Task.checkCancellation()
                guard Int64(data.count) <= artifact.expectedBytes - count else { throw GemmaInstallFailure.oversized }
                try output.write(contentsOf: data); count += Int64(data.count)
                if count - lastReport >= 1_048_576 { lastReport = count; progress(.copying(count)) }
            }
            try output.synchronize(); try output.close()
            guard count == artifact.expectedBytes else { throw GemmaInstallFailure.incomplete }
            progress(.copying(count))
        } catch { try? output.close(); throw error }
        try Task.checkCancellation()
        return try publish(artifact, progress: progress)
    }

    func discardPartial(_ kind: GemmaModelKind) throws {
        guard !busy else { throw GemmaInstallFailure.busy }
        try removeRegular(partial(catalog(kind)))
    }

    func delete(_ kind: GemmaModelKind) throws {
        guard !busy else { throw GemmaInstallFailure.busy }
        let artifact = catalog(kind)
        try removeRegular(partial(artifact))
        try removeRegular(root.appendingPathComponent(artifact.filename))
    }

    private func verifiedExisting(_ artifact: GemmaModelArtifact) throws -> URL? {
        let target = root.appendingPathComponent(artifact.filename)
        guard FileManager.default.fileExists(atPath: target.path) else { return nil }
        do { try verify(artifact, target); return target }
        catch is CancellationError { throw CancellationError() }
        catch { throw GemmaInstallFailure.existingInvalidModel }
    }

    private func publish(_ artifact: GemmaModelArtifact, progress: @Sendable (GemmaInstallProgress) -> Void) throws -> URL {
        let file = partial(artifact), target = root.appendingPathComponent(artifact.filename)
        guard try regularSize(file) == artifact.expectedBytes else { throw GemmaInstallFailure.incomplete }
        progress(.verifying)
        do { try verify(artifact, file) }
        catch is CancellationError { throw CancellationError() }
        catch {
            // A complete corrupt file cannot be resumed; remove only this
            // known staging file so the next explicit download starts at zero.
            try removeRegular(file); throw GemmaInstallFailure.corrupt
        }
        try Task.checkCancellation()
        // Same-volume rename. An existing installed file is never overwritten.
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }

    private func partial(_ artifact: GemmaModelArtifact) -> URL {
        root.appendingPathComponent(".partial-\(artifact.kind.rawValue)", isDirectory: true).appendingPathComponent(artifact.filename)
    }
    private func prepare(_ artifact: GemmaModelArtifact) throws {
        guard root.isFileURL else { throw GemmaInstallFailure.invalidFile }
        for directory in [root, partial(artifact).deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let attributes = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { throw GemmaInstallFailure.invalidFile }
            #if os(iOS)
            var url = directory, values = URLResourceValues(); values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
            #endif
        }
    }
    private func regularSize(_ file: URL) throws -> Int64 {
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true, let bytes = attributes.fileSize else { throw GemmaInstallFailure.invalidFile }
        return Int64(bytes)
    }
    private func removeRegular(_ file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        _ = try regularSize(file)
        try FileManager.default.removeItem(at: file)
    }
}

/// Serializes transport callbacks and closes the real file before the store
/// can verify/publish/delete. Bounded streaming never buffers a model in RAM.
private final class GemmaModelDownloadSink: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private let expected: Int64
    private let requested: Int64
    private var count: Int64
    private var responseSeen = false
    private var lastReport: Int64
    private let progress: @Sendable (GemmaInstallProgress) -> Void
    init(file: URL, expected: Int64, offset: Int64, progress: @escaping @Sendable (GemmaInstallProgress) -> Void) throws {
        if !FileManager.default.fileExists(atPath: file.path) {
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw GemmaInstallFailure.invalidFile }
        }
        let attrs = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, attrs.fileSize == Int(offset) else { throw GemmaInstallFailure.invalidFile }
        self.handle = try FileHandle(forWritingTo: file)
        self.expected = expected; requested = offset; count = offset; lastReport = offset; self.progress = progress
    }
    func receive(_ response: GemmaDownloadResponse) throws {
        lock.lock(); defer { lock.unlock() }
        guard let handle, !responseSeen else { throw GemmaInstallFailure.invalidResponse }
        let offset = try response.writeOffset(requested: requested, expected: expected)
        if offset == 0 { try handle.truncate(atOffset: 0) }
        try handle.seek(toOffset: UInt64(offset)); count = offset; lastReport = offset; responseSeen = true
        progress(.copying(count))
    }
    func append(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        guard let handle, responseSeen else { throw GemmaInstallFailure.invalidResponse }
        guard Int64(data.count) <= expected - count else { throw GemmaInstallFailure.oversized }
        try handle.write(contentsOf: data); count += Int64(data.count)
        if count - lastReport >= 1_048_576 { lastReport = count; progress(.copying(count)) }
    }
    func finish() throws {
        lock.lock(); defer { lock.unlock() }
        guard let handle, responseSeen else { throw GemmaInstallFailure.invalidResponse }
        try handle.synchronize(); try handle.close(); self.handle = nil
        guard count == expected else { throw GemmaInstallFailure.incomplete }
        progress(.copying(count))
    }
    func close() {
        lock.lock(); defer { lock.unlock() }
        try? handle?.close(); handle = nil
    }
    deinit { try? handle?.close() }
}
