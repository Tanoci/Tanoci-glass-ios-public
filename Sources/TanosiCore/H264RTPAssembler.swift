import Foundation

public struct RTPVideoPacket: Equatable, Sendable {
    public let sequence: UInt16
    public let timestamp: UInt32
    public let ssrc: UInt32
    public let payloadType: UInt8
    public let marker: Bool
    public let payload: Data
    public init(data: Data) throws {
        guard (12...65_535).contains(data.count) else { throw GlassesStreamFailure.malformedMessage }
        let b = [UInt8](data)
        guard b[0] >> 6 == 2 else { throw GlassesStreamFailure.malformedMessage }
        var start = 12 + Int(b[0] & 15) * 4
        guard start <= b.count else { throw GlassesStreamFailure.malformedMessage }
        if b[0] & 16 != 0 {
            guard start + 4 <= b.count else { throw GlassesStreamFailure.malformedMessage }
            let words = Int(b[start + 2]) * 256 + Int(b[start + 3])
            start += 4 + words * 4
            guard start <= b.count else { throw GlassesStreamFailure.malformedMessage }
        }
        var end = b.count
        if b[0] & 32 != 0 {
            let padding = Int(b[b.count - 1])
            guard padding > 0, padding <= end - start else { throw GlassesStreamFailure.malformedMessage }
            end -= padding
        }
        guard start < end else { throw GlassesStreamFailure.malformedMessage }
        sequence = UInt16(b[2]) << 8 | UInt16(b[3])
        timestamp = Self.word(b, 4); ssrc = Self.word(b, 8)
        payloadType = b[1] & 127; marker = b[1] & 128 != 0
        payload = Data(b[start..<end])
    }
    private static func word(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
}

public struct H264AccessUnit: Equatable, Sendable {
    public let timestamp: UInt32
    public let nalUnits: [Data]
    public var isKeyFrame: Bool { nalUnits.contains { $0.first.map { $0 & 31 == 5 } ?? false } }
    /// Length-prefixed AVC sample. Platform decoder still validates the actual
    /// H.264 bitstream; packet integrity is not proof that a frame decoded.
    public var avcc: Data {
        var result = Data()
        for nal in nalUnits {
            let length = UInt32(nal.count)
            result.append(contentsOf: [UInt8((length >> 24) & 255), UInt8((length >> 16) & 255), UInt8((length >> 8) & 255), UInt8(length & 255)])
            result.append(nal)
        }
        return result
    }
}
public enum H264RTPEvent: Equatable, Sendable {
    case discontinuity
    case parameterSets([Data])
    case accessUnit(H264AccessUnit)
}

/// RFC 6184 single-NAL / STAP-A / FU-A (packetization modes 0 and 1).
/// Feed the negotiated video RTP stream in transport order; an optional UDP
/// reordering buffer belongs before this parser. RTP timestamps remain raw so
/// the decoder, rather than this packet layer, can handle B-frame presentation.
public struct H264RTPAssembler: Sendable {
    private let payloadType: UInt8
    private let maximumBytes: Int
    private var source: UInt32?
    private var previous: RTPVideoPacket?
    private var timestamp: UInt32?
    private var units: [Data] = []
    private var unitBytes = 0
    private var fragment: Data?
    private var fragmentHeader: UInt8?
    private var packetCount = 0
    private var boundaryKnown = false
    public private(set) var awaitingKeyFrame = true
    public init(payloadType: UInt8, maximumAccessUnitBytes: Int = 4 * 1_024 * 1_024) throws {
        guard payloadType < 128, (64...(16 * 1_024 * 1_024)).contains(maximumAccessUnitBytes) else { throw GlassesStreamFailure.unsupportedVideo }
        self.payloadType = payloadType; maximumBytes = maximumAccessUnitBytes
    }
    public mutating func append(_ data: Data) throws -> [H264RTPEvent] {
        do { return try consume(RTPVideoPacket(data: data)) }
        catch { clearUnit(); boundaryKnown = false; awaitingKeyFrame = true; throw error }
    }
    public mutating func reset() {
        clearUnit(); source = nil; previous = nil; boundaryKnown = false; awaitingKeyFrame = true
    }
    private mutating func consume(_ packet: RTPVideoPacket) throws -> [H264RTPEvent] {
        guard packet.payloadType == payloadType else { return [] }
        if let source, source != packet.ssrc { throw GlassesStreamFailure.lostStream }
        source = packet.ssrc
        var events: [H264RTPEvent] = []
        if let previous {
            if packet.sequence == previous.sequence {
                guard packet == previous else { throw GlassesStreamFailure.malformedMessage }
                return []
            }
            let distance = packet.sequence &- (previous.sequence &+ 1)
            if distance >= 0x8000 { return [] } // Late packet cannot rewind this stream.
            if distance != 0 {
                clearUnit(); boundaryKnown = false; awaitingKeyFrame = true
                events.append(.discontinuity)
            }
        }
        previous = packet
        if let timestamp, timestamp != packet.timestamp {
            if fragment != nil {
                clearUnit(); awaitingKeyFrame = true; events.append(.discontinuity)
            } else { events += finishUnit() }
            // Consecutive packets straddling timestamps establish a boundary
            // even when a sender omitted the previous marker bit.
            boundaryKnown = true
        }
        if timestamp == nil { timestamp = packet.timestamp }
        packetCount += 1
        guard packetCount <= 8_192 else { throw GlassesStreamFailure.tooLarge }
        let b = [UInt8](packet.payload), type = b[0] & 31
        guard b[0] & 128 == 0 else { throw GlassesStreamFailure.malformedMessage }
        switch type {
        case 1...23:
            guard fragment == nil else { throw GlassesStreamFailure.malformedMessage }
            try addNAL(packet.payload)
        case 24:
            guard fragment == nil else { throw GlassesStreamFailure.malformedMessage }
            var offset = 1, count = 0
            while offset < b.count {
                guard offset + 2 <= b.count else { throw GlassesStreamFailure.malformedMessage }
                let size = Int(b[offset]) * 256 + Int(b[offset + 1]); offset += 2
                guard size > 0, size <= b.count - offset else { throw GlassesStreamFailure.malformedMessage }
                try addNAL(Data(b[offset..<(offset + size)])); offset += size; count += 1
            }
            guard count > 0 else { throw GlassesStreamFailure.malformedMessage }
        case 28:
            guard b.count >= 2 else { throw GlassesStreamFailure.malformedMessage }
            let starts = b[1] & 128 != 0, ends = b[1] & 64 != 0
            let nalType = b[1] & 31, header = (b[0] & 0xe0) | nalType
            guard (1...23).contains(nalType), !(starts && ends) else { throw GlassesStreamFailure.malformedMessage }
            // The reserved FU bit is ignored as RFC 6184 requires. Empty FU
            // payloads are permitted, but packet and access-unit limits remain.
            if starts {
                guard fragment == nil else { throw GlassesStreamFailure.malformedMessage }
                fragment = Data([header]); fragmentHeader = header
            } else if fragment == nil {
                // Startup/loss may land mid-fragment; do not construct a NAL.
                boundaryKnown = false; awaitingKeyFrame = true
                if packet.marker { clearUnit(); boundaryKnown = true }
                return events
            }
            guard fragmentHeader == header else { throw GlassesStreamFailure.malformedMessage }
            guard unitBytes + (fragment?.count ?? 0) + b.count - 2 + 4 <= maximumBytes else { throw GlassesStreamFailure.tooLarge }
            fragment?.append(contentsOf: b.dropFirst(2))
            if ends {
                let nal = fragment!; fragment = nil; fragmentHeader = nil; try addNAL(nal)
            }
        default: throw GlassesStreamFailure.unsupportedVideo
        }
        if packet.marker {
            guard fragment == nil else { throw GlassesStreamFailure.malformedMessage }
            events += finishUnit(); boundaryKnown = true
        }
        return events
    }
    private mutating func addNAL(_ data: Data) throws {
        guard let header = data.first, header & 128 == 0, (1...23).contains(header & 31) else { throw GlassesStreamFailure.malformedMessage }
        guard units.count < 256, data.count + 4 <= maximumBytes - unitBytes else { throw GlassesStreamFailure.tooLarge }
        units.append(data); unitBytes += data.count + 4
    }
    private mutating func finishUnit() -> [H264RTPEvent] {
        defer { clearUnit() }
        guard let timestamp else { return [] }
        var events: [H264RTPEvent] = []
        let parameters = units.filter { [UInt8(7), 8].contains($0.first! & 31) }
        if !parameters.isEmpty { events.append(.parameterSets(parameters)) }
        let hasVideo = units.contains { (1...5).contains($0.first! & 31) }
        let unit = H264AccessUnit(timestamp: timestamp, nalUnits: units)
        // Discard the first/partial AU until a marker or timestamp boundary was
        // actually observed; an IDR tail alone is not a complete startup frame.
        guard boundaryKnown, hasVideo, !awaitingKeyFrame || unit.isKeyFrame else { return events }
        awaitingKeyFrame = false; events.append(.accessUnit(unit))
        return events
    }
    private mutating func clearUnit() {
        timestamp = nil; units.removeAll(keepingCapacity: false); unitBytes = 0
        fragment = nil; fragmentHeader = nil; packetCount = 0
    }
}
