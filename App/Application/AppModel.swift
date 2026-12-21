import Foundation
import AVFoundation
import Combine
import UIKit
import TanosiCore

@MainActor final class AppModel: ObservableObject {
    @Published private(set) var connection = ConnectionSnapshot()
    @Published private(set) var conversation: ConversationState = .idle
    @Published private(set) var demoEnabled = false
    @Published private(set) var message = "안경 연결을 준비하고 있어요."
    @Published private(set) var live = LiveGlassesSnapshot()
    @Published private(set) var mediaSettings = GlassesMediaSettingsState()
    @Published private(set) var voiceWake = GlassesVoiceWakeState()
    @Published private(set) var cameraPrivacyLocked = false
    private let vendorDriver: VendorGlassesDriver
    private let liveController: LiveGlassesController
    private let mediaController: GlassesMediaSettingsController
    private let voiceWakeController: GlassesVoiceWakeController
    private let mediaActivities: ActivityCoordinator
    var vendorAvailable: Bool { liveController.available }
    private var audioRouteObserver: NSObjectProtocol?
    var onPhysicalConversationStart: (@MainActor () -> Bool)? {
        get { vendorDriver.onPhysicalConversationStart }
        set { vendorDriver.onPhysicalConversationStart = newValue }
    }
    var isPhysicalConversationRunning: (@MainActor () -> Bool)? {
        get { vendorDriver.isPhysicalConversationRunning }
        set { vendorDriver.isPhysicalConversationRunning = newValue }
    }
    var onPhysicalConversationStop: (@MainActor (PhysicalButtonSignal) -> Bool)? {
        get { vendorDriver.onPhysicalConversationStop }
        set { vendorDriver.onPhysicalConversationStop = newValue }
    }
    var onPhysicalCameraButton: (@MainActor (_ video: Bool) -> Void)? {
        get { vendorDriver.onPhysicalCameraButton }
        set { vendorDriver.onPhysicalCameraButton = newValue }
    }

    private var glasses = FakeGlassesTransport()
    private var realtime = FakeRealtimeTransport()
    private var manager: ConnectionManager
    private var session: ConversationSession
    private var connectionTask: Task<Void, Never>?
    private var conversationTask: Task<Void, Never>?
    private var informationReadDevice: UUID?
private var physicalPhotoBaseline: (target: GlassesControlTarget, index: GlassesMediaIndex)?
/// A downloaded shutter photo waiting for the app to store it. Its listing becomes the
/// baseline only after that, so a photo whose import failed can still be received again.
/// 마지막 묶음 가져오기에서 받지 못하고 안경에 남은 사진 수 (#365).
private(set) var physicalPhotoMissed = 0
/// 호출어 대기만 안경 마이크를 쓰는 중인지 (TanosiApp이 연결, #365).
var wakeStandbyListening: (@MainActor () -> Bool)? {
    get { wakeProbe.read }
    set { wakeProbe.read = newValue }
}
private let wakeProbe: WakeListeningProbe
private var pendingPhysicalPhoto: (token: UUID, target: GlassesControlTarget, index: GlassesMediaIndex, names: [String], expectedCount: UInt32)?

