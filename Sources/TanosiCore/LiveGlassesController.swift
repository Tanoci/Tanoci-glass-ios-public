import Foundation

public struct NearbyGlasses: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public init(id: UUID, name: String, rssi: Int) {
        self.id = id; self.name = String(name.prefix(80)); self.rssi = rssi
    }
}

/// Accepts M08 models with a single trailing model character.
public enum SupportedGlassesModel {
    public static func matches(_ advertisedName: String?) -> Bool {
        guard let advertisedName else { return false }
        let normalized = advertisedName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return normalized.range(of: "(^|[^A-Z0-9])M08[A-Z0-9]([^A-Z0-9]|$)", options: .regularExpression) != nil
    }
}

public struct GlassesInformation: Equatable, Sendable {
    public let batteryPercent: Int
    public let charging: Bool
    public let batteryVoltageMillivolts: Int?
    public let bluetoothFirmware: String
    public let cameraFirmware: String
    public init(batteryPercent: Int, charging: Bool, batteryVoltageMillivolts: Int? = nil,
                bluetoothFirmware: String, cameraFirmware: String) {
        self.batteryPercent = batteryPercent; self.charging = charging
        self.batteryVoltageMillivolts = batteryVoltageMillivolts.flatMap { (2_500...5_000).contains($0) ? $0 : nil }
        self.bluetoothFirmware = String(bluetoothFirmware.prefix(120))
        self.cameraFirmware = String(cameraFirmware.prefix(120))
    }
}

public enum BluetoothAvailability: Equatable, Sendable { case unknown, ready, poweredOff, denied, unsupported }
public enum LiveLinkObservation: Equatable, Sendable { case connected, connecting, disconnected }
public enum LiveGlassesPhase: Equatable, Sendable {
    case idle, preparing, scanning, selecting, connecting, connected, uncertain, suspended, unavailable
}
public enum DeviceReadState: Equatable, Sendable { case idle, reading, verified, failed }
/// 안경의 클래식 블루투스(소리 A2DP·마이크 HFP) 연결. 데이터(BLE) 연결과 따로 본다 (#414).
public enum GlassesAudioLink: Equatable, Sendable { case unknown, connected, disconnected }
/// 화면에 보이는 안경 연결 상태 (#414). 데이터·소리·마이크가 모두 붙어야 `connected`다.
/// 기능 조건(사진·대화 등)은 지금처럼 `phase`(데이터 연결)로 판단한다.
public enum GlassesConnectionDisplay: Equatable, Sendable { case connected, checking, disconnected }

public struct LiveGlassesSnapshot: Equatable, Sendable {
    public var phase: LiveGlassesPhase = .idle
    public var bluetooth: BluetoothAvailability = .unknown
    public var discoveries: [NearbyGlasses] = []
    public var selected: NearbyGlasses?
    public var information: GlassesInformation?
    public var readState: DeviceReadState = .idle
    public var preparationFailed = false
    public var mediaBusy: Bool?
    public var audioLink: GlassesAudioLink = .unknown
    public init() {}

    public var display: GlassesConnectionDisplay {
        switch phase {
        case .connected: return audioLink == .connected ? .connected : .checking
        case .preparing, .connecting, .uncertain: return .checking
        case .idle, .scanning, .selecting, .suspended, .unavailable: return .disconnected
        }
    }
}

public enum LiveGlassesEvent: Sendable {
    case preparationFailed
    case bluetooth(BluetoothAvailability)
    case discovered(scan: UUID, devices: [NearbyGlasses])
    case scanFinished(scan: UUID, succeeded: Bool)
    case link(LiveLinkObservation, device: NearbyGlasses?)
    case information(request: UUID, device: UUID, value: GlassesInformation)
    case firmware(request: UUID, device: UUID, bluetooth: String, camera: String)
    case mediaBusy(device: UUID, value: Bool)
    case audioLink(device: UUID, connected: Bool)
}

