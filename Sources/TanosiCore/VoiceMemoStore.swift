import Foundation

public protocol VoiceMemoRecordStoring: Sendable {
    func saveVoiceMemo(_ record: LibraryRecord, source: URL) async throws
    func recordAudioURL(id: UUID) async throws -> URL
}
extension LocalLibrary: VoiceMemoRecordStoring {}

public protocol VoiceMemoSummarizing: Sendable {
    func summarizeVoiceMemo(transcript: String) async throws -> String
}

public struct ExtractiveVoiceMemoSummarizer: VoiceMemoSummarizing {
    public init() {}
    public func summarizeVoiceMemo(transcript: String) async throws -> String {
        try Task.checkCancellation()
        return VoiceMemoPolicy.fallbackSummary(transcript)
    }
}

public enum VoiceMemoPolicy {
    public static func title(_ text: String, startedAt: Date, timeZone: TimeZone = .current) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 200, startedAt.timeIntervalSince1970.isFinite else { throw LibraryError.invalidRecord }
        if !trimmed.isEmpty { return trimmed }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "ko_KR"); formatter.timeZone = timeZone
        formatter.dateFormat = "M월 d일 HH:mm"
        return "음성 메모 " + formatter.string(from: startedAt)
    }
    /// Android's deterministic MockAIProvider branch. This is an excerpt, not
    /// an implemented language-model inference path; no tasks are invented.
    public static func fallbackSummary(_ transcript: String) -> String {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "임시 AI 요약을 만들지 못했습니다." }
        var prefix = "", count = 0
        for scalar in trimmed.unicodeScalars {
            let width = scalar.value > 0xffff ? 2 : 1
            guard count + width <= 120 else { break }
            prefix.unicodeScalars.append(scalar); count += width
        }
        return "기록 내용을 요약하면 " + prefix + "입니다."
    }
}

public struct VoiceMemoDraft: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let startedAt: Date
    public fileprivate(set) var published = false
}

