import Foundation

public enum GlassesTransferFailure: Error, Equatable, Sendable {
    case invalidSource, invalidIndex, ambiguousPhoto, missingVideo, tooLarge, incomplete, network, storage, closed
    public var message: String {
        switch self {
        case .invalidSource: return "안경 파일을 받을 주소를 확인하지 못했어요. 다시 연결해 주세요."
        case .invalidIndex: return "안경의 파일 목록을 정확히 확인하지 못했어요."
        case .ambiguousPhoto: return "방금 찍은 사진을 구분하지 못했어요. 사진 목록을 확인해 주세요."
        case .missingVideo: return "방금 촬영한 새 영상을 안경 파일 목록에서 확인하지 못했어요. 안경의 저장이 끝난 뒤 갤러리에서 다시 가져와 주세요."
        case .tooLarge: return "받을 파일이 지원하는 크기를 초과했어요."
        case .incomplete: return "파일을 끝까지 받지 못했어요. 다시 시도해 주세요."
        case .network: return "안경에서 파일을 받지 못했어요. 연결 상태를 확인해 주세요."
        case .storage: return "파일을 저장하지 못했어요. 저장 공간을 확인해 주세요."
        case .closed: return "안경 파일 가져오기가 종료됐어요."
        }
    }
}

/// Same media.config protocol as the supplied iOS demo and Android's original
/// photo reader. A validated endpoint is still NOT proof of Wi-Fi peer identity.
public struct GlassesMediaEndpoint: Equatable, Sendable {
    public let base: URL
    public init(_ raw: String) throws {
        guard raw.utf8.count <= 1_024, raw.hasPrefix("http://"),
              raw.utf8.allSatisfy({ $0 > 32 && $0 < 127 }), !raw.contains("%"), !raw.contains("\\"),
              let components = URLComponents(string: raw), components.scheme == "http",
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, let host = components.host,
              Self.isPrivateIPv4(host), (1...65_535).contains(components.port ?? 80),
              components.path.hasPrefix("/"), components.path.hasSuffix("/"),
              components.path == "/" || GlassesMediaIndex.isSafeName(String(components.path.dropFirst().dropLast())),
              let url = components.url else { throw GlassesTransferFailure.invalidSource }
        base = url
    }
    public func fileURL(_ name: String) throws -> URL {
        guard GlassesMediaIndex.isSafeName(name), var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw GlassesTransferFailure.invalidIndex
        }
        components.path = base.path + (base.path.hasSuffix("/") ? "" : "/") + name
        guard let url = components.url, url.host == base.host, url.port == base.port else { throw GlassesTransferFailure.invalidSource }
        return url
    }
    public var indexURL: URL { try! fileURL("media.config") }
    static func isPrivateIPv4(_ host: String) -> Bool {
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 4 else { return false }
        var octets: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(piece), (0...255).contains(value), String(value) == piece else { return false }
            octets.append(value)
        }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) ||
            (octets[0] == 192 && octets[1] == 168)
    }
}

