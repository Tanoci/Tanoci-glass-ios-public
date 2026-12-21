import Foundation

public enum GlassesRTSPEvent: Equatable, Sendable {
    case send(Data)
    case negotiated(GlassesVideoTrack)
    case video(H264RTPEvent)
    case stopped
}

/// One RTSP/TCP attempt. The socket owner supplies monotonic seconds, enforces
/// tick deadlines and retires its connection after failure/stop. A successful
/// PLAY response is only protocol negotiation, never proof of decoded video.
public struct GlassesRTSPSession: Sendable {
    public enum Phase: Equatable, Sendable { case idle, describing, settingUp, starting, playing, stopping, stopped, failed }
    public private(set) var phase: Phase = .idle
    public private(set) var track: GlassesVideoTrack?
    public private(set) var lastNALType: UInt8?
    private let endpoint: GlassesRTSPEndpoint
    private var decoder = RTSPWireDecoder()
    private var assembler: H264RTPAssembler?
    private var sequence = 0
    private var pending: RTSPMethod?
    private var deadline: TimeInterval?
    private var lastNow: TimeInterval?
    private var nextKeepalive: TimeInterval?
    private var keepaliveInterval: TimeInterval = 30
    private var keepaliveMethod: RTSPMethod = .getParameter
    private var session: String?
    private var rtpChannel: UInt8 = 0
    private var rtcpChannel: UInt8 = 1
    public init(endpoint: GlassesRTSPEndpoint) { self.endpoint = endpoint }

