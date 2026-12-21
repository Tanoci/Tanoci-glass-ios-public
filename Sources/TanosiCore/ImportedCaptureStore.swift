import Foundation

/// App-owned original bytes, separate from the camera's normalized JPEG library.
/// The production hasher streams SHA-256; tests inject a deterministic file hasher.
public actor ImportedCaptureStore {
    private struct Index: Codable {
        var version = 1
        var captures: [ImportedCapture] = []
        /// Glasses file names the user deleted in the app (#428). Glasses imports skip them
        /// so a deleted photo or video is not downloaded again. Older index files have none.
        var dismissedSourceNames: [String] = []
        init() {}
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            version = try values.decode(Int.self, forKey: .version)
            captures = try values.decode([ImportedCapture].self, forKey: .captures)
            dismissedSourceNames = try values.decodeIfPresent([String].self, forKey: .dismissedSourceNames) ?? []
        }
    }
    public static let maximumEntries = 4_096
    private let directory: URL
    private let temporaryDirectory: URL
    private let digest: @Sendable (URL) throws -> String
    private let files = FileManager.default
    #if os(iOS)
    private var backgroundPrepared: Set<UUID> = []
    #endif
    private var indexURL: URL { directory.appendingPathComponent("captures-v1.json") }
    public init(directory: URL, temporaryDirectory: URL, digest: @escaping @Sendable (URL) throws -> String) {
        self.directory = directory.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        self.temporaryDirectory = temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        self.digest = digest
    }
    public func load() throws -> [ImportedCapture] { try readIndex().captures }
    /// Saved captures and the glasses names the user deleted (#428), read in one pass.
    public func loadForImport() throws -> (captures: [ImportedCapture], dismissed: Set<String>) {
        let index = try readIndex()
        return (index.captures, Set(index.dismissedSourceNames))
    }
    /// Drops deleted names the glasses no longer list (#428), so a reused name after the
    /// glasses are cleared is imported again. Writes only when something changes.
    public func pruneDismissed(keeping names: Set<String>) throws {
        var index = try readIndex()
        let kept = index.dismissedSourceNames.filter { names.contains($0) || names.contains(Self.glassesName(fromAccepted: $0)) }
        guard kept.count != index.dismissedSourceNames.count else { return }
        index.dismissedSourceNames = kept
        try persist(index)
    }
    /// A converted Allwinner video is saved as "<glasses name>.mp4" (#428).
    private static func glassesName(fromAccepted name: String) -> String {
        name.hasSuffix(".mp4") ? String(name.dropLast(4)) : name
    }
    /// Older v1 originals used complete protection. Migrate only validated,
    /// indexed local originals before starting a batch, so a protection failure
    /// cannot consume each file's automatic retry budget. Bytes are unchanged.
    public func prepareForBackgroundExport() throws {
        #if os(iOS)
        let index = try readIndex()
        for capture in index.captures where capture.canAutomaticallyExport && !backgroundPrepared.contains(capture.id) {
            let url = directory.appendingPathComponent(capture.filename)
            // Missing/unsafe originals are handled by normal per-file validation;
            // never follow a substituted link while changing protection.
            do { try regular(url, parent: directory) } catch { continue }
            try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
            backgroundPrepared.insert(capture.id)
        }
        #endif
    }
    /// Caller has decoded/inspected the format before committing. Transfer receipt
    /// alone is not a decoder receipt. This verifies original bytes during copy.
    public func accept(temporary: URL, sourceName: String, format: CaptureFormat,
                       byteCount: Int64, durationMillis: Int64?, playbackReady: Bool) throws -> ImportedCapture {
        try Task.checkCancellation()
        let source = temporary.standardizedFileURL
        guard source.deletingLastPathComponent().standardizedFileURL.path == temporaryDirectory.path,
              source.lastPathComponent.hasPrefix("tanoci-glasses-"), source.pathExtension == "part" else { throw CaptureStoreFailure.unsafePath }
        try regular(source, parent: temporaryDirectory)
        guard try size(source) == byteCount, byteCount > 0, byteCount <= format.maximumBytes else { throw CaptureStoreFailure.invalidMedia }
        let hash = try digest(source)
        let capture = ImportedCapture(sourceName: sourceName, format: format, sha256: hash, byteCount: byteCount,
                                      durationMillis: durationMillis, playbackReady: playbackReady)
        guard capture.valid else { throw CaptureStoreFailure.invalidMedia }
        var index = try readIndex()
        if let existing = index.captures.first(where: { $0.sha256 == hash }) {
            guard existing.format == format, existing.byteCount == byteCount else { throw CaptureStoreFailure.invalidMedia }
            _ = try file(id: existing.id)
            return existing
        }
        guard index.captures.count < Self.maximumEntries else { throw CaptureStoreFailure.limit }
        let destination = directory.appendingPathComponent(capture.filename)
        guard !files.fileExists(atPath: destination.path) else { throw CaptureStoreFailure.unsafePath }
        var committed = false
        defer { if !committed { try? files.removeItem(at: destination) } }
        try copy(source, to: destination, expected: byteCount)
        guard try digest(destination) == hash else { throw CaptureStoreFailure.invalidMedia }
        try Task.checkCancellation()
        index.captures.insert(capture, at: 0)
        index.dismissedSourceNames.removeAll { $0 == sourceName }
        try persist(index)
        committed = true
        // After the index commit a cancellation cannot erase a durable receipt.
        return capture
    }
    /// Restores a cloud backup under its original ID after a reinstall. The Photos export
    /// state is kept as it was: a saved receipt prevents a second save, and a pending one
    /// keeps its attempt so the usual Photos check runs before anything is submitted again.
    @discardableResult
    public func restore(_ incoming: ImportedCapture, from source: URL) throws -> Bool {
        try Task.checkCancellation()
        let capture = incoming
        guard capture.valid else { throw CaptureStoreFailure.invalidMedia }
        var index = try readIndex()
        guard !index.captures.contains(where: { $0.id == capture.id || $0.sha256 == capture.sha256 }) else { return false }
        guard index.captures.count < Self.maximumEntries else { throw CaptureStoreFailure.limit }
        guard source.isFileURL, try size(source) == capture.byteCount else { throw CaptureStoreFailure.invalidMedia }
        let destination = directory.appendingPathComponent(capture.filename)
        index.captures.append(capture)
        index.captures.sort { $0.importedAt > $1.importedAt }
        if files.fileExists(atPath: destination.path) {
            try regular(destination, parent: directory)
            // An earlier restore copied the file but stopped before the index: keep it.
            if try size(destination) == capture.byteCount, try digest(destination) == capture.sha256 {
                try persist(index)
                return true
            }
            // A different leftover: set it aside, and put it back if this restore fails.
            let leftover = directory.appendingPathComponent(".restore-\(UUID().uuidString)")
            try files.moveItem(at: destination, to: leftover)
            do {
                try copyRestored(source, to: destination, capture: capture, index: index)
            } catch {
                try? files.moveItem(at: leftover, to: destination)
                throw error
            }
            try? files.removeItem(at: leftover)
            return true
        }
        try copyRestored(source, to: destination, capture: capture, index: index)
        return true
    }
    private func copyRestored(_ source: URL, to destination: URL, capture: ImportedCapture, index: Index) throws {
        var committed = false
        defer { if !committed { try? files.removeItem(at: destination) } }
        try copy(source, to: destination, expected: capture.byteCount)
        guard try digest(destination) == capture.sha256 else { throw CaptureStoreFailure.invalidMedia }
        try Task.checkCancellation()
        try persist(index)
        committed = true
    }
    public func file(id: UUID) throws -> URL {
        guard let value = try readIndex().captures.first(where: { $0.id == id }) else { throw CaptureStoreFailure.missing }
        let url = directory.appendingPathComponent(value.filename)
        try regular(url, parent: directory)
        guard try size(url) == value.byteCount, try digest(url) == value.sha256 else { throw CaptureStoreFailure.invalidMedia }
        return url
    }
    /// Removes the app-owned original only. A copy already exported to Photos is unaffected.
    public func delete(id: UUID) throws {
        try Task.checkCancellation()
        var index = try readIndex()
        guard let position = index.captures.firstIndex(where: { $0.id == id }) else { throw CaptureStoreFailure.missing }
        let capture = index.captures[position]
        guard capture.exportState != .pending else { throw CaptureStoreFailure.exportUncertain }
        let original = directory.appendingPathComponent(capture.filename)
        try regular(original, parent: directory)
        let staged = directory.appendingPathComponent(".deleting-\(UUID().uuidString)")
        try files.moveItem(at: original, to: staged)
        index.captures.remove(at: position)
        // Remember the glasses name so the next import does not bring it back (#428).
        index.dismissedSourceNames.removeAll { $0 == capture.sourceName }
        index.dismissedSourceNames.append(capture.sourceName)
        if index.dismissedSourceNames.count > Self.maximumEntries {
            index.dismissedSourceNames.removeFirst(index.dismissedSourceNames.count - Self.maximumEntries)
        }
        do { try persist(index) }
        catch {
            try? files.moveItem(at: staged, to: original)
            throw error
        }
        try files.removeItem(at: staged)
    }
    /// nil = already has a durable successful Photos receipt. A previous pending
    /// operation stays uncertain after relaunch and is never auto-submitted again.
    public func beginExport(id: UUID, resetRetryBudget: Bool = false) throws -> UUID? {
        try Task.checkCancellation()
        var index = try readIndex()
        guard let position = index.captures.firstIndex(where: { $0.id == id }) else { throw CaptureStoreFailure.missing }
        let value = index.captures[position]
        guard value.format.exportableToPhotos else { throw CaptureStoreFailure.notExportable }
        if value.exportState == .saved { return nil }
        guard value.exportState != .pending else { throw CaptureStoreFailure.exportUncertain }
        guard resetRetryBudget || value.exportAttempts < ImportedCapture.automaticAttemptLimit else { throw CaptureStoreFailure.retryLimit }
        _ = try file(id: id)
        let attempt = UUID()
        index.captures[position].exportState = .pending; index.captures[position].exportAttempt = attempt
        index.captures[position].exportAttempts = resetRetryBudget ? 1 : value.exportAttempts + 1
        try persist(index)
        return attempt
    }
    /// A missing/corrupt local source must not schedule unbounded background jobs.
    /// It has not been submitted to Photos; an explicit retry can start a new budget.
    public func recordExportPreparationFailure(id: UUID, resetRetryBudget: Bool) throws {
        var index = try readIndex()
        guard let position = index.captures.firstIndex(where: { $0.id == id }) else { throw CaptureStoreFailure.missing }
        let value = index.captures[position]
        guard value.format.exportableToPhotos, value.exportState == .notRequested || value.exportState == .retryable else {
            throw CaptureStoreFailure.staleExport
        }
        index.captures[position].exportState = .retryable
        index.captures[position].exportAttempts = resetRetryBudget ? 1 : min(ImportedCapture.automaticAttemptLimit, value.exportAttempts + 1)
        try persist(index)
    }
    /// Never check Task cancellation after Photos committed; its actual receipt
    /// must be persisted even when the originating screen has disappeared.
    public func finishExport(id: UUID, attempt: UUID, outcome: CaptureExportOutcome) throws {
        var index = try readIndex()
        guard let position = index.captures.firstIndex(where: { $0.id == id }) else { throw CaptureStoreFailure.missing }
        guard index.captures[position].exportState == .pending, index.captures[position].exportAttempt == attempt else {
            throw CaptureStoreFailure.staleExport
        }
        switch outcome {
        case .saved(let identifier):
            guard ImportedCapture.validIdentifier(identifier) else { throw CaptureStoreFailure.exportUncertain }
            index.captures[position].exportState = .saved
            index.captures[position].exportAttempt = nil; index.captures[position].photosIdentifier = identifier
        case .notSaved:
            index.captures[position].exportState = .retryable; index.captures[position].exportAttempt = nil
        case .unknown: return
        }
        try persist(index)
    }
    private func readIndex() throws -> Index {
        try prepare()
        guard files.fileExists(atPath: indexURL.path) else { return Index() }
        try regular(indexURL, parent: directory)
        guard try size(indexURL) <= 8 * 1_024 * 1_024 else { throw CaptureStoreFailure.corruptIndex }
        let index: Index
        do { index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: indexURL)) }
        catch { throw CaptureStoreFailure.corruptIndex }
        guard index.version == 1 else { throw CaptureStoreFailure.unsupportedSchema }
        guard index.captures.count <= Self.maximumEntries, index.captures.allSatisfy(\.valid),
              Set(index.captures.map(\.id)).count == index.captures.count,
              Set(index.captures.map(\.sha256)).count == index.captures.count else { throw CaptureStoreFailure.corruptIndex }
        #if os(iOS)
        try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: indexURL.path)
        #endif
        return index
    }
    private func prepare() throws {
        guard directory.isFileURL, temporaryDirectory.isFileURL else { throw CaptureStoreFailure.unsafePath }
        #if os(iOS)
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        #else
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        #endif
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.path,
              try files.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else { throw CaptureStoreFailure.unsafePath }
        #if os(iOS)
        try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
        #endif
    }
    private func regular(_ url: URL, parent: URL) throws {
        guard url.isFileURL, url.deletingLastPathComponent().standardizedFileURL.path == parent.path,
              url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path,
              try files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else { throw CaptureStoreFailure.unsafePath }
    }
    private func size(_ url: URL) throws -> Int64 {
        guard let value = try files.attributesOfItem(atPath: url.path)[.size] as? NSNumber else { throw CaptureStoreFailure.storage }
        return value.int64Value
    }
    private func copy(_ source: URL, to destination: URL, expected: Int64) throws {
        #if os(iOS)
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        let attributes: [FileAttributeKey: Any] = [:]
        #endif
        guard files.createFile(atPath: destination.path, contents: nil, attributes: attributes) else { throw CaptureStoreFailure.storage }
        let input = try FileHandle(forReadingFrom: source), output = try FileHandle(forWritingTo: destination)
        defer { try? input.close(); try? output.close() }
        var budget = try GlassesMediaByteBudget(expected: expected, maximum: expected)
        while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation(); try budget.append(count: chunk.count); try output.write(contentsOf: chunk)
        }
        try budget.finish(); try output.synchronize()
        guard try size(destination) == expected else { throw CaptureStoreFailure.storage }
    }
    private func persist(_ index: Index) throws {
        if files.fileExists(atPath: indexURL.path) { try regular(indexURL, parent: directory) }
        let bytes = try JSONEncoder().encode(index)
        guard bytes.count <= 8 * 1_024 * 1_024 else { throw CaptureStoreFailure.limit }
        #if os(iOS)
        try bytes.write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try bytes.write(to: indexURL, options: .atomic)
        #endif
    }
}
