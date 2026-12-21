import XCTest
import TanosiCore
@testable import MediaConnectionHarness

final class MediaConnectionHarnessTests: XCTestCase {
    @MainActor private func wait(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Expected callback did not arrive"); throw GlassesTransferFailure.incomplete
    }
    @MainActor func testConnectionRequiresSDKModeThenActualHotspotBeforeReturningHTTP() async throws {
        let hotspot = GlassesHotspot.shared; hotspot.reset()
        let port = FilePort(), activities = ActivityCoordinator()
        let connection = GlassesMediaConnection(port: port, activities: activities)
        var returned = false
        let opening = Task { let http = try await connection.open(device: port.device); returned = true; return http }
        try await wait { port.opens == 1 }
        XCTAssertEqual(hotspot.joins, 0); XCTAssertFalse(returned)
        port.opened()
        XCTAssertEqual(hotspot.joins, 1); XCTAssertFalse(returned)
        XCTAssertEqual(hotspot.ssid, port.ssid); XCTAssertEqual(hotspot.password, port.password)
        XCTAssertEqual(hotspot.ssid.utf8.count, 8); XCTAssertEqual(hotspot.password.utf8.count, 8)
        XCTAssertThrowsError(try activities.acquire(.translation, resources: [.glassesMedia]))
        hotspot.receiver?(.joined)
        let http = try await opening.value
        XCTAssertTrue(returned)
        let confirmed = await connection.close(), closed = await http.closed
        XCTAssertTrue(confirmed); XCTAssertTrue(closed)
        XCTAssertEqual(port.closes, 1); XCTAssertEqual(hotspot.closes, 1)
        XCTAssertNoThrow(try activities.acquire(.translation, resources: [.glassesMedia]))
        let firstSSID = port.ssid, firstPassword = port.password
        let next = GlassesMediaConnection(port: port, activities: ActivityCoordinator())
        let secondOpening = Task { try await next.open(device: port.device) }
        try await wait { port.opens == 2 }
        XCTAssertEqual(port.ssid, firstSSID); XCTAssertEqual(port.password, firstPassword)
        secondOpening.cancel()
        _ = try? await secondOpening.value
        _ = await next.close()
    }
    @MainActor func testHotspotCanJoinBeforeFileAddressArrives() async throws {
        let hotspot = GlassesHotspot.shared; hotspot.reset()
        let port = FilePort()
        let connection = GlassesMediaConnection(port: port, activities: ActivityCoordinator())
        var returned = false
        let opening = Task { let http = try await connection.open(device: port.device); returned = true; return http }
        try await wait { port.opens == 1 }
        port.receive?(.modeReady)
        XCTAssertEqual(hotspot.joins, 1)
        hotspot.receiver?(.joined)
        XCTAssertFalse(returned)
        port.receive?(.opened(try GlassesMediaEndpoint("http://192.168.1.1:8080/")))
        _ = try await opening.value
        XCTAssertTrue(returned)
        let confirmed = await connection.close()
        XCTAssertTrue(confirmed)
    }
    @MainActor func testConnectionCancellationBeforeEndpointDoesNotStartHotspotLater() async throws {
        let hotspot = GlassesHotspot.shared; hotspot.reset()
        let port = FilePort()
        let active = GlassesMediaConnection(port: port, activities: ActivityCoordinator())
        let opening = Task { try await active.open(device: port.device) }
        try await wait { port.opens == 1 }; let lateCallback = port.receive; opening.cancel()
        do { _ = try await opening.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        _ = await active.close(); lateCallback?(.opened(try GlassesMediaEndpoint("http://192.168.1.1/")))
        XCTAssertEqual(hotspot.joins, 0); XCTAssertEqual(port.closes, 1)
    }
    @MainActor func testConnectionHotspotFailureRetiresSDKWithoutReturningClient() async throws {
        let hotspot = GlassesHotspot.shared; hotspot.reset()
        let port = FilePort()
        let active = GlassesMediaConnection(port: port, activities: ActivityCoordinator())
        let opening = Task { try await active.open(device: port.device) }
        try await wait { port.opens == 1 }; port.opened(); hotspot.receiver?(.failed(.denied))
        do { _ = try await opening.value; XCTFail() } catch { XCTAssertEqual(error as? GlassesHotspotFailure, .denied) }
        let confirmed = await active.close()
        XCTAssertTrue(confirmed); XCTAssertEqual(port.closes, 1); XCTAssertEqual(hotspot.closes, 1)
    }
    @MainActor func testConnectionReadyFailureCancelsHTTPAndNotifiesOnce() async throws {
        let hotspot = GlassesHotspot.shared; hotspot.reset()
        let port = FilePort()
        let connection = GlassesMediaConnection(port: port, activities: ActivityCoordinator())
        var failures = 0; connection.onFailure = { _ in failures += 1 }
        let opening = Task { try await connection.open(device: port.device) }
        try await wait { port.opens == 1 }; port.opened(); hotspot.receiver?(.joined)
        let http = try await opening.value
        let lateCallback = hotspot.receiver
        lateCallback?(.failed(.lost)); lateCallback?(.failed(.lost))
        _ = await connection.close()
        let closed = await http.closed
        XCTAssertTrue(closed); XCTAssertEqual(failures, 1)
        lateCallback?(.joined); XCTAssertEqual(failures, 1)
    }
    @MainActor func testConnectionResourceConflictNeverTouchesDriver() async throws {
        let hotspot = GlassesHotspot.shared; hotspot.reset()
        let port = FilePort(), activities = ActivityCoordinator()
        let busy = try activities.acquire(.translation, resources: [.glassesMedia])
        let connection = GlassesMediaConnection(port: port, activities: activities)
        let opening = Task { try await connection.open(device: port.device) }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(port.opens, 0); XCTAssertEqual(hotspot.joins, 0)
        opening.cancel()
        do { _ = try await opening.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        _ = await connection.close(); XCTAssertTrue(activities.owns(busy)); activities.release(busy)
    }
    @MainActor func testConnectionWaitsForOtherMediaSessionToRetire() async throws {
        let hotspot = GlassesHotspot.shared; hotspot.reset()
        let port = FilePort(), activities = ActivityCoordinator()
        let busy = try activities.acquire(.translation, resources: [.glassesMedia])
        let connection = GlassesMediaConnection(port: port, activities: activities)
        let opening = Task { try await connection.open(device: port.device) }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(port.opens, 0)
        activities.release(busy)
        try await wait { port.opens == 1 }
        port.opened(); hotspot.receiver?(.joined)
        _ = try await opening.value
        let closed = await connection.close()
        XCTAssertTrue(closed)
    }
    @MainActor func testConnectionUnconfirmedSDKStopIsNotReportedAsSuccess() async throws {
        let hotspot = GlassesHotspot.shared; hotspot.reset()
        let port = FilePort(); port.confirmStop = false
        let connection = GlassesMediaConnection(port: port, activities: ActivityCoordinator())
        let opening = Task { try await connection.open(device: port.device) }
        try await wait { port.opens == 1 }; port.opened(); hotspot.receiver?(.joined)
        _ = try await opening.value
        let confirmed = await connection.close(); XCTAssertFalse(confirmed)
        let again = await connection.close(); XCTAssertFalse(again)
        XCTAssertEqual(port.closes, 1)
    }
    @MainActor func testConnectionSynchronousSDKRefusalReleasesOnlyItsLease() async throws {
        let hotspot = GlassesHotspot.shared; hotspot.reset()
        let port = FilePort(), activities = ActivityCoordinator(); port.refuse = true
        let connection = GlassesMediaConnection(port: port, activities: activities)
        do { _ = try await connection.open(device: port.device); XCTFail() } catch { XCTAssertEqual(error as? GlassesFileLinkFailure, .busy) }
        let closed = await connection.close(); XCTAssertTrue(closed)
        XCTAssertEqual(port.closes, 0); XCTAssertEqual(hotspot.joins, 0)
        XCTAssertNoThrow(try activities.acquire(.settings, resources: [.glassesMedia]))
    }
    @MainActor func testConnectionDeviceLossBeforeHotspotReceiptCannotPublishHTTP() async throws {
        let hotspot = GlassesHotspot.shared; hotspot.reset()
        let port = FilePort(), activities = ActivityCoordinator()
        let connection = GlassesMediaConnection(port: port, activities: activities)
        let opening = Task { try await connection.open(device: port.device) }
        try await wait { port.opens == 1 }; port.opened(); port.current = false
        hotspot.receiver?(.joined)
        do { _ = try await opening.value; XCTFail() } catch {}
        _ = await connection.close()
        XCTAssertEqual(hotspot.closes, 1); XCTAssertEqual(port.closes, 1)
    }
}

@MainActor private final class FilePort: GlassesFileLinkPort {
    let device = UUID()
    var current = true, refuse = false, confirmStop = true
    var opens = 0, closes = 0
    var owner: UUID?
    var ssid = "", password = ""
    var receive: (@MainActor (GlassesFileLinkEvent) -> Void)?
    func isFileDeviceCurrent(_ device: UUID) -> Bool { current && device == self.device }
    func openFileLink(device: UUID, owner: UUID, ssid: String, password: String,
                      receive: @escaping @MainActor (GlassesFileLinkEvent) -> Void) throws {
        if refuse { throw GlassesFileLinkFailure.busy }
        self.owner = owner; self.receive = receive; self.ssid = ssid; self.password = password; opens += 1
    }
    func opened() {
        receive?(.modeReady)
        receive?(.opened(try! GlassesMediaEndpoint("http://192.168.1.1:8080/")))
    }
    func closeFileLink(owner: UUID) {
        guard self.owner == owner else { return }
        closes += 1; let callback = receive; receive = nil; self.owner = nil; callback?(.closed(confirmed: confirmStop))
    }
}
