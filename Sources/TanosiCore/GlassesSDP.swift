import Foundation

public struct GlassesVideoTrack: Equatable, Sendable {
    public let control: GlassesRTSPEndpoint
    public let aggregate: GlassesRTSPEndpoint
    public let payloadType: UInt8
    public let packetizationMode: Int
    public let parameterSets: [Data]
}

/// Selects one H.264 video track. Audio is deliberately not negotiated here:
/// glasses microphone ownership is a separate requirement for live publishing.
public enum GlassesSDP {
    private struct Media {
        var kind: String
        var supportedTransport: Bool
        var payloads: [UInt8]
        var control: String?
        var maps: [UInt8: String] = [:]
        var formats: [UInt8: String] = [:]
    }
    public static func video(_ data: Data, endpoint: GlassesRTSPEndpoint,
                             contentBase: String? = nil) throws -> GlassesVideoTrack {
        guard !data.isEmpty, data.count <= 65_536, let text = String(data: data, encoding: .utf8),
              text.utf8.allSatisfy({ $0 == 9 || $0 == 10 || $0 == 13 || $0 >= 32 && $0 != 127 }) else {
            throw GlassesStreamFailure.malformedMessage
        }
        let base = try contentBase.map { try endpoint.control($0) } ?? endpoint
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count <= 512, lines.first == "v=0" else { throw GlassesStreamFailure.malformedMessage }
        var sessionControl: String?
        var media: [Media] = []
        for (index, line) in lines.enumerated() {
            if line.isEmpty && index == lines.count - 1 { continue }
            guard line.utf8.count <= 8_192, !line.contains("\r"), line.count >= 2,
                  line.dropFirst().first == "=" else { throw GlassesStreamFailure.malformedMessage }
            if index > 0 && line.hasPrefix("v=") { throw GlassesStreamFailure.malformedMessage }
            if line.hasPrefix("m=") {
                let parts = line.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                guard media.count < 16, parts.count >= 4, parts.count <= 35,
                      RTSPWireDecoder.decimal(parts[1]), let port = Int(parts[1]), (0...65_535).contains(port) else {
                    throw GlassesStreamFailure.malformedMessage
                }
                var payloads: [UInt8] = []
                for value in parts.dropFirst(3) {
                    guard RTSPWireDecoder.decimal(value), let pt = UInt8(value), pt < 128,
                          !payloads.contains(pt) else { throw GlassesStreamFailure.malformedMessage }
                    payloads.append(pt)
                }
                // SDP's zero port is common for RTSP-controlled unicast tracks;
                // SETUP chooses the actual transport rather than using this port.
                media.append(Media(kind: parts[0], supportedTransport: parts[2].uppercased() == "RTP/AVP", payloads: payloads))
            } else if line.hasPrefix("a=control:") {
                let value = String(line.dropFirst(10))
                guard !value.isEmpty else { throw GlassesStreamFailure.malformedMessage }
                if media.isEmpty {
                    guard sessionControl == nil else { throw GlassesStreamFailure.malformedMessage }
                    sessionControl = value
                } else {
                    guard media[media.count - 1].control == nil else { throw GlassesStreamFailure.malformedMessage }
                    media[media.count - 1].control = value
                }
            } else if line.hasPrefix("a=rtpmap:") || line.hasPrefix("a=fmtp:") {
                guard !media.isEmpty else { throw GlassesStreamFailure.malformedMessage }
                let isMap = line.hasPrefix("a=rtpmap:")
                let parts = line.dropFirst(isMap ? 9 : 7).split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
                guard parts.count == 2, RTSPWireDecoder.decimal(String(parts[0])), let pt = UInt8(parts[0]),
                      media[media.count - 1].payloads.contains(pt) else { throw GlassesStreamFailure.malformedMessage }
                if isMap {
                    guard media[media.count - 1].maps[pt] == nil else { throw GlassesStreamFailure.malformedMessage }
                    media[media.count - 1].maps[pt] = String(parts[1])
                } else {
                    guard media[media.count - 1].formats[pt] == nil else { throw GlassesStreamFailure.malformedMessage }
                    media[media.count - 1].formats[pt] = String(parts[1])
                }
            }
        }
        let aggregate = try sessionControl.map { try endpoint.control($0, contentBase: base) }
        for track in media where track.kind == "video" && track.supportedTransport {
            for pt in track.payloads where track.maps[pt]?.uppercased() == "H264/90000" {
                guard let control = track.control, control != "*" else { throw GlassesStreamFailure.malformedMessage }
                let destination = try endpoint.control(control, contentBase: base)
                let format = try parameters(track.formats[pt] ?? "")
                let rawMode = format["packetization-mode"] ?? "0"
                guard rawMode == "0" || rawMode == "1" else { continue }
                if let profile = format["profile-level-id"] {
                    guard profile.utf8.count == 6, profile.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
                        throw GlassesStreamFailure.malformedMessage
                    }
                }
                let sets = try parameterSets(format["sprop-parameter-sets"])
                return GlassesVideoTrack(control: destination, aggregate: aggregate ?? destination,
                    payloadType: pt, packetizationMode: rawMode == "1" ? 1 : 0, parameterSets: sets)
            }
        }
        #if DEBUG
        let video = media.filter { $0.kind == "video" }
        NSLog("[TanosiLive] SDP unsupported videoTracks=%ld rtpAvp=%ld h264=%ld h265=%ld",
              video.count, video.filter(\.supportedTransport).count,
              video.filter { $0.maps.values.contains { $0.uppercased() == "H264/90000" } }.count,
              video.filter { $0.maps.values.contains { $0.uppercased().hasPrefix("H265/") } }.count)
        #endif
        throw GlassesStreamFailure.unsupportedVideo
    }
    private static func parameters(_ value: String) throws -> [String: String] {
        if value.isEmpty { return [:] }
        let pieces = value.split(separator: ";", omittingEmptySubsequences: false)
        guard pieces.count <= 32 else { throw GlassesStreamFailure.tooLarge }
        var result: [String: String] = [:]
        for piece in pieces {
            let pair = piece.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { throw GlassesStreamFailure.malformedMessage }
            let key = pair[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            guard RTSPWireDecoder.token(key), !value.isEmpty, result[key] == nil else { throw GlassesStreamFailure.malformedMessage }
            result[key] = value
        }
        return result
    }
    private static func parameterSets(_ raw: String?) throws -> [Data] {
        guard let raw else { return [] } // In-band SPS/PPS are supported by the RTP assembler.
        let encoded = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard (2...16).contains(encoded.count) else { throw GlassesStreamFailure.malformedMessage }
        var sets: [Data] = []
        for value in encoded {
            guard value.utf8.count <= 5_464, let data = Data(base64Encoded: String(value)),
                  (2...4_096).contains(data.count), data.first! & 128 == 0,
                  [7, 8].contains(data.first! & 31), data.base64EncodedString() == value else {
                throw GlassesStreamFailure.malformedMessage
            }
            sets.append(data)
        }
        guard sets.contains(where: { $0.first! & 31 == 7 }), sets.contains(where: { $0.first! & 31 == 8 }) else {
            throw GlassesStreamFailure.malformedMessage
        }
        return sets
    }
}
