import Foundation

/// Metadata-only write-ahead intent. File names are derived from typed IDs,
/// never accepted as paths. The atomic index replacement is the commit point.
struct LibraryManagedFile: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case photo, record, voiceMemo, conversationPhoto }
    let kind: Kind
    let id: UUID
    let sha256: String
    let byteCount: Int
    var filename: String {
        (kind == .voiceMemo ? "voice-" : kind == .record ? "record-" : kind == .conversationPhoto ? "conversation-" : "") + id.uuidString.lowercased() + (kind == .voiceMemo ? ".m4a" : ".jpg")
    }
    var valid: Bool { byteCount > 0 && byteCount <= (kind == .voiceMemo ? LibraryRecordAudio.maximumBytes : kind == .conversationPhoto ? 150_000 : 20 * 1_024 * 1_024) && matches(sha256, "\\A[a-f0-9]{64}\\z") }
    init(_ photo: LibraryPhoto) { kind = .photo; id = photo.id; sha256 = photo.sha256; byteCount = photo.byteCount }
    init?(_ record: LibraryRecord) {
        if let photo = record.photo { kind = .record; id = record.id; sha256 = photo.sha256; byteCount = photo.byteCount }
        else if let audio = record.audio { kind = .voiceMemo; id = record.id; sha256 = audio.sha256; byteCount = audio.byteCount }
        else if let photo = record.conversationPhoto { kind = .conversationPhoto; id = record.id; sha256 = photo.sha256; byteCount = photo.byteCount }
        else { return nil }
    }
    static func inventory(_ snapshot: LibrarySnapshot) -> [Self] {
        snapshot.photos.map(Self.init) + snapshot.records.compactMap(Self.init)
    }
}

struct LibraryMutation: Codable, Sendable {
    var schemaVersion = 1
    let beforeIndexSHA256: String?
    let afterIndexSHA256: String
    let created: [LibraryManagedFile]
    let removed: [LibraryManagedFile]
    var valid: Bool {
        schemaVersion == 1 && (beforeIndexSHA256 == nil || matches(beforeIndexSHA256!, "\\A[a-f0-9]{64}\\z"))
            && matches(afterIndexSHA256, "\\A[a-f0-9]{64}\\z") && beforeIndexSHA256 != afterIndexSHA256
            && created.count + removed.count > 0 && created.count + removed.count <= 2_000
            && (created + removed).allSatisfy(\.valid)
            && Set((created + removed).map(\.filename)).count == created.count + removed.count
    }
}
