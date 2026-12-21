import Foundation

public enum CaptureFormat: String, Codable, Sendable {
    case jpeg = "jpg", png, webp, mp4, m4v, mov, threeGP = "3gp", opus, allwinnerVideo = "allwinner"
    public init?(name: String) {
        let ext = name.split(separator: ".").last?.lowercased() ?? ""
        if ext == name.lowercased(), name.lowercased().hasPrefix("video-") {
            self = .allwinnerVideo
            return
        }
        self.init(rawValue: ext == "jpeg" ? "jpg" : ext)
    }
    public var isPhoto: Bool { self == .jpeg || self == .png || self == .webp }
    public var isVideo: Bool { !isPhoto && self != .opus }
    public var exportableToPhotos: Bool { self != .opus }
    public var maximumBytes: Int64 { isPhoto ? 48 * 1_024 * 1_024 : self == .opus ? 512 * 1_024 * 1_024 : 2 * 1_024 * 1_024 * 1_024 }
}
public enum CaptureExportState: String, Codable, Sendable { case notRequested, pending, saved, retryable }
public struct ImportedCapture: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let importedAt: Date
    public let sourceName: String
    public let format: CaptureFormat
    public let sha256: String
    public let byteCount: Int64
    public let durationMillis: Int64?
    public let playbackReady: Bool
    public internal(set) var exportState: CaptureExportState = .notRequested
    public internal(set) var exportAttempt: UUID?
    public internal(set) var photosIdentifier: String?
    public internal(set) var exportAttempts = 0
    public static let automaticAttemptLimit = 3
    public var canAutomaticallyExport: Bool {
        format.isPhoto && (exportState == .notRequested || exportState == .retryable) && exportAttempts < Self.automaticAttemptLimit
    }
    public var filename: String { id.uuidString.lowercased() + "." + format.rawValue }
    public init(id: UUID = UUID(), importedAt: Date = Date(), sourceName: String, format: CaptureFormat,
                sha256: String, byteCount: Int64, durationMillis: Int64?, playbackReady: Bool) {
        self.id = id; self.importedAt = importedAt; self.sourceName = sourceName; self.format = format
        self.sha256 = sha256; self.byteCount = byteCount; self.durationMillis = durationMillis; self.playbackReady = playbackReady
    }
    private enum CodingKeys: String, CodingKey {
        case id, importedAt, sourceName, format, sha256, byteCount, durationMillis, playbackReady
        case exportState, exportAttempt, photosIdentifier, exportAttempts
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        importedAt = try values.decode(Date.self, forKey: .importedAt)
        sourceName = try values.decode(String.self, forKey: .sourceName)
        format = try values.decode(CaptureFormat.self, forKey: .format)
        sha256 = try values.decode(String.self, forKey: .sha256)
        byteCount = try values.decode(Int64.self, forKey: .byteCount)
        durationMillis = try values.decodeIfPresent(Int64.self, forKey: .durationMillis)
        playbackReady = try values.decode(Bool.self, forKey: .playbackReady)
        exportState = try values.decode(CaptureExportState.self, forKey: .exportState)
        exportAttempt = try values.decodeIfPresent(UUID.self, forKey: .exportAttempt)
        photosIdentifier = try values.decodeIfPresent(String.self, forKey: .photosIdentifier)
        // Version-1 journals before bounded automatic retries retain all receipts.
        exportAttempts = try values.decodeIfPresent(Int.self, forKey: .exportAttempts) ?? (exportState == .notRequested ? 0 : 1)
    }
    var valid: Bool {
        guard importedAt.timeIntervalSince1970.isFinite, GlassesMediaIndex.isSafeName(sourceName),
              CaptureFormat(name: sourceName) == format, Self.validHash(sha256),
              byteCount > 0, byteCount <= format.maximumBytes else { return false }
        if let durationMillis, durationMillis <= 0 { return false }
        if format.isPhoto, durationMillis != nil || !playbackReady { return false }
        if format.isVideo, durationMillis == nil || !playbackReady { return false }
        if playbackReady && !format.isPhoto && durationMillis == nil { return false }
        if !format.exportableToPhotos && exportState != .notRequested { return false }
        guard (0...Self.automaticAttemptLimit).contains(exportAttempts) else { return false }
        if exportState == .notRequested && exportAttempts != 0 { return false }
        if exportState != .notRequested && exportAttempts == 0 { return false }
        switch exportState {
        case .notRequested, .retryable: return exportAttempt == nil && photosIdentifier == nil
        case .pending: return format.exportableToPhotos && exportAttempt != nil && photosIdentifier == nil
        case .saved: return format.exportableToPhotos && exportAttempt == nil && Self.validIdentifier(photosIdentifier)
        }
    }
    static func validHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func validIdentifier(_ value: String?) -> Bool {
        guard let value, !value.isEmpty, value.utf8.count <= 1_024 else { return false }
        return value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}
public enum CaptureStoreFailure: Error, Equatable, Sendable {
    case invalidMedia, corruptIndex, unsupportedSchema, unsafePath, storage, limit, missing, exportUncertain, notExportable, staleExport, retryLimit
    public var message: String {
        switch self {
        case .invalidMedia: return "완성된 미디어 파일인지 확인하지 못했어요."
        case .corruptIndex, .unsupportedSchema: return "받은 파일 목록을 읽지 못했어요. 보관된 원본은 유지합니다."
        case .unsafePath, .storage: return "받은 파일을 안전하게 저장하지 못했어요. 저장 공간을 확인해 주세요."
        case .limit: return "가져올 수 있는 파일 수나 크기를 초과했어요."
        case .missing: return "앱에 보관된 원본 파일을 찾지 못했어요."
        case .exportUncertain: return "사진 앱 저장 결과를 확인해야 해요. 중복 저장을 피하려면 사진 앱을 먼저 확인해 주세요."
        case .notExportable: return "이 녹음 파일은 앱에 보관합니다."
        case .staleExport: return "이전 사진 앱 저장 작업의 응답입니다."
        case .retryLimit: return "사진 앱 저장을 완료하지 못했어요. 공간과 권한을 확인한 뒤 ‘저장 다시 확인’을 눌러 주세요."
        }
    }
}
public enum CaptureExportOutcome: Sendable { case saved(String), notSaved, unknown }