/// AAC capture is written by the platform adapter to this actor's reserved URL.
/// A finalized draft is published with a stable record ID. Failed persistence
/// retains the draft; a confirmed library copy precedes any draft cleanup.
public actor VoiceMemoDraftStore {
    private let root: URL
    private let digest: @Sendable (URL) throws -> String
    private let files = FileManager.default
    private var publishing = Set<UUID>()
    public init(root: URL, digest: @escaping @Sendable (URL) throws -> String) {
        self.root = URL(fileURLWithPath: root.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: true)
        self.digest = digest
    }
    public func begin(now: Date = Date()) throws -> VoiceMemoDraft {
        try prepare()
        guard now.timeIntervalSince1970.isFinite,
              try files.contentsOfDirectory(atPath: root.path).count < 1_000 else { throw LibraryError.limitExceeded }
        let draft = VoiceMemoDraft(id: UUID(), startedAt: now), directory = folder(draft.id)
        guard !exists(directory) else { throw LibraryError.unsafePath }
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        try write(JSONEncoder().encode(draft), to: directory.appendingPathComponent("draft.json"))
        return draft
    }
    public func captureURL(id: UUID) throws -> URL {
        let draft = try metadata(id)
        guard !draft.published, !publishing.contains(id), !exists(folder(id).appendingPathComponent("record.json")) else { throw LibraryError.invalidRecord }
        let audio = folder(id).appendingPathComponent("audio.m4a")
        guard !exists(audio) else { throw LibraryError.unsafePath }
        return audio
    }
    public func finish(id: UUID, title: String, transcript: String, durationMillis: Int64,
                       summary: String? = nil, tasks: [String] = []) throws -> LibraryRecord {
        let draft = try metadata(id)
        guard !draft.published, !publishing.contains(id), durationMillis > 0,
              transcript.count <= 100_000, !exists(folder(id).appendingPathComponent("record.json")) else { throw LibraryError.invalidRecord }
        let audio = folder(id).appendingPathComponent("audio.m4a")
        let size = try validateAudio(audio, expected: nil)
        let value = LibraryRecord(id: id, createdAt: draft.startedAt, kind: .voiceMemo,
            title: try VoiceMemoPolicy.title(title, startedAt: draft.startedAt), transcript: transcript,
            summary: summary ?? VoiceMemoPolicy.fallbackSummary(transcript), durationMillis: durationMillis,
            taskCandidates: tasks, audio: LibraryRecordAudio(sha256: try digest(audio), byteCount: size))
        guard value.isValidForStorage else { throw LibraryError.invalidRecord }
        let encoded = try JSONEncoder().encode(value)
        guard encoded.count <= 1_024 * 1_024 else { throw LibraryError.limitExceeded }
        try write(encoded, to: folder(id).appendingPathComponent("record.json"))
        return value
    }
    /// Freeze audio/transcript first, then atomically add the optional model
    /// answer. Once publication was attempted, its exact record is immutable
    /// even if the library committed before returning an error/losing receipt.
    public func updateSummary(id: UUID, summary: String) throws {
        guard !publishing.contains(id), !exists(folder(id).appendingPathComponent("publication-started")),
              var record = try readyRecord(id: id) else { throw LibraryError.invalidRecord }
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.invalidRecord }
        record.summary = trimmed
        guard record.isValidForStorage else { throw LibraryError.invalidRecord }
        let encoded = try JSONEncoder().encode(record)
        guard encoded.count <= 1_024 * 1_024 else { throw LibraryError.limitExceeded }
        try write(encoded, to: folder(id).appendingPathComponent("record.json"))
    }
    /// Unfinished captures remain listed separately from ready records. Merely
    /// reopening the app neither starts recording nor uploads/recognizes audio.
    public func pending() throws -> [VoiceMemoDraft] {
        try prepare()
        var result: [VoiceMemoDraft] = []
        for directory in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: directory.lastPathComponent), id.uuidString.lowercased() == directory.lastPathComponent else { continue }
            guard directory.resolvingSymlinksInPath().standardizedFileURL == directory,
                  (try? files.destinationOfSymbolicLink(atPath: directory.path)) == nil,
                  try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw LibraryError.unsafePath }
            if try files.contentsOfDirectory(atPath: directory.path).isEmpty { try files.removeItem(at: directory); continue }
            let draft = try metadata(id)
            if draft.published { try cleanup(draft) }
            else { result.append(draft) }
        }
        return result.sorted { $0.startedAt < $1.startedAt }
    }
    public func readyRecord(id: UUID) throws -> LibraryRecord? {
        let draft = try metadata(id), file = folder(id).appendingPathComponent("record.json")
        guard !draft.published else { return nil }
        guard exists(file) else { return nil }
        let value = try JSONDecoder().decode(LibraryRecord.self, from: read(file, maximum: 1_024 * 1_024))
        guard value.id == id, value.createdAt == draft.startedAt, value.kind == .voiceMemo, value.isValidForStorage,
              let audio = value.audio else { throw LibraryError.invalidRecord }
        _ = try validateAudio(folder(id).appendingPathComponent("audio.m4a"), expected: audio)
        return value
    }
    public func publish(id: UUID, to repository: any VoiceMemoRecordStoring) async throws -> LibraryRecord {
        guard publishing.insert(id).inserted else { throw LibraryError.invalidRecord }
        defer { publishing.remove(id) }
        guard let record = try readyRecord(id: id) else { throw LibraryError.invalidRecord }
        try write(Data([1]), to: folder(id).appendingPathComponent("publication-started"))
        try await repository.saveVoiceMemo(record, source: folder(id).appendingPathComponent("audio.m4a"))
        _ = try await repository.recordAudioURL(id: id)
        var draft = try metadata(id); draft.published = true
        try write(JSONEncoder().encode(draft), to: folder(id).appendingPathComponent("draft.json"))
        try cleanup(draft)
        return record
    }
    private func validateAudio(_ file: URL, expected: LibraryRecordAudio?) throws -> Int {
        try owned(file)
        guard let size = try files.attributesOfItem(atPath: file.path)[.size] as? NSNumber,
              size.intValue > 0, size.intValue <= LibraryRecordAudio.maximumBytes else { throw LibraryError.limitExceeded }
        try CompleteMediaContainer.validateISOFile(file)
        if let expected {
            guard expected.valid, size.intValue == expected.byteCount, try digest(file) == expected.sha256 else { throw LibraryError.invalidRecord }
        }
        return size.intValue
    }
    private func metadata(_ id: UUID) throws -> VoiceMemoDraft {
        try prepare()
        let directory = folder(id)
        guard directory.resolvingSymlinksInPath().standardizedFileURL == directory,
              (try? files.destinationOfSymbolicLink(atPath: directory.path)) == nil,
              try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw LibraryError.unsafePath }
        let draft = try JSONDecoder().decode(VoiceMemoDraft.self, from: read(directory.appendingPathComponent("draft.json"), maximum: 2_048))
        guard draft.id == id, draft.startedAt.timeIntervalSince1970.isFinite else { throw LibraryError.invalidRecord }
        return draft
    }
    private func cleanup(_ draft: VoiceMemoDraft) throws {
        guard draft.published else { throw LibraryError.invalidRecord }
        let directory = folder(draft.id), allowed: Set<String> = ["audio.m4a", "record.json", "draft.json", "publication-started"]
        let contents = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        guard contents.allSatisfy({ allowed.contains($0.lastPathComponent) }) else { throw LibraryError.unsafePath }
        for file in contents { try owned(file) }
        // The durable published marker is last, so an interrupted cleanup resumes.
        for name in ["audio.m4a", "record.json", "publication-started", "draft.json"] {
            let file = directory.appendingPathComponent(name)
            if exists(file) { try files.removeItem(at: file) }
        }
        try files.removeItem(at: directory)
    }
    private func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true) }
    private func prepare() throws {
        try Task.checkCancellation()
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        guard root.resolvingSymlinksInPath().standardizedFileURL == root else { throw LibraryError.unsafePath }
    }
    private func exists(_ file: URL) -> Bool { files.fileExists(atPath: file.path) || (try? files.destinationOfSymbolicLink(atPath: file.path)) != nil }
    private func owned(_ file: URL) throws {
        let directory = file.deletingLastPathComponent()
        guard directory.deletingLastPathComponent().standardizedFileURL == root,
              file.resolvingSymlinksInPath().standardizedFileURL == file.standardizedFileURL,
              (try? files.destinationOfSymbolicLink(atPath: file.path)) == nil,
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw LibraryError.unsafePath }
    }
    private func read(_ file: URL, maximum: Int) throws -> Data {
        try owned(file)
        guard let size = try files.attributesOfItem(atPath: file.path)[.size] as? NSNumber, size.intValue <= maximum else { throw LibraryError.limitExceeded }
        return try Data(contentsOf: file)
    }
    private func write(_ data: Data, to file: URL) throws {
        if exists(file) { try owned(file) }
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
}
