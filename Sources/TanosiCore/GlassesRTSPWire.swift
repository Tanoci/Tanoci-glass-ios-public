import Foundation

public enum GlassesStreamFailure: Error, Equatable, Sendable {
    case invalidEndpoint, malformedMessage, tooLarge, unsupportedVideo, lostStream
    public var message: String {
        switch self {
        case .invalidEndpoint: return "안경 LIVE 영상 주소를 확인하지 못했어요."
        case .malformedMessage: return "안경 LIVE 영상 응답을 읽지 못했어요."
        case .tooLarge: return "안경 LIVE 영상 데이터가 처리 범위를 초과했어요."
        case .unsupportedVideo: return "이 안경 LIVE 영상 형식은 아직 재생할 수 없어요."
        case .lostStream: return "안경 LIVE 영상 연결이 끊겼어요."
        }
    }
}

/// Only the private glasses peer supplied by the active SDK/Wi-Fi owner.
/// SDP control URLs may change the path, but never switch host, port or scheme.
public struct GlassesRTSPEndpoint: Equatable, Sendable {
    public let url: URL
    public var host: String { url.host! }
    public var port: Int { url.port ?? 554 }
    public init(_ raw: String) throws {
        guard raw.utf8.count <= 2_048, raw.utf8.allSatisfy({ $0 > 32 && $0 < 127 }), !raw.contains("\\"),
              var parts = URLComponents(string: raw), parts.scheme?.lowercased() == "rtsp",
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let host = parts.host, GlassesMediaEndpoint.isPrivateIPv4(host),
              (1...65_535).contains(parts.port ?? 554),
              !parts.path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == "." || $0 == ".." }) else {
            throw GlassesStreamFailure.invalidEndpoint
        }
        parts.scheme = "rtsp"
        if parts.path.isEmpty { parts.path = "/" }
        guard let url = parts.url else { throw GlassesStreamFailure.invalidEndpoint }
        self.url = url
    }
    public func control(_ value: String, contentBase: GlassesRTSPEndpoint? = nil) throws -> GlassesRTSPEndpoint {
        let base = contentBase ?? self
        guard samePeer(base), !value.isEmpty, value.utf8.count <= 2_048,
              value.utf8.allSatisfy({ $0 > 32 && $0 < 127 }), !value.contains("\\") else { throw GlassesStreamFailure.invalidEndpoint }
        if value == "*" { return base }
        guard let resolved = URL(string: value, relativeTo: base.url)?.absoluteURL else { throw GlassesStreamFailure.invalidEndpoint }
        let target = try GlassesRTSPEndpoint(resolved.absoluteString)
        guard samePeer(target) else { throw GlassesStreamFailure.invalidEndpoint }
        return target
    }
    private func samePeer(_ other: GlassesRTSPEndpoint) -> Bool { host == other.host && port == other.port }
}

public struct RTSPControlMessage: Equatable, Sendable {
    public enum Start: Equatable, Sendable {
        case response(status: Int)
        case request(method: String, target: String)
    }
    public let start: Start
    public let cseq: Int
    public let headers: [String: String]
    public let body: Data
}
public enum RTSPInbound: Equatable, Sendable {
    case control(RTSPControlMessage)
    case interleaved(channel: UInt8, payload: Data)
}

