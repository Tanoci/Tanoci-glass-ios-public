import Foundation

public struct MeetingMetadata: Codable, Equatable, Sendable {
    public let id: UUID
    public let startedAt: Date
    public let keepAudio: Bool
    public var captureComplete: Bool
    public var published: Bool
    public var captureWarning: String?
}
public struct MeetingSegment: Equatable, Sendable {
    public let index: Int
    public let byteCount: Int
    public let sealed: Bool
    public let result: MeetingNotes?
    public var timestamp: String { String(format: "%d:%02d", index / 2, index % 2 * 30) }
}
public struct MeetingSnapshot: Equatable, Sendable {
    public let metadata: MeetingMetadata
    public let segments: [MeetingSegment]
    public var totalBytes: Int { segments.reduce(0) { $0 + $1.byteCount } }
    public var durationSeconds: Double { Double(totalBytes) / 32_000 }
    public var needsAnalysis: Bool { segments.contains { $0.result == nil } }
    public var notes: String {
        let minutes = Dictionary(grouping: segments.filter { $0.result != nil }, by: { $0.index / 2 })
        return minutes.keys.sorted().map { minute in
            MeetingRecordPolicy.minuteLabel(minute * 60) + " " + minutes[minute]!.sorted { $0.index < $1.index }
                .compactMap(\.result?.notes).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
    public func transcriptPreview(maximumUTF16: Int = 95_000) -> String {
        var value = ""
        let minutes = Dictionary(grouping: segments, by: { $0.index / 2 })
        for minute in minutes.keys.sorted() {
            let transcript = minutes[minute]!.sorted { $0.index < $1.index }
                .map { $0.result?.transcript ?? "[이 구간은 아직 분석하지 못했습니다]" }.joined(separator: "\n")
            let line = "\(MeetingRecordPolicy.minuteLabel(minute * 60)) \(transcript)\n\n"
            if value.utf16.count + line.utf16.count > maximumUTF16 {
                value += "[나머지 발언은 회의 구간별 원문에 보관되어 있습니다]"; break
            }
            value += line
        }
        return value
    }
}
public struct MeetingCaptureProgress: Equatable, Sendable {
    public let totalBytes: Int
    public let sealedSegments: Int
    public var reachedLimit: Bool { totalBytes >= 960_000 * 240 }
}

/// Durable 16 kHz mono PCM16 journal. No raw audio is deleted until its derived
/// text was atomically written. A restart only enumerates drafts; it never uploads.
public actor MeetingJournalStore {
    public static let segmentBytes = 960_000
    public static let maximumSegments = 240
    private let root: URL
    private let files = FileManager.default
    #if os(iOS)
    // Locked-screen capture needs files to remain available after the first unlock.
    private let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    #else
    private let protection: [FileAttributeKey: Any] = [:]
    #endif
    #if os(iOS)
    private var didMigrateProtection = false
    #endif
    private struct Active {
        let id: UUID
        var index = 0
        var segmentBytes = 0
        var totalBytes = 0
        var handle: FileHandle?
    }
    private struct SavedSegment: Codable {
        let index: Int
        let byteCount: Int
        let result: MeetingNotes
    }
    private var active: Active?
    public init(root: URL) { self.root = root.resolvingSymlinksInPath().standardizedFileURL }

    public func begin(keepAudio: Bool, now: Date = Date()) throws -> MeetingMetadata {
        try Task.checkCancellation()
        guard active == nil else { throw MeetingFailure.busy }
        try prepareRoot()
        guard let capacity = try files.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber,
              capacity.int64Value > 80_000_000 else { throw MeetingFailure.storage }
        let directories = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        guard directories.count < 1_000 else { throw MeetingFailure.limit }
        let metadata = MeetingMetadata(id: UUID(), startedAt: now, keepAudio: keepAudio, captureComplete: false, published: false, captureWarning: nil)
        let directory = folder(metadata.id)
        guard !files.fileExists(atPath: directory.path) else { throw MeetingFailure.storage }
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: protection)
        try write(try JSONEncoder().encode(metadata), to: directory.appendingPathComponent("meeting.json"))
        active = Active(id: metadata.id)
        return metadata
    }

    public func append(id: UUID, pcm: Data) throws -> MeetingCaptureProgress {
        try Task.checkCancellation()
        guard var state = active, state.id == id else { throw MeetingFailure.invalidInput }
        guard !pcm.isEmpty, pcm.count <= 3_200, pcm.count.isMultiple(of: 2) else { throw MeetingFailure.invalidInput }
        var offset = 0
        // Always retain the last successfully written position if an I/O call fails.
        defer { active = state }
        while offset < pcm.count, state.index < Self.maximumSegments {
            if state.handle == nil {
                let url = segmentURL(id, index: state.index, suffix: "pcm")
                guard !files.fileExists(atPath: url.path) else { throw MeetingFailure.storage }
                try write(Data(), to: url)
                state.handle = try FileHandle(forWritingTo: url)
            }
            let amount = min(pcm.count - offset, Self.segmentBytes - state.segmentBytes)
            if (state.totalBytes + amount) / 32_000 != state.totalBytes / 32_000 {
                guard let capacity = try files.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber,
                      capacity.int64Value > 30_000_000 else { throw MeetingFailure.storage }
            }
            let before = state.segmentBytes
            try state.handle?.write(contentsOf: pcm.subdata(in: offset..<offset + amount))
            state.segmentBytes += amount; state.totalBytes += amount; offset += amount
            if state.segmentBytes / 32_000 != before / 32_000 { try state.handle?.synchronize() }
            if state.segmentBytes == Self.segmentBytes {
                try state.handle?.synchronize(); try state.handle?.close()
                state.handle = nil; state.index += 1; state.segmentBytes = 0
            }
        }
        return MeetingCaptureProgress(totalBytes: state.totalBytes, sealedSegments: state.index)
    }

    public func finish(id: UUID, warning: String? = nil) throws -> MeetingSnapshot {
        if let state = active {
            guard state.id == id else { throw MeetingFailure.busy }
            // Cleanup must run even when the capture consumer's task was cancelled.
            defer { active = nil }
            try state.handle?.synchronize(); try state.handle?.close()
        }
        var metadata = try readMetadata(id)
        metadata.captureComplete = true
        if let warning { metadata.captureWarning = String(warning.prefix(500)) }
        try write(try JSONEncoder().encode(metadata), to: folder(id).appendingPathComponent("meeting.json"))
        return try snapshot(id: id)
    }

    public func snapshot(id: UUID) throws -> MeetingSnapshot {
        let metadata = try readMetadata(id)
        var segments: [MeetingSegment] = []
        let entries = try files.contentsOfDirectory(at: folder(id), includingPropertiesForKeys: nil)
        guard entries.count <= 500 else { throw MeetingFailure.storage }
        var indices = Set<Int>()
        for entry in entries {
            let name = entry.lastPathComponent
            guard (name.count == 8 && name.hasSuffix(".pcm")) || (name.count == 9 && name.hasSuffix(".json")) else { continue }
            guard let index = Int(name.prefix(4)), String(format: "%04d", index) == String(name.prefix(4)),
                  (0..<Self.maximumSegments).contains(index) else { throw MeetingFailure.storage }
            indices.insert(index)
        }
        let ordered = indices.sorted()
        guard ordered == Array(0..<ordered.count) else { throw MeetingFailure.storage }
        for index in ordered {
            let pcm = segmentURL(id, index: index, suffix: "pcm")
            let resultFile = segmentURL(id, index: index, suffix: "json")
            var stored: SavedSegment?
            if files.fileExists(atPath: resultFile.path) {
                let data = try read(resultFile, maximum: 130_000)
                guard let value = try? JSONDecoder().decode(SavedSegment.self, from: data), value.index == index,
                      (1...Self.segmentBytes).contains(value.byteCount), value.byteCount.isMultiple(of: 2),
                      (try? MeetingNotes.parse(OmniProtocol.json(["transcript": value.result.transcript, "notes": value.result.notes]))) != nil else { throw MeetingFailure.storage }
                stored = value
            }
            let bytes: Int
            if files.fileExists(atPath: pcm.path) {
                bytes = try size(pcm, maximum: Self.segmentBytes)
                guard bytes.isMultiple(of: 2), stored == nil || stored?.byteCount == bytes else { throw MeetingFailure.storage }
            } else {
                guard let stored else { throw MeetingFailure.storage }
                bytes = stored.byteCount
            }
            if bytes == 0 { continue }
            let sealed = active?.id != id || index < (active?.index ?? 0)
            segments.append(MeetingSegment(index: index, byteCount: bytes, sealed: sealed, result: stored?.result))
        }
        return MeetingSnapshot(metadata: metadata, segments: segments)
    }

    public func pending() throws -> [MeetingSnapshot] {
        try prepareRoot()
        let entries = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        guard entries.count <= 1_000 else { throw MeetingFailure.limit }
        return try entries.compactMap { entry in
            guard let id = UUID(uuidString: entry.lastPathComponent), entry.lastPathComponent == id.uuidString.lowercased() else { return nil }
            let value = try snapshot(id: id)
            return !value.metadata.published && !value.segments.isEmpty ? value : nil
        }.sorted { $0.metadata.startedAt < $1.metadata.startedAt }
    }

    public func readSegment(id: UUID, index: Int) throws -> Data {
        let value = try snapshot(id: id)
        guard let segment = value.segments.first(where: { $0.index == index }), segment.sealed else { throw MeetingFailure.busy }
        let data = try read(segmentURL(id, index: index, suffix: "pcm"), maximum: Self.segmentBytes)
        guard data.count == segment.byteCount else { throw MeetingFailure.storage }
        return data
    }

    public func saveResult(id: UUID, index: Int, text: String, expectedBytes: Int) throws {
        try Task.checkCancellation()
        let value = try snapshot(id: id)
        guard let segment = value.segments.first(where: { $0.index == index }), segment.sealed,
              segment.byteCount == expectedBytes else { throw MeetingFailure.invalidInput }
        if segment.result != nil { return }
        let notes = try MeetingNotes.parse(text)
        let result = SavedSegment(index: index, byteCount: expectedBytes, result: notes)
        try write(try JSONEncoder().encode(result), to: segmentURL(id, index: index, suffix: "json"))
        // This operation runs only after atomic derived-text persistence succeeded.
        if !value.metadata.keepAudio { try files.removeItem(at: segmentURL(id, index: index, suffix: "pcm")) }
    }

    /// Call only after the visible library record is durable. Incomplete meetings
    /// stay recoverable; raw audio is not removed by publishing.
    public func publish(id: UUID) throws {
        let value = try snapshot(id: id)
        guard active?.id != id, !value.needsAnalysis, !value.segments.isEmpty else { throw MeetingFailure.invalidInput }
        var metadata = value.metadata; metadata.published = true; metadata.captureComplete = true
        try write(try JSONEncoder().encode(metadata), to: folder(id).appendingPathComponent("meeting.json"))
    }

    /// Build a playable copy on demand, streaming bounded buffers. PCM originals
    /// remain authoritative and are preserved if WAV generation is interrupted.
    public func audioWAV(id: UUID) throws -> URL {
        try Task.checkCancellation()
        let value = try snapshot(id: id)
        guard active?.id != id, value.metadata.keepAudio, value.totalBytes > 0 else { throw MeetingFailure.invalidInput }
        let capacity = try files.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber
        guard let capacity, capacity.int64Value > Int64(value.totalBytes + 10_000_000) else { throw MeetingFailure.storage }
        let output = folder(id).appendingPathComponent("recording.wav")
        let temporary = folder(id).appendingPathComponent("recording.wav.tmp")
        let maximum = Self.segmentBytes * Self.maximumSegments + 44
        if files.fileExists(atPath: temporary.path) { _ = try size(temporary, maximum: maximum); try files.removeItem(at: temporary) }
        try write(Data(), to: temporary)
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            try handle.write(contentsOf: Self.wavHeader(bytes: value.totalBytes))
            for segment in value.segments {
                try Task.checkCancellation()
                let url = segmentURL(id, index: segment.index, suffix: "pcm")
                guard try size(url, maximum: Self.segmentBytes) == segment.byteCount else { throw MeetingFailure.storage }
                let source = try FileHandle(forReadingFrom: url)
                do {
                    var remaining = segment.byteCount
                    while remaining > 0 {
                        try Task.checkCancellation()
                        guard let bytes = try source.read(upToCount: min(8_192, remaining)), !bytes.isEmpty else { throw MeetingFailure.storage }
                        try handle.write(contentsOf: bytes); remaining -= bytes.count
                    }
                    try source.close()
                } catch { try? source.close(); throw error }
            }
            try handle.synchronize(); try handle.close()
        } catch { try? handle.close(); throw error }
        if files.fileExists(atPath: output.path) { _ = try size(output, maximum: maximum); try files.removeItem(at: output) }
        try files.moveItem(at: temporary, to: output)
        return output
    }