@MainActor public protocol LiveGlassesDriver: AnyObject {
    var available: Bool { get }
    func activate(receive: @escaping @MainActor (LiveGlassesEvent) -> Void)
    func scan(id: UUID)
    func stopScan()
    func connect(id: UUID)
    func observeLink()
    func readInformation(device: UUID, request: UUID)
    func cancelRead()
    /// 안경에 클래식 블루투스(소리·마이크) 연결 상태를 묻는다. 결과는 `.audioLink`로 온다 (#414).
    func readAudioLink()
    /// Stops app work only. Must not silently unbind/reset or claim physical disconnect.
    func suspend()
}

/// Hardware-independent policy. Scan/query tickets and lifecycle generation
/// prevent old callbacks from publishing stale discovery or device information.
@MainActor public final class LiveGlassesController {
    public private(set) var snapshot = LiveGlassesSnapshot()
    public var onChange: (@MainActor () -> Void)?
    public var available: Bool { driver.available }
    private let driver: any LiveGlassesDriver
    private var generation = UUID()
    private var active = false
    private var wantsScan = false
    private var scanID: UUID?
    private var requestedDeviceID: UUID?
    private var readID: UUID?
    private var firmwareID: UUID?
    private var deadline: Task<Void, Never>?
    private var readDeadline: Task<Void, Never>?
    private var informationRetry: Task<Void, Never>?
    private var informationRetryUsed = false
    private var audioRecheck: Task<Void, Never>?
    private let timeoutNanoseconds: UInt64
    private let audioRecheckNanoseconds: UInt64

    public init(driver: any LiveGlassesDriver, timeoutNanoseconds: UInt64 = 12_000_000_000,
                audioRecheckNanoseconds: UInt64 = 5_000_000_000) {
        self.driver = driver; self.timeoutNanoseconds = timeoutNanoseconds
        self.audioRecheckNanoseconds = audioRecheckNanoseconds
    }

    public func search() {
        search(requestedDeviceID: nil)
    }

    public func connectRemembered(id: UUID) {
        search(requestedDeviceID: id)
    }

    private func search(requestedDeviceID: UUID?) {
        guard driver.available else { snapshot.phase = .unavailable; notify(); return }
        guard snapshot.phase != .connected else { return }
        self.requestedDeviceID = requestedDeviceID
        if snapshot.phase == .scanning, let requestedDeviceID,
           snapshot.discoveries.contains(where: { $0.id == requestedDeviceID }) {
            connect(id: requestedDeviceID)
            return
        }
        if active, snapshot.phase == .preparing, !wantsScan {
            wantsScan = true
            if snapshot.bluetooth == .ready { startScanning() }
            return
        }
        if active, snapshot.phase == .uncertain {
            wantsScan = true; snapshot.selected = nil; snapshot.discoveries = []
            snapshot.phase = .preparing; armDeadline(); startScanning()
            return
        }
        guard ![.scanning, .preparing, .connecting, .uncertain, .connected].contains(snapshot.phase) else { return }
        generation = UUID(); let ticket = generation
        active = true; wantsScan = true; snapshot.phase = .preparing
        firmwareID = nil; informationRetry?.cancel(); informationRetry = nil; informationRetryUsed = false
        snapshot.preparationFailed = false
        snapshot.discoveries = []; snapshot.selected = nil
        snapshot.information = nil; snapshot.readState = .idle
        armDeadline()
        notify()
        driver.activate { [weak self] event in
            guard let self, self.active, self.generation == ticket else { return }
            self.receive(event)
        }
    }

    /// Reopens the vendor SDK's remembered binding without starting a scan or
    /// changing the saved pairing. A user scan remains available after timeout.
    public func restoreConnection() {
        guard driver.available else { snapshot.phase = .unavailable; notify(); return }
        guard !active || [.idle, .suspended, .unavailable].contains(snapshot.phase) else { return }
        generation = UUID(); let ticket = generation
        active = true; wantsScan = false; scanID = nil; requestedDeviceID = nil
        firmwareID = nil; informationRetry?.cancel(); informationRetry = nil; informationRetryUsed = false
        snapshot.phase = .preparing; snapshot.preparationFailed = false
        snapshot.selected = nil; snapshot.information = nil; snapshot.readState = .idle
        armDeadline(); notify()
        driver.activate { [weak self] event in
            guard let self, self.active, self.generation == ticket else { return }
            self.receive(event)
        }
    }

