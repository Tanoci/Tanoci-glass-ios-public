import Foundation

/// Same application/key separation as Android StreamTargetUrlPolicy. Never accepts
/// credentials, a query, or a second path segment inside the server field.
public enum LiveStreamTargetPolicy {
    public static let defaultIngest = "rtmps://a.rtmps.youtube.com:443/live2"
    public static func normalizeIngest(_ raw: String) -> String? {
        let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard candidate.utf8.count <= 2048,
              candidate.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }),
              !candidate.contains("%"), !candidate.contains("\\"),
              validPort(candidate),
              let parts = URLComponents(string: candidate), parts.scheme?.lowercased() == "rtmps",
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let host = parts.host?.lowercased(), validHost(host),
              parts.port == nil || (1...65535).contains(parts.port!),
              candidate.range(of: #"^rtmps://(?:\[[0-9a-f:.]+\]|[a-z0-9.-]+)(?::[0-9]+)?/[A-Za-z0-9._~-]+/?$"#, options: [.regularExpression, .caseInsensitive]) != nil
        else { return nil }
        let application = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard application != ".", application != ".." else { return nil }
        if host == "a.rtmps.youtube.com", application == "live2", parts.port == nil || parts.port == 443 {
            return defaultIngest
        }
        return "rtmps://\(host)\(parts.port.map { ":\($0)" } ?? "")/\(application)"
    }
    public static func normalizeKey(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...512).contains(key.utf8.count), key != ".", key != "..",
              key.range(of: #"^[A-Za-z0-9._~-]+$"#, options: .regularExpression) != nil else { return nil }
        return key
    }
    public static func publishURL(ingest: String, key: String) -> URL? {
        guard let endpoint = normalizeIngest(ingest), let token = normalizeKey(key) else { return nil }
        return URL(string: endpoint + "/" + token)
    }
    private static func validHost(_ host: String) -> Bool {
        if host.hasPrefix("["), host.hasSuffix("]") {
            return validIPv6(String(host.dropFirst().dropLast()))
        }
        guard !host.isEmpty, host.utf8.count <= 253, !host.hasSuffix(".") else { return false }
        return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-") &&
            label.allSatisfy { "abcdefghijklmnopqrstuvwxyz0123456789-".contains($0) }
        }
    }
    private static func validPort(_ candidate: String) -> Bool {
        let authority = String(candidate.dropFirst(8).prefix { $0 != "/" })
        let suffix: Substring
        if authority.hasPrefix("["), let end = authority.firstIndex(of: "]") {
            suffix = authority[authority.index(after: end)...]
        } else if let start = authority.firstIndex(of: ":") { suffix = authority[start...] }
        else { return true }
        guard !suffix.isEmpty else { return true }
        guard suffix.first == ":", let port = Int(suffix.dropFirst()), (1...65535).contains(port) else { return false }
        return true
    }
    private static func validIPv6(_ literal: String) -> Bool {
        // Foundation's URL parser also accepts malformed literals such as [:::].
        // Validate compression and group counts independently on every platform.
        guard literal.contains(":"), !literal.contains(":::") else { return false }
        let halves = literal.components(separatedBy: "::")
        guard halves.count <= 2 else { return false }
        let groups = halves.flatMap { $0.isEmpty ? [] : $0.components(separatedBy: ":") }
        var count = 0
        for (index, group) in groups.enumerated() {
            if group.contains(".") {
                guard index == groups.count - 1, literal.hasSuffix(group) else { return false }
                let octets = group.components(separatedBy: ".")
                guard octets.count == 4, octets.allSatisfy({ part in
                    !part.isEmpty && part.count <= 3 && part.allSatisfy { "0123456789".contains($0) } &&
                    (Int(part).map { (0...255).contains($0) } ?? false) && (part.count == 1 || !part.hasPrefix("0"))
                }) else { return false }
                count += 2
            } else {
                guard (1...4).contains(group.count), group.allSatisfy({ "0123456789abcdef".contains($0) }) else { return false }
                count += 1
            }
        }
        return halves.count == 2 ? count < 8 : count == 8
    }
}

