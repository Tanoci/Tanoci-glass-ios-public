import XCTest
@testable import TanosiCore

@MainActor private final class FakeLiveDriver: LiveGlassesDriver {
    var available = true
    var receivers: [@MainActor (LiveGlassesEvent) -> Void] = []
    var scans: [UUID] = []
    var connections: [UUID] = []
    var reads: [(UUID, UUID)] = []
    var observedLinks = 0
    var rememberedDevice: NearbyGlasses?
    var suspends = 0
    var cancelledReads = 0
    var audioLinkReads = 0
    func activate(receive: @escaping @MainActor (LiveGlassesEvent) -> Void) { receivers.append(receive) }
    func scan(id: UUID) { scans.append(id) }
    func stopScan() {}
    func connect(id: UUID) { connections.append(id) }
    func observeLink() {
        observedLinks += 1
        if let rememberedDevice { emit(.link(.connected, device: rememberedDevice)) }
    }
    func readInformation(device: UUID, request: UUID) { reads.append((device, request)) }
    func cancelRead() { cancelledReads += 1 }
    func readAudioLink() { audioLinkReads += 1 }
    func suspend() { suspends += 1 }
    func emit(_ event: LiveGlassesEvent, activation: Int? = nil) {
        let index = activation ?? (receivers.count - 1)
        guard receivers.indices.contains(index) else { return }
        receivers[index](event)
    }
}

