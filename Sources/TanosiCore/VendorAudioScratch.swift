import Foundation

public enum VendorAudioScratchFailure: Error, Equatable, Sendable { case invalidRoot, unsafeEntry, storage }

/// SDK 1.1.5 hardcodes Documents/Audio/Audio.opus and Audio.pcm. This store never
/// reads, uploads, imports, or recursively deletes that directory. The SDK writer
/// must be quiescent before purge; a successful purge is only a filesystem receipt.
public final class VendorAudioScratch {
    public static let fileNames = ["Audio.opus", "Audio.pcm"]
    public let directory: URL
    private let documents: URL
    private let files: FileManager
    public init(documentsDirectory: URL, files: FileManager = .default) throws {
        guard documentsDirectory.isFileURL else { throw VendorAudioScratchFailure.invalidRoot }
        // Foundation may return /var/... while the OS uses /private/var/....
        // Resolve the trusted app-container root once, then forbid later redirects.
        documents = documentsDirectory.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        directory = documents.appendingPathComponent("Audio", isDirectory: true)
        self.files = files
        try validateDocuments()
    }
    /// Before constructing/activating the vendor singleton. Removes leftovers
    /// from a prior crash before new capture can overwrite those known paths.
    public func prepare() throws {
        try validateDocuments()
        do {
            if try attributes(directory) == nil {
                #if os(iOS)
                try files.createDirectory(at: directory, withIntermediateDirectories: false,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                #else
                try files.createDirectory(at: directory, withIntermediateDirectories: false)
                #endif
            }
            try validateDirectory()
            try protect(directory)
            _ = try purge()
        } catch let error as VendorAudioScratchFailure { throw error }
        catch { throw VendorAudioScratchFailure.storage }
    }
    /// Applies protection to known files, including files recreated by SDK code.
    /// Does not inspect payload bytes; returns observed aggregate size only.
    @discardableResult public func protectExisting() throws -> UInt64 {
        try validateDocuments()
        guard try attributes(directory) != nil else { return 0 }
        try validateDirectory(); try protect(directory)
        let entries = try knownFiles()
        var total: UInt64 = 0
        for (url, size) in entries {
            do { try protect(url) }
            catch {
                // SDK replacement can remove a file between enumeration and
                // protection. A still-present failure is not silently ignored.
                if try attributes(url) == nil { continue }
                throw error
            }
            let added = total.addingReportingOverflow(size)
            guard !added.overflow else { throw VendorAudioScratchFailure.storage }
            total = added.partialValue
        }
        return total
    }
    /// Validates both entries before deleting either. Unexpected entries and the
    /// directory itself are preserved. Call again after any later SDK file write.
    @discardableResult public func purge() throws -> Int {
        try validateDocuments()
        guard try attributes(directory) != nil else { return 0 }
        try validateDirectory()
        let entries = try knownFiles()
        do {
            for (url, _) in entries {
                try files.removeItem(at: url)
                guard try attributes(url) == nil else { throw VendorAudioScratchFailure.storage }
            }
            return entries.count
        } catch let error as VendorAudioScratchFailure { throw error }
        catch { throw VendorAudioScratchFailure.storage }
    }
    private func validateDocuments() throws {
        guard let attributes = try attributes(documents), attributes[.type] as? FileAttributeType == .typeDirectory,
              documents.resolvingSymlinksInPath().standardizedFileURL.path == documents.path else { throw VendorAudioScratchFailure.invalidRoot }
    }
    private func validateDirectory() throws {
        guard directory.deletingLastPathComponent().standardizedFileURL.path == documents.path,
              let attributes = try attributes(directory), attributes[.type] as? FileAttributeType == .typeDirectory,
              directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path else { throw VendorAudioScratchFailure.unsafeEntry }
    }
    private func knownFiles() throws -> [(URL, UInt64)] {
        try Self.fileNames.compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let attributes = try attributes(url) else { return nil }
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path,
                  let bytes = attributes[.size] as? NSNumber, bytes.int64Value >= 0,
                  (attributes[.referenceCount] as? NSNumber)?.intValue == 1 else { throw VendorAudioScratchFailure.unsafeEntry }
            return (url, bytes.uint64Value)
        }
    }
    private func attributes(_ url: URL) throws -> [FileAttributeKey: Any]? {
        do { return try files.attributesOfItem(atPath: url.path) }
        catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) { return nil }
            throw VendorAudioScratchFailure.storage
        }
    }
    /// #399: SDK는 iPhone이 잠긴 뒤(백그라운드 안경 대화)에도 이 파일에 NSFileHandle writeData:로 쓴다. `complete` 등급이면 잠금 약 10초 뒤
    /// 쓰기가 EPERM으로 막히고, 그 메서드는 Objective-C 예외를 던져 앱이 꺼졌다. 첫 잠금 해제 뒤로는 잠겨도 쓸 수 있는 등급으로 둔다.
    private func protect(_ url: URL) throws {
        #if os(iOS)
        do {
            try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
            var mutableURL = url; var values = URLResourceValues(); values.isExcludedFromBackup = true
            try mutableURL.setResourceValues(values)
            let actual = try files.attributesOfItem(atPath: url.path)[.protectionKey]
            let verified = (actual as? FileProtectionType)?.rawValue ?? (actual as? String)
            guard verified == FileProtectionType.completeUntilFirstUserAuthentication.rawValue,
                  try mutableURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else { throw VendorAudioScratchFailure.storage }
        } catch { throw VendorAudioScratchFailure.storage }
        #endif
    }
}