    private static func wavHeader(bytes: Int) -> Data {
        var data = Data("RIFF".utf8)
        func integer<T: FixedWidthInteger>(_ number: T) { var value = number.littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) } }
        integer(UInt32(bytes + 36)); data.append(Data("WAVEfmt ".utf8)); integer(UInt32(16))
        integer(UInt16(1)); integer(UInt16(1)); integer(UInt32(16_000)); integer(UInt32(32_000))
        integer(UInt16(2)); integer(UInt16(16)); data.append(Data("data".utf8)); integer(UInt32(bytes))
        return data
    }

    /// Invoked only by the record's explicit delete action. UUID ownership and
    /// symlink resolution are checked before recursive removal of this one draft.
    public func delete(id: UUID) throws {
        guard active?.id != id else { throw MeetingFailure.busy }
        let directory = folder(id).standardizedFileURL
        guard directory.deletingLastPathComponent().standardizedFileURL.path == root.path,
              root.resolvingSymlinksInPath().standardizedFileURL == root,
              directory.resolvingSymlinksInPath().standardizedFileURL == directory else { throw MeetingFailure.storage }
        if files.fileExists(atPath: directory.path) { try files.removeItem(at: directory) }
    }

    private func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true) }
    private func segmentURL(_ id: UUID, index: Int, suffix: String) -> URL { folder(id).appendingPathComponent(String(format: "%04d.%@", index, suffix)) }
    private func prepareRoot() throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: protection)
        guard root.resolvingSymlinksInPath().standardizedFileURL == root else { throw MeetingFailure.storage }
        #if os(iOS)
        guard !didMigrateProtection else { return }
        try applyProtection(to: root.path)
        for directory in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) {
            guard let id = UUID(uuidString: directory.lastPathComponent), directory.lastPathComponent == id.uuidString.lowercased() else { continue }
            guard directory.resolvingSymlinksInPath().standardizedFileURL == directory.standardizedFileURL,
                  try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw MeetingFailure.storage }
            try applyProtection(to: directory.path)
            for file in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                guard file.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL,
                      file.resolvingSymlinksInPath().standardizedFileURL == file.standardizedFileURL else { throw MeetingFailure.storage }
                try applyProtection(to: file.path)
            }
        }
        didMigrateProtection = true
        #endif
    }
    private func readMetadata(_ id: UUID) throws -> MeetingMetadata {
        let directory = folder(id)
        guard directory.resolvingSymlinksInPath().standardizedFileURL == directory.standardizedFileURL else { throw MeetingFailure.storage }
        let data = try read(directory.appendingPathComponent("meeting.json"), maximum: 4_096)
        guard let metadata = try? JSONDecoder().decode(MeetingMetadata.self, from: data), metadata.id == id,
              metadata.startedAt.timeIntervalSince1970.isFinite else { throw MeetingFailure.storage }
        return metadata
    }
    private func size(_ url: URL, maximum: Int) throws -> Int {
        guard url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL,
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              let bytes = try files.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
              bytes.int64Value >= 0, bytes.int64Value <= Int64(maximum) else { throw MeetingFailure.storage }
        return bytes.intValue
    }
    private func read(_ url: URL, maximum: Int) throws -> Data {
        let expected = try size(url, maximum: maximum)
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count == expected else { throw MeetingFailure.storage }
        return data
    }
    private func write(_ data: Data, to url: URL) throws {
        guard url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == url.deletingLastPathComponent().standardizedFileURL else { throw MeetingFailure.storage }
        if files.fileExists(atPath: url.path) { _ = try size(url, maximum: 130_000) }
        #if os(iOS)
        try data.write(to: url, options: .atomic)
        try applyProtection(to: url.path)
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
    private func applyProtection(to path: String) throws {
        #if os(iOS)
        if try files.attributesOfItem(atPath: path)[.protectionKey] as? FileProtectionType != .completeUntilFirstUserAuthentication {
            try files.setAttributes(protection, ofItemAtPath: path)
        }
        #endif
    }
}
