import Foundation

public enum SupportFileFailure: Error { case unavailable, tooLarge, readbackMismatch }

/// The root must be the app's dedicated diagnostics directory. Never traverses
/// media folders, follows report symlinks, or overwrites an existing report.
public actor SupportReportStore {
    private let root: URL, fm = FileManager.default
    public init(directory:URL) { root = directory.standardizedFileURL }
    private func prepare() throws {
        guard root.isFileURL else {throw SupportFileFailure.unavailable}
        if !fm.fileExists(atPath:root.path) {try fm.createDirectory(at:root,withIntermediateDirectories:true)}
        guard try fm.attributesOfItem(atPath:root.path)[.type] as? FileAttributeType == .typeDirectory else {throw SupportFileFailure.unavailable}
        #if os(iOS)
        var local = root, values = URLResourceValues(); values.isExcludedFromBackup = true; try local.setResourceValues(values)
        try fm.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:root.path)
        #endif
    }
    public func restore() throws -> Data? {
        try prepare(); let file = root.appendingPathComponent("recent.json")
        guard fm.fileExists(atPath:file.path) else {return nil}
        return try Self.read(file,limit:BugReportPolicy.maximumEventBytes)
    }
    public func checkpoint(_ events:[SupportEvent]) throws {
        try prepare(); let bytes = try BugReportPolicy.encode(events), file = root.appendingPathComponent("recent.json")
        if fm.fileExists(atPath:file.path), try fm.attributesOfItem(atPath:file.path)[.type] as? FileAttributeType != .typeRegular {throw SupportFileFailure.unavailable}
        #if os(iOS)
        try bytes.write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        #else
        try bytes.write(to:file,options:.atomic)
        #endif
        guard try Self.read(file,limit:BugReportPolicy.maximumEventBytes) == bytes else {throw SupportFileFailure.readbackMismatch}
    }
    public func create(_ snapshot:BugReportSnapshot,description:String,now:Date = Date()) throws -> URL {
        try prepare(); try cleanup(now:now,reservingOne:true)
        let bytes = try snapshot.render(description:description)
        let file = root.appendingPathComponent("TANOCI-bug-\(snapshot.id.uuidString.lowercased())-\(UUID().uuidString.lowercased()).txt")
        // withoutOverwriting creates a new immutable attachment; a failed attempt
        // never truncates or deletes a pre-existing file.
        #if os(iOS)
        try bytes.write(to:file,options:[.withoutOverwriting,.completeFileProtection])
        #else
        try bytes.write(to:file,options:.withoutOverwriting)
        #endif
        do {
            guard try Self.read(file,limit:BugReportPolicy.maximumReportBytes) == bytes else {throw SupportFileFailure.readbackMismatch}
            return file
        } catch {try? fm.removeItem(at:file);throw error}
    }
    public func cleanup(now:Date = Date(),reservingOne:Bool = false) throws {
        try prepare()
        let files = try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:[]).compactMap {url -> (URL,Date)? in
            guard url.lastPathComponent.range(of:#"^TANOCI-bug-[0-9a-fA-F-]+\.txt$"#,options:.regularExpression) != nil,
                  let attrs = try? fm.attributesOfItem(atPath:url.path),attrs[.type] as? FileAttributeType == .typeRegular,
                  let date = attrs[.modificationDate] as? Date else {return nil}
            return (url,date)
        }.sorted {$0.1 == $1.1 ? $0.0.lastPathComponent > $1.0.lastPathComponent : $0.1 > $1.1}
        for (index,item) in files.enumerated() where index >= (reservingOne ? 9 : 10) || now.timeIntervalSince(item.1) > Double(BugReportPolicy.retentionMS)/1_000 {
            try fm.removeItem(at:item.0)
        }
    }
    /// Used for the user's chosen exported URL, only while its security scope is
    /// held by the Apple adapter. This does not establish receiver delivery.
    public nonisolated static func verify(_ url:URL,expected:Data) throws {
        guard expected.count <= BugReportPolicy.maximumReportBytes else {throw SupportFileFailure.tooLarge}
        guard try read(url,limit:BugReportPolicy.maximumReportBytes) == expected else {throw SupportFileFailure.readbackMismatch}
    }
    private nonisolated static func read(_ url:URL,limit:Int) throws -> Data {
        guard url.isFileURL,try FileManager.default.attributesOfItem(atPath:url.path)[.type] as? FileAttributeType == .typeRegular else {throw SupportFileFailure.unavailable}
        let handle = try FileHandle(forReadingFrom:url);defer {try? handle.close()}
        var bytes = Data()
        while let part = try handle.read(upToCount:min(8_192,limit+1-bytes.count)),!part.isEmpty {
            bytes.append(part);guard bytes.count <= limit else {throw SupportFileFailure.tooLarge}
        }
        return bytes
    }
}
