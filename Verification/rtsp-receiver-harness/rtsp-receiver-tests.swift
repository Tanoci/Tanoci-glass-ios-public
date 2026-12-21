import XCTest
import Foundation
import Network
import TanosiCore
@testable import RTSPReceiverHarness

final class RTSPReceiverTests: XCTestCase {
    @MainActor private func settle() async { for _ in 0..<30 { await Task.yield() } }
    private func endpoint() throws -> GlassesRTSPEndpoint { try GlassesRTSPEndpoint("rtsp://192.168.4.1/live/") }
    private func response(_ seq: Int, _ fields: String = "", _ body: String = "") -> Data {
        Data("RTSP/1.0 200 OK\r\nCSeq: \(seq)\r\n\(fields)Content-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
    }
    @MainActor private func close(_ receiver: GlassesRTSPReceiver, _ connection: NWConnection) async {
        receiver.stop(); connection.emit(.cancelled); await settle()
    }
    @MainActor func testReceiverUsesWiFiAndWaitsForReadyBeforeDescribe() async throws {
        let receiver = GlassesRTSPReceiver(); try receiver.start(endpoint: endpoint()) { _ in }
        let connection = NWConnection.connections.last!
        XCTAssertEqual(connection.host.value, "192.168.4.1"); XCTAssertEqual(connection.port.rawValue, 554)
        XCTAssertEqual(connection.parameters.requiredInterfaceType, .wifi); XCTAssertTrue(connection.sent.isEmpty)
        connection.emit(.ready); await settle()
        XCTAssertEqual(connection.sent.count, 1); XCTAssertEqual(connection.reads, 1)
        XCTAssertTrue(String(decoding: connection.sent[0], as: UTF8.self).hasPrefix("DESCRIBE "))
        connection.emit(.ready); await settle(); XCTAssertEqual(connection.sent.count, 1)
        await close(receiver, connection)
    }
    @MainActor func testReceiverPreventsReplacementUntilCancellationReceipt() async throws {
        let receiver = GlassesRTSPReceiver(); var retired = 0
        try receiver.start(endpoint: endpoint()) { if case .retired = $0 { retired += 1 } }
        let connection = NWConnection.connections.last!; receiver.stop(); receiver.stop()
        XCTAssertEqual(connection.cancelCount, 1); XCTAssertEqual(retired, 0)
        XCTAssertThrowsError(try receiver.start(endpoint: endpoint()) { _ in })
        connection.emit(.cancelled); await settle(); XCTAssertEqual(retired, 1)
        try receiver.start(endpoint: endpoint()) { _ in }; await close(receiver, NWConnection.connections.last!)
    }
    @MainActor func testReceiverFragmentedSDPAndSetupYieldNegotiationOnlyAfterPlay() async throws {
        let receiver = GlassesRTSPReceiver(); var negotiated = 0
        try receiver.start(endpoint: endpoint()) { if case .negotiated = $0 { negotiated += 1 } }
        let connection = NWConnection.connections.last!; connection.emit(.ready); await settle()
        let sdp = "v=0\r\na=control:*\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 H264/90000\r\na=control:track\r\n"
        let describe = response(1, "Content-Type: application/sdp\r\n", sdp)
        connection.deliver(Data(describe.dropLast())); await settle(); XCTAssertEqual(connection.sent.count, 1)
        connection.deliver(Data(describe.suffix(1))); await settle(); XCTAssertEqual(connection.sent.count, 2)
        connection.deliver(response(2, "Session: id\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n")); await settle()
        XCTAssertEqual(connection.sent.count, 3); XCTAssertEqual(negotiated, 0)
        connection.deliver(response(3)); await settle(); XCTAssertEqual(negotiated, 1)
        receiver.stop(); XCTAssertEqual(connection.cancelCount, 0)
        connection.deliver(response(4)); await settle(); XCTAssertEqual(connection.cancelCount, 1)
        connection.emit(.cancelled); await settle()
    }
    @MainActor func testReceiverLateCallbacksCannotRetireReplacement() async throws {
        let receiver = GlassesRTSPReceiver(); try receiver.start(endpoint: endpoint()) { _ in }
        let old = NWConnection.connections.last!; let late = old.stateUpdateHandler!
        await close(receiver, old)
        var failures = 0; var retired = 0
        try receiver.start(endpoint: endpoint()) { event in
            if case .failed = event { failures += 1 }; if case .retired = event { retired += 1 }
        }
        let next = NWConnection.connections.last!
        late(.failed(NWError())); late(.cancelled); await settle()
        XCTAssertEqual(failures, 0); XCTAssertEqual(retired, 0); XCTAssertEqual(next.cancelCount, 0)
        await close(receiver, next)
    }
    @MainActor func testReceiverNetworkFailureReportsOnceAndWaitsForRetirement() async throws {
        let receiver = GlassesRTSPReceiver(); var failures = 0; var retired = 0
        try receiver.start(endpoint: endpoint()) { event in
            if case .failed = event { failures += 1 }; if case .retired = event { retired += 1 }
        }
        let connection = NWConnection.connections.last!
        connection.emit(.failed(NWError())); connection.emit(.failed(NWError())); await settle()
        XCTAssertEqual(failures, 1); XCTAssertEqual(retired, 0); XCTAssertEqual(connection.cancelCount, 1)
        connection.emit(.cancelled); await settle(); XCTAssertEqual(retired, 1)
    }
    @MainActor func testReceiverEOFStopsReadLoopAndCancels() async throws {
        let receiver = GlassesRTSPReceiver(); var failed = false
        try receiver.start(endpoint: endpoint()) { if case .failed = $0 { failed = true } }
        let connection = NWConnection.connections.last!; connection.emit(.ready); await settle()
        connection.deliver(nil, complete: true); await settle()
        XCTAssertTrue(failed); XCTAssertEqual(connection.reads, 1); XCTAssertEqual(connection.cancelCount, 1)
        connection.emit(.cancelled); await settle()
    }
    @MainActor func testReceiverProtocolFailureCannotScheduleAnotherRead() async throws {
        let receiver = GlassesRTSPReceiver(); try receiver.start(endpoint: endpoint()) { _ in }
        let connection = NWConnection.connections.last!; connection.emit(.ready); await settle()
        connection.deliver(response(99)); await settle()
        XCTAssertEqual(connection.reads, 1); XCTAssertEqual(connection.cancelCount, 1)
        connection.emit(.cancelled); await settle()
    }
    @MainActor func testReceiverSendFailureCannotAffectNewConnection() async throws {
        let receiver = GlassesRTSPReceiver(); try receiver.start(endpoint: endpoint()) { _ in }
        let old = NWConnection.connections.last!; old.emit(.ready); await settle()
        let callback = old.pendingSends[0]; await close(receiver, old)
        try receiver.start(endpoint: endpoint()) { _ in }; let next = NWConnection.connections.last!
        callback(NWError()); await settle(); XCTAssertEqual(next.cancelCount, 0)
        await close(receiver, next)
    }
    @MainActor func testReceiverStopFromNegotiatedCallbackDropsRemainingVideoEvents() async throws {
        let receiver = GlassesRTSPReceiver(); var video = 0
        try receiver.start(endpoint: endpoint()) { event in
            if case .negotiated = event { receiver.stop() }
            if case .video = event { video += 1 }
        }
        let connection = NWConnection.connections.last!; connection.emit(.ready); await settle()
        let sdp = "v=0\r\na=control:*\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 H264/90000\r\na=control:track\r\na=fmtp:96 sprop-parameter-sets=Z0IAHg==,aM4G4g==\r\n"
        connection.deliver(response(1, "Content-Type: application/sdp\r\n", sdp)); await settle()
        connection.deliver(response(2, "Session: id\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n")); await settle()
        connection.deliver(response(3)); await settle()
        XCTAssertEqual(video, 0); XCTAssertEqual(connection.sent.count, 4)
        connection.deliver(response(4)); await settle(); connection.emit(.cancelled); await settle()
    }
}