final class LiveGlassesControllerTests: XCTestCase {
    func testSupportedModelFilterMatchesSingleCharacterM08Advertisements() {
        XCTAssertTrue(SupportedGlassesModel.matches("M08E"))
        XCTAssertTrue(SupportedGlassesModel.matches("M08F"))
        XCTAssertTrue(SupportedGlassesModel.matches("M081"))
        XCTAssertTrue(SupportedGlassesModel.matches("m08a"))
        XCTAssertTrue(SupportedGlassesModel.matches(" m08e-black "))
        XCTAssertTrue(SupportedGlassesModel.matches("M08E_rev2"))
        XCTAssertTrue(SupportedGlassesModel.matches("MGlasses M08E"))
        XCTAssertTrue(SupportedGlassesModel.matches("MoYoung-M08E-1234"))
        XCTAssertFalse(SupportedGlassesModel.matches("M08"))
        XCTAssertFalse(SupportedGlassesModel.matches("M08E2"))
        XCTAssertFalse(SupportedGlassesModel.matches("M08EF"))
        XCTAssertFalse(SupportedGlassesModel.matches("XM08F"))
        XCTAssertFalse(SupportedGlassesModel.matches("Other Glasses"))
        XCTAssertFalse(SupportedGlassesModel.matches(nil))
    }
    @MainActor func testGlassesMediaBusyStatusRequiresCurrentDeviceAndClearsOnDisconnect() async {
        let driver = FakeLiveDriver()
        let shared = LiveGlassesController(driver: driver)
        connect(shared, driver)
        driver.emit(.mediaBusy(device: UUID(), value: true)); XCTAssertNil(shared.snapshot.mediaBusy)
        driver.emit(.mediaBusy(device: device.id, value: true)); XCTAssertEqual(shared.snapshot.mediaBusy, true)
        driver.emit(.link(.disconnected, device: device)); XCTAssertNil(shared.snapshot.mediaBusy)
        driver.emit(.mediaBusy(device: device.id, value: true)); XCTAssertNil(shared.snapshot.mediaBusy)
        shared.suspend()
    }
    // #414: 데이터·소리·마이크가 모두 붙어야 화면에 "연결됨"이다.
    @MainActor func testDisplayRequiresDataAndAudioLink() async {
        let driver = FakeLiveDriver()
        let controller = LiveGlassesController(driver: driver, audioRecheckNanoseconds: 60_000_000_000)
        XCTAssertEqual(controller.snapshot.display, .disconnected)
        connect(controller, driver)
        XCTAssertEqual(controller.snapshot.phase, .connected)
        XCTAssertEqual(controller.snapshot.audioLink, .unknown)
        XCTAssertEqual(controller.snapshot.display, .checking)
        XCTAssertEqual(driver.audioLinkReads, 1)
        driver.emit(.audioLink(device: device.id, connected: true))
        XCTAssertEqual(controller.snapshot.display, .connected)
        driver.emit(.audioLink(device: device.id, connected: false))
        XCTAssertEqual(controller.snapshot.audioLink, .disconnected)
        XCTAssertEqual(controller.snapshot.display, .checking)
        XCTAssertEqual(controller.snapshot.phase, .connected)
        controller.suspend()
    }
    @MainActor func testDataDisconnectShowsDisconnectedAndResetsAudioLink() async {
        let driver = FakeLiveDriver()
        let controller = LiveGlassesController(driver: driver, audioRecheckNanoseconds: 60_000_000_000)
        connect(controller, driver)
        driver.emit(.audioLink(device: device.id, connected: true))
        driver.emit(.link(.disconnected, device: device))
        XCTAssertEqual(controller.snapshot.display, .disconnected)
        XCTAssertEqual(controller.snapshot.audioLink, .unknown)
        driver.emit(.audioLink(device: device.id, connected: true))
        XCTAssertEqual(controller.snapshot.audioLink, .unknown)
        controller.suspend()
    }
    @MainActor func testAudioLinkIgnoresOtherDeviceAndAudioRouteCountsAsConnected() async {
        let driver = FakeLiveDriver()
        let controller = LiveGlassesController(driver: driver, audioRecheckNanoseconds: 60_000_000_000)
        connect(controller, driver)
        driver.emit(.audioLink(device: UUID(), connected: true))
        XCTAssertEqual(controller.snapshot.display, .checking)
        controller.observeAudioRoute(device: UUID())
        XCTAssertEqual(controller.snapshot.display, .checking)
        controller.observeAudioRoute(device: device.id)
        XCTAssertEqual(controller.snapshot.display, .connected)
        controller.suspend()
        XCTAssertEqual(controller.snapshot.audioLink, .unknown)
        XCTAssertEqual(controller.snapshot.display, .disconnected)
    }
    @MainActor func testMissingAudioLinkIsRecheckedUntilConnected() async throws {
        let driver = FakeLiveDriver()
        let controller = LiveGlassesController(driver: driver, audioRecheckNanoseconds: 20_000_000)
        connect(controller, driver)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(driver.audioLinkReads, 4)
        controller.suspend()
    }
    private let device = NearbyGlasses(id: UUID(), name: "M08E fixture", rssi: -50)
    private let info = GlassesInformation(batteryPercent: 73, charging: false, bluetoothFirmware: "fixture-JL", cameraFirmware: "fixture-QZ")
    @MainActor private func discover(_ controller: LiveGlassesController, _ driver: FakeLiveDriver) {
        controller.search(); driver.emit(.bluetooth(.ready))
        driver.emit(.discovered(scan: driver.scans.last!, devices: [device]))
    }
    @MainActor private func connect(_ controller: LiveGlassesController, _ driver: FakeLiveDriver) {
        discover(controller, driver); controller.connect(id: device.id)
        driver.emit(.link(.connected, device: device))
    }
    @MainActor func testNoScanBeforeBluetoothReadyAndNoDuplicateSearch() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        controller.search(); controller.search()
        XCTAssertEqual(driver.receivers.count, 1); XCTAssertEqual(driver.scans.count, 0)
        driver.emit(.bluetooth(.ready)); driver.emit(.bluetooth(.ready))
        XCTAssertEqual(driver.scans.count, 1)
        controller.suspend()
    }
    @MainActor func testDeniedBluetoothStopsWithoutConnecting() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        controller.search(); driver.emit(.bluetooth(.denied))
        XCTAssertEqual(controller.snapshot.phase, .unavailable)
        XCTAssertTrue(driver.scans.isEmpty); XCTAssertTrue(driver.connections.isEmpty)
        controller.suspend()
    }
    @MainActor func testRestoreChecksRememberedConnectionWithoutStartingScan() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        controller.restoreConnection()
        XCTAssertEqual(controller.snapshot.phase, .preparing)
        XCTAssertTrue(driver.scans.isEmpty)
        driver.emit(.bluetooth(.ready))
        XCTAssertEqual(driver.observedLinks, 1)
        XCTAssertTrue(driver.scans.isEmpty)
        driver.emit(.bluetooth(.poweredOff))
        XCTAssertEqual(controller.snapshot.phase, .unavailable)
        driver.emit(.bluetooth(.ready))
        XCTAssertEqual(controller.snapshot.phase, .preparing)
        XCTAssertEqual(driver.observedLinks, 2)
        driver.emit(.link(.connected, device: device))
        XCTAssertEqual(controller.snapshot.phase, .connected)
        XCTAssertEqual(controller.snapshot.selected, device)
        XCTAssertEqual(driver.reads.count, 1, "Restoring a saved connection should automatically request battery information.")
        let request = driver.reads[0].1
        driver.emit(.information(request: request, device: device.id,
            value: .init(batteryPercent: 73, charging: true, batteryVoltageMillivolts: 4_241,
                         bluetoothFirmware: "", cameraFirmware: "")))
        XCTAssertEqual(controller.snapshot.readState, .verified)
        XCTAssertEqual(controller.snapshot.information?.batteryPercent, 73)
        XCTAssertEqual(controller.snapshot.information?.charging, true)
        XCTAssertEqual(controller.snapshot.information?.batteryVoltageMillivolts, 4_241)
        driver.emit(.firmware(request: request, device: device.id, bluetooth: "JL-1", camera: "QZ-1"))
        XCTAssertEqual(controller.snapshot.information?.bluetoothFirmware, "JL-1")
        XCTAssertEqual(controller.snapshot.information?.cameraFirmware, "QZ-1")
        controller.suspend()
    }
    @MainActor func testPeriodicBatterySampleUpdatesConnectedDeviceInformation() {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        connect(controller, driver)
        let request = driver.reads.last!.1
        driver.emit(.information(request: request, device: device.id,
            value: .init(batteryPercent: 73, charging: false, batteryVoltageMillivolts: 4_200,
                         bluetoothFirmware: "JL-1", cameraFirmware: "QZ-1")))

        controller.observeBattery(device: device.id, percent: 52, charging: false)
        XCTAssertEqual(controller.snapshot.information?.batteryPercent, 52)
        XCTAssertEqual(controller.snapshot.information?.batteryVoltageMillivolts, 4_200)
        XCTAssertEqual(controller.snapshot.information?.bluetoothFirmware, "JL-1")
        controller.observeBattery(device: UUID(), percent: 5, charging: false)
        controller.observeBattery(device: device.id, percent: 255, charging: false)
        XCTAssertEqual(controller.snapshot.information?.batteryPercent, 52)

        controller.suspend()
        controller.observeBattery(device: device.id, percent: 30, charging: false)
        XCTAssertNil(controller.snapshot.information)
    }

    @MainActor func testConnectedDeviceReplacesStaleSelection() {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        let replacement = NearbyGlasses(id: UUID(), name: "M08E replacement", rssi: -40)
        controller.restoreConnection()
        driver.emit(.bluetooth(.ready))
        driver.emit(.link(.connected, device: device))
        driver.emit(.mediaBusy(device: device.id, value: true))
        XCTAssertEqual(controller.snapshot.selected?.id, device.id)

        driver.emit(.link(.connected, device: replacement))
        XCTAssertEqual(controller.snapshot.phase, .connected)
        XCTAssertEqual(controller.snapshot.selected?.id, replacement.id)
        XCTAssertNil(controller.snapshot.mediaBusy)
        XCTAssertEqual(driver.reads.last?.0, replacement.id)
        controller.suspend()
    }
    @MainActor func testRestoreFindsAlreadyConnectedGlassesAfterBluetoothBecomesReady() {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        driver.rememberedDevice = device
        controller.restoreConnection()
        driver.emit(.bluetooth(.ready))
        XCTAssertEqual(controller.snapshot.phase, .connected)
        XCTAssertEqual(controller.snapshot.selected, device)
        XCTAssertEqual(driver.reads.count, 1)
        XCTAssertTrue(driver.scans.isEmpty)
        controller.suspend()
    }
    @MainActor func testSearchPromotesAnInProgressRestoreToNearbyScan() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        controller.restoreConnection()
        driver.emit(.bluetooth(.ready))
        XCTAssertEqual(controller.snapshot.phase, .preparing)
        XCTAssertTrue(driver.scans.isEmpty)
        controller.search()
        XCTAssertEqual(controller.snapshot.phase, .scanning)
        XCTAssertEqual(driver.scans.count, 1)
        controller.suspend()
    }
    @MainActor func testSearchAfterUncertainRestoreStartsScanAndIgnoresOldConnectingCallback() {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        controller.restoreConnection(); driver.emit(.bluetooth(.ready))
        driver.emit(.link(.connecting, device: nil))
        XCTAssertEqual(controller.snapshot.phase, .uncertain)
        controller.search()
        XCTAssertEqual(controller.snapshot.phase, .scanning)
        XCTAssertEqual(driver.scans.count, 1)
        driver.emit(.link(.connecting, device: nil))
        XCTAssertEqual(controller.snapshot.phase, .scanning)
        controller.suspend()
    }
    @MainActor func testRestoreWaitsForRememberedConnectionWithoutStartingNearbyScan() {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        controller.restoreConnection()
        driver.emit(.link(.disconnected, device: nil))
        XCTAssertTrue(driver.scans.isEmpty)
        driver.emit(.bluetooth(.ready))
        driver.emit(.link(.disconnected, device: nil))
        XCTAssertEqual(controller.snapshot.phase, .preparing)
        XCTAssertTrue(driver.scans.isEmpty, "Do not interrupt the SDK's asynchronous remembered-link restore.")
        driver.emit(.link(.connected, device: device))
        XCTAssertEqual(controller.snapshot.phase, .connected)
        XCTAssertEqual(controller.snapshot.selected, device)
        XCTAssertTrue(driver.scans.isEmpty)
        controller.suspend()
    }
    @MainActor func testDiscoveryDeduplicationAndStaleScanRejected() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        discover(controller, driver); let old = driver.scans.last!
        driver.emit(.discovered(scan: old, devices: [device, device]))
        XCTAssertEqual(controller.snapshot.discoveries.count, 1)
        controller.stopSearch(); controller.search(); driver.emit(.bluetooth(.ready))
        driver.emit(.discovered(scan: old, devices: [device]))
        XCTAssertTrue(controller.snapshot.discoveries.isEmpty)
        controller.suspend()
    }
    @MainActor func testFirstConnectionRequiresSelectionEvenWithOneDiscovery() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        discover(controller, driver)
        driver.emit(.scanFinished(scan: driver.scans.last!, succeeded: true))
        XCTAssertTrue(driver.connections.isEmpty)
        XCTAssertEqual(controller.snapshot.phase, .selecting)
        controller.connect(id: device.id)
        XCTAssertEqual(driver.connections, [device.id])
        XCTAssertEqual(controller.snapshot.phase, .connecting)
        controller.suspend()
    }
    @MainActor func testRememberedDeviceConnectsOnlyWhenItsIDIsDiscovered() {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        let other = NearbyGlasses(id: UUID(), name: "M08I", rssi: -40)
        controller.connectRemembered(id: device.id)
        driver.emit(.bluetooth(.ready))
        let scan = driver.scans.last!
        driver.emit(.discovered(scan: scan, devices: [other]))
        XCTAssertTrue(driver.connections.isEmpty)
        driver.emit(.discovered(scan: scan, devices: [device]))
        XCTAssertEqual(driver.connections, [device.id])
        controller.suspend()
    }
    @MainActor func testMultipleDiscoveredGlassesWaitForSelection() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        discover(controller, driver)
        let other = NearbyGlasses(id: UUID(), name: "M08F", rssi: -45)
        driver.emit(.discovered(scan: driver.scans.last!, devices: [other]))
        driver.emit(.scanFinished(scan: driver.scans.last!, succeeded: true))
        XCTAssertTrue(driver.connections.isEmpty)
        XCTAssertEqual(controller.snapshot.phase, .selecting)
        controller.suspend()
    }
    @MainActor func testOldRestoreConnectingCallbackDoesNotBlockSelectingDiscoveredGlasses() {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        discover(controller, driver)
        let other = NearbyGlasses(id: UUID(), name: "M08F", rssi: -45)
        driver.emit(.discovered(scan: driver.scans.last!, devices: [other]))
        driver.emit(.scanFinished(scan: driver.scans.last!, succeeded: true))
        driver.emit(.link(.connecting, device: nil))
        XCTAssertEqual(controller.snapshot.phase, .selecting)
        controller.connect(id: device.id)
        XCTAssertEqual(driver.connections, [device.id])
        controller.suspend()
    }
    @MainActor func testOnlyDiscoveredDeviceConnectsAndAwaitsCallback() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        discover(controller, driver); controller.connect(id: UUID())
        XCTAssertTrue(driver.connections.isEmpty)
        controller.connect(id: device.id); controller.connect(id: device.id)
        XCTAssertEqual(driver.connections, [device.id])
        XCTAssertEqual(controller.snapshot.phase, .connecting)
        driver.emit(.link(.connected, device: NearbyGlasses(id: UUID(), name: "other", rssi: -60)))
        XCTAssertEqual(controller.snapshot.phase, .connecting)
        driver.emit(.link(.connected, device: device))
        XCTAssertEqual(controller.snapshot.phase, .connected)
        XCTAssertEqual(driver.reads.count, 1, "A manually connected device should automatically request battery information.")
        controller.suspend()
    }
    @MainActor func testStopUseFencesPendingConnectionWithoutClaimingDisconnect() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        discover(controller, driver); controller.connect(id: device.id); controller.suspend()
        driver.emit(.link(.connected, device: device))
        XCTAssertEqual(controller.snapshot.phase, .suspended)
        XCTAssertEqual(driver.suspends, 1)
        controller.search(); driver.emit(.link(.connected, device: device), activation: 0)
        XCTAssertEqual(controller.snapshot.phase, .preparing)
        controller.suspend()
    }
    @MainActor func testReadRequiresConnectionAndCorrectReceipt() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        controller.refreshInformation(); XCTAssertTrue(driver.reads.isEmpty)
        connect(controller, driver); controller.refreshInformation(); controller.refreshInformation()
        XCTAssertEqual(driver.reads.count, 1)
        let request = driver.reads[0].1
        driver.emit(.information(request: UUID(), device: device.id, value: info))
        driver.emit(.information(request: request, device: UUID(), value: info))
        XCTAssertNil(controller.snapshot.information)
        driver.emit(.information(request: request, device: device.id, value: info))
        XCTAssertEqual(controller.snapshot.information, info)
        XCTAssertEqual(controller.snapshot.readState, .verified)
        controller.suspend()
    }
    @MainActor func testDisconnectRejectsInflightInformation() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        connect(controller, driver); controller.refreshInformation(); let request = driver.reads[0].1
        driver.emit(.link(.disconnected, device: device))
        driver.emit(.information(request: request, device: device.id, value: info))
        XCTAssertNil(controller.snapshot.information)
        XCTAssertEqual(controller.snapshot.phase, .selecting)
        controller.suspend()
    }
    @MainActor func testInvalidBatteryCannotBecomeVerified() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        connect(controller, driver); controller.refreshInformation()
        driver.emit(.information(request: driver.reads[0].1, device: device.id,
            value: .init(batteryPercent: 255, charging: false, bluetoothFirmware: "JL", cameraFirmware: "QZ")))
        XCTAssertEqual(controller.snapshot.readState, .failed); XCTAssertNil(controller.snapshot.information)
        controller.suspend()
    }
    @MainActor func testConnectTimeoutBecomesUncertainAndDoesNotRetry() async throws {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver, timeoutNanoseconds: 1_000_000)
        discover(controller, driver); controller.connect(id: device.id)
        for _ in 0..<100 {
            if controller.snapshot.phase == .uncertain { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(controller.snapshot.phase, .uncertain)
        controller.search(); controller.connect(id: device.id)
        XCTAssertEqual(driver.connections.count, 1)
        controller.suspend()
    }
    @MainActor func testQueryTimeoutRejectsLateData() async throws {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver, timeoutNanoseconds: 1_000_000)
        connect(controller, driver); controller.refreshInformation(); let request = driver.reads[0].1
        for _ in 0..<100 {
            if controller.snapshot.readState == .failed { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(controller.snapshot.readState, .failed)
        driver.emit(.information(request: request, device: device.id, value: info))
        XCTAssertNil(controller.snapshot.information)
        XCTAssertEqual(driver.cancelledReads, 1)
        controller.suspend()
    }
    @MainActor func testBatteryReadAutomaticallyRetriesOnceAfterTimeout() async throws {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver, timeoutNanoseconds: 1_000_000)
        connect(controller, driver)
        for _ in 0..<300 {
            if driver.reads.count == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(driver.reads.count, 2)
        // The test uses a 1 ms read deadline, so the retry can already have
        // timed out by the time this assertion runs.
        XCTAssertTrue([.reading, .failed].contains(controller.snapshot.readState))
        controller.suspend()
    }
    @MainActor func testSimulatorDriverUnavailableWithoutRequestingPermission() async {
        let driver = FakeLiveDriver(); driver.available = false
        let controller = LiveGlassesController(driver: driver); controller.search()
        XCTAssertEqual(controller.snapshot.phase, .unavailable)
        XCTAssertTrue(driver.receivers.isEmpty)
    }
    @MainActor func testLateConnectedCannotOverrideBluetoothOff() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        connect(controller, driver)
        driver.emit(.bluetooth(.poweredOff))
        driver.emit(.link(.connected, device: device))
        XCTAssertEqual(controller.snapshot.phase, .unavailable)
        XCTAssertEqual(controller.snapshot.bluetooth, .poweredOff)
        controller.suspend()
    }
    @MainActor func testSDKPreparationFailureRetiresCallbacksAndAllowsFreshRetry() async {
        let driver = FakeLiveDriver(); let controller = LiveGlassesController(driver: driver)
        controller.search(); driver.emit(.preparationFailed)
        XCTAssertEqual(controller.snapshot.phase, .unavailable); XCTAssertTrue(controller.snapshot.preparationFailed)
        driver.emit(.bluetooth(.ready)); driver.emit(.link(.connected, device: device))
        XCTAssertTrue(driver.scans.isEmpty); XCTAssertEqual(controller.snapshot.phase, .unavailable)
        XCTAssertEqual(driver.suspends, 1)
        controller.search(); XCTAssertFalse(controller.snapshot.preparationFailed)
        driver.emit(.bluetooth(.ready)); XCTAssertEqual(driver.scans.count, 1); controller.suspend()
    }
    @MainActor func testSilentRestoreEndsWithoutStartingUnrequestedScan() async {
        let driver = FakeLiveDriver()
        let controller = LiveGlassesController(driver: driver, timeoutNanoseconds: 20_000_000)
        controller.restoreConnection()
        driver.emit(.bluetooth(.ready))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(controller.snapshot.phase, .selecting)
        XCTAssertTrue(driver.scans.isEmpty)
        controller.restoreConnection()
        XCTAssertEqual(controller.snapshot.phase, .selecting)
        XCTAssertEqual(driver.receivers.count, 1)
        controller.suspend()
    }
}