    public func stopSearch() {
        guard snapshot.phase == .preparing || snapshot.phase == .scanning else { return }
        wantsScan = false; scanID = nil; requestedDeviceID = nil; deadline?.cancel(); deadline = nil
        driver.stopScan(); snapshot.phase = .selecting; notify()
    }

    public func connect(id: UUID) {
        guard active, snapshot.bluetooth == .ready,
              [.selecting, .scanning, .uncertain].contains(snapshot.phase),
              let device = snapshot.discoveries.first(where: { $0.id == id }) else { return }
        wantsScan = false; scanID = nil; requestedDeviceID = nil; driver.stopScan()
        snapshot.selected = device; snapshot.information = nil; snapshot.phase = .connecting
        armDeadline(); notify(); driver.connect(id: id)
    }

    public func refreshInformation() {
        guard active, snapshot.phase == .connected, let device = snapshot.selected,
              snapshot.readState != .reading else { return }
        informationRetry?.cancel(); informationRetry = nil
        let request = UUID(); let ticket = generation
        readID = request; firmwareID = request; snapshot.readState = .reading; snapshot.information = nil
        readDeadline?.cancel()
        readDeadline = Task { [weak self] in
            guard let delay = self?.timeoutNanoseconds else { return }
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard let self, self.active, self.generation == ticket, self.readID == request else { return }
            self.readID = nil; self.firmwareID = nil; self.driver.cancelRead(); self.snapshot.readState = .failed; self.notify()
            self.retryInformationOnce(for: device.id, generation: ticket)
        }
        notify(); driver.readInformation(device: device.id, request: request)
    }

    public func observeBattery(device: UUID, percent: Int, charging: Bool) {
        guard active, snapshot.phase == .connected, snapshot.selected?.id == device,
              (0...100).contains(percent) else { return }
        let current = snapshot.information
        guard current?.batteryPercent != percent || current?.charging != charging else { return }
        snapshot.information = GlassesInformation(
            batteryPercent: percent, charging: charging,
            batteryVoltageMillivolts: current?.batteryVoltageMillivolts,
            bluetoothFirmware: current?.bluetoothFirmware ?? "",
            cameraFirmware: current?.cameraFirmware ?? "")
        notify()
    }

    public func checkConnection() {
        guard active else { return }
        driver.observeLink()
        if snapshot.phase == .connected { driver.readAudioLink() }
    }

    /// 앱 쪽 근거(현재 오디오 경로에 안경 포트가 보임)로 소리·마이크가 붙었음을 알린다 (#414).
    public func observeAudioRoute(device: UUID) {
        guard active, snapshot.phase == .connected, snapshot.selected?.id == device,
              snapshot.audioLink != .connected else { return }
        snapshot.audioLink = .connected
        notify()
    }

    public func suspend() {
        generation = UUID(); active = false; wantsScan = false
        scanID = nil; requestedDeviceID = nil; readID = nil; firmwareID = nil
        deadline?.cancel(); deadline = nil; readDeadline?.cancel(); readDeadline = nil
        informationRetry?.cancel(); informationRetry = nil; informationRetryUsed = false
        audioRecheck?.cancel(); audioRecheck = nil
        driver.suspend()
        snapshot.phase = .suspended; snapshot.readState = .idle
        snapshot.information = nil; snapshot.discoveries = []; snapshot.mediaBusy = nil
        snapshot.audioLink = .unknown
        notify()
    }

