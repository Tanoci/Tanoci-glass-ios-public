import XCTest
@testable import TanosiCore

final class GlassesRTSPSessionTests: XCTestCase {
    private let address = "rtsp://192.168.4.1/live/"
    private var endpoint: GlassesRTSPEndpoint { try! GlassesRTSPEndpoint(address) }
    private func sdp(_ extra: String = "", mode: Int = 1) -> Data {
        Data(("v=0\r\ns=M08E\r\na=control:*\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 H264/90000\r\na=control:trackID=0\r\na=fmtp:96 packetization-mode=\(mode);sprop-parameter-sets=Z0IAHg==,aM4G4g==\r\n" + extra).utf8)
    }
    private func reply(_ sequence: Int, status: Int = 200, headers: String = "", body: Data = Data()) -> Data {
        var result = Data("RTSP/1.0 \(status) Status\r\nCSeq: \(sequence)\r\n\(headers)Content-Length: \(body.count)\r\n\r\n".utf8)
        result.append(body); return result
    }
    private func request(_ events: [GlassesRTSPEvent]) throws -> RTSPControlMessage {
        guard case .send(let data) = events.first else { throw GlassesStreamFailure.malformedMessage }
        var wire = RTSPWireDecoder()
        guard case .control(let message) = try wire.append(data).first else { throw GlassesStreamFailure.malformedMessage }
        return message
    }
    private func connected(mode: Int = 1) throws -> GlassesRTSPSession {
        var session = GlassesRTSPSession(endpoint: endpoint)
        _ = try session.start(now: 0)
        _ = try session.receive(reply(1, headers: "Content-Type: application/sdp\r\n", body: sdp(mode: mode)), now: 1)
        _ = try session.receive(reply(2, headers: "Session: glasses;timeout=20\r\nTransport: RTP/AVP/TCP;unicast;interleaved=4-5\r\n"), now: 2)
        _ = try session.receive(reply(3), now: 3)
        return session
    }
    private func frame(_ channel: UInt8, sequence: UInt16, timestamp: UInt8, nal: [UInt8], marker: Bool = true) -> Data {
        let payload: [UInt8] = [0x80, marker ? 0xe0 : 0x60, UInt8(sequence >> 8), UInt8(sequence & 255), 0,0,0,timestamp,0,0,0,1] + nal
        return Data([36, channel, 0, UInt8(payload.count)] + payload)
    }
    func testSDPSelectsH264AndResolvesTrackAndAggregate() throws {
        let track = try GlassesSDP.video(sdp(), endpoint: endpoint)
        XCTAssertEqual(track.control.url.absoluteString, address + "trackID=0")
        XCTAssertEqual(track.aggregate, endpoint); XCTAssertEqual(track.payloadType, 96)
        XCTAssertEqual(track.packetizationMode, 1); XCTAssertEqual(track.parameterSets.count, 2)
    }
    func testSDPIgnoresAudioAndSelectsSecondSupportedPayload() throws {
        let text = "v=0\nm=audio 0 RTP/AVP 0\na=control:audio\nm=video 0 RTP/AVP 97 98\na=rtpmap:97 H265/90000\na=rtpmap:98 H264/90000\na=control:video\n"
        let track = try GlassesSDP.video(Data(text.utf8), endpoint: endpoint)
        XCTAssertEqual(track.payloadType, 98); XCTAssertEqual(track.packetizationMode, 0)
        XCTAssertEqual(track.aggregate, track.control); XCTAssertTrue(track.parameterSets.isEmpty)
    }
    func testSDPContentBaseCannotChangePeer() throws {
        let track = try GlassesSDP.video(sdp(), endpoint: endpoint, contentBase: "rtsp://192.168.4.1/base/")
        XCTAssertEqual(track.control.url.path, "/base/trackID=0")
        for base in ["rtsp://192.168.4.2/base/", "rtsp://192.168.4.1:8554/base/", "https://example.com/"] {
            XCTAssertThrowsError(try GlassesSDP.video(sdp(), endpoint: endpoint, contentBase: base))
        }
        let malicious = String(decoding: sdp(), as: UTF8.self).replacingOccurrences(of: "trackID=0", with: "rtsp://10.0.0.1/a")
        XCTAssertThrowsError(try GlassesSDP.video(Data(malicious.utf8), endpoint: endpoint))
    }
    func testSDPRejectsAmbiguousAttributesAndUnknownPayloadReferences() {
        for extra in ["a=control:other\r\n", "a=rtpmap:96 H264/90000\r\n", "a=fmtp:96 packetization-mode=0\r\n", "a=rtpmap:99 H264/90000\r\n", "v=0\r\n"] {
            XCTAssertThrowsError(try GlassesSDP.video(sdp(extra), endpoint: endpoint))
        }
    }
    func testSDPRejectsUnsupportedCodecRateAndInterleavedMode() {
        for replacement in ["H264/8000", "H265/90000", "H264/90000/2"] {
            let text = String(decoding: sdp(), as: UTF8.self).replacingOccurrences(of: "H264/90000", with: replacement)
            XCTAssertThrowsError(try GlassesSDP.video(Data(text.utf8), endpoint: endpoint))
        }
        XCTAssertThrowsError(try GlassesSDP.video(sdp(mode: 2), endpoint: endpoint))
    }
    func testSDPRejectsInvalidParameterSetsAndConflictingFormat() {
        for replacement in ["!!!!,aM4G4g==", "ZUIAHg==,aM4G4g==", "Z0IAHg==,Z0IAHg==", "Z0IAHg==", "Z0IAHg==,aM4G4g==;packetization-mode=0"] {
            let text = String(decoding: sdp(), as: UTF8.self).replacingOccurrences(of: "Z0IAHg==,aM4G4g==", with: replacement)
            XCTAssertThrowsError(try GlassesSDP.video(Data(text.utf8), endpoint: endpoint), replacement)
        }
    }
    func testSDPRejectsOversizedAndMalformedDocuments() {
        for data in [Data(), Data(repeating: 65, count: 65_537), Data("v=0\ra=x".utf8), Data("v=0\na=\u{0}\n".utf8), Data("s=x\nv=0\n".utf8)] {
            XCTAssertThrowsError(try GlassesSDP.video(data, endpoint: endpoint))
        }
    }
    func testRTSPSessionNegotiatesDescribeSetupPlayBeforeVideo() throws {
        var session = GlassesRTSPSession(endpoint: endpoint)
        let describe = try request(session.start(now: 0))
        XCTAssertEqual(describe.start, .request(method: "DESCRIBE", target: address))
        let setup = try request(session.receive(reply(1, headers: "Content-Type: application/sdp\r\n", body: sdp()), now: 1))
        XCTAssertEqual(setup.headers["transport"], "RTP/AVP/TCP;unicast;interleaved=0-1")
        let play = try request(session.receive(reply(2, headers: "Session: abc;timeout=30\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n"), now: 2))
        XCTAssertEqual(play.headers["session"], "abc"); XCTAssertEqual(session.phase, .starting)
        let events = try session.receive(reply(3), now: 3)
        XCTAssertEqual(session.phase, .playing)
        XCTAssertEqual(events, [.negotiated(session.track!), .video(.parameterSets(session.track!.parameterSets))])
    }
    func testRTSPSessionPreservesFragmentedResponseState() throws {
        var session = GlassesRTSPSession(endpoint: endpoint); _ = try session.start(now: 0)
        let response = reply(1, headers: "Content-Type: application/sdp\r\n", body: sdp())
        XCTAssertTrue(try session.receive(Data(response.dropLast()), now: 1).isEmpty)
        XCTAssertEqual(session.phase, .describing)
        XCTAssertEqual(try session.receive(Data(response.suffix(1)), now: 2).count, 1)
        XCTAssertEqual(session.phase, .settingUp)
    }
    func testRTSPSessionRejectsWrongSequenceAndCannotResumeFailedAttempt() throws {
        var session = GlassesRTSPSession(endpoint: endpoint); _ = try session.start(now: 0)
        XCTAssertThrowsError(try session.receive(reply(2), now: 1)); XCTAssertEqual(session.phase, .failed)
        XCTAssertThrowsError(try session.receive(reply(1), now: 2))
        XCTAssertThrowsError(try session.start(now: 3))
    }
    func testRTSPSessionRejectsRedirectsAndUnauthorizedResponse() throws {
        for status in [301, 401, 404, 500] {
            var session = GlassesRTSPSession(endpoint: endpoint); _ = try session.start(now: 0)
            XCTAssertThrowsError(try session.receive(reply(1, status: status), now: 1))
            XCTAssertEqual(session.phase, .failed)
        }
    }
    func testRTSPSessionDeadlineSurvivesInformationalResponses() throws {
        var session = GlassesRTSPSession(endpoint: endpoint); _ = try session.start(now: 0)
        XCTAssertTrue(try session.receive(reply(1, status: 100), now: 7).isEmpty)
        XCTAssertThrowsError(try session.tick(now: 8)); XCTAssertEqual(session.phase, .failed)
    }
    func testRTSPSessionKeepaliveUsesNegotiatedTimeoutAndOptionsFallback() throws {
        var session = try connected()
        XCTAssertTrue(try session.tick(now: 12).isEmpty)
        let keepalive = try request(session.tick(now: 13))
        XCTAssertEqual(keepalive.start, .request(method: "GET_PARAMETER", target: address))
        XCTAssertEqual(keepalive.headers["session"], "glasses")
        let fallback = try request(session.receive(reply(4, status: 405), now: 14))
        XCTAssertEqual(fallback.start, .request(method: "OPTIONS", target: address))
        _ = try session.receive(reply(5), now: 15)
        XCTAssertEqual(try request(session.tick(now: 25)).cseq, 6)
    }
    func testRTSPSessionRejectsChangedSessionIdentifier() throws {
        var session = try connected(); _ = try session.tick(now: 13)
        XCTAssertThrowsError(try session.receive(reply(4, headers: "Session: other\r\n"), now: 14))
    }
    func testRTSPSessionRejectsInvalidTransportAndSessionTimeout() throws {
        let cases = [
            ("x", "RTP/AVP;unicast;interleaved=0-1"),
            ("x", "RTP/AVP/TCP;multicast;interleaved=0-1"),
            ("x", "RTP/AVP/TCP;unicast;interleaved=0-0"),
            ("x", "RTP/AVP/TCP;unicast;interleaved=0-1;interleaved=2-3"),
            ("x;timeout=0", "RTP/AVP/TCP;unicast;interleaved=0-1")]
        for (id, transport) in cases {
            var session = GlassesRTSPSession(endpoint: endpoint); _ = try session.start(now: 0)
            _ = try session.receive(reply(1, headers: "Content-Type: application/sdp\r\n", body: sdp()), now: 1)
            XCTAssertThrowsError(try session.receive(reply(2, headers: "Session: \(id)\r\nTransport: \(transport)\r\n"), now: 2))
        }
    }
    func testRTSPSessionRoutesNegotiatedRTPAndIgnoresRTCP() throws {
        var session = try connected()
        XCTAssertTrue(try session.receive(Data([36,5,0,2,0x80,0xc8]), now: 4).isEmpty)
        _ = try session.receive(frame(4, sequence: 1, timestamp: 1, nal: [0x61,1]), now: 4)
        let events = try session.receive(frame(4, sequence: 2, timestamp: 2, nal: [0x65,2]), now: 5)
        XCTAssertTrue(events.contains { if case .video(.accessUnit(let unit)) = $0 { return unit.isKeyFrame }; return false })
        XCTAssertThrowsError(try session.receive(frame(0, sequence: 3, timestamp: 3, nal: [0x65,3]), now: 6))
    }
    func testRTSPSessionModeZeroAcceptsGlassesFragmentedNAL() throws {
        var session = try connected(mode: 0)
        XCTAssertTrue(try session.receive(frame(4, sequence: 1, timestamp: 1, nal: [0x7c,0x85,1], marker: false), now: 4).isEmpty)
        _ = try session.receive(frame(4, sequence: 2, timestamp: 1, nal: [0x7c,0x45,2]), now: 5)
        XCTAssertEqual(session.phase, .playing)
        XCTAssertEqual(session.lastNALType, 28)
    }
    func testRTSPSessionModeZeroStillRejectsUnsupportedNAL() throws {
        var session = try connected(mode: 0)
        XCTAssertThrowsError(try session.receive(frame(4, sequence: 1, timestamp: 1, nal: [0x79, 1]), now: 4))
    }
    func testRTSPSessionTeardownWaitsForMatchingResponse() throws {
        var session = try connected()
        let teardown = try request(session.stop(now: 4))
        XCTAssertEqual(teardown.start, .request(method: "TEARDOWN", target: address))
        XCTAssertEqual(session.phase, .stopping)
        XCTAssertEqual(try session.receive(reply(4), now: 5), [.stopped])
        XCTAssertTrue(try session.stop(now: 6).isEmpty)
    }
    func testRTSPSessionStopDuringOutstandingRequestClosesWithoutPipelining() throws {
        var session = try connected(); _ = try session.tick(now: 13)
        XCTAssertEqual(try session.stop(now: 14), [.stopped]); XCTAssertEqual(session.phase, .stopped)
        XCTAssertThrowsError(try session.receive(reply(4), now: 15))
    }
    func testRTSPSessionEOFAndRegressingClockFailAttempt() throws {
        var eof = try connected(); XCTAssertThrowsError(try eof.endOfStream()); XCTAssertEqual(eof.phase, .failed)
        var clock = try connected(); XCTAssertThrowsError(try clock.tick(now: 2)); XCTAssertEqual(clock.phase, .failed)
        var nonfinite = try connected(); XCTAssertThrowsError(try nonfinite.tick(now: .nan)); XCTAssertEqual(nonfinite.phase, .failed)
    }
func testOversizedVideoUnitDoesNotEndLiveRTSPConnection() throws {
    var session = try connected()
    for sequence in 1...256 {
        _ = try session.receive(frame(4, sequence: UInt16(sequence), timestamp: 1,
                                      nal: [0x65, 1], marker: false), now: 4)
    }
    XCTAssertEqual(try session.receive(frame(4, sequence: 257, timestamp: 1,
                                             nal: [0x65, 1], marker: false), now: 4),
                   [.video(.discontinuity)])
    XCTAssertEqual(session.phase, .playing)
    _ = try session.receive(frame(4, sequence: 258, timestamp: 2, nal: [0x65, 2]), now: 5)
    XCTAssertEqual(session.phase, .playing)
}
}
