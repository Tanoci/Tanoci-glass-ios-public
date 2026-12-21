import XCTest
@testable import TanosiCore

final class GlassesRTSPWireTests: XCTestCase {
    private func response(_ fields: String = "", body: Data = Data()) -> Data {
        var result = Data("RTSP/1.0 200 OK\r\nCSeq: 7\r\n\(fields)Content-Length: \(body.count)\r\n\r\n".utf8)
        result.append(body); return result
    }
    func testRTSPGlassesEndpointAllowsOnlyCanonicalPrivatePeer() throws {
        for host in ["10.0.0.1", "172.16.0.1", "172.31.255.254", "192.168.4.1"] {
            let endpoint = try GlassesRTSPEndpoint("rtsp://\(host)/live/stream?channel=0")
            XCTAssertEqual(endpoint.host, host); XCTAssertEqual(endpoint.port, 554)
        }
        XCTAssertEqual(try GlassesRTSPEndpoint("RTSP://192.168.4.1:8554").url.absoluteString, "rtsp://192.168.4.1:8554/")
    }
    func testRTSPGlassesEndpointRejectsPublicCredentialsFragmentsAndRequestInjection() {
        for raw in ["rtsp://example.com/a", "rtsp://127.0.0.1/a", "rtsp://8.8.8.8/a", "http://192.168.4.1/a",
                    "rtsp://172.32.1.1/a", "rtsp://192.168.004.1/a", "rtsp://user:pass@192.168.4.1/a",
                    "rtsp://192.168.4.1:0/a", "rtsp://192.168.4.1/a#x", "rtsp://192.168.4.1/a\r\nCSeq: 9",
                    "rtsp://192.168.4.1/../other", "rtsp://192.168.4.1/\\other", "rtsp://[::1]/a"] {
            XCTAssertThrowsError(try GlassesRTSPEndpoint(raw), raw)
        }
    }
    func testRTSPControlURIResolvesTrackAgainstSamePeerContentBase() throws {
        let endpoint = try GlassesRTSPEndpoint("rtsp://192.168.4.1/live")
        let base = try GlassesRTSPEndpoint("rtsp://192.168.4.1/live/")
        XCTAssertEqual(try endpoint.control("trackID=0", contentBase: base).url.absoluteString, "rtsp://192.168.4.1/live/trackID=0")
        XCTAssertEqual(try endpoint.control("*", contentBase: base), base)
        XCTAssertEqual(try endpoint.control("rtsp://192.168.4.1:554/track").port, 554)
    }
    func testRTSPControlURICannotRedirectToAnotherDeviceOrPort() throws {
        let endpoint = try GlassesRTSPEndpoint("rtsp://192.168.4.1/live/")
        for value in ["rtsp://192.168.4.2/track", "rtsp://192.168.4.1:8554/track", "//10.0.0.1/track", "https://192.168.4.1/track", "track\n"] {
            XCTAssertThrowsError(try endpoint.control(value))
        }
        let other = try GlassesRTSPEndpoint("rtsp://192.168.4.2/live/")
        XCTAssertThrowsError(try endpoint.control("track", contentBase: other))
    }
    func testRTSPRequestEncodesValidatedSequenceAndReadOnlyMethod() throws {
        let endpoint = try GlassesRTSPEndpoint("rtsp://192.168.4.1/live")
        let encoded = try RTSPRequest.encode(.describe, endpoint: endpoint, cseq: 3, headers: ["Accept": "application/sdp"])
        var decoder = RTSPWireDecoder()
        let events = try decoder.append(encoded)
        guard case .control(let message) = events.first else { return XCTFail("No request") }
        XCTAssertEqual(message.start, .request(method: "DESCRIBE", target: endpoint.url.absoluteString))
        XCTAssertEqual(message.cseq, 3); XCTAssertEqual(message.headers["accept"], "application/sdp")
        XCTAssertEqual(message.headers["user-agent"], "TANOCI-iOS"); XCTAssertTrue(message.body.isEmpty)
    }
    func testRTSPRequestRejectsHeaderInjectionAndReservedHeaderOverrides() throws {
        let endpoint = try GlassesRTSPEndpoint("rtsp://192.168.4.1/live")
        for headers in [["Session": "x\r\nCSeq: 99"], ["cSeQ": "9"], ["Content-Length": "4"], ["User-Agent": "other"], ["Bad Name": "x"], ["session": "a", "Session": "b"]] {
            XCTAssertThrowsError(try RTSPRequest.encode(.play, endpoint: endpoint, cseq: 1, headers: headers))
        }
        XCTAssertThrowsError(try RTSPRequest.encode(.play, endpoint: endpoint, cseq: 0))
    }
    func testRTSPWireWaitsForCompleteFragmentedHeader() throws {
        let data = response("Session: session-id;timeout=60\r\n")
        var decoder = RTSPWireDecoder()
        XCTAssertTrue(try decoder.append(Data(data.prefix(17))).isEmpty)
        let events = try decoder.append(Data(data.dropFirst(17)))
        guard case .control(let message) = events.first else { return XCTFail("No response") }
        XCTAssertEqual(message.start, .response(status: 200)); XCTAssertEqual(message.cseq, 7)
        XCTAssertEqual(message.headers["session"], "session-id;timeout=60"); XCTAssertEqual(decoder.pendingBytes, 0)
        XCTAssertNoThrow(try decoder.finish())
    }
    func testRTSPWireWaitsForCompleteBodyAndDoesNotParseItsDollarBytesAsRTP() throws {
        let body = Data("v=0\r\na=control:$track\r\n".utf8)
        let data = response("Content-Type: application/sdp\r\n", body: body)
        var decoder = RTSPWireDecoder()
        XCTAssertTrue(try decoder.append(Data(data.dropLast(3))).isEmpty)
        let events = try decoder.append(Data(data.suffix(3)))
        guard case .control(let message) = events.first else { return XCTFail("No response") }
        XCTAssertEqual(message.body, body); XCTAssertEqual(events.count, 1)
    }
    func testRTSPWireSeparatesInterleavedRTPAndRTCPFromFollowingControl() throws {
        let payload = Data([0x80, 0x60, 36, 13, 10, 13, 10])
        var wire = Data([36, 0, 0, UInt8(payload.count)]); wire.append(payload)
        wire.append(Data([36, 1, 0, 2, 0x81, 0xc9])); wire.append(response())
        var decoder = RTSPWireDecoder(); let events = try decoder.append(wire)
        XCTAssertEqual(events.count, 3); XCTAssertEqual(events[0], .interleaved(channel: 0, payload: payload))
        XCTAssertEqual(events[1], .interleaved(channel: 1, payload: Data([0x81, 0xc9])))
        guard case .control = events[2] else { return XCTFail("Missing following response") }
    }
    func testRTSPWireEveryTCPFragmentBoundaryProducesSameMessages() throws {
        var wire = response(body: Data([1, 2, 3])); wire.append(Data([36, 0, 0, 4, 0x80, 0x60, 1, 2])); wire.append(response())
        var full = RTSPWireDecoder(); let expected = try full.append(wire)
        for split in 0...wire.count {
            var decoder = RTSPWireDecoder()
            var actual = try decoder.append(Data(wire.prefix(split)))
            actual += try decoder.append(Data(wire.dropFirst(split)))
            XCTAssertEqual(actual, expected, "split \(split)"); XCTAssertNoThrow(try decoder.finish())
        }
    }
    func testRTSPWireRejectsAmbiguousDuplicateCriticalHeaders() {
        for field in ["CSeq: 8\r\n", "Content-Length: 0\r\n", "Session: a\r\nsession: b\r\n", "Transport: a\r\nTransport: b\r\n"] {
            var decoder = RTSPWireDecoder(); XCTAssertThrowsError(try decoder.append(response(field)))
        }
    }
    func testRTSPWireRejectsMissingSequenceFoldedHeadersAndChunkedBodies() {
        for message in ["RTSP/1.0 200 OK\r\n\r\n", "RTSP/1.0 200 OK\r\nCSeq: -1\r\n\r\n",
                        "RTSP/1.0 200 OK\r\nCSeq: 1\r\n Content-Length: 0\r\n\r\n",
                        "RTSP/1.0 200 OK\r\nCSeq: 1\r\nTransfer-Encoding: chunked\r\n\r\n"] {
            var decoder = RTSPWireDecoder(); XCTAssertThrowsError(try decoder.append(Data(message.utf8)))
        }
    }
    func testRTSPWireBoundsHeadersBodiesAndUnprocessedInput() {
        var header = RTSPWireDecoder(); XCTAssertThrowsError(try header.append(Data(repeating: 65, count: 8_193)))
        var body = RTSPWireDecoder()
        XCTAssertThrowsError(try body.append(Data("RTSP/1.0 200 OK\r\nCSeq: 1\r\nContent-Length: 65537\r\n\r\n".utf8)))
        var input = RTSPWireDecoder(); XCTAssertThrowsError(try input.append(Data(repeating: 0, count: 262_145)))
    }
    func testRTSPWireProtocolErrorPoisonsAttemptInsteadOfResynchronizing() {
        var decoder = RTSPWireDecoder()
        XCTAssertThrowsError(try decoder.append(Data("bad\r\n\r\n".utf8)))
        XCTAssertEqual(decoder.pendingBytes, 0)
        XCTAssertThrowsError(try decoder.append(response()))
    }
    func testRTSPWireParsesServerKeepaliveWithoutAuthorizingItsTarget() throws {
        var decoder = RTSPWireDecoder()
        let events = try decoder.append(Data("GET_PARAMETER rtsp://192.168.4.1/live RTSP/1.0\r\nCSeq: 21\r\nContent-Length: 0\r\n\r\n".utf8))
        guard case .control(let message) = events.first else { return XCTFail("No keepalive") }
        XCTAssertEqual(message.start, .request(method: "GET_PARAMETER", target: "rtsp://192.168.4.1/live"))
        XCTAssertEqual(message.cseq, 21)
    }
    func testRTSPWireEOFRejectsPartialPacketRatherThanPublishingIt() throws {
        var decoder = RTSPWireDecoder()
        XCTAssertTrue(try decoder.append(Data([36, 0, 0, 3, 1])).isEmpty)
        XCTAssertThrowsError(try decoder.finish())
        XCTAssertEqual(try decoder.append(Data([2, 3])), [.interleaved(channel: 0, payload: Data([1, 2, 3]))])
        XCTAssertNoThrow(try decoder.finish())
    }
}