    private func receive(_ event: LiveGlassesEvent) {
        var autoReadDevice: UUID?
        var retryDevice: UUID?
        switch event {
        case .mediaBusy(let device, let value):
            guard snapshot.phase == .connected, snapshot.selected?.id == device else { return }
            snapshot.mediaBusy = value
        case .audioLink(let device, let connected):
            guard snapshot.phase == .connected, snapshot.selected?.id == device else { return }
            let next: GlassesAudioLink = connected ? .connected : .disconnected
            guard snapshot.audioLink != next else { return }
            snapshot.audioLink = next
        case .preparationFailed:
            active = false; generation = UUID(); wantsScan = false; scanID = nil; readID = nil; firmwareID = nil
            deadline?.cancel(); readDeadline?.cancel(); driver.suspend()
            informationRetry?.cancel(); informationRetry = nil
            snapshot.phase = .unavailable; snapshot.preparationFailed = true
            snapshot.selected = nil; snapshot.discoveries = []; snapshot.information = nil; snapshot.readState = .idle
        case .bluetooth(let state):
            snapshot.bluetooth = state
            if state == .ready {
                driver.observeLink()
                if wantsScan && snapshot.phase == .preparing {
                    startScanning()
                } else if snapshot.phase == .preparing || snapshot.phase == .unavailable {
                    if snapshot.phase == .unavailable { snapshot.phase = .preparing; armDeadline() }
                }
            } else if state != .unknown {
                wantsScan = false; scanID = nil; requestedDeviceID = nil; readID = nil; firmwareID = nil
                deadline?.cancel(); readDeadline?.cancel(); driver.stopScan(); driver.cancelRead()
                informationRetry?.cancel(); informationRetry = nil; informationRetryUsed = false
                snapshot.phase = .unavailable; snapshot.information = nil; snapshot.readState = .idle
            }
        case .discovered(let scan, let devices):
            guard scanID == scan, snapshot.phase == .scanning else { return }
            for device in devices {
                if let index = snapshot.discoveries.firstIndex(where: { $0.id == device.id }) {
                    snapshot.discoveries[index] = device
                } else if snapshot.discoveries.count < 64 { snapshot.discoveries.append(device) }
            }
            snapshot.discoveries.sort { $0.rssi > $1.rssi }
            if let requestedDeviceID, snapshot.discoveries.contains(where: { $0.id == requestedDeviceID }) {
                connect(id: requestedDeviceID)
            }
        case .scanFinished(let scan, let succeeded):
            guard scanID == scan, snapshot.phase == .scanning else { return }
            scanID = nil; wantsScan = false; deadline?.cancel(); deadline = nil
            snapshot.phase = succeeded ? .selecting : .unavailable
            requestedDeviceID = nil
        case .link(let state, let device):
            if (state != .connected || snapshot.phase != .connected),
               let selected = snapshot.selected, let device, selected.id != device.id { return }
            switch state {
            case .connected:
                guard snapshot.bluetooth == .ready, let device else { return }
                let replacedDevice = snapshot.selected != nil && snapshot.selected?.id != device.id
                let newlyConnected = snapshot.phase != .connected || snapshot.selected?.id != device.id
                deadline?.cancel(); deadline = nil; wantsScan = false; scanID = nil; requestedDeviceID = nil
                if snapshot.phase != .connected || replacedDevice { snapshot.mediaBusy = nil; snapshot.audioLink = .unknown }
                if replacedDevice {
                    readDeadline?.cancel(); readDeadline = nil; readID = nil; firmwareID = nil; driver.cancelRead()
                    snapshot.information = nil; snapshot.readState = .idle
                }
                driver.stopScan(); snapshot.selected = device; snapshot.phase = .connected
                if newlyConnected {
                    informationRetry?.cancel(); informationRetry = nil; informationRetryUsed = false
                    autoReadDevice = device.id
                }
            case .connecting:
                guard snapshot.bluetooth == .ready || snapshot.bluetooth == .unknown else { return }
                if snapshot.phase == .scanning || (snapshot.phase == .selecting && !snapshot.discoveries.isEmpty) { break }
                snapshot.selected = device ?? snapshot.selected
                wantsScan = false; scanID = nil; driver.stopScan()
                if snapshot.phase != .connecting { snapshot.phase = .uncertain }
            case .disconnected:
                if [.connected, .connecting, .uncertain].contains(snapshot.phase) {
                    deadline?.cancel(); readDeadline?.cancel(); readID = nil; firmwareID = nil; driver.cancelRead()
                    informationRetry?.cancel(); informationRetry = nil; informationRetryUsed = false
                    snapshot.phase = .selecting; snapshot.selected = nil
                    snapshot.information = nil; snapshot.readState = .idle
                }
            }
        case .information(let request, let device, let value):
            guard snapshot.phase == .connected, readID == request, snapshot.selected?.id == device else { return }
            readID = nil; readDeadline?.cancel(); readDeadline = nil
            guard (0...100).contains(value.batteryPercent) else {
                firmwareID = nil; snapshot.readState = .failed; retryDevice = device; break
            }
            snapshot.information = value; snapshot.readState = .verified
        case .firmware(let request, let device, let bluetooth, let camera):
            guard snapshot.phase == .connected, firmwareID == request, snapshot.selected?.id == device,
                  let current = snapshot.information else { return }
            firmwareID = nil
            snapshot.information = GlassesInformation(batteryPercent: current.batteryPercent, charging: current.charging,
                batteryVoltageMillivolts: current.batteryVoltageMillivolts,
                bluetoothFirmware: bluetooth, cameraFirmware: camera)
        }
        if snapshot.phase != .connected { snapshot.mediaBusy = nil; snapshot.audioLink = .unknown }
        notify()
        if autoReadDevice != nil { refreshInformation(); driver.readAudioLink() }
        scheduleAudioRecheck()
        if let retryDevice { retryInformationOnce(for: retryDevice, generation: generation) }
    }