public struct GlassesMediaIndex: Equatable, Sendable {
    public static let maximumBytes = 512 * 1_024
    public static let maximumEntries = 4_096
    public let names: [String]
    public init(data: Data) throws {
        guard data.count <= Self.maximumBytes, let text = String(data: data, encoding: .utf8),
              !text.contains("\u{FFFD}"), !text.contains("\0") else { throw GlassesTransferFailure.invalidIndex }
        let rows = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard rows.count <= Self.maximumEntries, rows.allSatisfy(Self.isSafeName) else { throw GlassesTransferFailure.invalidIndex }
        var seen = Set<String>()
        names = rows.filter { seen.insert($0).inserted }
    }
    public static func isSafeName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 512 else { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { segment in
            let bytes = Array(segment.utf8)
            guard let first = bytes.first, Self.alphanumeric(first), bytes.count <= 128,
                  bytes.last != 32, bytes.last != 46 else { return false }
            return bytes.allSatisfy { Self.alphanumeric($0) || [32, 95, 46, 40, 41, 45].contains($0) }
        }
    }
    /// The SDK photo count edge confirms a completed capture before this listing is read.
    /// shortcut: media.config is assumed to append new files; verify this order on each glasses firmware.
    public var lastJPEG: String? {
        names.last { ["jpg", "jpeg"].contains($0.split(separator: ".").last?.lowercased() ?? "") }
    }
    public var jpegCount: UInt32 {
        UInt32(names.count { ["jpg", "jpeg"].contains($0.split(separator: ".").last?.lowercased() ?? "") })
    }
    /// Picks the photo a physical shutter press just created, or nil while it is not listed yet.
    /// - A saved listing (baseline) wins: only JPEGs absent from it can be chosen. Several new
    ///   files (burst, a video in between, a removed file) are not an error; the last new JPEG
    ///   in listing order is the latest one.
    /// - `expectedCount` is the glasses' own photo count after the shot; while the listing holds
    ///   fewer JPEGs the new photo is not there yet. 0 means the count was not reported.
    /// - Without a baseline (first photo from this glasses), a name already delivered before is
    ///   never returned again. With a baseline, a name missing from it is new even if the
    ///   glasses reused an old file name after their storage was cleared.
    /// - `window`: how many recent shots are still waiting to be received (#365). With 1 the latest
    ///   new JPEG is chosen. With more, the oldest of the last `window` new JPEGs is chosen so a batch
    ///   of background shots arrives in the order it was taken.
    public func physicalPhoto(baseline: GlassesMediaIndex?, expectedCount: UInt32, received: Set<String>,
                              window: Int = 1) -> String? {
        if expectedCount > 0, jpegCount < expectedCount { return nil }
        let jpegs = names.filter { ["jpg", "jpeg"].contains($0.split(separator: ".").last?.lowercased() ?? "") }
        guard let baseline else {
            // No earlier listing: only the latest JPEGs can be new, never a repeat, and
            // only when the glasses' photo count confirms the shot is already listed.
            guard expectedCount > 0 else { return nil }
            return jpegs.suffix(max(window, 1)).first { !received.contains($0) }
        }
        let known = Set(baseline.names)
        return jpegs.filter { !known.contains($0) }.suffix(max(window, 1)).first
    }
    /// The last `window` new JPEGs in shooting order (oldest first), for importing several
    /// background shots over one Wi-Fi connection (#365).
    public func physicalPhotos(baseline: GlassesMediaIndex?, expectedCount: UInt32, received: Set<String>,
                               window: Int) -> [String] {
        guard physicalPhoto(baseline: baseline, expectedCount: expectedCount, received: received, window: window) != nil else { return [] }
        let jpegs = names.filter { ["jpg", "jpeg"].contains($0.split(separator: ".").last?.lowercased() ?? "") }
        guard let baseline else { return jpegs.suffix(max(window, 1)).filter { !received.contains($0) } }
        let known = Set(baseline.names)
        return Array(jpegs.filter { !known.contains($0) }.suffix(max(window, 1)))
    }
    /// A complete pre-capture baseline takes precedence over listing order.
    public func newJPEG(comparedTo baseline: GlassesMediaIndex) throws -> String? {
        let old = Set(baseline.names), current = Set(names)
        guard old.isSubset(of: current) else { throw GlassesTransferFailure.ambiguousPhoto }
        let added = current.subtracting(old)
        guard !added.isEmpty else { return nil }
        guard added.count == 1, let name = added.first,
              ["jpg", "jpeg"].contains(name.split(separator: ".").last?.lowercased() ?? "") else {
            throw GlassesTransferFailure.ambiguousPhoto
        }
        return name
    }
    private static func alphanumeric(_ value: UInt8) -> Bool {
        (48...57).contains(value) || (65...90).contains(value) || (97...122).contains(value)
    }
}

/// Counts streamed bytes before allocating/writing them. A completed HTTP task
/// is insufficient when its announced body length does not match the payload.
public struct GlassesMediaByteBudget: Sendable {
    public private(set) var received: Int64 = 0
    private let expected: Int64
    private let maximum: Int64
    public init(expected: Int64, maximum: Int64) throws {
        guard maximum > 0, expected >= -1, expected <= maximum else { throw GlassesTransferFailure.tooLarge }
        self.expected = expected; self.maximum = maximum
    }
    public mutating func append(count: Int) throws {
        guard count >= 0 else { throw GlassesTransferFailure.incomplete }
        let sum = received.addingReportingOverflow(Int64(count))
        guard !sum.overflow, sum.partialValue <= maximum else { throw GlassesTransferFailure.tooLarge }
        guard expected < 0 || sum.partialValue <= expected else { throw GlassesTransferFailure.incomplete }
        received = sum.partialValue
    }
    public func finish(allowEmpty: Bool = false) throws {
        guard (allowEmpty || received > 0), expected < 0 || received == expected else { throw GlassesTransferFailure.incomplete }
    }
}
