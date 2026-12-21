import Foundation

public struct CaptureScratchRecovery: Equatable, Sendable {
    public let removedFiles: Int
    /// Logical lengths of removed directory entries, not free disk space:
    /// inspection hard links can share the same underlying bytes.
    public let removedLogicalBytes: UInt64
    public let retainedUnsafeEntries: Int
}

/// One actor per app process. Recovery runs before issuing any new temporary
/// URL, and never repeats while this process may still own active transfers.
/// Only exact generated names directly under the trusted temp root are removed.
public actor CaptureScratchSpace {
    private let root: URL
    private let files = FileManager.default
    private let createHardLink: @Sendable (URL, URL) throws -> Void
    private var recovery: CaptureScratchRecovery?
    public init(temporaryDirectory: URL, createHardLink: @escaping @Sendable (URL, URL) throws -> Void = { try FileManager.default.linkItem(at: $0, to: $1) }) {
        root = temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        self.createHardLink = createHardLink
    }
    @discardableResult public func prepare() throws -> CaptureScratchRecovery {
        try validateRoot()
        if let recovery { return recovery }
        var removed = 0, bytes: UInt64 = 0, retained = 0
        for url in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard Self.isGeneratedName(url.lastPathComponent) else { continue }
            guard let attributes = try attributes(url) else { continue }
            guard isRegular(url, attributes: attributes), let length = attributes[.size] as? NSNumber,
                  length.int64Value >= 0 else { retained += 1; continue }
            let sum = bytes.addingReportingOverflow(length.uint64Value)
            guard !sum.overflow else { throw CaptureStoreFailure.storage }
            // This is a regular direct child, never a directory or symlink.
            try files.removeItem(at: url)
            guard try self.attributes(url) == nil else { throw CaptureStoreFailure.storage }
            removed += 1; bytes = sum.partialValue
        }
        let result = CaptureScratchRecovery(removedFiles: removed, removedLogicalBytes: bytes, retainedUnsafeEntries: retained)
        recovery = result
        return result
    }
    /// Reservation only; HTTP creates the file after validating the response.
    public func downloadURL() throws -> URL {
        try prepare()
        return try uniqueName(prefix: "tanoci-glasses-", suffix: ".part")
    }
    /// Correct extension for AVFoundation, without a multi-GB duplicate copy.
    public func inspectionLink(source: URL, format: CaptureFormat) throws -> URL {
        try prepare()
        guard Self.isDownloadName(source.lastPathComponent),
              let attributes = try attributes(source), isRegular(source, attributes: attributes) else { throw CaptureStoreFailure.unsafePath }
        let target = try uniqueName(prefix: "tanoci-media-inspection-", suffix: "." + format.rawValue)
        var accepted = false
        defer { if !accepted { try? files.removeItem(at: target) } }
        try createHardLink(source, target)
        guard let actual = try self.attributes(target), isRegular(target, attributes: actual),
              let count = actual[.referenceCount] as? NSNumber, count.intValue >= 2,
              let sourceNumber = attributes[.systemFileNumber] as? NSNumber,
              let targetNumber = actual[.systemFileNumber] as? NSNumber, sourceNumber == targetNumber else { throw CaptureStoreFailure.unsafePath }
        accepted = true
        return target
    }
    public static func isGeneratedName(_ name: String) -> Bool {
        if isDownloadName(name) { return true }
        return ["jpg", "png", "webp", "mp4", "m4v", "mov", "3gp", "opus"].contains {
            matches(name, prefix: "tanoci-media-inspection-", suffix: "." + $0)
        }
    }
    private static func isDownloadName(_ name: String) -> Bool { matches(name, prefix: "tanoci-glasses-", suffix: ".part") }
    private static func matches(_ name: String, prefix: String, suffix: String) -> Bool {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.utf8.count == prefix.utf8.count + 36 + suffix.utf8.count else { return false }
        let value = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        guard let uuid = UUID(uuidString: value) else { return false }
        return uuid.uuidString.caseInsensitiveCompare(value) == .orderedSame
    }
    private func uniqueName(prefix: String, suffix: String) throws -> URL {
        let url = root.appendingPathComponent(prefix + UUID().uuidString + suffix)
        guard try attributes(url) == nil else { throw CaptureStoreFailure.storage }
        return url
    }
    private func validateRoot() throws {
        guard root.isFileURL, root.resolvingSymlinksInPath().standardizedFileURL.path == root.path,
              let attributes = try attributes(root), attributes[.type] as? FileAttributeType == .typeDirectory else { throw CaptureStoreFailure.unsafePath }
    }
    private func isRegular(_ url: URL, attributes: [FileAttributeKey: Any]) -> Bool {
        url.isFileURL && url.deletingLastPathComponent().standardizedFileURL.path == root.path &&
            url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == root.path &&
            attributes[.type] as? FileAttributeType == .typeRegular &&
            (try? files.destinationOfSymbolicLink(atPath: url.path)) == nil
    }
    private func attributes(_ url: URL) throws -> [FileAttributeKey: Any]? {
        do { return try files.attributesOfItem(atPath: url.path) }
        catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) { return nil }
            throw error
        }
    }
}