    private func retryInformationOnce(for device: UUID, generation ticket: UUID) {
        guard !informationRetryUsed, active, generation == ticket,
              snapshot.phase == .connected, snapshot.selected?.id == device else { return }
        informationRetryUsed = true
        informationRetry?.cancel()
        informationRetry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            guard let self, self.generation == ticket, self.active,
                  self.snapshot.phase == .connected, self.snapshot.selected?.id == device,
                  self.snapshot.readState == .failed else { return }
            self.informationRetry = nil
            self.refreshInformation()
        }
    }

    /// 데이터는 붙었는데 소리·마이크가 아직이면 몇 번 더 묻는다. SDK에 클래식 블루투스를 켜는 명령이 없어 확인만 한다 (#414).
    private func scheduleAudioRecheck() {
        guard active, snapshot.phase == .connected, snapshot.audioLink != .connected else {
            audioRecheck?.cancel(); audioRecheck = nil; return
        }
        guard audioRecheck == nil, let device = snapshot.selected?.id else { return }
        let ticket = generation, delay = audioRecheckNanoseconds
        audioRecheck = Task { [weak self] in
            for _ in 0..<3 {
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
                guard let self, self.active, self.generation == ticket,
                      self.snapshot.phase == .connected, self.snapshot.selected?.id == device,
                      self.snapshot.audioLink != .connected else { break }
                self.driver.readAudioLink()
            }
            self?.audioRecheck = nil
        }
    }

    private func armDeadline() {
        deadline?.cancel(); let ticket = generation
        deadline = Task { [weak self] in
            guard let delay = self?.timeoutNanoseconds else { return }
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard let self, self.active, self.generation == ticket else { return }
            if self.snapshot.phase == .connecting {
                // No non-destructive cancel-connect API exists in the provided SDK.
                self.snapshot.phase = .uncertain
            } else if self.snapshot.phase == .preparing || self.snapshot.phase == .scanning {
                self.scanID = nil; self.wantsScan = false; self.requestedDeviceID = nil; self.driver.stopScan()
                self.snapshot.phase = .selecting
            }
            self.notify()
        }
    }
    private func startScanning() {
        guard active, wantsScan, snapshot.bluetooth == .ready, snapshot.phase == .preparing else { return }
        let scan = UUID(); scanID = scan; snapshot.phase = .scanning
        driver.scan(id: scan)
        notify()
    }
    private func notify() { onChange?() }
}
