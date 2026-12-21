import Foundation
import XCTest
import TanosiCore
@testable import LiveConnectionHarness

@MainActor private final class LivePort: GlassesLiveLinkPort {
    var current = true; var reject = false; var opens = 0; var closes = 0
    var callback: (@MainActor (GlassesLiveLinkEvent) -> Void)?
    var owner: UUID?; var ssid = ""; var password = ""
    var autoClose = true; var confirmed = true
    func isLiveDeviceCurrent(_ device: UUID) -> Bool { current }
    func openLiveLink(device: UUID, owner: UUID, ssid: String, password: String,
                      receive: @escaping @MainActor (GlassesLiveLinkEvent) -> Void) throws {
        if reject { throw GlassesLiveLinkFailure.busy }
        opens += 1; self.owner = owner; self.ssid = ssid; self.password = password; callback = receive
    }
    func closeLiveLink(owner: UUID) {
        precondition(owner == self.owner); closes += 1
        if autoClose { callback?(.closed(confirmed: confirmed)) }
    }
}
final class LiveConnectionHarnessTests: XCTestCase {
    func testM08LiveEndpointFillsOnlyMissingMountAndKeepsQuery() throws {
        XCTAssertEqual(try M08LiveEndpoint.normalized("rtsp://192.168.1.1").url.absoluteString, "rtsp://192.168.1.1/ch0/")
        XCTAssertEqual(try M08LiveEndpoint.normalized("  rtsp://192.168.1.1:8554/?channel=1\n").url.absoluteString, "rtsp://192.168.1.1:8554/ch0/?channel=1")
    }
    func testM08LiveEndpointKeepsFirmwareMount() throws {
        let raw = "rtsp://192.168.1.1:8554/firmware/stream?channel=2"
        XCTAssertEqual(try M08LiveEndpoint.normalized(raw).url.absoluteString, raw)
    }
    func testM08LiveEndpointRejectsUnsafeAddressBeforeAddingMount() {
        for raw in ["http://192.168.1.1/", "rtsp://example.com/", "rtsp://user:password@192.168.1.1/", "rtsp://192.168.1.1/../", "rtsp://192.168.1.1/\r\nCSeq:9"] {
            XCTAssertThrowsError(try M08LiveEndpoint.normalized(raw))
        }
    }
    @MainActor private func settle() async { try? await Task.sleep(nanoseconds: 80_000_000) }
    private var endpoint: GlassesRTSPEndpoint { try! GlassesRTSPEndpoint("rtsp://192.168.1.1/live/") }
    private var track: GlassesVideoTrack {
        try! GlassesSDP.video(Data("v=0\na=control:*\nm=video 0 RTP/AVP 96\na=rtpmap:96 H264/90000\na=control:video\n".utf8), endpoint: endpoint)
    }
    @MainActor func testLiveConnectionOpensInSDKWiFiRTSPOrder() async throws {
        let port = LivePort(); let hotspot = GlassesHotspot(); let stream = GlassesRTSPReceiver(); let activities = ActivityCoordinator()
        let owner = GlassesLiveConnection(port: port, activities: activities, hotspot: hotspot, stream: stream, hotspotDelayNanoseconds: 0)
        var negotiated = 0
        let task = Task { try await owner.open(device: UUID()) { if case .negotiated = $0 { negotiated += 1 } } }
        await settle(); XCTAssertEqual(port.opens, 1); XCTAssertEqual(hotspot.joins, 0)
        port.callback?(.hotspotReady); XCTAssertEqual(hotspot.joins, 1); XCTAssertEqual(stream.starts, 0)
        XCTAssertEqual(port.ssid, hotspot.ssid); XCTAssertEqual(port.password, hotspot.password)
        XCTAssertEqual(port.ssid.utf8.count, 8); XCTAssertEqual(port.password.utf8.count, 8)
        XCTAssertTrue(port.ssid.hasPrefix("TNC"))
        hotspot.callback?(.joined); XCTAssertEqual(stream.starts, 0)
        port.callback?(.opened(endpoint)); XCTAssertEqual(stream.starts, 1); XCTAssertEqual(negotiated, 0)
        stream.callback?(.negotiated(track)); try await task.value; XCTAssertEqual(negotiated, 1)
        let result = await owner.close(); XCTAssertTrue(result)
        XCTAssertEqual(stream.stops, 1); XCTAssertEqual(port.closes, 1); XCTAssertEqual(hotspot.closes, 1)
        let lease = try activities.acquire(.gallery, resources: [.glassesMedia]); activities.release(lease)
    }
    @MainActor func testLiveConnectionWaitsForAPBeforeJoining() async throws {
        let port = LivePort(); let hotspot = GlassesHotspot()
        let owner = GlassesLiveConnection(port: port, activities: ActivityCoordinator(), hotspot: hotspot,
                                          hotspotDelayNanoseconds: 50_000_000)
        let task = Task { try await owner.open(device: UUID()) { _ in } }
        await settle()
        port.callback?(.hotspotReady)
        XCTAssertEqual(hotspot.joins, 0)
        await settle()
        XCTAssertEqual(hotspot.joins, 1)
        let close = Task { await owner.close() }
        do { try await task.value; XCTFail("Expected cancellation") } catch {}
        let retired = await close.value
        XCTAssertTrue(retired)
    }
    @MainActor func testLiveConnectionHoldsLeaseAndWiFiUntilSocketRetirement() async throws {
        let port = LivePort(); let hotspot = GlassesHotspot(); let stream = GlassesRTSPReceiver(); stream.autoRetire = false
        let activities = ActivityCoordinator(); let owner = GlassesLiveConnection(port: port, activities: activities, hotspot: hotspot, stream: stream, hotspotDelayNanoseconds: 0)
        let task = Task { try await owner.open(device: UUID()) { _ in } }; await settle()
        port.callback?(.opened(endpoint)); hotspot.callback?(.joined); stream.callback?(.negotiated(track)); try await task.value
        var finished = false
        let close = Task { let value = await owner.close(); finished = true; return value }
        await settle(); XCTAssertEqual(stream.stops, 1); XCTAssertEqual(port.closes, 0); XCTAssertEqual(hotspot.closes, 0)
        XCTAssertFalse(finished); XCTAssertThrowsError(try activities.acquire(.gallery, resources: [.glassesMedia]))
        stream.callback?(.retired); let result = await close.value; XCTAssertTrue(result)
        XCTAssertEqual(port.closes, 1); XCTAssertEqual(hotspot.closes, 1)
    }
    @MainActor func testLiveConnectionResourceConflictDoesNotEnterSDK() async throws {
        let port = LivePort(); let activities = ActivityCoordinator(); let held = try activities.acquire(.gallery, resources: [.glassesMedia])
        let owner = GlassesLiveConnection(port: port, activities: activities, hotspotDelayNanoseconds: 0)
        do { try await owner.open(device: UUID()) { _ in }; XCTFail("Accepted busy resource") } catch {}
        XCTAssertEqual(port.opens, 0); activities.release(held)
    }
    @MainActor func testLiveConnectionSDKRejectionReleasesWithoutExitingForeignMode() async throws {
        let port = LivePort(); port.reject = true; let hotspot = GlassesHotspot(); let activities = ActivityCoordinator()
        let owner = GlassesLiveConnection(port: port, activities: activities, hotspot: hotspot, hotspotDelayNanoseconds: 0)
        do { try await owner.open(device: UUID()) { _ in }; XCTFail("Expected failure") } catch {}
        let result = await owner.close(); XCTAssertTrue(result); XCTAssertEqual(port.closes, 0); XCTAssertEqual(hotspot.joins, 0)
        let lease = try activities.acquire(.gallery, resources: [.glassesMedia]); activities.release(lease)
    }
    @MainActor func testLiveConnectionCancellationBeforeURLStopsSDKAndIgnoresLateOpen() async throws {
        let port = LivePort(); let hotspot = GlassesHotspot(); let stream = GlassesRTSPReceiver()
        let owner = GlassesLiveConnection(port: port, activities: ActivityCoordinator(), hotspot: hotspot, stream: stream, hotspotDelayNanoseconds: 0)
        let task = Task { try await owner.open(device: UUID()) { _ in } }; await settle(); task.cancel()
        do { try await task.value; XCTFail("Expected cancellation") } catch {}
        let result = await owner.close(); XCTAssertTrue(result)
        port.callback?(.opened(endpoint)); XCTAssertEqual(hotspot.joins, 0); XCTAssertEqual(stream.starts, 0); XCTAssertEqual(port.closes, 1)
    }
    @MainActor func testLiveConnectionWiFiDenialRetiresSDKWithoutStartingRTSP() async throws {
        let port = LivePort(); let hotspot = GlassesHotspot(); hotspot.reject = true; let stream = GlassesRTSPReceiver()
        let owner = GlassesLiveConnection(port: port, activities: ActivityCoordinator(), hotspot: hotspot, stream: stream, hotspotDelayNanoseconds: 0)
        let task = Task { try await owner.open(device: UUID()) { _ in } }; await settle(); port.callback?(.opened(endpoint))
        do { try await task.value; XCTFail("Expected rejection") } catch {}
        let result = await owner.close(); XCTAssertTrue(result); XCTAssertEqual(port.closes, 1); XCTAssertEqual(stream.starts, 0)
    }
    @MainActor func testLiveConnectionStreamFailureReportsOnceAndDropsLateVideo() async throws {
        let port = LivePort(); let hotspot = GlassesHotspot(); let stream = GlassesRTSPReceiver()
        let owner = GlassesLiveConnection(port: port, activities: ActivityCoordinator(), hotspot: hotspot, stream: stream, hotspotDelayNanoseconds: 0)
        var failures = 0; var video = 0; owner.onFailure = { _ in failures += 1 }
        let task = Task { try await owner.open(device: UUID()) { if case .video = $0 { video += 1 } } }; await settle()
        port.callback?(.opened(endpoint)); hotspot.callback?(.joined); stream.callback?(.negotiated(track)); try await task.value
        stream.callback?(.failed(.lostStream)); stream.callback?(.failed(.lostStream)); stream.callback?(.video(.discontinuity))
        let result = await owner.close(); XCTAssertTrue(result); XCTAssertEqual(failures, 1); XCTAssertEqual(video, 0)
    }
    @MainActor func testLiveConnectionUnconfirmedSDKStopReturnsFalse() async throws {
        let port = LivePort(); port.confirmed = false; let owner = GlassesLiveConnection(port: port, activities: ActivityCoordinator(), hotspotDelayNanoseconds: 0)
        let task = Task { try await owner.open(device: UUID()) { _ in } }; await settle()
        let close = Task { await owner.close() }
        do { try await task.value; XCTFail("Expected stop") } catch {}
        let result = await close.value; XCTAssertFalse(result)
    }
    @MainActor func testLiveConnectionRepeatedJoinAndNegotiationCannotDuplicateInput() async throws {
        let port = LivePort(); let hotspot = GlassesHotspot(); let stream = GlassesRTSPReceiver()
        let owner = GlassesLiveConnection(port: port, activities: ActivityCoordinator(), hotspot: hotspot, stream: stream, hotspotDelayNanoseconds: 0)
        var negotiated = 0
        let task = Task { try await owner.open(device: UUID()) { if case .negotiated = $0 { negotiated += 1 } } }; await settle()
        port.callback?(.opened(endpoint)); hotspot.callback?(.joined); hotspot.callback?(.joined)
        stream.callback?(.negotiated(track)); stream.callback?(.negotiated(track)); try await task.value
        XCTAssertEqual(stream.starts, 1); XCTAssertEqual(negotiated, 1)
        _ = await owner.close(); _ = await owner.close(); XCTAssertEqual(port.closes, 1)
    }
}