/// RFC 2326 control messages and $-framed RTP/RTCP share one TCP byte stream.
/// A protocol error poisons this attempt; it must not be reused to resynchronize
/// arbitrary bytes into video. Network ownership and RTP decoding are separate.
public struct RTSPWireDecoder: Sendable {
    public static let maximumHeaderBytes = 8_192
    public static let maximumBodyBytes = 65_536
    public static let maximumBufferedBytes = 262_144
    private var buffer = Data()
    private var failed = false
    public init() {}
    public var pendingBytes: Int { buffer.count }
    public mutating func append(_ data: Data) throws -> [RTSPInbound] {
        guard !failed else { throw GlassesStreamFailure.malformedMessage }
        do { return try decode(data) }
        catch { failed = true; buffer.removeAll(keepingCapacity: false); throw error }
    }
    public func finish() throws {
        guard !failed, buffer.isEmpty else { throw GlassesStreamFailure.lostStream }
    }
    private mutating func decode(_ data: Data) throws -> [RTSPInbound] {
        guard data.count <= Self.maximumBufferedBytes - buffer.count else { throw GlassesStreamFailure.tooLarge }
        buffer.append(data)
        var events: [RTSPInbound] = []
        while !buffer.isEmpty {
            guard events.count < 1_024 else { throw GlassesStreamFailure.tooLarge }
            if buffer[0] == 36 {
                guard buffer.count >= 4 else { break }
                let count = Int(buffer[2]) * 256 + Int(buffer[3])
                guard buffer.count >= 4 + count else { break }
                events.append(.interleaved(channel: buffer[1], payload: buffer.subdata(in: 4..<(4 + count))))
                buffer = Data(buffer.dropFirst(4 + count))
                continue
            }
            guard let boundary = buffer.range(of: Data([13, 10, 13, 10])) else {
                guard buffer.count <= Self.maximumHeaderBytes else { throw GlassesStreamFailure.tooLarge }
                break
            }
            guard boundary.upperBound <= Self.maximumHeaderBytes else { throw GlassesStreamFailure.tooLarge }
            let parsed = try parseHeader(buffer.subdata(in: 0..<boundary.lowerBound))
            let end = boundary.upperBound + parsed.length
            guard buffer.count >= end else { break }
            events.append(.control(RTSPControlMessage(start: parsed.start, cseq: parsed.cseq, headers: parsed.headers,
                body: buffer.subdata(in: boundary.upperBound..<end))))
            buffer = Data(buffer.dropFirst(end))
        }
        return events
    }
    private func parseHeader(_ data: Data) throws -> (start: RTSPControlMessage.Start, cseq: Int, headers: [String: String], length: Int) {
        guard let text = String(data: data, encoding: .ascii) else { throw GlassesStreamFailure.malformedMessage }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first, lines.count <= 129 else { throw GlassesStreamFailure.malformedMessage }
        let parts = first.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { throw GlassesStreamFailure.malformedMessage }
        let start: RTSPControlMessage.Start
        if parts[0] == "RTSP/1.0" {
            guard parts[1].utf8.count == 3, Self.decimal(parts[1]), let status = Int(parts[1]), (100...599).contains(status),
                  Self.headerValue(parts[2]) else { throw GlassesStreamFailure.malformedMessage }
            start = .response(status: status)
        } else {
            guard Self.token(parts[0]), parts[0].utf8.count <= 32, parts[2] == "RTSP/1.0", !parts[1].isEmpty,
                  parts[1].utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { throw GlassesStreamFailure.malformedMessage }
            start = .request(method: parts[0], target: parts[1])
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw GlassesStreamFailure.malformedMessage }
            let name = String(line[..<colon]).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard Self.token(name), Self.headerValue(value), value.utf8.count <= 2_048 else { throw GlassesStreamFailure.malformedMessage }
            if headers[name] != nil {
                guard !["cseq", "content-length", "session", "transport", "content-base", "content-location", "content-type"].contains(name) else { throw GlassesStreamFailure.malformedMessage }
                headers[name] = headers[name]! + ", " + value
            } else { headers[name] = value }
        }
        guard let cseqText = headers["cseq"], Self.decimal(cseqText), let cseq = Int(cseqText), cseq > 0,
              headers["transfer-encoding"] == nil else { throw GlassesStreamFailure.malformedMessage }
        let lengthText = headers["content-length"] ?? "0"
        guard Self.decimal(lengthText), let length = Int(lengthText), length <= Self.maximumBodyBytes else { throw GlassesStreamFailure.tooLarge }
        return (start, cseq, headers, length)
    }
    static func decimal(_ value: String) -> Bool { !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) } }
    static func token(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }
    static func headerValue(_ value: String) -> Bool { value.utf8.allSatisfy { $0 == 9 || (32..<127).contains($0) } }
}

public enum RTSPMethod: String, Sendable { case options = "OPTIONS", describe = "DESCRIBE", setup = "SETUP", play = "PLAY", getParameter = "GET_PARAMETER", teardown = "TEARDOWN" }
public enum RTSPRequest {
    public static func encode(_ method: RTSPMethod, endpoint: GlassesRTSPEndpoint, cseq: Int, headers: [String: String] = [:]) throws -> Data {
        guard cseq > 0, headers.count <= 16 else { throw GlassesStreamFailure.malformedMessage }
        var seen: Set<String> = ["cseq", "user-agent", "content-length"]
        var lines = ["\(method.rawValue) \(endpoint.url.absoluteString) RTSP/1.0", "CSeq: \(cseq)", "User-Agent: TANOCI-iOS"]
        for key in headers.keys.sorted() {
            let value = headers[key]!
            guard RTSPWireDecoder.token(key), seen.insert(key.lowercased()).inserted, RTSPWireDecoder.headerValue(value), value.utf8.count <= 2_048 else {
                throw GlassesStreamFailure.malformedMessage
            }
            lines.append("\(key): \(value)")
        }
        lines.append("Content-Length: 0")
        let result = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        guard result.count <= RTSPWireDecoder.maximumHeaderBytes else { throw GlassesStreamFailure.tooLarge }
        return result
    }
}
