import Foundation

/// App-owned files only. No arbitrary filename from the manifest is ever used.
/// Bad/unknown indexes fail closed and are preserved, never replaced by empty data.
public actor LocalLibrary: LibraryRepository {
    public static let maximumPhotoBytes = 20 * 1_024 * 1_024
    private let directory: URL
    private let files = FileManager.default
    private let digest: @Sendable (Data) throws -> String
    private let fileDigest: @Sendable (URL) throws -> String
    private var mutationURL: URL { directory.appendingPathComponent("library-mutation-v1.json") }
    private var indexURL: URL { directory.appendingPathComponent("library-v1.json") }
    /// Production injects CryptoKit SHA-256. Tests can exercise exact file/index
    /// operations without depending on a particular platform's crypto module.
    public init(directory: URL, digest: @escaping @Sendable (Data) throws -> String,
                fileDigest: (@Sendable (URL) throws -> String)? = nil) {
        self.directory = URL(fileURLWithPath: directory.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: true)
        self.digest = digest
        self.fileDigest = fileDigest ?? { try digest(Data(contentsOf: $0, options: .mappedIfSafe)) }
    }

    public func load() throws -> LibrarySnapshot {
        let document = try readDocument()
        try recoverMutation(document)
        var restored = try migrateLegacyAnalyses(document)
        for index in restored.records.indices {
            guard let photo = restored.records[index].conversationPhoto else { continue }
            let filename = "conversation-" + restored.records[index].id.uuidString.lowercased() + ".jpg"
            restored.records[index].conversationPhotoJPEG = try readPhotoBytes(filename: filename, byteCount: photo.byteCount, expectedHash: photo.sha256)
        }
        return restored
    }
    private func readDocument() throws -> LibrarySnapshot {
        try Task.checkCancellation()
        try prepareDirectory()
        guard exists(indexURL) else { return LibrarySnapshot() }
        try requireOwnedFile(indexURL)
        let size = try files.attributesOfItem(atPath: indexURL.path)[.size] as? NSNumber
        guard let size, size.intValue <= 8 * 1_024 * 1_024 else { throw LibraryError.corruptIndex }
        let data = try Data(contentsOf: indexURL)
        let document: LibrarySnapshot
        do { document = try JSONDecoder().decode(LibrarySnapshot.self, from: data) }
        catch { throw LibraryError.corruptIndex }
        guard document.schemaVersion == 1 else { throw LibraryError.unsupportedSchema }
        guard document.photos.count <= 1_000, document.records.count <= 1_000,
              Set(document.photos.map(\.id)).count == document.photos.count,
              Set(document.records.map(\.id)).count == document.records.count,
              Set(document.photos.map(\.sha256)).count == document.photos.count,
              document.photos.allSatisfy({ $0.byteCount > 0 && $0.byteCount <= Self.maximumPhotoBytes &&
              $0.recognizedText.count <= 50_000 && ($0.analysis?.isValid ?? true) && $0.validExportState && matches($0.sha256, "\\A[a-f0-9]{64}\\z") }),
              document.records.allSatisfy(validRecord) else { throw LibraryError.corruptIndex }
        let records = Dictionary(uniqueKeysWithValues: document.records.map { ($0.id, $0) })
        for photo in document.photos {
            if let id = photo.analysisRecordID {
                guard let record = records[id], record.kind == .photo,
                      record.photo?.sourcePhotoID == photo.id, record.photo?.analysis == photo.analysis,
                      record.photo?.sha256 == photo.sha256, record.photo?.byteCount == photo.byteCount else { throw LibraryError.corruptIndex }
            }
        }
        return document
    }

    public func importJPEG(_ data: Data) throws -> LibraryPhoto {
        try Task.checkCancellation()
        guard data.count >= 4, data.count <= Self.maximumPhotoBytes else { throw LibraryError.limitExceeded }
        guard data.starts(with: [0xFF, 0xD8, 0xFF]), data.suffix(2) == Data([0xFF, 0xD9]) else { throw LibraryError.invalidPhoto }
        var document = try load()
        let hash = try hash(data)
        if let existing = document.photos.first(where: { $0.sha256 == hash }) {
            // Verify the duplicate's managed file still exists and is intact.
            _ = try photoData(id: existing.id)
            return existing
        }
        guard document.photos.count < 1_000 else { throw LibraryError.limitExceeded }
        let photo = LibraryPhoto(id: UUID(), createdAt: Date(), sha256: hash, byteCount: data.count, recognizedText: "")
        let url = directory.appendingPathComponent(photo.filename)
        let original = document
        document.photos.insert(photo, at: 0)
        try mutate(from: original, to: document) { try write(data, to: url) }
        return photo
    }

    public func photoData(id: UUID) throws -> Data {
        let document = try load()
        guard let photo = document.photos.first(where: { $0.id == id }) else { throw LibraryError.missingPhoto }
        return try readPhotoBytes(filename: photo.filename, byteCount: photo.byteCount, expectedHash: photo.sha256)
    }
    public func markPhotoAlreadySaved(id: UUID, identifier: String) async throws {
        guard ImportedCapture.validIdentifier(identifier) else { throw PhotoExportFailure.unknownOutcome }
        var document = try load()
        guard let index = document.photos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingPhoto }
        document.photos[index].exportState = .saved
        document.photos[index].exportAttempt = nil
        document.photos[index].photosIdentifier = identifier
        try persist(document)
    }
    public func beginPhotoExport(id: UUID) async throws -> UUID? {
        try Task.checkCancellation()
        var document = try load()
        guard let index = document.photos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingPhoto }
        switch document.photos[index].exportState {
        case .saved: return nil
        // shortcut: interrupted iPhone receipts remain blocked; add Photos reconciliation before retrying.
        case .pending: throw PhotoExportFailure.unknownOutcome
        case .notRequested, .retryable: break
        }
        let attempt = UUID()
        document.photos[index].exportState = .pending
        document.photos[index].exportAttempt = attempt
        try persist(document)
        return attempt
    }
    public func finishPhotoExport(id: UUID, attempt: UUID, outcome: CaptureExportOutcome) async throws {
        var document = try load()
        guard let index = document.photos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingPhoto }
        guard document.photos[index].exportState == .pending,
              document.photos[index].exportAttempt == attempt else { throw PhotoExportFailure.unknownOutcome }
        switch outcome {
        case .saved(let identifier):
            guard ImportedCapture.validIdentifier(identifier) else { throw PhotoExportFailure.unknownOutcome }
            document.photos[index].exportState = .saved
            document.photos[index].exportAttempt = nil
            document.photos[index].photosIdentifier = identifier
        case .notSaved:
            document.photos[index].exportState = .retryable
            document.photos[index].exportAttempt = nil
        case .unknown: return
        }
        try persist(document)
    }
    public func recordPhotoData(id: UUID) throws -> Data {
        let document = try load()
        guard let record = document.records.first(where: { $0.id == id }), let photo = record.photo,
              let filename = record.photoFilename else { throw LibraryError.missingPhoto }
        return try readPhotoBytes(filename: filename, byteCount: photo.byteCount, expectedHash: photo.sha256)
    }
    /// The capture adapter must validate AAC audio tracks/duration before this
    /// call. Core independently verifies complete container, size and digest.
    public func saveVoiceMemo(_ record: LibraryRecord, source: URL) throws {
        try Task.checkCancellation()
        guard record.kind == .voiceMemo, validRecord(record), let audio = record.audio,
              let filename = record.audioFilename else { throw LibraryError.invalidRecord }
        var document = try load()
        if let existing = document.records.first(where: { $0.id == record.id }) {
            guard existing == record else { throw LibraryError.invalidRecord }
            _ = try recordAudioURL(id: record.id); return
        }
        guard document.records.count < 1_000 else { throw LibraryError.limitExceeded }
        try validateAudio(source, metadata: audio)
        let original = document
        document.records.append(record); document.records.sort { $0.createdAt > $1.createdAt }
        try mutate(from: original, to: document) {
            // A mapped read plus atomic write keeps partial destinations out of
            // the committed namespace. The draft remains intact on all failures.
            try write(Data(contentsOf: source, options: .mappedIfSafe), to: directory.appendingPathComponent(filename))
        }
    }
    public func recordAudioURL(id: UUID) throws -> URL {
        let document = try load()
        guard let record = document.records.first(where: { $0.id == id }), let audio = record.audio,
              let filename = record.audioFilename else { throw LibraryError.invalidRecord }
        let file = directory.appendingPathComponent(filename)
        try requireOwnedFile(file); try validateAudio(file, metadata: audio)
        return file
    }

    public func saveRecognizedText(_ text: String, photoID: UUID) throws {
        try Task.checkCancellation()
        guard text.count <= 50_000 else { throw LibraryError.limitExceeded }
        var document = try load()
        guard let index = document.photos.firstIndex(where: { $0.id == photoID }) else { throw LibraryError.missingPhoto }
        document.photos[index].recognizedText = text
        try persist(document)
    }

    public func savePhotoAnalysis(_ analysis: SavedPhotoAnalysis, recognizedText: String, photoID: UUID) throws {
        try Task.checkCancellation()
        guard analysis.isValid, recognizedText.count <= 50_000 else { throw LibraryError.invalidRecord }
        var document = try load()
        guard let index = document.photos.firstIndex(where: { $0.id == photoID }) else { throw LibraryError.missingPhoto }
        guard document.records.count < 1_000 else { throw LibraryError.limitExceeded }
        let source = document.photos[index]
        let data = try readPhotoBytes(filename: source.filename, byteCount: source.byteCount, expectedHash: source.sha256)
        let record = makePhotoRecord(source: source, analysis: analysis, recognizedText: recognizedText)
        let target = directory.appendingPathComponent(record.photoFilename!)
        guard !document.records.contains(where: { $0.id == record.id }) else { throw LibraryError.unsafePath }
        let original = document
        document.records.append(record)
        document.records.sort { $0.createdAt == $1.createdAt ? $0.id.uuidString > $1.id.uuidString : $0.createdAt > $1.createdAt }
        document.photos[index].recognizedText = recognizedText
        document.photos[index].analysis = analysis
        document.photos[index].analysisRecordID = record.id
        try mutate(from: original, to: document) { try write(data, to: target) }
    }

    public func deletePhoto(id: UUID) throws {
        try Task.checkCancellation()
        var document = try load()
        guard document.photos.contains(where: { $0.id == id }) else { return }
        let original = document
        document.photos.removeAll { $0.id == id }
        try mutate(from: original, to: document) {}
    }
    public func saveRecord(_ record: LibraryRecord) throws {
        try Task.checkCancellation()
        guard validRecord(record), record.kind != .photo, record.audio == nil else { throw LibraryError.invalidRecord }
        var document = try load()
        let previous = document.records.first { $0.id == record.id }
        guard previous?.kind != .photo, previous?.audio == nil else { throw LibraryError.invalidRecord }
        if let previousPhoto = previous?.conversationPhoto {
            guard record.conversationPhoto == previousPhoto,
                  record.conversationPhotoJPEG == previous?.conversationPhotoJPEG else { throw LibraryError.invalidRecord }
        } else if record.conversationPhoto != nil { throw LibraryError.invalidRecord }
        let original = document
        var stored = record
        let capturedJPEG = previous?.conversationPhoto == nil ? record.conversationPhotoJPEG : nil
        if let capturedJPEG {
            stored.conversationPhoto = LibraryConversationPhoto(sha256: try hash(capturedJPEG), byteCount: capturedJPEG.count)
        }
        stored.conversationPhotoJPEG = nil
        document.records.removeAll { $0.id == record.id }
        guard document.records.count < 1_000 else { throw LibraryError.limitExceeded }
        document.records.append(stored)
        document.records.sort { $0.createdAt > $1.createdAt }
        if let capturedJPEG {
            try mutate(from: original, to: document) {
                try write(capturedJPEG, to: directory.appendingPathComponent("conversation-" + record.id.uuidString.lowercased() + ".jpg"))
            }
        } else { try persist(document) }
    }
    public func deleteRecord(id: UUID) throws {
        try Task.checkCancellation()
        var document = try load()
        guard document.records.contains(where: { $0.id == id }) else { return }
        let original = document
        document.records.removeAll { $0.id == id }
        for index in document.photos.indices where document.photos[index].analysisRecordID == id {
            let source = document.photos[index].id
            let latest = document.records.filter { $0.photo?.sourcePhotoID == source }.sorted {
                $0.createdAt == $1.createdAt ? $0.id.uuidString > $1.id.uuidString : $0.createdAt > $1.createdAt
            }.first
            document.photos[index].analysisRecordID = latest?.id
            document.photos[index].analysis = latest?.photo?.analysis
            document.photos[index].recognizedText = latest?.transcript ?? ""
        }
        if original.records.contains(where: { $0.id == id && ($0.photo != nil || $0.audio != nil || $0.conversationPhoto != nil) }) {
            try mutate(from: original, to: document) {}
        } else { try persist(document) }
    }
    /// Restores a cloud copy under its original ID after a reinstall. Existing IDs are
    /// kept as they are. Conversation photo bytes were never uploaded, so only the text
    /// part of such a record returns. New files are verified through `mutate`.
    @discardableResult
    public func restoreRecord(_ incoming: LibraryRecord, photoJPEG: Data?, audioFile: URL?) throws -> Bool {
        try Task.checkCancellation()
        var record = incoming
        record.conversationPhoto = nil
        record.conversationPhotoJPEG = nil
        guard validRecord(record) else { throw LibraryError.invalidRecord }
        var document = try load()
        guard !document.records.contains(where: { $0.id == record.id }) else { return false }
        guard document.records.count < 1_000 else { throw LibraryError.limitExceeded }
        let original = document
        document.records.append(record)
        document.records.sort { $0.createdAt == $1.createdAt ? $0.id.uuidString > $1.id.uuidString : $0.createdAt > $1.createdAt }
        if let photo = record.photo, let filename = record.photoFilename {
            guard let photoJPEG, photoJPEG.count == photo.byteCount, try hash(photoJPEG) == photo.sha256 else { throw LibraryError.invalidPhoto }
            try mutate(from: original, to: document) { try write(photoJPEG, to: directory.appendingPathComponent(filename)) }
        } else if let audio = record.audio, let filename = record.audioFilename {
            guard let audioFile else { throw LibraryError.invalidRecord }
            // Reject a mismatched file before `mutate` writes its intent: a file that fails the
            // post-write check would leave an intent that recovery refuses to discard.
            try validateRestoredAudio(audioFile, metadata: audio)
            try mutate(from: original, to: document) {
                try write(Data(contentsOf: audioFile, options: .mappedIfSafe), to: directory.appendingPathComponent(filename))
            }
        } else {
            try persist(document)
        }
        return true
    }

    /// Restores a cloud photo under its original ID. An analysis link survives only
    /// when its record is already present, so the index never points at a missing
    /// record and legacy migration never invents a duplicate record.
    @discardableResult
    public func restorePhoto(_ incoming: LibraryPhoto, jpeg: Data) throws -> Bool {
        try Task.checkCancellation()
        var document = try load()
        guard !document.photos.contains(where: { $0.id == incoming.id || $0.sha256 == incoming.sha256 }) else { return false }
        guard document.photos.count < 1_000 else { throw LibraryError.limitExceeded }
        guard jpeg.count == incoming.byteCount, jpeg.count >= 4, jpeg.count <= Self.maximumPhotoBytes,
              jpeg.starts(with: [0xFF, 0xD8, 0xFF]), jpeg.suffix(2) == Data([0xFF, 0xD9]), try hash(jpeg) == incoming.sha256,
              // The same limits `readDocument` enforces, so a restored photo can never make
              // the whole index unreadable.
              incoming.recognizedText.count <= 50_000, incoming.analysis?.isValid ?? true else { throw LibraryError.invalidPhoto }
        var photo = incoming
        if let recordID = photo.analysisRecordID {
            let linked = document.records.contains {
                $0.id == recordID && $0.kind == .photo && $0.photo?.sourcePhotoID == photo.id &&
                $0.photo?.analysis == photo.analysis && $0.photo?.sha256 == photo.sha256 && $0.photo?.byteCount == photo.byteCount
            }
            if !linked { photo.analysisRecordID = nil; photo.analysis = nil }
        } else {
            photo.analysis = nil
        }
        // A pending Photos export keeps its state: it stays blocked until Photos is checked,
        // so the same photo is never submitted to Photos a second time.
        guard photo.validExportState else { throw LibraryError.invalidPhoto }
        let original = document
        document.photos.append(photo)
        document.photos.sort { $0.createdAt > $1.createdAt }
        try mutate(from: original, to: document) { try write(jpeg, to: directory.appendingPathComponent(photo.filename)) }
        return true
    }

    /// `validateAudio` checks for a file inside the library; a restored file still sits in
    /// the temporary folder, so only its content is checked here.
    private func validateRestoredAudio(_ url: URL, metadata: LibraryRecordAudio) throws {
        guard metadata.valid, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              let size = try files.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
              size.intValue == metadata.byteCount else { throw LibraryError.invalidRecord }
        try CompleteMediaContainer.validateISOFile(url)
        guard try fileDigest(url) == metadata.sha256 else { throw LibraryError.invalidRecord }
    }

    private func validRecord(_ record: LibraryRecord) -> Bool {
        record.isValidForStorage
    }
    private func hash(_ data: Data) throws -> String {
        let value = try digest(data)
        guard matches(value, "\\A[a-f0-9]{64}\\z") else { throw LibraryError.invalidPhoto }
        return value
    }
    private func readPhotoBytes(filename: String, byteCount: Int, expectedHash: String) throws -> Data {
        let url = directory.appendingPathComponent(filename)
        try requireOwnedFile(url)
        guard let size = try files.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
              size.intValue == byteCount else { throw LibraryError.invalidPhoto }
        let data = try Data(contentsOf: url)
        guard try hash(data) == expectedHash else { throw LibraryError.invalidPhoto }
        return data
    }
    private func makePhotoRecord(source: LibraryPhoto, analysis: SavedPhotoAnalysis, recognizedText: String) -> LibraryRecord {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "M월 d일 HH:mm"
        return LibraryRecord(createdAt: analysis.analyzedAt, kind: .photo,
            title: "사진 기록 " + formatter.string(from: analysis.analyzedAt), transcript: recognizedText, summary: analysis.answer.text,
            photo: LibraryRecordPhoto(sourcePhotoID: source.id, sha256: source.sha256, byteCount: source.byteCount, analysis: analysis))
    }
    /// Upgrade all legacy caches in one index commit; a pending intent names
    /// every new copy so a restart can roll back a partially written batch.
    private func migrateLegacyAnalyses(_ original: LibrarySnapshot) throws -> LibrarySnapshot {
        let indices = original.photos.indices.filter { original.photos[$0].analysis != nil && original.photos[$0].analysisRecordID == nil }
        guard !indices.isEmpty else { return original }
        guard original.records.count + indices.count <= 1_000 else { throw LibraryError.limitExceeded }
        var document = original
        var copies: [(LibraryPhoto, LibraryRecord)] = []
        for index in indices {
            let source = document.photos[index]
            let record = makePhotoRecord(source: source, analysis: source.analysis!, recognizedText: source.recognizedText)
            guard !document.records.contains(where: { $0.id == record.id }) else { throw LibraryError.unsafePath }
            document.records.append(record); document.photos[index].analysisRecordID = record.id
            copies.append((source, record))
        }
        document.records.sort { $0.createdAt == $1.createdAt ? $0.id.uuidString > $1.id.uuidString : $0.createdAt > $1.createdAt }
        try mutate(from: original, to: document) {
            for (source, record) in copies {
                try Task.checkCancellation()
                let data = try readPhotoBytes(filename: source.filename, byteCount: source.byteCount, expectedHash: source.sha256)
                try write(data, to: directory.appendingPathComponent(record.photoFilename!))
            }
        }
        return document
    }

    /// The app uses one LocalLibrary actor per directory. Recovery runs before
    /// any read/mutation. Unknown/corrupt state is preserved rather than guessed.
    private func mutate(from original: LibrarySnapshot, to document: LibrarySnapshot, create: () throws -> Void) throws {
        let before = Set(LibraryManagedFile.inventory(original)), after = Set(LibraryManagedFile.inventory(document))
        let created = Array(after.subtracting(before)), removed = Array(before.subtracting(after))
        let data = try encoded(document)
        let mutation = LibraryMutation(beforeIndexSHA256: try indexDigest(), afterIndexSHA256: try hash(data), created: created, removed: removed)
        guard mutation.valid, !exists(mutationURL) else { throw LibraryError.corruptIndex }
        for file in created { guard !exists(directory.appendingPathComponent(file.filename)) else { throw LibraryError.unsafePath } }
        // Verify deletions before the commit too. Missing old files may be legacy
        // interrupted deletions, but changed/foreign files must never be removed.
        for file in removed { try validateIfPresent(file) }
        let intent = try JSONEncoder().encode(mutation)
        guard intent.count <= 512 * 1_024 else { throw LibraryError.limitExceeded }
        try write(intent, to: mutationURL)
        do {
            try create()
            for file in created { try validateManagedFile(file) }
            try Task.checkCancellation()
            try write(data, to: indexURL)
        } catch {
            // A cancelled task may leave recovery for the next uncancelled load.
            try? recoverMutation(readDocument())
            throw error
        }
        do { try recoverMutation(document) }
        catch { throw LibraryError.cleanupPending }
    }
    private func recoverMutation(_ document: LibrarySnapshot) throws {
        guard exists(mutationURL) else { return }
        try requireOwnedFile(mutationURL)
        guard let size = try files.attributesOfItem(atPath: mutationURL.path)[.size] as? NSNumber,
              size.intValue <= 512 * 1_024 else { throw LibraryError.corruptIndex }
        let mutation: LibraryMutation
        do { mutation = try JSONDecoder().decode(LibraryMutation.self, from: Data(contentsOf: mutationURL)) }
        catch { throw LibraryError.corruptIndex }
        guard mutation.valid else { throw LibraryError.corruptIndex }
        let current = try indexDigest(), live = Set(LibraryManagedFile.inventory(document))
        let discard: [LibraryManagedFile], retained: [LibraryManagedFile]
        if current == mutation.beforeIndexSHA256 { discard = mutation.created; retained = mutation.removed }
        else if current == mutation.afterIndexSHA256 { discard = mutation.removed; retained = mutation.created }
        else { throw LibraryError.corruptIndex }
        let names = Set(live.map(\.filename))
        guard discard.allSatisfy({ !names.contains($0.filename) }), retained.allSatisfy({ live.contains($0) }) else { throw LibraryError.corruptIndex }
        if current == mutation.afterIndexSHA256 {
            for file in mutation.created { try validateManagedFile(file) }
        }
        // Check the entire set before deleting anything. If bytes changed or a
        // path was replaced by a directory/symlink, retain intent and all evidence.
        for file in discard { try validateIfPresent(file) }
        for file in discard {
            let url = directory.appendingPathComponent(file.filename)
            if exists(url) { try files.removeItem(at: url) }
        }
        try files.removeItem(at: mutationURL)
    }
    private func validateIfPresent(_ file: LibraryManagedFile) throws {
        if exists(directory.appendingPathComponent(file.filename)) {
            try validateManagedFile(file)
        }
    }
    private func validateManagedFile(_ file: LibraryManagedFile) throws {
        if file.kind == .voiceMemo {
            let url = directory.appendingPathComponent(file.filename)
            try requireOwnedFile(url)
            try validateAudio(url, metadata: LibraryRecordAudio(sha256: file.sha256, byteCount: file.byteCount))
        } else { _ = try readPhotoBytes(filename: file.filename, byteCount: file.byteCount, expectedHash: file.sha256) }
    }
    private func validateAudio(_ url: URL, metadata: LibraryRecordAudio) throws {
        guard metadata.valid, (try? files.destinationOfSymbolicLink(atPath: url.path)) == nil,
              url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL,
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              let size = try files.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
              size.intValue == metadata.byteCount else { throw LibraryError.invalidRecord }
        try CompleteMediaContainer.validateISOFile(url)
        guard try fileDigest(url) == metadata.sha256 else { throw LibraryError.invalidRecord }
    }
    private func indexDigest() throws -> String? {
        guard exists(indexURL) else { return nil }
        try requireOwnedFile(indexURL)
        guard let size = try files.attributesOfItem(atPath: indexURL.path)[.size] as? NSNumber,
              size.intValue <= 8 * 1_024 * 1_024 else { throw LibraryError.corruptIndex }
        return try hash(Data(contentsOf: indexURL))
    }
    private func exists(_ url: URL) -> Bool {
        files.fileExists(atPath: url.path) || (try? files.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
    private func prepareDirectory() throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        guard directory.resolvingSymlinksInPath().standardizedFileURL == directory else { throw LibraryError.unsafePath }
    }
    private func requireOwnedFile(_ url: URL) throws {
        guard url.deletingLastPathComponent().standardizedFileURL == directory,
              url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL,
              (try? files.destinationOfSymbolicLink(atPath: url.path)) == nil,
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw LibraryError.unsafePath }
    }
    private func encoded(_ document: LibrarySnapshot) throws -> Data {
        let data = try JSONEncoder().encode(document)
        guard data.count <= 8 * 1_024 * 1_024 else { throw LibraryError.limitExceeded }
        return data
    }
    private func persist(_ document: LibrarySnapshot) throws { try write(encoded(document), to: indexURL) }
    private func write(_ data: Data, to url: URL) throws {
        guard url.deletingLastPathComponent().standardizedFileURL == directory else { throw LibraryError.unsafePath }
        if exists(url) { try requireOwnedFile(url) }
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
