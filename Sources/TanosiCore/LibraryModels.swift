import Foundation

public struct LibraryPhoto: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let sha256: String
    public let byteCount: Int
    public var recognizedText: String
    public var analysis: SavedPhotoAnalysis? = nil
    public var analysisRecordID: UUID? = nil
    public var exportState: CaptureExportState = .notRequested
    public var exportAttempt: UUID?
    public var photosIdentifier: String?
    public var filename: String { id.uuidString.lowercased() + ".jpg" }
    var validExportState: Bool {
        switch exportState {
        case .notRequested, .retryable: return exportAttempt == nil && photosIdentifier == nil
        case .pending: return exportAttempt != nil && photosIdentifier == nil
        case .saved: return exportAttempt == nil && ImportedCapture.validIdentifier(photosIdentifier)
        }
    }

    public init(id: UUID, createdAt: Date, sha256: String, byteCount: Int, recognizedText: String) {
        self.id = id; self.createdAt = createdAt; self.sha256 = sha256
        self.byteCount = byteCount; self.recognizedText = recognizedText
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, sha256, byteCount, recognizedText, analysis, analysisRecordID
        case exportState, exportAttempt, photosIdentifier
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        sha256 = try values.decode(String.self, forKey: .sha256)
        byteCount = try values.decode(Int.self, forKey: .byteCount)
        recognizedText = try values.decode(String.self, forKey: .recognizedText)
        analysis = try values.decodeIfPresent(SavedPhotoAnalysis.self, forKey: .analysis)
        analysisRecordID = try values.decodeIfPresent(UUID.self, forKey: .analysisRecordID)
        exportState = try values.decodeIfPresent(CaptureExportState.self, forKey: .exportState) ?? .notRequested
        exportAttempt = try values.decodeIfPresent(UUID.self, forKey: .exportAttempt)
        photosIdentifier = try values.decodeIfPresent(String.self, forKey: .photosIdentifier)
    }
}
public enum LibraryRecordKind: String, CaseIterable, Codable, Sendable {
    case meeting, voiceMemo, photo, aiConversation
    public var label: String {
        switch self { case .meeting: return "회의 기록"; case .voiceMemo: return "음성 메모"; case .photo: return "사진 기록"; case .aiConversation: return "AI 대화" }
    }
}
public enum ConversationRecordMode: String, Codable, Sendable {
    case text, voice
}
public struct LibraryRecordPhoto: Codable, Equatable, Sendable {
    public let sourcePhotoID: UUID
    public let sha256: String
    public let byteCount: Int
    public let analysis: SavedPhotoAnalysis
    public init(sourcePhotoID: UUID, sha256: String, byteCount: Int, analysis: SavedPhotoAnalysis) {
        self.sourcePhotoID = sourcePhotoID; self.sha256 = sha256; self.byteCount = byteCount; self.analysis = analysis
    }
}
public struct LibraryRecordAudio: Codable, Equatable, Sendable {
    public static let maximumBytes = 128 * 1_024 * 1_024
    public let sha256: String
    public let byteCount: Int
    public init(sha256: String, byteCount: Int) { self.sha256 = sha256; self.byteCount = byteCount }
    var valid: Bool { byteCount > 0 && byteCount <= Self.maximumBytes && matches(sha256, "\\A[a-f0-9]{64}\\z") }
}
public struct LibraryConversationPhoto: Codable, Equatable, Sendable {
    public let sha256: String
    public let byteCount: Int
    public init(sha256: String, byteCount: Int) { self.sha256 = sha256; self.byteCount = byteCount }
    var valid: Bool { (4...150_000).contains(byteCount) && matches(sha256, "\\A[a-f0-9]{64}\\z") }
}
public struct LibraryRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let kind: LibraryRecordKind
    public var conversationSessionID: UUID?
    public var conversationMode: ConversationRecordMode?
    public var conversationPhotoJPEG: Data?
    public var conversationPhoto: LibraryConversationPhoto?
    public var title: String
    public var transcript: String
    public var summary: String
    public var durationMillis: Int64?
    public var taskCandidates: [String]
    public var completedTaskIndexes: [Int]
    public let photo: LibraryRecordPhoto?
    public let audio: LibraryRecordAudio?
    public var photoFilename: String? { photo == nil ? nil : "record-" + id.uuidString.lowercased() + ".jpg" }
    public var audioFilename: String? { audio == nil ? nil : "voice-" + id.uuidString.lowercased() + ".m4a" }
    public init(id: UUID = UUID(), createdAt: Date = Date(), kind: LibraryRecordKind, title: String, transcript: String, summary: String,
                durationMillis: Int64? = nil, taskCandidates: [String] = [], completedTaskIndexes: [Int] = [], photo: LibraryRecordPhoto? = nil, audio: LibraryRecordAudio? = nil,
                conversationSessionID: UUID? = nil, conversationMode: ConversationRecordMode? = nil,
                conversationPhotoJPEG: Data? = nil) {
        self.id = id; self.createdAt = createdAt; self.kind = kind
        self.conversationSessionID = conversationSessionID; self.conversationMode = conversationMode
        self.conversationPhotoJPEG = conversationPhotoJPEG
        self.conversationPhoto = nil
        self.title = title; self.transcript = transcript; self.summary = summary
        self.durationMillis = durationMillis; self.taskCandidates = taskCandidates; self.completedTaskIndexes = completedTaskIndexes
        self.photo = photo
        self.audio = audio
    }
    private enum CodingKeys: String, CodingKey { case id, createdAt, kind, title, transcript, summary, durationMillis, taskCandidates, completedTaskIndexes, photo, audio, conversationSessionID, conversationMode, conversationPhoto }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        kind = try values.decode(LibraryRecordKind.self, forKey: .kind)
        conversationSessionID = try values.decodeIfPresent(UUID.self, forKey: .conversationSessionID)
        conversationMode = try values.decodeIfPresent(ConversationRecordMode.self, forKey: .conversationMode)
        conversationPhoto = try values.decodeIfPresent(LibraryConversationPhoto.self, forKey: .conversationPhoto)
        conversationPhotoJPEG = nil
        title = try values.decode(String.self, forKey: .title)
        transcript = try values.decode(String.self, forKey: .transcript)
        summary = try values.decode(String.self, forKey: .summary)
        durationMillis = try values.decodeIfPresent(Int64.self, forKey: .durationMillis)
        // Version-1 records predating these fields must retain their content.
        taskCandidates = try values.decodeIfPresent([String].self, forKey: .taskCandidates) ?? []
        completedTaskIndexes = try values.decodeIfPresent([Int].self, forKey: .completedTaskIndexes) ?? []
        photo = try values.decodeIfPresent(LibraryRecordPhoto.self, forKey: .photo)
        audio = try values.decodeIfPresent(LibraryRecordAudio.self, forKey: .audio)
    }
    var isValidForStorage: Bool {
        guard createdAt.timeIntervalSince1970.isFinite,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 200,
              transcript.count <= 100_000, summary.count <= 50_000,
              !transcript.isEmpty || !summary.isEmpty,
              taskCandidates.count <= 100,
              completedTaskIndexes.count <= taskCandidates.count,
              Set(completedTaskIndexes).count == completedTaskIndexes.count,
              completedTaskIndexes.allSatisfy({ taskCandidates.indices.contains($0) }),
              taskCandidates.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 1_000 }) else { return false }
        if let durationMillis, durationMillis < 0 || (kind == .meeting && durationMillis > 7_200_000) { return false }
        if kind != .aiConversation && (conversationSessionID != nil || conversationMode != nil) { return false }
        if let conversationPhotoJPEG, kind != .aiConversation || !(4...150_000).contains(conversationPhotoJPEG.count) ||
            !conversationPhotoJPEG.starts(with: [0xFF, 0xD8, 0xFF]) || conversationPhotoJPEG.suffix(2) != Data([0xFF, 0xD9]) { return false }
        if let conversationPhoto, kind != .aiConversation || !conversationPhoto.valid { return false }
        if kind == .aiConversation, durationMillis != nil || photo != nil || audio != nil || !taskCandidates.isEmpty { return false }
        if let audio {
            guard kind == .voiceMemo, photo == nil, audio.valid, let durationMillis, durationMillis > 0 else { return false }
        }
        if kind == .photo {
            guard let photo, photo.analysis.isValid, photo.byteCount > 0, photo.byteCount <= 20 * 1_024 * 1_024,
                  matches(photo.sha256, "\\A[a-f0-9]{64}\\z"), summary == photo.analysis.answer.text,
                  createdAt == photo.analysis.analyzedAt, durationMillis == nil, taskCandidates.isEmpty else { return false }
        } else if photo != nil { return false }
        return true
    }
}
public struct LibrarySnapshot: Codable, Equatable, Sendable {
    public var schemaVersion = 1
    public var photos: [LibraryPhoto] = []
    public var records: [LibraryRecord] = []
    public init() {}
}
public enum LibraryError: Error, Equatable {
    case corruptIndex, unsupportedSchema, limitExceeded, invalidPhoto, missingPhoto, invalidRecord, unsafePath, cleanupPending
}
public protocol LibraryRepository: Sendable {
    func load() async throws -> LibrarySnapshot
    func importJPEG(_ data: Data) async throws -> LibraryPhoto
    func photoData(id: UUID) async throws -> Data
    func markPhotoAlreadySaved(id: UUID, identifier: String) async throws
    func beginPhotoExport(id: UUID) async throws -> UUID?
    func finishPhotoExport(id: UUID, attempt: UUID, outcome: CaptureExportOutcome) async throws
    func saveRecognizedText(_ text: String, photoID: UUID) async throws
    func savePhotoAnalysis(_ analysis: SavedPhotoAnalysis, recognizedText: String, photoID: UUID) async throws
    func deletePhoto(id: UUID) async throws
    func saveRecord(_ record: LibraryRecord) async throws
    func deleteRecord(id: UUID) async throws
}