    init(activities: ActivityCoordinator) {
        mediaActivities = activities
        let driver = VendorGlassesDriver()
        // 호출어 대기만 안경 마이크를 쓰는 동안에는 사진 개수 확인을 멈추지 않는다 (#365). 멈추면 대기모드에서
        // 찍은 사진을 감지하지 못해 백그라운드 사진 알림이 오지 않았다. 대화·파일 전송 중에는 지금처럼 멈춘다.
        let probe = WakeListeningProbe(); wakeProbe = probe
        driver.cameraPhotoPollingAllowed = { [weak activities] in
            (activities?.isAvailable(.glassesMedia) ?? false) || (probe.read?() ?? false)
        }
        vendorDriver = driver; liveController = LiveGlassesController(driver: driver)
        voiceWakeController = GlassesVoiceWakeController(port: driver, load: { device in
            let key = "tanoci.glasses-voice-wake.v1." + device.uuidString.lowercased()
            guard let value = UserDefaults.standard.object(forKey: key) else { return false }
            guard let value = value as? String, value == "enabled" || value == "disabled" else { throw GlassesVoiceWakeFailure.read }
            return value == "enabled"
        }, save: { device, enabled in
            let key = "tanoci.glasses-voice-wake.v1." + device.uuidString.lowercased(), value = enabled ? "enabled" : "disabled"
            UserDefaults.standard.set(value, forKey: key)
            guard UserDefaults.standard.string(forKey: key) == value else { throw GlassesVoiceWakeFailure.write }
        })
        mediaController = GlassesMediaSettingsController(port: driver, activities: activities, persist: { device, value in
            let data = try JSONEncoder().encode(value)
            let key = "tanoci.glasses-video-settings.v1." + device.uuidString.lowercased()
            UserDefaults.standard.set(data, forKey: key)
            guard UserDefaults.standard.data(forKey: key) == data else { throw GlassesMediaFailure.write }
        })
        manager = ConnectionManager(transport: UnavailableGlassesTransport())
        session = ConversationSession(transport: realtime)
        bind()
        // #414: 소리·마이크(클래식 블루투스) 경로가 바뀌면 안경 연결 표시를 다시 확인한다.
        audioRouteObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.observeGlassesAudioRoute()
                if !self.demoEnabled, self.live.phase == .connected { self.liveController.checkConnection() }
            }
        }
    }

    /// #414: 현재 오디오 경로에 이름에 M08이 든 블루투스 포트(소리 A2DP·통화 HFP)가 있으면 안경 소리·마이크가 붙은 것으로 본다.
    private func observeGlassesAudioRoute() {
        guard !demoEnabled, live.phase == .connected, let device = live.selected?.id else { return }
        let route = AVAudioSession.sharedInstance().currentRoute
        let ports: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothHFP]
        guard (route.outputs + route.inputs).contains(where: {
            ports.contains($0.portType) && $0.portName.uppercased().contains("M08")
        }) else { return }
        liveController.observeAudioRoute(device: device)
    }

    private func bind() {
        voiceWakeController.onChange = { [weak self] in
            guard let self else { return }; self.voiceWake = self.voiceWakeController.state
        }
        mediaController.onChange = { [weak self] in
            guard let self else { return }; self.mediaSettings = self.mediaController.state
        }
        liveController.onChange = { [weak self] in
            guard let self else { return }
            self.trackGlassesReconnect(self.liveController.snapshot)
            self.live = self.liveController.snapshot
            self.mediaController.setDevice(!self.demoEnabled && self.live.phase == .connected ? self.live.selected?.id : nil)
            self.voiceWakeController.setTarget(!self.demoEnabled && self.live.phase == .connected ? self.vendorDriver.controlSnapshot().target : nil)
            if !self.demoEnabled, self.live.phase == .connected, let device = self.live.selected?.id {
                if self.informationReadDevice != device {
                    self.informationReadDevice = device
                    self.liveController.refreshInformation()
                    self.observeGlassesAudioRoute()
                }
            } else {
                self.informationReadDevice = nil
            }
            self.writeSavedVideoDurationIfNeeded()
        }
        manager.onChange = { [weak self] in
            guard let self else { return }
            self.connection = self.manager.snapshot
        }
        session.onChange = { [weak self] in
            guard let self else { return }
            self.conversation = self.session.state
        }
        session.onReady = { [weak self] in self?.message = "시뮬레이션 준비가 완료됐어요." }
    }

    func setDemo(_ enabled: Bool) {
        stopAll()
        demoEnabled = enabled
        glasses = FakeGlassesTransport()
        realtime = FakeRealtimeTransport()
        if enabled {
            manager = ConnectionManager(transport: glasses)
        } else {
            manager = ConnectionManager(transport: UnavailableGlassesTransport())
        }
        session = ConversationSession(transport: realtime)
        bind()
        connection = manager.snapshot; conversation = session.state
        message = enabled ? "실제 안경과 마이크를 사용하지 않는 체험입니다." : "안경 연결을 준비하고 있어요."
    }

    func searchGlasses() { guard !demoEnabled else { return }; liveController.search() }
    func restoreGlassesConnection() { guard !demoEnabled else { return }; liveController.restoreConnection() }
    func stopSearch() { liveController.stopSearch() }
    func connectGlasses(_ id: UUID) { liveController.connect(id: id) }
    func connectRememberedGlasses(_ id: UUID) { guard !demoEnabled else { return }; liveController.connectRemembered(id: id) }
    func refreshGlasses() { liveController.refreshInformation() }
    func readBatteryForAlert(device: UUID, receive: @escaping @MainActor (Int, Bool) -> Void) {
        guard !demoEnabled, live.phase == .connected, live.selected?.id == device else { return }
        vendorDriver.readBatteryForAlert(device: device) { [weak self] percent, charging in
            self?.liveController.observeBattery(device: device, percent: percent, charging: charging)
            receive(percent, charging)
        }
    }
    func checkGlassesConnection() { liveController.checkConnection() }
    func currentBroadcastDevice() -> UUID? {
        guard !demoEnabled, live.phase == .connected, let selected = live.selected?.id else { return nil }
        if vendorDriver.isLiveDeviceCurrent(selected) { return selected }
        liveController.checkConnection()
        guard live.phase == .connected, let current = live.selected?.id,
              vendorDriver.isLiveDeviceCurrent(current) else { return nil }
        return current
    }
    func suspendGlasses() { voiceWakeController.setTarget(nil); mediaController.setDevice(nil); liveController.suspend() }
    func setVoiceWakeEnabled(_ enabled: Bool) { guard !demoEnabled else { return }; voiceWakeController.apply(enabled) }
    func retryVoiceWakeSetting() { guard !demoEnabled else { return }; voiceWakeController.restore() }
    // #416: This firmware never answers getVideoConfig, and an unanswered readback blocks recording,
    // AI photos and file import on that link. Keep the duration in the app; each startRecord carries it.
    private static func videoSettingsKey(_ device: UUID) -> String {
        "tanoci.glasses-video-settings.v1." + device.uuidString.lowercased()
    }
    func savedVideoSettings(device: UUID) -> GlassesVideoSettings {
        guard let data = UserDefaults.standard.data(forKey: Self.videoSettingsKey(device)),
              let saved = try? JSONDecoder().decode(GlassesVideoSettings.self, from: data), saved.selectable else { return GlassesVideoSettings() }
        return saved
    }
    @discardableResult func saveVideoDuration(_ seconds: Int, device: UUID) -> GlassesVideoSettings? {
        let next = GlassesVideoSettings(seconds: seconds, fps: savedVideoSettings(device: device).fps)
        guard next.selectable, let data = try? JSONEncoder().encode(next) else { return nil }
        UserDefaults.standard.set(data, forKey: Self.videoSettingsKey(device))
        objectWillChange.send()
        // #417: 안경 버튼으로 시작한 녹화도 고른 시간에 멈추도록 안경에도 바로 써 둔다.
        if !demoEnabled, live.phase == .connected, live.selected?.id == device {
            videoDurationWrittenDevice = vendorDriver.writeVideoDuration(next, device: device) ? device : nil
        }
        return next
    }
    /// #417: 연결마다 한 번, 안경이 정보 요청에 답한 뒤(명령을 받을 준비가 된 뒤) 저장된 녹화 시간을 안경에 써 둔다.
    private var videoDurationWrittenDevice: UUID?
    private func writeSavedVideoDurationIfNeeded() {
        guard !demoEnabled, live.phase == .connected, live.information != nil, let device = live.selected?.id else {
            if live.phase != .connected { videoDurationWrittenDevice = nil }
            return
        }
        guard videoDurationWrittenDevice != device else { return }
        if vendorDriver.writeVideoDuration(savedVideoSettings(device: device), device: device) { videoDurationWrittenDevice = device }
    }
    func setCameraPrivacyLocked(_ value: Bool) {
        cameraPrivacyLocked = value; vendorDriver.setCameraPrivacyLocked(value)
    }
    func glassesControlSnapshot() -> GlassesControlSnapshot {
        guard !demoEnabled, live.phase == .connected else { return .init(target: nil) }
        return vendorDriver.controlSnapshot()
    }
    /// `allowBackground` is for Claude requests made while the user is in the Claude app. The AI frame comes over
    /// Bluetooth, which keeps working in the background; the camera privacy lock still applies.
    func visualPhoto(target: GlassesControlTarget, allowBackground: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        guard allowBackground || UIApplication.shared.applicationState == .active, !demoEnabled else { throw GlassesVisualPhotoFailure.unavailable }
        guard !cameraPrivacyLocked else { throw GlassesVisualPhotoFailure.privacyLocked }
        guard glassesControlSnapshot().target == target else { throw GlassesVisualPhotoFailure.disconnected }
        let data = try await vendorDriver.visualPhoto(target: target)
return data
    }
    func observeCameraPhotos(receive: @escaping @MainActor @Sendable (GlassesCameraEvent) -> Void) -> UUID? {
        guard photoAccessAllowed, !demoEnabled, !cameraPrivacyLocked,
              let target = glassesControlSnapshot().target else { return nil }
return vendorDriver.observeVisualPhotos(target: target) { [weak self] event in
    receive(event)
}
    }
    func stopObservingCameraPhotos(_ id: UUID) { vendorDriver.stopObservingVisualPhotos(id) }