public enum LiveStreamEndpointSelection: Codable, Equatable, Sendable {
    case defaultServer, custom(String), invalid
}
public enum LiveStreamTargetFailure: Error, Equatable, Sendable {
    case invalidEndpoint, invalidKey, missingKey, storageUnavailable
    public var message: String {
        switch self {
        case .invalidEndpoint: return "송출 서버 주소를 확인해 주세요. rtmps:// 주소와 앱 경로만 입력해 주세요."
        case .invalidKey: return "스트림 키 형식을 확인해 주세요. 공백이나 / 기호는 사용할 수 없어요."
        case .missingKey: return "스트림 키를 먼저 저장해 주세요."
        case .storageUnavailable: return "송출 설정을 읽거나 저장하지 못했어요. 기기 잠금을 해제한 뒤 다시 시도해 주세요."
        }
    }
}
public protocol LiveStreamEndpointPersisting: AnyObject {
    func loadEndpoint() throws -> LiveStreamEndpointSelection
    func saveEndpoint(_ value: LiveStreamEndpointSelection) throws
}
public protocol LiveStreamKeyPersisting: AnyObject {
    func readKey() throws -> String?
    func writeKey(_ key: String) throws
    func deleteKey() throws
}
public struct LiveStreamTargetSnapshot: Equatable, Sendable {
    public let ingest: String
    public let hasKey: Bool
    public let endpointInvalid: Bool
    public let storageUnavailable: Bool
    public init(ingest: String, hasKey: Bool, endpointInvalid: Bool, storageUnavailable: Bool) {
        self.ingest = ingest
        self.hasKey = hasKey
        self.endpointInvalid = endpointInvalid
        self.storageUnavailable = storageUnavailable
    }
}
public struct LivePublishTarget: CustomStringConvertible, CustomDebugStringConvertible {
    public let ingest: String
    public let streamKey: String
    public var description: String { "LivePublishTarget(<redacted>)" }
    public var debugDescription: String { description }
}

/// Caller serializes access (the app owns this on MainActor). Secrets never enter
/// the UI snapshot or endpoint preferences; resolution rereads storage each time.
public final class LiveStreamTargetStore {
    private let endpoints: any LiveStreamEndpointPersisting
    private let keys: any LiveStreamKeyPersisting
    public init(endpoints: any LiveStreamEndpointPersisting, keys: any LiveStreamKeyPersisting) {
        self.endpoints = endpoints; self.keys = keys
    }
    public func snapshot() -> LiveStreamTargetSnapshot {
        do {
            let selection = try endpoints.loadEndpoint()
            let endpoint = normalized(selection)
            let key = try keys.readKey()
            return LiveStreamTargetSnapshot(ingest: endpoint ?? "",
                hasKey: key.flatMap(LiveStreamTargetPolicy.normalizeKey) != nil,
                endpointInvalid: endpoint == nil, storageUnavailable: false)
        } catch {
            return LiveStreamTargetSnapshot(ingest: "",
                hasKey: false, endpointInvalid: true, storageUnavailable: true)
        }
    }
    /// Empty key input preserves the saved key. Only the dedicated delete action removes it.
    public func save(ingest: String, enteredKey: String) throws {
        let selection: LiveStreamEndpointSelection
        guard let endpoint = LiveStreamTargetPolicy.normalizeIngest(ingest) else { throw LiveStreamTargetFailure.invalidEndpoint }
        selection = .custom(endpoint)
        do { try endpoints.saveEndpoint(selection) } catch { throw LiveStreamTargetFailure.storageUnavailable }
        if !enteredKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let key = LiveStreamTargetPolicy.normalizeKey(enteredKey) else { throw LiveStreamTargetFailure.invalidKey }
            do { try keys.writeKey(key) } catch { throw LiveStreamTargetFailure.storageUnavailable }
        }
    }
    public func clearKey() throws {
        do { try keys.deleteKey() } catch { throw LiveStreamTargetFailure.storageUnavailable }
    }
    public func resolve() throws -> LivePublishTarget {
        let selection: LiveStreamEndpointSelection
        let saved: String?
        do { selection = try endpoints.loadEndpoint(); saved = try keys.readKey() }
        catch { throw LiveStreamTargetFailure.storageUnavailable }
        guard let endpoint = normalized(selection) else { throw LiveStreamTargetFailure.invalidEndpoint }
        guard let saved else { throw LiveStreamTargetFailure.missingKey }
        guard let key = LiveStreamTargetPolicy.normalizeKey(saved) else { throw LiveStreamTargetFailure.invalidKey }
        return LivePublishTarget(ingest: endpoint, streamKey: key)
    }
    private func normalized(_ selection: LiveStreamEndpointSelection) -> String? {
        switch selection {
        case .defaultServer: return nil
        case .custom(let value): return LiveStreamTargetPolicy.normalizeIngest(value)
        case .invalid: return nil
        }
    }
}
