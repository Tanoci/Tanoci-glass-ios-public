import Foundation

public struct FirstUseGuideProgress: Equatable, Sendable {
    public static let pageCount = 2
    public private(set) var page = 0
    public var isLast: Bool { page == Self.pageCount - 1 }
    public init() {}
    public mutating func next() { page = min(page + 1, Self.pageCount - 1) }
    public mutating func previous() { page = max(page - 1, 0) }
}

/// A device-local acknowledgement, not permission or consent to any service.
/// The app host is created only after the guide exits; failure to save is not a lockout.
public actor FirstUseGuideStore {
    private let directory: URL
    private var marker: URL { directory.appendingPathComponent("first-use-guide-v2") }
    public init(directory: URL) { self.directory = directory }

    public func completed() -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: marker) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 5)) == Data("seen".utf8)
    }

    @discardableResult public func complete() -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #if os(iOS)
            var localDirectory = directory
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try localDirectory.setResourceValues(values)
            try Data("seen".utf8).write(to: marker, options: [.atomic, .completeFileProtection])
            #else
            try Data("seen".utf8).write(to: marker, options: .atomic)
            #endif
            return true
        } catch { return false }
    }
}