func receivePhysicalPhoto(expectedCount: UInt32, window: Int = 1, onProgress: @escaping @Sendable (Int) -> Void) async throws -> [Data] {
    // 일시적인 연결 실패는 최대 3번까지 다시 시도한다 (#365). 사용자의 거부·설정 오류·재연결 필요는 바로 알린다.
    var attempt = 0
    while true {
        attempt += 1
        do { return try await receivePhysicalPhotoOnce(expectedCount: expectedCount, window: window, onProgress: onProgress) }
        catch {
            guard attempt < 3, !Task.isCancelled, Self.retryablePhotoFailure(error) else { throw error }
#if DEBUG
            NSLog("[TanosiBLE] physical photo attempt %d failed, retrying: %@", attempt, String(describing: error))
#endif
            try await Task.sleep(for: .milliseconds(attempt == 1 ? 1500 : 3000))
        }
    }
}
private static func retryablePhotoFailure(_ error: Error) -> Bool {
    if let failure = error as? GlassesFileLinkFailure { return [.busy, .timeout, .interrupted].contains(failure) }
    if let failure = error as? GlassesHotspotFailure { return [.busy, .timeout, .lost].contains(failure) }
    if let failure = error as? GlassesTransferFailure { return [.network, .incomplete, .closed].contains(failure) }
    return false
}
private func receivePhysicalPhotoOnce(expectedCount: UInt32, window: Int, onProgress: @escaping @Sendable (Int) -> Void) async throws -> [Data] {
    guard photoAccessAllowed, !cameraPrivacyLocked,
          let target = glassesControlSnapshot().target else { throw GlassesVisualPhotoFailure.disconnected }
    // The saved listing survives relaunches and failed transfers, so a new photo is always
    // compared with what was already on the glasses instead of guessing "the last JPEG".
    let baseline = physicalPhotoBaseline?.target == target ? physicalPhotoBaseline?.index : Self.savedPhotoBaseline(device: target.device)
    let received = Self.receivedPhysicalPhotos(device: target.device)
    let link = makeMediaConnection()
#if DEBUG
	    let started = ContinuousClock.now
#endif
    do {
        let http = try await link.open(device: target.device)
onProgress(20)
#if DEBUG
	        let connected = ContinuousClock.now
#endif
        var index = try await http.index()
        var name = index.physicalPhoto(baseline: baseline, expectedCount: expectedCount, received: received, window: window)
        // Without the glasses' photo count (expectedCount 0) a new name alone does not prove it
        // is this shot; wait until the listing stays unchanged for about a second first.
        var stableReads = 0
        for _ in 0..<40 where name == nil || (expectedCount == 0 && stableReads < 4) {
            try await Task.sleep(for: .milliseconds(250))
            let next = try await http.index()
            if name != nil, next == index { stableReads += 1; continue }
            index = next
            name = index.physicalPhoto(baseline: baseline, expectedCount: expectedCount, received: received, window: window)
            stableReads = 0
        }
        guard name != nil else { throw GlassesTransferFailure.incomplete }
        // 미뤄 둔 사진 여러 장을 같은 Wi-Fi 연결 한 번으로 찍은 순서대로 받는다 (#365).
        let names = index.physicalPhotos(baseline: baseline, expectedCount: expectedCount, received: received, window: window)
        guard !names.isEmpty else { throw GlassesTransferFailure.incomplete }
onProgress(30)
#if DEBUG
	        let indexed = ContinuousClock.now
#endif
        // 연결을 다시 열지 않고 같은 Wi-Fi 연결에서 사진만 다시 받는다 (#365).
        var photos: [Data] = []
        let total = names.count
        for (position, name) in names.enumerated() {
        var data = Data()
        do {
        for download in 1...3 {
            do {
                data = try await http.photo(name: name) { progress in
                    if let percent = progress.percent { onProgress(30 + min(60, (position * 100 + percent) * 60 / (total * 100))) }
                }
                break
            } catch let failure as GlassesTransferFailure where download < 3 && (failure == .network || failure == .incomplete) {
#if DEBUG
                NSLog("[TanosiBLE] physical photo download %d failed, retrying: %@", download, String(describing: failure))
#endif
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        } catch {
            // 이미 받은 사진이 있으면 버리지 않는다 (#365). 받은 사진만 저장·확정하고, 실패한 사진부터는
            // 안경에 새 사진으로 남겨 다음 알림 탭에서 받는다. 다시 시도해도 앞 사진을 또 받지 않는다.
            guard !photos.isEmpty, !(error is CancellationError) else { throw error }
#if DEBUG
            NSLog("[TanosiBLE] physical photo batch stopped after %ld of %ld: %@", photos.count, total, String(describing: error))
#endif
            break
        }
        photos.append(data)
        }
        let receivedNames = Array(names.prefix(photos.count))
        physicalPhotoMissed = names.count - receivedNames.count
onProgress(96)
        try Task.checkCancellation()
#if DEBUG
	        func milliseconds(_ duration: Duration) -> Int64 {
	            let parts = duration.components
	            return parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
	        }
	        NSLog("[TanosiBLE] physical photo timing file=%lldms index=%lldms image=%lldms bytes=%d",
	              milliseconds(started.duration(to: connected)),
	              milliseconds(connected.duration(to: indexed)),
	              milliseconds(indexed.duration(to: ContinuousClock.now)),
	              photos.reduce(0) { $0 + $1.count })
#endif
        pendingPhysicalPhoto = (UUID(), target, index, receivedNames, expectedCount)
        // Show the received photo while FILE mode retires in the background.
        Task { _ = await link.close() }
        return photos
    } catch {
        let closed = await link.close()
        if !closed { throw GlassesFileLinkFailure.reconnectRequired }
        throw error
    }
}
    /// Taken right after `receivePhysicalPhoto` returns; call the result once that photo is
    /// stored. It commits only that receipt: if another photo was received meanwhile, it does nothing.
    func physicalPhotoCommit() -> @MainActor () -> Void {
        guard let token = pendingPhysicalPhoto?.token else { return {} }
        return { [weak self] in
            guard let self, let pending = self.pendingPhysicalPhoto, pending.token == token else { return }
            self.pendingPhysicalPhoto = nil
            // 이전 기준 목록에 방금 받은 사진만 더한다 (#365). 전체 목록으로 바꾸면 백그라운드에서 여러 장 찍어
            // 아직 받지 않은 사진까지 "이미 본 사진"이 되어, 알림을 눌러도 마지막 한 장만 가져오게 된다.
            let prior = self.physicalPhotoBaseline?.target == pending.target
                ? self.physicalPhotoBaseline?.index : Self.savedPhotoBaseline(device: pending.target.device)
            // 기준 목록이 없으면(이 안경에서 처음) 받은 사진까지의 목록만 기준으로 삼아, 뒤에 찍힌 사진은 새 사진으로 남긴다.
            let lastName = pending.names.last ?? ""
            // 기준 목록은 안경의 현재 목록 안에서만 만든다 (#365). 지워진 사진 이름이 끝없이 쌓여 4096행 한도를 넘으면
            // 목록 전체로 대체되어, 아직 받지 않은 사진까지 "이미 본 사진"이 되는 것을 막는다.
            let current = pending.index.names
            let names: [String]
            if let prior {
                let known = Set(prior.names).union(pending.names)
                names = current.filter { known.contains($0) }
            } else {
                names = Array(current.prefix(through: current.firstIndex(of: lastName) ?? current.count - 1))
            }
            let fallback = prior ?? pending.index
            let merged = (try? GlassesMediaIndex(data: Data(names.joined(separator: "\n").utf8))) ?? fallback
            self.physicalPhotoBaseline = (pending.target, merged)
            Self.savePhotoBaseline(merged, received: pending.names, device: pending.target.device)
            // 보관함에서 다 가져온 뒤 새로 찍은 사진을 이번에 모두 받았으면, 안경의 지금 장수까지 앱에 다 있다고 기록한다 (#394).
            // 그러면 보관함 가져오기가 Wi-Fi를 켜지 않고 바로 "새로 가져올 것이 없다"고 알릴 수 있다.
            let device = pending.target.device
            if pending.expectedCount > 0, let synced = self.glassesSyncedCount(device: device),
               synced.photos + UInt32(pending.names.count) == pending.expectedCount {
                self.saveGlassesSyncedCount(device: device, count: (pending.expectedCount, synced.videos))
            }
        }
    }
    private static func baselineKey(_ device: UUID) -> String { "tanoci.glasses-photo-baseline.v1." + device.uuidString.lowercased() }
    private static func receivedKey(_ device: UUID) -> String { "tanoci.glasses-photo-received.v1." + device.uuidString.lowercased() }
    private static func savedPhotoBaseline(device: UUID) -> GlassesMediaIndex? {
        UserDefaults.standard.data(forKey: baselineKey(device)).flatMap { try? GlassesMediaIndex(data: $0) }
    }
    private static func receivedPhysicalPhotos(device: UUID) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: receivedKey(device)) ?? [])
    }
    private static func savePhotoBaseline(_ index: GlassesMediaIndex, received names: [String], device: UUID) {
        UserDefaults.standard.set(Data(index.names.joined(separator: "\n").utf8), forKey: baselineKey(device))
        var received = UserDefaults.standard.stringArray(forKey: receivedKey(device)) ?? []
        received.removeAll { names.contains($0) }
        received.append(contentsOf: names)
        UserDefaults.standard.set(Array(received.suffix(500)), forKey: receivedKey(device))
    }
    /// 보관함 가져오기로 안경의 사진·영상을 모두 받았다 (#394). 지금 안경 목록 전체를 기준으로 삼아,
    /// 알림을 누르거나 앱에 돌아왔을 때 같은 사진을 다시 받지 않게 한다.
    func markGlassesMediaImported(device: UUID, index: GlassesMediaIndex) {
        if let target = physicalPhotoBaseline?.target, target.device == device { physicalPhotoBaseline = (target, index) }
        Self.savePhotoBaseline(index, received: [], device: device)
    }
    /// 안경 버튼 촬영·알림으로 이미 받은 안경 사진 이름 (#394). 보관함 가져오기가 같은 사진을 다시 받지 않게 한다.
    func receivedGlassesPhotoNames(device: UUID) -> Set<String> { Self.receivedPhysicalPhotos(device: device) }
    private static func syncedCountKey(_ device: UUID) -> String { "tanoci.glasses-media-synced.v1." + device.uuidString.lowercased() }
    /// 안경의 사진·영상이 모두 앱에 있던 때의 안경 장수 (#394). 블루투스로 읽은 장수가 같으면 새 파일이 없다.
    /// 안경은 앱에서 파일을 지우지 않으므로, 장수가 같으면 그 사이 새로 찍은 것이 없다.
    func glassesSyncedCount(device: UUID) -> (photos: UInt32, videos: UInt32)? {
        guard let values = UserDefaults.standard.array(forKey: Self.syncedCountKey(device)) as? [Int], values.count == 2,
              values.allSatisfy({ $0 >= 0 }) else { return nil }
        return (UInt32(values[0]), UInt32(values[1]))
    }
    func saveGlassesSyncedCount(device: UUID, count: (photos: UInt32, videos: UInt32)) {
        UserDefaults.standard.set([Int(count.photos), Int(count.videos)], forKey: Self.syncedCountKey(device))
    }
    // MARK: 안경 버튼 되돌리기 (#419)
    enum GlassesMediaPending: Equatable { case nothing, found(photos: UInt32, videos: UInt32), unknown }
    /// 초기화 전에 안경에 가져오지 않은 사진·영상이 있는지 본다. 갤러리 "새로 가져올 사진·영상이 없어요"(#394)와
    /// 같은 기준: 안경 개수가 0이거나 마지막으로 다 가져왔을 때 저장한 개수와 같으면 남은 것이 없다.
    func glassesMediaPendingImport() async -> GlassesMediaPending {
        guard !demoEnabled, live.phase == .connected, let device = live.selected?.id,
              let count = await vendorDriver.glassesMediaFileCount(device: device) else { return .unknown }
        if count.photos == 0 && count.videos == 0 { return .nothing }
        if let synced = glassesSyncedCount(device: device), synced.photos == count.photos, synced.videos == count.videos { return .nothing }
        return .found(photos: count.photos, videos: count.videos)
    }
    /// [먼저 가져오기]: 갤러리를 열고 전체 가져오기를 시작한다. 연결 화면은 AppModel만 받으므로 TanosiApp이 연결한다.
    var onImportGlassesMedia: (@MainActor () -> Void)?
    func restoreGlassesButton() -> VendorGlassesDriver.ButtonRestoreResult {
        guard !demoEnabled, live.phase == .connected, let device = live.selected?.id else { return .notConnected }
        return vendorDriver.restoreButtonDefaults(device: device)
    }
    func controlGlasses(target: GlassesControlTarget, action: GlassesControlAction, orientation: CameraOrientation = .landscapeRight, allowBackground: Bool = false) async throws -> GlassesControlDispatch {
        try Task.checkCancellation()
        guard allowBackground || UIApplication.shared.applicationState == .active, !demoEnabled else { return .unavailable }
        guard glassesControlSnapshot().target == target else { return .disconnected }
        guard action == .stopRecording || !cameraPrivacyLocked else { return .privacyLocked }
        var settings = GlassesVideoSettings()
        let settingsKey = "tanoci.glasses-video-settings.v1." + target.device.uuidString.lowercased()
        if action == .startRecording, let saved = UserDefaults.standard.data(forKey: settingsKey) {
            if let decoded = try? JSONDecoder().decode(GlassesVideoSettings.self, from: saved), decoded.selectable {
                settings = decoded
            } else {
                UserDefaults.standard.removeObject(forKey: settingsKey)
            }
        }
        return try await vendorDriver.storedControl(target: target, action: action, settings: settings, orientation: orientation)
    }
    func setGlassesVideoOrientation(_ orientation: CameraOrientation) {
        vendorDriver.setVideoOrientation(orientation)
    }
    func makeTranslationCapture() -> GlassesTranslationCapture {
        // Translation already owns the exclusive glasses-media lease and the
        // driver rejects a second capture owner. Do not wait for an idle-stop
        // ACK some firmware never sends; verify the DNS start and first PCM instead.
        // A start that gets no response is sent again in place (stop, quiet, start)
        // up to twice, so the AI connections are not rebuilt for it.
        GlassesTranslationCapture(port: vendorDriver,
                                  requiresBaselineStop: vendorDriver.requiresCaptureResynchronization,
                                  startRetryLimit: 2)
    }
    func makeConversationGlassesInput() -> MainConversationGlassesInput {
        MainConversationGlassesInput(activities:mediaActivities,currentTarget:{ [weak self] in
            guard let self, !demoEnabled, live.phase == .connected else { return nil }
            return live.selected?.id
        },makeCapture:{ [vendorDriver] in GlassesTranslationCapture(port:vendorDriver,
            requiresBaselineStop:vendorDriver.requiresCaptureResynchronization) })
    }
    var canResumeConversationCapture: Bool { vendorDriver.conversationCaptureAvailable }
    func awaitPhysicalDialogueExit() async -> Bool { await vendorDriver.awaitPhysicalDialogueExit() }
    /// #409: a video or photo import whose file-mode exit was never confirmed blocks the glasses microphone
    /// until the glasses reconnect. Only the next import cleared it, so interpretation opened after a video
    /// failed four times as "interrupted". Check the glasses left file mode and clear the block first.
    func retirePreviousGlassesFileLink() async { _ = await vendorDriver.retirePreviousFileLink() }
    var conversationInputLink: MainConversationInputLink {
        guard !demoEnabled else { return .phone }
        if live.phase == .connected, let id = live.selected?.id { return .glasses(id) }
        return .phone
    }
    /// #393: 블루투스가 잠깐 재연결 중("연결 확인 중")이 되기만 해도 대화가 바로 끝나고 오류 창이 떴다.
    /// 직전까지 연결돼 있던 같은 안경이 이 시간 안에 돌아오면 진행 중인 대화를 그대로 이어 간다.
    static let glassesReconnectGrace: TimeInterval = 8
    private var heldGlassesID: UUID?
    private(set) var glassesUncertainSince: TimeInterval?
    /// 직전까지 연결돼 있던 안경이 지금 유예 시간 안의 "연결 확인 중"이다.
    var glassesReconnectPending: Bool {
        guard !demoEnabled, live.phase == .uncertain, let id = heldGlassesID, live.selected?.id == id,
              let since = glassesUncertainSince else { return false }
        return ProcessInfo.processInfo.systemUptime - since < Self.glassesReconnectGrace
    }
    /// 이미 안경으로 시작한 대화가 아직 유효한지 볼 때만 쓴다. 새 대화 시작은 `conversationInputLink`를 쓴다.
    var conversationInputLinkHeld: MainConversationInputLink {
        if glassesReconnectPending, let id = heldGlassesID { return .glasses(id) }
        return conversationInputLink
    }
    private func trackGlassesReconnect(_ next: LiveGlassesSnapshot) {
        if next.phase == .connected {
            heldGlassesID = next.selected?.id; glassesUncertainSince = nil
        } else if next.phase == .uncertain, let id = heldGlassesID, next.selected?.id == id {
            if glassesUncertainSince == nil { glassesUncertainSince = ProcessInfo.processInfo.systemUptime }
        } else {
            heldGlassesID = nil; glassesUncertainSince = nil
        }
    }
    func makeMediaConnection() -> GlassesMediaConnection { GlassesMediaConnection(port: vendorDriver, activities: mediaActivities) }
    func makeTimeMachineConnection() -> GlassesLiveConnection {
        let driver = vendorDriver
        driver.allowsVideoRecordingDuringLive = true
        // 안경 준비 4초 + Wi-Fi 1초 = 5초 뒤 연결 요청(제조사 예제 시간). 전에는 8초, 백그라운드 14초였다 (#392).
        let connection = GlassesLiveConnection(port: driver, activities: mediaActivities, feature: .timeMachine,
                                               hotspotDelayNanoseconds: 4_000_000_000, quickWiFi: true)
        connection.onClosed = { [weak driver] in driver?.allowsVideoRecordingDuringLive = false }
        return connection
    }
    func makeProtectedLiveSource(mode: BroadcastPrivacy,
        receive: @escaping @MainActor (GlassesProtectedLiveSource.Event) -> Void) -> GlassesProtectedLiveSource {
        GlassesProtectedLiveSource(port: vendorDriver, activities: mediaActivities, mode: mode, receive: receive)
    }

    func connect() {
        guard demoEnabled, connection.control != .connecting, connection.control != .connected else { return }
        manager.connect()
        connectionTask?.cancel()
        connectionTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 600_000_000)
                guard let self else { return }
                self.glasses.emit(.controlReady)
                try await Task.sleep(nanoseconds: 400_000_000)
                self.glasses.emit(.audioReady)
                // Media remains disconnected: BLE/audio is not a file-transfer receipt.
            } catch { return }
        }
    }

    func disconnect() {
        stopConversation()
        connectionTask?.cancel(); connectionTask = nil
        manager.disconnect()
    }

    func startConversation() {
        guard demoEnabled, connection.audio == .connected,
              conversation == .idle || conversation == .failed else { return }
        message = "대화를 준비 중입니다."
        session.start()
        conversationTask?.cancel()
        conversationTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 800_000_000)
                guard let self else { return }
                self.realtime.emit(.sessionUpdated)
                self.realtime.emit(.inputReady)
                self.realtime.emit(.outputReady)
            } catch { return }
        }
    }

    func stopConversation() {
        conversationTask?.cancel(); conversationTask = nil
        session.stop()
        message = demoEnabled ? "시뮬레이션을 중지했어요." : "안경 연결을 준비하고 있어요."
    }

    /// 안경이 연결된 동안은 백그라운드에서도 연결을 유지해, 물리 버튼 클릭이 앱을 깨우게 한다 (#365).
    var holdsGlassesForPhysicalButton: Bool { !demoEnabled && live.phase == .connected }
    /// 백그라운드 사진 감시 중에는 화면이 꺼져 있어도 셔터 감지와 사진 전송을 허용한다 (#365).
    var allowsBackgroundPhotoImport = false
    private var photoAccessAllowed: Bool { UIApplication.shared.applicationState == .active || allowsBackgroundPhotoImport }
    func stopAll() { disconnect(); suspendGlasses() }
}

/// 사진 개수 확인 허용 여부를 정할 때 호출어 대기 상태를 읽는 통로 (#365).
@MainActor final class WakeListeningProbe { var read: (@MainActor () -> Bool)? }