    public mutating func start(now: TimeInterval) throws -> [GlassesRTSPEvent] {
        guard phase == .idle else { throw GlassesStreamFailure.malformedMessage }
        try clock(now)
        phase = .describing
        return [try request(.describe, target: endpoint, headers: ["Accept": "application/sdp"], now: now)]
    }
    public mutating func receive(_ data: Data, now: TimeInterval) throws -> [GlassesRTSPEvent] {
        guard phase != .idle, phase != .failed, phase != .stopped else { throw GlassesStreamFailure.lostStream }
        do {
            try clock(now)
            if let deadline, now >= deadline { throw GlassesStreamFailure.lostStream }
            var output: [GlassesRTSPEvent] = []
            for event in try decoder.append(data) {
                switch event {
                case .control(let message): output += try response(message, now: now)
                case .interleaved(let channel, let payload):
                    guard session != nil, channel == rtpChannel || channel == rtcpChannel else { throw GlassesStreamFailure.malformedMessage }
                    if phase == .playing && channel == rtpChannel {
                        let packet = try RTPVideoPacket(data: payload)
                        if packet.payloadType == track!.payloadType, let first = packet.payload.first {
                            lastNALType = first & 31
                        }
                        // Glasses firmware advertises mode 0 but sends FU-A (28).
                        // The assembler validates supported NAL types and fragment bounds.
                        // A lost marker can make one access unit exceed its bound.
                        // Drop that unit and wait for a keyframe without closing RTSP.
                        do {
                            output += try assembler!.append(payload).map(GlassesRTSPEvent.video)
                        } catch GlassesStreamFailure.tooLarge {
                            output.append(.video(.discontinuity))
                        }
                    }
                }
            }
            return output
        } catch { fail(); throw error }
    }
    public mutating func tick(now: TimeInterval) throws -> [GlassesRTSPEvent] {
        guard phase != .failed, phase != .stopped else { return [] }
        do {
            try clock(now)
            if let deadline, now >= deadline { throw GlassesStreamFailure.lostStream }
            if phase == .playing, pending == nil, let nextKeepalive, now >= nextKeepalive {
                return [try request(keepaliveMethod, target: track!.aggregate, now: now)]
            }
            return []
        } catch { fail(); throw error }
    }
    /// During an in-flight request, close the socket instead of pipelining a
    /// TEARDOWN whose response could be mistaken for the previous operation.
    public mutating func stop(now: TimeInterval) throws -> [GlassesRTSPEvent] {
        guard phase != .stopped else { return [] }
        do {
            try clock(now)
            if session != nil, pending == nil, phase == .playing {
                phase = .stopping
                return [try request(.teardown, target: track!.aggregate, now: now)]
            }
            phase = .stopped; pending = nil; deadline = nil; assembler = nil
            return [.stopped]
        } catch { fail(); throw error }
    }
    public mutating func endOfStream() throws {
        if phase == .stopped { return }
        fail(); throw GlassesStreamFailure.lostStream
    }
    private mutating func response(_ message: RTSPControlMessage, now: TimeInterval) throws -> [GlassesRTSPEvent] {
        guard case .response(let status) = message.start, message.cseq == sequence, let method = pending else {
            throw GlassesStreamFailure.malformedMessage
        }
        if status >= 100 && status < 200 { return [] }
        if method == .getParameter && (status == 405 || status == 501) {
            pending = nil; deadline = nil; keepaliveMethod = .options
            return [try request(.options, target: track!.aggregate, now: now)]
        }
        guard status == 200 else { throw GlassesStreamFailure.lostStream }
        if let raw = message.headers["session"], method != .setup {
            guard try sessionHeader(raw).id == session else { throw GlassesStreamFailure.malformedMessage }
        }
        pending = nil; deadline = nil
        switch method {
        case .describe:
            guard message.headers["content-type"]?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() == "application/sdp",
                  message.headers["content-encoding"] == nil else { throw GlassesStreamFailure.unsupportedVideo }
            let base: String?
            if let contentBase = message.headers["content-base"] { base = contentBase }
            else { base = message.headers["content-location"] }
            let selected = try GlassesSDP.video(message.body, endpoint: endpoint, contentBase: base)
            track = selected; assembler = try H264RTPAssembler(payloadType: selected.payloadType)
            phase = .settingUp
            return [try request(.setup, target: selected.control, headers: ["Transport": "RTP/AVP/TCP;unicast;interleaved=0-1"], now: now)]
        case .setup:
            guard let raw = message.headers["session"], let transport = message.headers["transport"] else { throw GlassesStreamFailure.malformedMessage }
            let parsed = try sessionHeader(raw); session = parsed.id
            keepaliveInterval = min(30, Double(parsed.timeout) / 2)
            let channels = try transportChannels(transport); rtpChannel = channels.0; rtcpChannel = channels.1
            phase = .starting
            return [try request(.play, target: track!.aggregate, now: now)]
        case .play:
            phase = .playing; nextKeepalive = now + keepaliveInterval
            var events: [GlassesRTSPEvent] = [.negotiated(track!)]
            if !track!.parameterSets.isEmpty { events.append(.video(.parameterSets(track!.parameterSets))) }
            return events
        case .getParameter, .options:
            nextKeepalive = now + keepaliveInterval; return []
        case .teardown:
            phase = .stopped; assembler = nil; return [.stopped]
        }
    }
    private mutating func request(_ method: RTSPMethod, target: GlassesRTSPEndpoint,
                                 headers: [String: String] = [:], now: TimeInterval) throws -> GlassesRTSPEvent {
        guard sequence < Int.max, pending == nil else { throw GlassesStreamFailure.malformedMessage }
        sequence += 1
        var fields = headers
        if let session { fields["Session"] = session }
        let data = try RTSPRequest.encode(method, endpoint: target, cseq: sequence, headers: fields)
        pending = method; deadline = now + min(8, keepaliveInterval)
        return .send(data)
    }
    private mutating func clock(_ now: TimeInterval) throws {
        guard now.isFinite, now >= 0, lastNow.map({ now >= $0 }) ?? true else { throw GlassesStreamFailure.malformedMessage }
        lastNow = now
    }
    private mutating func fail() { phase = .failed; pending = nil; deadline = nil; assembler = nil }
    private func sessionHeader(_ raw: String) throws -> (id: String, timeout: Int) {
        let parts = raw.split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let id = parts.first, !id.isEmpty, id.utf8.count <= 256,
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [36,45,95,46,43].contains($0) }),
              parts.count <= 2 else { throw GlassesStreamFailure.malformedMessage }
        var timeout = 60
        if parts.count == 2 {
            let pair = parts[1].split(separator: "=", omittingEmptySubsequences: false)
            guard pair.count == 2, pair[0].lowercased() == "timeout", RTSPWireDecoder.decimal(String(pair[1])),
                  let value = Int(pair[1]), (2...86_400).contains(value) else { throw GlassesStreamFailure.malformedMessage }
            timeout = value
        }
        return (id, timeout)
    }
    private func transportChannels(_ raw: String) throws -> (UInt8, UInt8) {
        let fields = raw.split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.first?.uppercased() == "RTP/AVP/TCP", fields.count <= 16, !raw.contains(",") else { throw GlassesStreamFailure.unsupportedVideo }
        var seen: Set<String> = []; var channels: (UInt8, UInt8)?
        for field in fields.dropFirst() {
            let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = pair.first else { throw GlassesStreamFailure.malformedMessage }
            let name = first.lowercased()
            guard seen.insert(name).inserted, name != "multicast" else { throw GlassesStreamFailure.malformedMessage }
            if name == "interleaved" {
                guard pair.count == 2 else { throw GlassesStreamFailure.malformedMessage }
                let values = pair[1].split(separator: "-", omittingEmptySubsequences: false)
                guard values.count == 2, values.allSatisfy({ RTSPWireDecoder.decimal(String($0)) }),
                      let a = UInt8(values[0]), let b = UInt8(values[1]), a < 255, b == a + 1 else { throw GlassesStreamFailure.malformedMessage }
                channels = (a, b)
            } else if name == "mode" {
                guard pair.count == 2, pair[1].uppercased().replacingOccurrences(of: "\"", with: "") == "PLAY" else { throw GlassesStreamFailure.unsupportedVideo }
            } else if name == "unicast" && pair.count != 1 { throw GlassesStreamFailure.malformedMessage }
        }
        guard seen.contains("unicast"), let channels else { throw GlassesStreamFailure.malformedMessage }
        return channels
    }
}
