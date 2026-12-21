import Foundation
import TanosiCore

/// 안경 왼쪽 버튼과 함께 들어오는 신호의 종류 (#366 리뷰). 어떤 신호로 대화·대기모드를 끝낼지 나눠 본다.
enum PhysicalButtonSignal: Sendable, Equatable {
    /// 버튼 이벤트, 시리(HFP)로 넘어간 누름: 사용자가 누른 것이 확실하다.
    case button
    /// 펌웨어 AI가 켜짐(상태 0→1, AI 의도). `settled`: 그 전에 펌웨어 AI가 충분히 꺼져 있었고
    /// 앱이 방금 펌웨어 AI를 끄라고 보내지 않았다. 아니면 끄는 중에 상태가 흔들린 것일 수 있다.
    case firmwareAI(settled: Bool)
    /// 펌웨어 AI 대화 채널의 음성 데이터. 펌웨어 AI만 보낸다.
    case firmwareAudio
    /// 앱 명령과 무관한 오디오 시작. 버튼을 누르면 펌웨어 AI가 켜지면서 가장 먼저 온다 (#366).
    case firmwareAudioStart
    /// 오디오 시작인데 앱이 3초 안에 안경 마이크 명령을 보냈다. 앱 자신의 마이크 사용에서 온 것으로 본다.
    case captureStart
}

#if TANOSI_VENDOR_SDK && !targetEnvironment(simulator)
import CoreBluetooth
import CRPSmartGlasses

/// 파일 개수 응답과 시간 초과 중 먼저 온 쪽만 결과를 돌려주게 한다 (#394).
@MainActor private final class FileCountGate { var done = false }

private final class StoredMediaCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// One retained delegate for the singleton SDK. Never calls remove/reset/OTA.
/// UI and policy run on MainActor; delegate callbacks copy scalar values before
/// hopping to MainActor. PCM and explicitly owned AI photos use bounded relays.
@MainActor final class VendorGlassesDriver: NSObject, LiveGlassesDriver, GlassesCapturePort, GlassesMediaSettingsPort, GlassesFileLinkPort, GlassesLiveLinkPort, GlassesVisualPhotoPort, GlassesVoiceWakePort {
    var allowsVideoRecordingDuringLive = false
    var onPhysicalConversationStart: (@MainActor () -> Bool)?
    /// 대화가 진행 중인지 (#366). 대화 중에만 앱 마이크 시작 신호를 무시한다. 대기모드는 예전 처리를 그대로 쓴다.
    var isPhysicalConversationRunning: (@MainActor () -> Bool)?
    /// 대화 중이거나 대기모드일 때 왼쪽 버튼을 누르면 대화를 끝낸다 (#366). 끝냈으면 true.
    var onPhysicalConversationStop: (@MainActor (PhysicalButtonSignal) -> Bool)?
    /// 오른쪽 버튼 1번(사진)·2번(동영상) 클릭. 앱이 백그라운드일 때 알림으로 이어 주는 용도다 (#365).
    var onPhysicalCameraButton: (@MainActor (_ video: Bool) -> Void)?
    var available: Bool { true }
    private var sdk: CRPSmartGlassesSDK { CRPSmartGlassesSDK.sharedInstance }
#if DEBUG
    private func bluetoothLog(_ message: String) { NSLog("[TanosiBLE] %@", message) }
#else
    private func bluetoothLog(_ message: String) {}
#endif
    private var proxy: VendorDelegateProxy?
    private var receiver: (@MainActor (LiveGlassesEvent) -> Void)?
    private var discoveries: [UUID: CRPDiscovery] = [:]
    private var pendingReconnect: CRPDiscovery?
    private var active = false
    private var lifetime = UUID()
    private var reconnectAttemptedForLifetime: UUID?
    private var scanTicket: UUID?
    private var sdkScanStartedTicket: UUID?
    private var readTicket: UUID?
    private var bluetooth: BluetoothAvailability = .unknown
    private var sdkBluetoothReady = false
    private var readyPeripheral: UUID?
    private var monitor: CBCentralManager?
    private let powerObserver = BluetoothPowerObserver()
    private var pcmRelay = VendorPCMRelay()
    private var audioScratch: VendorAudioScratch?
    private var scratchMonitor: Task<Void, Never>?
    private var captureRelay = VendorCaptureRelay()
    private var captureOwner: UUID?
    private var captureDevice: UUID?
    private var captureLinkEpoch: UUID?
    private var linkEpoch = UUID()
    private var blockedCaptureDevice: UUID?
    private var captureReceiver: (@MainActor (GlassesCaptureEvent) -> Void)?
    private var lastPhysicalDialogueStart: ContinuousClock.Instant?
    private var physicalDialogueStatus = false
    /// 펌웨어 AI 상태가 꺼진(0) 시각, 앱이 마지막으로 펌웨어 AI를 끄라고 보낸 시각 (#366 리뷰).
    private var physicalDialogueOffSince: ContinuousClock.Instant?
    private var lastFirmwareExitRequest: ContinuousClock.Instant?
    /// 마지막 펌웨어 AI 켜짐(0→1)의 시각과 그때의 판정. 같은 누름에서 뒤따르는 AI 의도 신호가 같은 판정을 쓴다.
    private var lastFirmwareAIStart: (at: ContinuousClock.Instant, settled: Bool)?
    /// 앱이 마지막으로 안경 마이크 명령(`setAudioCtrl`)을 보낸 시각. 그 응답으로 오는 오디오 시작을 버튼으로 보지 않는다.
    private var lastAppCaptureCommand: ContinuousClock.Instant?
    private var physicalExitPending = false
    private var physicalExitConfirmed = false
    private let scratchDocuments: URL?
    init(scratchDocuments: URL? = nil) { self.scratchDocuments = scratchDocuments; super.init() }

    private var controlConnectionEpoch = UUID()
    private struct WakeRead {
        let id: UUID, target: GlassesControlTarget, link: UUID, lifetime: UUID
        let complete: @MainActor (Result<Bool, GlassesVoiceWakeFailure>) -> Void
    }
    private var wakeRead: WakeRead?
    private var blockedWakeLink: UUID?
    private var wakeReadback: (GlassesControlTarget, ContinuousClock.Instant)?
    func isVoiceWakeTargetCurrent(_ target: GlassesControlTarget) -> Bool { controlSnapshot().target == target }
    func readVoiceWake(target: GlassesControlTarget, request: UUID,
        complete: @escaping @MainActor (Result<Bool, GlassesVoiceWakeFailure>) -> Void) throws {
        guard isVoiceWakeTargetCurrent(target) else { throw GlassesVoiceWakeFailure.disconnected }
        guard blockedWakeLink != linkEpoch else { throw GlassesVoiceWakeFailure.reconnectRequired }
        guard wakeRead == nil else { throw GlassesVoiceWakeFailure.busy }
        let pending = WakeRead(id: request, target: target, link: linkEpoch, lifetime: lifetime, complete: complete)
        wakeRead = pending; wakeReadback = nil
        sdk.readVoiceWakeupState { [weak self] state in
            let raw = state.type.rawValue
            Task { @MainActor in
                guard let self, let current = self.wakeRead, current.id == request,
                      current.target == target, current.link == self.linkEpoch,
                      current.lifetime == self.lifetime, self.isVoiceWakeTargetCurrent(target) else { return }
                self.wakeRead = nil
                guard raw == 0 || raw == 1 else { complete(.failure(.read)); return }
                self.wakeReadback = (target, ContinuousClock.now)
                complete(.success(raw == 0))
            }
        }
    }
    func writeVoiceWake(target: GlassesControlTarget, enabled: Bool) throws {
        guard isVoiceWakeTargetCurrent(target) else { throw GlassesVoiceWakeFailure.disconnected }
        guard blockedWakeLink != linkEpoch else { throw GlassesVoiceWakeFailure.reconnectRequired }
        guard wakeRead == nil else { throw GlassesVoiceWakeFailure.busy }
        guard let (observedTarget, time) = wakeReadback, observedTarget == target,
              time.duration(to: ContinuousClock.now) < .seconds(8) else { throw GlassesVoiceWakeFailure.read }
        // Optional firmware control is never sent before a valid capability read.
        sdk.setVoiceWakeup(state: CRPVoiceWakeUp(type: enabled ? .TypeOn : .TypeOff))
    }
    func cancelVoiceWake(request: UUID) {
        guard let pending = wakeRead, pending.id == request else { return }
        blockedWakeLink = pending.link; wakeRead = nil; wakeReadback = nil
    }
    private var cameraPrivacyLocked = false
    private var storedRequest: StoredRequest?
    private var storedPoll: Task<Void, Never>?
    private var blockedStoredLink: UUID?
    private var recordingSample: (GlassesControlTarget, Bool, ContinuousClock.Instant)?
    private var videoOrientation: CameraOrientation = .landscapeRight
    private var videoOrientationAppliedDevice: UUID?
    private var batterySample: (GlassesControlTarget, Int, ContinuousClock.Instant)?
    private let visualRelay = VendorVisualPhotoRelay()
    private var visualRequest: VisualRequest?, visualPoll: Task<Void,Never>?, blockedVisualLink: UUID?, staleVisualTakePictureLink: UUID?
    private var cameraObserverPoll: Task<Void, Never>?
    var cameraPhotoPollingAllowed: @MainActor () -> Bool = { true }
    private var cameraPhotoObserver: (id: UUID, target: GlassesControlTarget, receive: @MainActor @Sendable (GlassesCameraEvent) -> Void)?
private var cameraObserverResume: (target: GlassesControlTarget, receive: @MainActor @Sendable (GlassesCameraEvent) -> Void)?
private var cameraPhotoCountEdge = CameraPhotoCountEdge()
private var cameraPhotoCountTarget: GlassesControlTarget?
private var cameraTakingPhoto = false
    /// 셔터 상태를 본 뒤 사진 개수 증가로 이미 촬영을 알렸는지 (#365). 알렸으면 5초 뒤 보조 알림을 다시 보내지 않는다.
    /// (같은 사진이 두 번 세져 3장을 찍었는데 5장으로 표시되고, 장수 0인 알림이 실제 장수를 덮어썼다.)
    private var photoCountSeenSinceShutter = false
private var cameraCountRequest: (id: UUID, started: ContinuousClock.Instant)?
    private struct VisualRequest {
        let id: UUID, target: GlassesControlTarget, link: UUID, lifetime: UUID
        let started: ContinuousClock.Instant, cancellation: StoredMediaCancellation
        var policy = GlassesVisualPhotoPolicy()
        var receivedImage = false
        var complete: (@MainActor (Result<Data,Error>) -> Void)?
        func seconds(_ time: ContinuousClock.Instant) -> TimeInterval {
            let parts = started.duration(to:time).components
            return Double(parts.seconds)+Double(parts.attoseconds)/1e18
        }
    }
    func visualPhoto(target: GlassesControlTarget) async throws -> Data {
        try Task.checkCancellation()
        guard controlSnapshot().target == target else { throw GlassesVisualPhotoFailure.disconnected }
        guard !cameraPrivacyLocked else { throw GlassesVisualPhotoFailure.privacyLocked }
        guard blockedVisualLink != linkEpoch else { throw GlassesVisualPhotoFailure.reconnectRequired }
        // A missing audio-stop callback blocks another audio capture. Photo's
        // status check below independently confirms the device is idle first.
        guard visualRequest == nil, storedRequest == nil, blockedStoredLink != linkEpoch,
              fileRequest == nil, liveRequest == nil, mediaRequest == nil, captureOwner == nil,
              blockedFileLink != linkEpoch, blockedLiveLink != linkEpoch,
              blockedMediaLink != linkEpoch else { throw GlassesVisualPhotoFailure.busy }
        let id = UUID(), cancellation = StoredMediaCancellation(), relay = visualRelay
        return try await withTaskCancellationHandler {
            let image: Data = try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, !cancellation.isCancelled else { continuation.resume(throwing:CancellationError()); return }
                visualRequest = VisualRequest(id:id,target:target,link:linkEpoch,lifetime:lifetime,started:ContinuousClock.now,cancellation:cancellation,
                    complete:{ continuation.resume(with:$0) })
                visualPoll = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds:250_000_000) } catch { return }
                        guard let self, let request = visualRequest, request.id == id else { return }
                        guard controlSnapshot().target == request.target, request.link == linkEpoch, request.lifetime == lifetime else {
                            interruptVisualPhoto(.disconnected); return
                        }
                        updateVisual { $0.tick(now:request.seconds(ContinuousClock.now)) }
                    }
                }
                updateVisual { $0.begin() }
            }
            try Task.checkCancellation(); return image
        } onCancel: {
            cancellation.cancel(); relay.disarm(owner:id)
            Task { @MainActor [weak self] in
                guard let self, visualRequest?.id == id, visualRequest?.complete != nil else { return }
                interruptVisualPhoto(.cancelled)
            }
        }
    }
    private func interruptVisualPhoto(_ failure: GlassesVisualPhotoFailure) {
        updateVisual { $0.cancel(failure) }
    }
    private func updateVisual(image: Data? = nil, _ update: (inout GlassesVisualPhotoPolicy) -> [GlassesVisualPhotoPolicy.Effect]) {
        guard var request = visualRequest else { return }
        let effects = request.complete != nil && request.cancellation.isCancelled ? request.policy.cancel() : update(&request.policy)
        visualRequest = request
        for effect in effects {
            guard visualRequest?.id == request.id else { return }
            switch effect {
            case .command(let command):
                if request.complete != nil, request.cancellation.isCancelled { interruptVisualPhoto(.cancelled); return }
                guard controlSnapshot().target == request.target, request.link == linkEpoch, request.lifetime == lifetime else { interruptVisualPhoto(.disconnected); return }
                switch command {
                case .readStatus: sdk.readRunningStatus()
                case .capture:
                    guard !cameraPrivacyLocked else { interruptVisualPhoto(.privacyLocked); return }
                    let photoLifetime = request.lifetime
                    visualRelay.arm(owner:request.id,lifetime:photoLifetime) { [weak self] id,data,count,observed in
                        self?.visualImage(owner:id,data:data,byteCount:count,observedAt:observed,lifetime:photoLifetime)
                    }
                    guard !request.cancellation.isCancelled else { visualRelay.disarm(owner:request.id); interruptVisualPhoto(.cancelled); return }
                    sdk.setTakePhoto(takePhoto:CRPTakePhoto(mode:.modeAirecognition,param:Data()))
                }
            case .imageAccepted:
                visualRequest?.receivedImage = true
                let complete = visualRequest?.complete; visualRequest?.complete = nil
                if let image { complete?(.success(image)) } else { complete?(.failure(GlassesVisualPhotoFailure.invalidImage)) }
            case .failure(let failure):
                let complete = visualRequest?.complete; visualRequest?.complete = nil
                complete?(.failure(failure == .cancelled ? CancellationError() : failure))
            case .released(let blocked):
                if blocked { blockedVisualLink = request.link }
                else if request.receivedImage, blockedCaptureDevice == request.target.device { blockedCaptureDevice = nil }
                visualRelay.disarm(owner:request.id); visualPoll?.cancel(); visualPoll = nil
                let unfinished = visualRequest?.complete; visualRequest = nil
                unfinished?(.failure(GlassesVisualPhotoFailure.unavailable))
            }
        }
    }
    func observeVisualPhotos(target: GlassesControlTarget, receive: @escaping @MainActor @Sendable (GlassesCameraEvent) -> Void) -> UUID? {
        guard active, !cameraPrivacyLocked, controlSnapshot().target == target else { return nil }
        clearCameraPhotoObserver()
cameraObserverResume = nil
        let id = UUID(), ticket = lifetime
        cameraPhotoObserver = (id, target, receive)
        if cameraPhotoCountTarget != target {
            cameraPhotoCountEdge = CameraPhotoCountEdge()
            cameraPhotoCountTarget = target
            cameraTakingPhoto = false
        }
        bluetoothLog("camera shutter observer armed")
        visualRelay.observe(owner:id,lifetime:ticket) { [weak self] _,data,_,_ in
            guard let self, self.active, self.lifetime == ticket, !self.cameraPrivacyLocked,
                  self.controlSnapshot().target == target, self.cameraPhotoObserver?.id == id else { return }
            self.cameraPhotoObserver = nil; self.cameraObserverPoll?.cancel(); self.cameraObserverPoll = nil
            if let data { receive(.photo(data)) } else { receive(.invalidImage) }
        }
        // shortcut: the SDK has no shutter event; a new stored photo count confirms one finished.
        cameraObserverPoll?.cancel()
        cameraObserverPoll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.active, self.lifetime == ticket,
                      self.cameraPhotoObserver?.id == id, self.controlSnapshot().target == target else { return }
                let now = ContinuousClock.now
                if !self.cameraPhotoPollingAllowed() {
                    self.cameraCountRequest = nil
                } else if let request = self.cameraCountRequest,
                   request.started.duration(to: now) < .seconds(3) {
                    // Wait for the outstanding SDK callback.
                } else {
                    let requestID = UUID()
                    self.cameraCountRequest = (requestID, now)
                    self.sdk.readRunningStatus()
                    // 보관함의 개수 확인과 같은 요청을 함께 쓴다 (#394). 따로 보내면 SDK가 한쪽 응답만 돌려줬다.
                    self.sharedFileCount { [weak self] value in
                        let photos = value.photos
                        do {
                            guard let self, self.active, self.lifetime == ticket,
                                  self.cameraPhotoObserver?.id == id,
                                  self.cameraCountRequest?.id == requestID,
                                  self.cameraPhotoPollingAllowed(),
                                  self.controlSnapshot().target == target else { return }
                            self.cameraCountRequest = nil
                            let added = self.cameraPhotoCountEdge.addedPhotos(photos)
                            if added > 0 {
                                self.photoCountSeenSinceShutter = true
                                self.bluetoothLog("physical photo file count increased by \(added)")
                                // 늘어난 장수만큼 촬영을 알린다. 대화 중 확인을 쉬는 사이 찍은 사진도 모두 가져오게 한다 (#365).
                                for _ in 0..<min(added, 50) {
                                    receive(.shutterPressed)
                                    receive(.shutterFinished(photos))
                                }
                            }
                        }
                    }
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        return id
    }
    func stopObservingVisualPhotos(_ id: UUID) {
        guard cameraPhotoObserver?.id == id else { return }
        clearCameraPhotoObserver()
    }
    private func clearCameraPhotoObserver() {
        cameraPhotoObserver = nil; cameraObserverPoll?.cancel(); cameraObserverPoll = nil
cameraCountRequest = nil
        visualRelay.disarmObserver()
    }
    fileprivate func cameraShutterStatus(takingPhoto: Bool, fileSync: Bool, lifetime ticket: UUID) {
        guard active, ticket == lifetime else { return }
        let wasTakingPhoto = cameraTakingPhoto
        cameraTakingPhoto = takingPhoto
        guard takingPhoto, !wasTakingPhoto, !fileSync, visualRequest == nil,
              let observer = cameraPhotoObserver, cameraPhotoPollingAllowed(),
              controlSnapshot().target == observer.target else { return }
        bluetoothLog("physical shutter status detected")
        photoCountSeenSinceShutter = false
        observer.receive(.shutterPressed)
        Task { [weak self] in
            // Give the file count callback time to confirm the photo before FILE mode starts.
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, self.cameraPhotoObserver?.id == observer.id,
                  self.controlSnapshot().target == observer.target,
                  !self.photoCountSeenSinceShutter else { return }
            observer.receive(.shutterFinished(0))
        }
    }
    private func cameraObserverConnectionLost() {
        guard let observer = cameraPhotoObserver else { return }
cameraObserverResume = (observer.target, observer.receive)
        clearCameraPhotoObserver()
        observer.receive(.connectionLost)
    }
    fileprivate func visualImage(owner: UUID, data: Data?, byteCount: Int, observedAt: ContinuousClock.Instant, lifetime ticket: UUID) {
        guard active, lifetime == ticket, let request = visualRequest, request.id == owner,
              request.link == linkEpoch, controlSnapshot().target == request.target else { return }
        updateVisual(image:data) { $0.image(byteCount:byteCount,observedAt:request.seconds(observedAt),now:request.seconds(ContinuousClock.now)) }
    }
    fileprivate func visualStatus(takingPhoto: Bool, aiVisual: Bool, otherBusy: Bool, observedAt: ContinuousClock.Instant, lifetime ticket: UUID) {
        guard active, lifetime == ticket, let request = visualRequest, request.link == linkEpoch,
              controlSnapshot().target == request.target else { return }
        if !takingPhoto { staleVisualTakePictureLink = nil }
        let settlingImage = request.policy.phase == .settling && request.receivedImage
        // M08E may keep takePicture true after delivering an AI photo; aiVisual still gates an active capture.
        let cameraBusy = aiVisual || (takingPhoto && !settlingImage && staleVisualTakePictureLink != linkEpoch)
        updateVisual { $0.status(cameraBusy:cameraBusy,otherBusy:otherBusy,observedAt:request.seconds(observedAt),now:request.seconds(ContinuousClock.now)) }
        if settlingImage, takingPhoto, !aiVisual, visualRequest == nil, blockedVisualLink != linkEpoch {
            staleVisualTakePictureLink = linkEpoch
        }
    }
    private struct StoredRequest {
        let id: UUID, target: GlassesControlTarget, link: UUID, lifetime: UUID
        let orientation: CameraOrientation
        let started: ContinuousClock.Instant
        let cancellation: StoredMediaCancellation
        var policy: GlassesStoredMediaPolicy
        var complete: (@MainActor (GlassesControlDispatch) -> Void)?
        func seconds(_ time: ContinuousClock.Instant) -> TimeInterval {
            let parts = started.duration(to: time).components
            return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
    }
    func controlSnapshot() -> GlassesControlSnapshot {
        guard let device = readyPeripheral, validDevice(device) else { return .init(target: nil) }
        let target = GlassesControlTarget(device: device, connection: controlConnectionEpoch)
        let now = ContinuousClock.now
        let recording = recordingSample.flatMap { sample -> Bool? in
            sample.0 == target && sample.2 <= now && sample.2.duration(to: now) < .seconds(8) ? sample.1 : nil
        }
        let battery = batterySample.flatMap { sample -> Int? in
            sample.0 == target && sample.2 <= now && sample.2.duration(to: now) < .seconds(60) ? sample.1 : nil
        }
        return .init(target: target, recording: recording, batteryPercent: battery)
    }
    /// 녹화 시간을 안경에 저장한다 (#417). 이 펌웨어는 녹화 시작 명령(`startRecord`)에 실은 시간이 아니라
    /// 안경에 저장된 영상 설정 시간으로 멈춘다(2분 설정 → 예전에 저장된 3분에 멈춤). 안경 버튼으로 시작한 녹화도
    /// 이 저장값을 쓴다. 되읽기(`getVideoConfig`)는 이 펌웨어가 답하지 않아 다른 작업을 막으므로 쓰기만 보낸다(#416).
    enum ButtonRestoreResult { case sent, notConnected, busy }
    /// 안경 버튼 되돌리기 (#419). 왼쪽 버튼이 시리로 가는 펌웨어 설정을 되돌리려고 안경을 공장 초기화한다.
    /// SDK에 버튼 설정만 바꾸는 공개 함수가 없어 `reset()`을 쓴다(#366에서 효과 확인). 사용자가 직접 누를 때만,
    /// 안경이 준비됐고 촬영·녹화·전송·라이브·대화가 없을 때만 보낸다. 초기화 뒤 안경이 끊기고 다시 연결해야 한다.
    func restoreButtonDefaults(device: UUID) -> ButtonRestoreResult {
        guard active, readyPeripheral == device, validDevice(device) else { return .notConnected }
        guard captureOwner == nil, storedRequest == nil, visualRequest == nil, mediaRequest == nil,
              fileRequest == nil, liveRequest == nil, !physicalDialogueStatus,
              isPhysicalConversationRunning?() != true else { return .busy }
        bluetoothLog("glasses factory reset requested (#419 button restore) device=\(device.uuidString.prefix(8))")
        sdk.reset()
        return .sent
    }
    @discardableResult func writeVideoDuration(_ value: GlassesVideoSettings, device: UUID) -> Bool {
        guard active, value.selectable, !cameraPrivacyLocked, readyPeripheral == device, validDevice(device),
              captureOwner == nil, storedRequest == nil, visualRequest == nil, mediaRequest == nil,
              fileRequest == nil, liveRequest == nil else {
            bluetoothLog("video duration write skipped (busy or not ready) seconds=\(value.seconds)")
            return false
        }
        bluetoothLog("video duration write seconds=\(value.seconds) fps=\(value.fps)")
        sdk.setVideoConfig(videoConfig: CRPVideoConfig(fps: UInt32(value.fps), maxDuration: UInt32(value.seconds)))
        return true
    }
    func setCameraPrivacyLocked(_ value: Bool) {
        guard cameraPrivacyLocked != value else { return }; cameraPrivacyLocked = value
        if value { interruptVisualPhoto(.privacyLocked); clearCameraPhotoObserver() }
        guard value, let request = storedRequest else { return }
        if request.policy.action == .startRecording,
           request.policy.phase == .starting || request.policy.phase == .recording,
           validDevice(request.target.device), request.link == linkEpoch {
            // Stop only the recording reserved by this controller. A lock is
            // not permission to stop someone else's FILE/LIVE/audio operation.
            sdk.setVideoRecord(video: CRPVideoRecord(action: .stopRecord, config: CRPVideoConfig(fps: 0, maxDuration: 0)))
        }
        if request.policy.action != .stopRecording { updateStored { $0.cancel() } }
    }
    func setVideoOrientation(_ orientation: CameraOrientation) {
        videoOrientation = orientation
        videoOrientationAppliedDevice = nil
        applyVideoOrientationIfReady()
    }
    private var buttonRouteDiagnosedLink: UUID?
    /// 왼쪽 버튼이 시리로 가는 조건 진단 (#366). 링크마다 한 번 읽기만 한다(안경 설정은 바꾸지 않는다).
    private func logButtonRouteDiagnostics() {
        guard let device = readyPeripheral, validDevice(device), buttonRouteDiagnosedLink != linkEpoch else { return }
        buttonRouteDiagnosedLink = linkEpoch
        sdk.getDeviceLicense { [weak self] info in
            let status = info.license_status, hasKey = !info.license_key.isEmpty, hasAuth = !info.auth_code.isEmpty
            Task { @MainActor in self?.bluetoothLog("DIAG license status=\(status) key=\(hasKey) auth=\(hasAuth)") }
        }
    }
    private func applyVideoOrientationIfReady() {
        logButtonRouteDiagnostics()
        guard let device = readyPeripheral, validDevice(device),
              videoOrientationAppliedDevice != device,
              recordingSample?.1 != true else { return }
        sdk.setCameraConfig(config: CRPVideoDirection(type: videoOrientation == .portrait ? .Vertical : .Horizontal))
        videoOrientationAppliedDevice = device
    }
    func storedControl(target: GlassesControlTarget, action: GlassesControlAction,
                       settings: GlassesVideoSettings, orientation: CameraOrientation) async throws -> GlassesControlDispatch {
        try Task.checkCancellation()
        guard controlSnapshot().target == target else { return .disconnected }
        guard action == .stopRecording || !cameraPrivacyLocked else { return .privacyLocked }
        guard visualRequest == nil, blockedVisualLink != linkEpoch, fileRequest == nil, liveRequest == nil, mediaRequest == nil, captureOwner == nil,
              blockedFileLink != linkEpoch, blockedLiveLink != linkEpoch, blockedMediaLink != linkEpoch else { return .busy }
        // #377: a missing audio-stop callback (some firmware never sends it after a voice conversation) blocks
        // another audio capture, not a still photo: the visual photo path already ignores it. Only recording,
        // which uses the microphone, still waits for it. This refused every "사진 찍어줘" after a conversation.
        if action == .startRecording, blockedCaptureDevice == target.device, captureOwner == nil,
           let stop = CRPAudioAction(rawValue: GlassesCaptureCommand.stop.rawValue) {
            // #409: the last microphone use (interpretation, a conversation) never got its stop answer; some firmware
            // never sends it. That blocked every video until the glasses reconnected. Nobody holds the microphone
            // now, so send the stop once to bring the glasses in line (the same stop interpretation sends first)
            // and go on with the recording.
            NSLog("[Glasses] #409 audio stop resent before video recording; the previous stop was never answered")
            sdk.setAudioCtrl(model: CRPAudioCtrl(action: stop))
            blockedCaptureDevice = nil
            try await Task.sleep(nanoseconds: 300_000_000)
            return try await storedControl(target: target, action: action, settings: settings, orientation: orientation)
        }
        guard action == .photo || blockedCaptureDevice != target.device else { return .busy }
        guard action == .stopRecording || blockedStoredLink != linkEpoch else { return .busy }
        if let previous = storedRequest {
            guard action == .stopRecording, previous.policy.action != .photo else { return .busy }
            // An explicit stop invalidates an unfinished start's callback. A
            // still outstanding SDK configuration callback taints this link.
            if previous.policy.phase == .configuring { blockedStoredLink = linkEpoch }
            storedRequest = nil; storedPoll?.cancel(); storedPoll = nil
            previous.complete?(.outcomeUnknown)
        }
        let id = UUID(), cancellation = StoredMediaCancellation()
        return try await withTaskCancellationHandler(operation: {
            let result = await withCheckedContinuation { continuation in
                if Task.isCancelled || cancellation.isCancelled { continuation.resume(returning: GlassesControlDispatch.unavailable); return }
                storedRequest = StoredRequest(id: id, target: target, link: linkEpoch, lifetime: lifetime, orientation: orientation,
                    started: ContinuousClock.now, cancellation: cancellation, policy: .init(action: action, settings: settings),
                    complete: { continuation.resume(returning: $0) })
                storedPoll = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                        guard let self, let request = self.storedRequest, request.id == id else { return }
                        guard self.controlSnapshot().target == request.target, request.link == self.linkEpoch,
                              request.lifetime == self.lifetime else { self.updateStored { $0.disconnected() }; return }
                        self.updateStored { $0.tick(now: request.seconds(ContinuousClock.now)) }
                    }
                }
                updateStored { $0.begin() }
            }
            try Task.checkCancellation(); return result
        }, onCancel: {
            // Synchronous fence: a previously queued configuration callback
            // must not win the hop back to MainActor and start after cancellation.
            cancellation.cancel()
            Task { @MainActor [weak self] in
            // Once the command result returned, its media reservation continues
            // independently of the cancelled model turn until status retires it.
            guard let self, let request = self.storedRequest, request.id == id, request.complete != nil else { return }
            self.updateStored { $0.cancel() }
        } })
    }
    private func updateStored(_ update: (inout GlassesStoredMediaPolicy) -> [GlassesStoredMediaPolicy.Effect]) {
        guard var request = storedRequest else { return }
        let effects = request.complete != nil && request.cancellation.isCancelled ? request.policy.cancel() : update(&request.policy)
        storedRequest = request
        for effect in effects {
            guard storedRequest?.id == request.id else { return }
            switch effect {
            case .command(let command):
                if request.complete != nil, request.cancellation.isCancelled { updateStored { $0.cancel() }; return }
                guard controlSnapshot().target == request.target, request.link == linkEpoch, request.lifetime == lifetime else {
                    updateStored { $0.disconnected() }; return
                }
                switch command {
                case .readStatus: sdk.readRunningStatus()
                case .configure(let value):
                    guard !cameraPrivacyLocked else { updateStored { $0.cancel() }; return }
                    sdk.setVideoConfig(videoConfig: CRPVideoConfig(fps: UInt32(value.fps), maxDuration: UInt32(value.seconds)))
                    sdk.getVideoConfig { [weak self] config in
                        let value = GlassesVideoSettings(seconds: Int(config.maxDuration), fps: Int(config.fps))
                        let observed = ContinuousClock.now
                        Task { @MainActor in
                            guard let self, let current = self.storedRequest, current.id == request.id,
                                  current.lifetime == self.lifetime, current.link == self.linkEpoch,
                                  self.controlSnapshot().target == current.target else { return }
                            self.updateStored { $0.configuration(value, observedAt: current.seconds(observed), now: current.seconds(ContinuousClock.now)) }
                        }
                    }
                case .photo:
                    guard !cameraPrivacyLocked else { updateStored { $0.cancel() }; return }
                    sdk.setTakePhoto(takePhoto: CRPTakePhoto(mode: .modeNormal, param: Data()))
                case .start(let value):
                    guard !cameraPrivacyLocked else { updateStored { $0.cancel() }; return }
                    sdk.setCameraConfig(config: CRPVideoDirection(type: request.orientation == .portrait ? .Vertical : .Horizontal))
                    // #417: 펌웨어는 안경에 저장된 시간으로 멈춘다. 시작 직전에 저장값도 같이 써서 고른 시간이 적용되게 한다.
                    sdk.setVideoConfig(videoConfig: CRPVideoConfig(fps: UInt32(value.fps), maxDuration: UInt32(value.seconds)))
                    sdk.setVideoRecord(video: CRPVideoRecord(action: .startRecord, config: CRPVideoConfig(fps: UInt32(value.fps), maxDuration: UInt32(value.seconds))))
                case .stop:
                    sdk.setVideoRecord(video: CRPVideoRecord(action: .stopRecord, config: CRPVideoConfig(fps: 0, maxDuration: 0)))
                }
            case .result(let result):
                let complete = storedRequest?.complete; storedRequest?.complete = nil; complete?(result)
            case .released(let blocked):
                if blocked { blockedStoredLink = request.link }
                let unfinished = storedRequest?.complete
                storedRequest = nil; storedPoll?.cancel(); storedPoll = nil
                unfinished?(.outcomeUnknown)
            }
        }
    }
    private func invalidateStoredConnection() {
        if let pending = wakeRead { cancelVoiceWake(request: pending.id); pending.complete(.failure(.disconnected)) }
        wakeReadback = nil
        interruptVisualPhoto(.disconnected)
        updateStored { $0.disconnected() }
        controlConnectionEpoch = UUID(); recordingSample = nil; batterySample = nil
        cameraPhotoCountTarget = nil
        cameraPhotoCountEdge = CameraPhotoCountEdge()
        cameraTakingPhoto = false
    }
    fileprivate func storedStatus(recording: Bool, otherBusy: Bool, observedAt: ContinuousClock.Instant, lifetime ticket: UUID) {
        guard active, lifetime == ticket, let device = readyPeripheral, validDevice(device) else { return }
        let target = GlassesControlTarget(device: device, connection: controlConnectionEpoch)
        if observedAt <= ContinuousClock.now, recordingSample == nil || observedAt >= recordingSample!.2 {
            let previousRecording = recordingSample.flatMap { $0.0 == target ? $0.1 : nil }
            recordingSample = (target, recording, observedAt)
            if !recording { applyVideoOrientationIfReady() }
            if previousRecording != nil, previousRecording != recording,
               let observer = cameraPhotoObserver, observer.target == target {
                observer.receive(.videoRecordingChanged(recording))
            }
        }
        guard let request = storedRequest, request.target == target, request.link == linkEpoch, request.lifetime == ticket else { return }
        updateStored { $0.status(recording: recording, otherBusy: otherBusy, observedAt: request.seconds(observedAt), now: request.seconds(ContinuousClock.now)) }
    }

    /// 안경의 클래식 블루투스(통화·소리) 연결 상태 알림 `02 18` (#397). `08 01`은 연결, `08 00`은 끊김이고, 매번 `02 1a`(연결 종류)와 함께 온다.
    /// #366 때는 이 패킷을 "왼쪽 버튼이 시리로 갔다"로 보고 대화를 시작했지만, 12-10 기기 로그에서 iPhone 블루투스 소리가 붙거나 끊길 때마다
    /// 버튼 없이 왔다. 버튼 신호가 아니므로 대화를 시작하지 않고, 안경 페어링 기록도 지우지 않는다.
    /// #414: 소리·마이크 연결 상태로 화면에 반영한다.
    fileprivate func classicBluetoothLinkChanged(connected: Bool, lifetime ticket: UUID) {
        guard ticket == lifetime else { return }
        bluetoothLog("classic bt link changed (02 18) connected=\(connected), not a button")
        guard active, let device = readyPeripheral else { return }
        receiver?(.audioLink(device: device, connected: connected))
    }
    fileprivate func physicalButtonTouch(key: Int, action: Int, lifetime ticket: UUID) {
        #if DEBUG
        bluetoothLog("physical button dispatch key=\(key) action=\(action) active=\(active) current=\(lifetime == ticket)")
        #endif
        // shortcut: SDK says left/right, not front/rear; verify left is rear on M08E hardware.
        if key == CRPKeyEventKey.left.rawValue, action == CRPKeyEventAction.click.rawValue {
            physicalConversationStarted(lifetime: ticket, signal: .button)
            return
        }
        // #366: 왼쪽 버튼 길게 누르기는 따로 오는 이벤트(longPress)라 그동안 처리하지 않아 종료가 안 됐다.
        if key == CRPKeyEventKey.left.rawValue, action == CRPKeyEventAction.longPress.rawValue {
            physicalLongPressStop(lifetime: ticket)
            return
        }
        if active, lifetime == ticket, key == CRPKeyEventKey.right.rawValue {
            if action == CRPKeyEventAction.click.rawValue { onPhysicalCameraButton?(false) }
            else if action == CRPKeyEventAction.doubleClick.rawValue { onPhysicalCameraButton?(true) }
        }
        // 녹화는 오른쪽 버튼 두 번 누르기만 받는다 (#365 리뷰). 왼쪽 두 번 누르기가 녹화 시작으로 잘못 들어갔다.
        guard active, lifetime == ticket, key == CRPKeyEventKey.right.rawValue, action == CRPKeyEventAction.doubleClick.rawValue,
              let observer = cameraPhotoObserver,
              controlSnapshot().target == observer.target else { return }
        recordingSample = (observer.target, true, ContinuousClock.now)
        observer.receive(.videoRecordingChanged(true))
    }

    /// `signal`: 어떤 신호로 불렸는지. 끝낼지는 대화 쪽이 신호 종류를 보고 정한다 (#366 리뷰).
    fileprivate func physicalConversationStarted(lifetime ticket: UUID, firmwareDialogue: Bool = true, signal: PhysicalButtonSignal) {
        guard active, lifetime == ticket,
              let device = readyPeripheral, validDevice(device),
              let onPhysicalConversationStart else {
            bluetoothLog("physical AI start rejected: device or callback unavailable")
            return
        }
        // #366: 앱이 안경 마이크를 열면 안경이 "오디오 시작"으로 답한다. 대화 중이면 버튼 누름이 아니므로 아무것도 하지 않는다.
        // 대기모드는 예전 처리를 그대로 둔다. 대기모드까지 무시했더니 대기모드에서 왼쪽 버튼이 안 먹었다.
        // 예전에는 대화 중이라 시작이 거절되면서 펌웨어 AI 끄기(exitAIReply)를 보냈고, 이 명령이 방금 연 마이크까지 멈춰
        // 인사 뒤 마이크가 켜져 보여도 말이 안 들어갔다. 8초 감시가 마이크를 다시 열고 나서야 인식됐다.
        if signal == .captureStart, isPhysicalConversationRunning?() == true {
            bluetoothLog("#366 app capture start echo ignored during conversation")
            return
        }
        let now = ContinuousClock.now
        // #366: 버튼으로 시작·종료한 뒤 8초 동안은 버튼 이벤트가 아닌 펌웨어 신호(오디오 시작, AI 켜짐)로 끝내지 않는다.
        // 시작 직후 펌웨어 AI가 다시 켜지며 오는 신호에 대화가 시작하자마자 끝났다. 버튼 이벤트는 지금처럼 4초 기준이다.
        if let lastPhysicalDialogueStart,
           lastPhysicalDialogueStart.duration(to: now) < .seconds(4)
            || (signal != .button && lastPhysicalDialogueStart.duration(to: now) < .seconds(8)) {
            // #366 리뷰: 버튼으로 시작한 직후 다시 누르면 끝낸다. 같은 누름에서 따라오는 펌웨어 AI 상태·음성 신호는
            // 버튼 이벤트가 아니라서 여기서 걸러진다. 1.5초 안의 버튼 신호도 같은 누름의 중복으로 본다.
            guard signal == .button, lastPhysicalDialogueStart.duration(to: now) >= .milliseconds(1_500),
                  let onPhysicalConversationStop, onPhysicalConversationStop(.button) else {
                bluetoothLog("#366 physical AI signal ignored within 4s of the last press signal=\(signal)")
                // #366: 버튼으로 대화를 시작한 직후 펌웨어 자체 AI가 다시 켜지면, 무시만 해서는 안 된다. 펌웨어 AI가
                // 켜져 있으면 안경 마이크 소리가 대화 채널이 아닌 펌웨어 AI 채널로 가서, 마이크가 켜져 보여도 말이 들어가지 않았다.
                // 무시하는 신호여도 펌웨어 AI는 끈다. 음성 프레임마다 보내지 않게 1초에 한 번만 보낸다.
                // 로그 확인(12-04 15:02): 끄기가 확인되고 0.4초 뒤 펌웨어가 AI를 혼자 다시 켰다(오디오 시작 fromApp=false).
                // 1초 안에 끄기를 보냈다는 이유로 다시 끄지 않아, 펌웨어 AI가 10초 동안 마이크를 잡고 녹음했다. 그동안
                // 인사가 지직거리며 끊기고, 앱 마이크에 소리가 없었고, 대화 중 버튼 누름도 알 수 없었다.
                // 그래서 펌웨어 AI가 켜졌다는 신호(오디오 시작, AI 켜짐)에는 곧바로 다시 끈다. 음성 데이터 프레임만 1초에 한 번으로 줄인다.
                let restarted: Bool
                switch signal {
                case .firmwareAudioStart, .firmwareAI: restarted = true
                default: restarted = false
                }
                if firmwareDialogue, signal != .captureStart,
                   restarted || (lastFirmwareExitRequest.map({ $0.duration(to: now) >= .seconds(1) }) ?? true) {
                    bluetoothLog("#366 firmware AI exit sent while ignoring signal restarted=\(restarted)")
                    stopFirmwareDialogue()
                }
                return
            }
            bluetoothLog("#366 physical AI stop accepted (second press)")
            self.lastPhysicalDialogueStart = now
            if firmwareDialogue { physicalExitPending = false; stopFirmwareDialogue() }
            return
        }
        // 대화 중이거나 대기모드면 이 버튼은 "끝내기"다 (#366). 대기모드에서는 버튼 신호보다 펌웨어 AI의
        // 오디오 시작·음성 데이터가 먼저 오기도 해서, 그 신호도 넘겨 대기모드 쪽에서 끝낼지 정한다.
        if let onPhysicalConversationStop, onPhysicalConversationStop(signal) {
            bluetoothLog("#366 physical AI stop accepted signal=\(signal)")
            lastPhysicalDialogueStart = now
            // 버튼으로 펌웨어 자체 AI가 켜졌으면 끈다. 켜 두면 안경 마이크를 계속 잡는다.
            if firmwareDialogue { physicalExitPending = false; stopFirmwareDialogue() }
            return
        }
        guard onPhysicalConversationStart() else {
            bluetoothLog("#366 physical AI start rejected by conversation state signal=\(signal)")
            // The firmware may still enter its own AI mode and take the microphone.
            if firmwareDialogue { stopFirmwareDialogue() }
            return
        }
        bluetoothLog("#366 physical AI start accepted signal=\(signal)\(firmwareDialogue ? "" : " (from phone assistant signal)")")
        lastPhysicalDialogueStart = now
        guard firmwareDialogue else { physicalExitPending = false; return }
        physicalExitPending = true
        physicalExitConfirmed = false
        // Finish firmware-owned AI dialogue before the app opens its DNS capture.
        stopFirmwareDialogue()
    }

    /// 펌웨어 AI 모드만 종료하고 앱 AI(타노시)가 대화를 맡는다. dev와 같은 동작으로 되돌렸다 (#365).
    private func stopFirmwareDialogue() {
        lastFirmwareExitRequest = .now
        sdk.exitAIReply()
    }
    func awaitPhysicalDialogueExit() async -> Bool {
        let ticket = lifetime
        // 재시도처럼 기다릴 펌웨어 종료가 없으면 바로 진행한다 (#365: 재시도가 매번 여기서 실패했다).
        guard physicalExitPending else { return active && lifetime == ticket }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while active, lifetime == ticket, physicalExitPending, !physicalExitConfirmed,
              ContinuousClock.now < deadline, !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return false }
        }
        let exited = active && lifetime == ticket && physicalExitPending && physicalExitConfirmed
        physicalExitPending = false
        bluetoothLog("#366 physical AI firmware exit \(exited ? "confirmed" : "timed out")")
        return exited
    }

    fileprivate func physicalAudioAction(_ action: Int, lifetime ticket: UUID) {
        guard active, lifetime == ticket, physicalExitPending else { return }
        if action == CRPAudioAction.audioCancel.rawValue || action == CRPAudioAction.audioStop.rawValue {
            physicalExitConfirmed = true
        }
    }

    fileprivate func physicalDialogueStatusChanged(_ activeDialogue: Bool, lifetime ticket: UUID) {
        guard active, lifetime == ticket else { return }
        if physicalExitPending && physicalDialogueStatus && !activeDialogue {
            physicalExitConfirmed = true
        }
        let started = activeDialogue && !physicalDialogueStatus
        // 켜짐을 알리기 전에 "충분히 꺼져 있었는지"를 먼저 본다. 꺼진 시각은 0으로 바뀔 때 기록한다.
        let settled = firmwareAISettled()
        if !activeDialogue, physicalDialogueStatus || physicalDialogueOffSince == nil { physicalDialogueOffSince = .now }
        if activeDialogue { physicalDialogueOffSince = nil }
        physicalDialogueStatus = activeDialogue
        if started { lastFirmwareAIStart = (.now, settled) }
        if started {
            bluetoothLog("#366 SDK AI dialogue status started settled=\(settled)")
            physicalConversationStarted(lifetime: ticket, signal: .firmwareAI(settled: settled))
        }
    }

    /// 펌웨어 AI가 1초 넘게 꺼져 있었고, 앱이 3초 안에 펌웨어 AI 끄기를 보내지 않았다 (#366 리뷰).
    /// 끄는 도중 상태가 0→1로 흔들린 것을 버튼 누름으로 보지 않기 위해서다. 상태를 아직 못 받았으면 꺼진 것으로 본다.
    fileprivate func firmwareAISettled() -> Bool {
        let now = ContinuousClock.now
        // 상태 0→1 직후(2초 안)에 온 AI 의도는 같은 누름이다. 그때 판정을 쓴다. 상태가 이미 1이라 늘 거절되던 문제를 고친다.
        if physicalDialogueStatus, let lastFirmwareAIStart, lastFirmwareAIStart.at.duration(to: now) < .seconds(2) {
            return lastFirmwareAIStart.settled
        }
        if let lastFirmwareExitRequest, lastFirmwareExitRequest.duration(to: now) < .seconds(3) { return false }
        if physicalDialogueStatus { return false }
        guard let physicalDialogueOffSince else { return true }
        return physicalDialogueOffSince.duration(to: now) >= .seconds(1)
    }

    /// 왼쪽 버튼 길게 누르기 (#366): 대화 중이거나 대기모드면 끝낸다. 끝낼 것이 없으면 새 대화는 시작하지 않는다.
    /// 4초 중복 방지와 상관없이 받는다. 길게 누르기는 사용자가 일부러 한 동작이라 다른 신호의 중복일 수 없다.
    fileprivate func physicalLongPressStop(lifetime ticket: UUID) {
        guard active, lifetime == ticket, let onPhysicalConversationStop else { return }
        guard onPhysicalConversationStop(.button) else {
            bluetoothLog("physical long press ignored: no conversation or standby")
            return
        }
        bluetoothLog("physical AI stop accepted (long press)")
        // 길게 누르기로 펌웨어 자체 AI가 켜질 수 있다. 뒤따르는 신호가 새 대화를 시작하지 않게 막고 펌웨어 AI를 끈다.
        lastPhysicalDialogueStart = .now
        physicalExitPending = false; stopFirmwareDialogue()
    }

    /// 안경이 오디오 시작을 알렸다 (#366). 대기모드에서 왼쪽 버튼을 누르면 이 신호만 오는 때가 있어, 앱 자신의
    /// 마이크 명령에 대한 응답이 아니면 펌웨어 AI 신호로 넘긴다. 앞선 리뷰 수정에서 이 신호를 모두 빼서 대기모드 종료가 가끔 안 됐다.
    fileprivate func physicalAudioStartReceived(lifetime ticket: UUID) {
        let fromApp = lastAppCaptureCommand.map { $0.duration(to: .now) < .seconds(3) } ?? false
        bluetoothLog("#366 SDK audio start fromApp=\(fromApp)")
        physicalConversationStarted(lifetime: ticket, signal: fromApp ? .captureStart : .firmwareAudioStart)
    }

    fileprivate func physicalConversationAudioReceived(lifetime ticket: UUID) {
        guard !physicalDialogueStatus else { return }
        physicalConversationStarted(lifetime: ticket, signal: .firmwareAudio)
    }

    private struct MediaRequest {
        let id: UUID
        let device: UUID
        let lifetime: UUID
        let link: UUID
        let started: ContinuousClock.Instant
        let desired: GlassesVideoSettings?
        let complete: @MainActor (Result<GlassesVideoSettings, GlassesMediaFailure>) -> Void
        var waitingForStatus = true
    }
    private var mediaRequest: MediaRequest?
    private var blockedMediaLink: UUID?

    private struct FileRequest {
        let id: UUID
        let device: UUID
        let lifetime: UUID
        let link: UUID
        let start: ContinuousClock.Instant
        let ssid: String
        let password: String
        let receive: @MainActor (GlassesFileLinkEvent) -> Void
        var policy = GlassesFileLinkPolicy()
        func seconds(_ time: ContinuousClock.Instant) -> TimeInterval {
            let parts = start.duration(to: time).components
            return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
    }
    private var fileRequest: FileRequest?
    private var filePoll: Task<Void, Never>?
    private var blockedFileLink: UUID?
private var lastFileStatus: (sync: Bool, busy: Bool)?
    /// 요청이 없을 때도 남기는 안경 파일 모드 상태 (#394). 덜 닫힌 이전 연결을 정리할 때 본다.
    private var lastFileModeStatus: (sync: Bool, observedAt: ContinuousClock.Instant)?
    private var fileCountWaiters: [@MainActor ((photos: UInt32, videos: UInt32)) -> Void] = []
    private var fileCountRequestedAt: ContinuousClock.Instant?
    func isFileDeviceCurrent(_ device: UUID) -> Bool { validDevice(device) }
    func openFileLink(device: UUID, owner: UUID, ssid: String, password: String,
        receive: @escaping @MainActor (GlassesFileLinkEvent) -> Void) throws {
        guard validDevice(device) else { throw GlassesFileLinkFailure.disconnected }
        guard visualRequest == nil, blockedVisualLink != linkEpoch, storedRequest == nil, blockedStoredLink != linkEpoch, fileRequest == nil, liveRequest == nil, mediaRequest == nil, captureOwner == nil else { throw GlassesFileLinkFailure.busy }
        guard blockedFileLink != linkEpoch, blockedLiveLink != linkEpoch, blockedMediaLink != linkEpoch else { throw GlassesFileLinkFailure.reconnectRequired }
        guard (1...32).contains(ssid.utf8.count), (8...63).contains(password.utf8.count),
              ssid.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }), password.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw GlassesFileLinkFailure.rejected
        }
        fileRequest = FileRequest(id: owner, device: device, lifetime: lifetime, link: linkEpoch,
            start: ContinuousClock.now, ssid: ssid, password: password, receive: receive)
lastFileStatus = nil
        filePoll = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard let self, let request = self.fileRequest, request.id == owner else { return }
                guard self.validDevice(request.device), request.link == self.linkEpoch, request.lifetime == self.lifetime else {
                    self.interruptFileLink(sendExit: false); return
                }
                self.updateFilePolicy { $0.tick(now: request.seconds(ContinuousClock.now)) }
            }
        }
        sdk.readRunningStatus()
    }
    func closeFileLink(owner: UUID) {
        guard let request = fileRequest, request.id == owner else { return }
        updateFilePolicy { $0.close(now: request.seconds(ContinuousClock.now)) }
    }
    /// 블루투스로 안경의 사진·영상 개수를 읽는다 (#394). 2.5초씩 최대 3번 묻고, 끝내 답이 없으면 nil.
    func glassesMediaFileCount(device: UUID) async -> (photos: UInt32, videos: UInt32)? {
        let ticket = lifetime
        for attempt in 1...3 {
            guard active, lifetime == ticket, validDevice(device), !Task.isCancelled else { return nil }
            let gate = FileCountGate()
            let value: (photos: UInt32, videos: UInt32)? = await withCheckedContinuation { waiter in
                sharedFileCount { value in
                    guard !gate.done else { return }
                    gate.done = true; waiter.resume(returning: value)
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(2500))
                    guard !gate.done else { return }
                    gate.done = true; waiter.resume(returning: nil)
                }
            }
            guard active, lifetime == ticket, validDevice(device) else { return nil }
            if let value {
                bluetoothLog("file count photos=\(value.photos) videos=\(value.videos) attempt=\(attempt)")
                return value
            }
            bluetoothLog("file count timed out attempt=\(attempt)")
        }
        return nil
    }
    /// 안경 파일 개수 요청을 하나로 묶는다 (#394). SDK는 개수 응답 콜백을 하나만 기억하는 것으로 보여,
    /// 촬영 감지와 보관함이 따로 요청하면 한쪽이 답을 못 받았다. 기다리는 쪽 모두에게 같은 답을 준다.
    /// 2초 넘게 답이 없으면 요청을 다시 보낸다.
    private func sharedFileCount(_ waiter: @escaping @MainActor ((photos: UInt32, videos: UInt32)) -> Void) {
        fileCountWaiters.append(waiter)
        if let started = fileCountRequestedAt, started.duration(to: ContinuousClock.now) < .seconds(2) { return }
        fileCountRequestedAt = ContinuousClock.now
        let ticket = lifetime
        sdk.getFileCount { [weak self] count in
            let value = (photos: count.pictureCount, videos: count.videoCount)
            Task { @MainActor [weak self] in
                guard let self, self.lifetime == ticket else { return }
                self.fileCountRequestedAt = nil
                let waiters = self.fileCountWaiters
                self.fileCountWaiters = []
                for waiter in waiters { waiter(value) }
            }
        }
    }
    /// 종료가 확인되지 않아 막아 둔 이전 파일 연결을 다시 정리한다 (#394). 블루투스를 다시 연결하지 않아도
    /// 안경 파일 모드가 꺼진 것을 확인하면 막힘을 푼다. 다른 작업이 파일 연결을 쓰는 중이면 건드리지 않는다.
    func retirePreviousFileLink() async -> Bool {
        let epoch = linkEpoch
        guard fileRequest == nil, blockedFileLink == epoch, active else { return true }
        func still() -> Bool { fileRequest == nil && blockedFileLink == epoch && linkEpoch == epoch && active }
        let queryStarted = ContinuousClock.now
        sdk.readRunningStatus()
        let queryDeadline = queryStarted.advanced(by: .seconds(2))
        while (lastFileModeStatus == nil || lastFileModeStatus!.observedAt < queryStarted) && ContinuousClock.now < queryDeadline {
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard still() else { return blockedFileLink != linkEpoch }
        guard let status = lastFileModeStatus, status.observedAt >= queryStarted else { return false }
        if !status.sync {
            bluetoothLog("previous file mode already off; unblocking")
            blockedFileLink = nil
            return true
        }
        bluetoothLog("exiting previous glasses file mode")
        sdk.setFileSyncModeExit()
        let exitStarted = ContinuousClock.now
        let exitDeadline = exitStarted.advanced(by: .seconds(10))
        while ContinuousClock.now < exitDeadline {
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard still() else { return blockedFileLink != linkEpoch }
            if let status = lastFileModeStatus, status.observedAt > exitStarted, !status.sync {
                bluetoothLog("previous file mode exited; unblocking")
                blockedFileLink = nil
                return true
            }
            sdk.readRunningStatus()
        }
        bluetoothLog("previous file mode did not exit")
        return false
    }
    private func updateFilePolicy(_ update: (inout GlassesFileLinkPolicy) -> [GlassesFileLinkPolicy.Action]) {
        guard var request = fileRequest else { return }
        let actions = update(&request.policy); fileRequest = request
        // Send the scoped retirement before notifying observers: an observer
        // may synchronously suspend the driver from a failure callback.
        let commands = actions.filter { if case .event = $0 { return false }; return true }
        let events = actions.filter { if case .event = $0 { return true }; return false }
        for action in commands + events {
            guard fileRequest?.id == request.id else { return }
            switch action {
            case .readStatus, .enter, .exit:
                guard validDevice(request.device), request.link == linkEpoch, request.lifetime == lifetime else {
                    interruptFileLink(sendExit: false); return
                }
                switch action {
                case .readStatus: sdk.readRunningStatus()
case .enter:
bluetoothLog("file mode enter requested ssidBytes=\(request.ssid.utf8.count) passwordBytes=\(request.password.utf8.count)")
sdk.setFileSyncModeEnter(wifiCtrl: CRPWifiCtrl(mode: .startAp, ssid: request.ssid, password: request.password, channel: 0))
                case .exit: sdk.setFileSyncModeExit()
                default: break
                }
            case .event(let event):
bluetoothLog("file mode event=\(event)")
                if case .closed(let confirmed) = event {
                    if !confirmed { blockedFileLink = request.link }
                    fileRequest = nil; filePoll?.cancel(); filePoll = nil
                }
                request.receive(event)
            }
        }
    }
    private func interruptFileLink(sendExit: Bool) {
        guard let request = fileRequest else { return }
        if sendExit, validDevice(request.device), request.link == linkEpoch, request.lifetime == lifetime {
            closeFileLink(owner: request.id)
        }
        updateFilePolicy { $0.disconnected() }
    }
    fileprivate func fileStatus(fileSync: Bool, otherBusy: Bool, observedAt: ContinuousClock.Instant, lifetime ticket: UUID) {
        if active, ticket == lifetime { lastFileModeStatus = (fileSync, observedAt) }
        guard let request = fileRequest, active, ticket == lifetime, request.lifetime == ticket, request.link == linkEpoch,
              validDevice(request.device) else { return }
if lastFileStatus?.sync != fileSync || lastFileStatus?.busy != otherBusy {
lastFileStatus = (fileSync, otherBusy)
bluetoothLog("file mode status sync=\(fileSync) busy=\(otherBusy)")
}
        updateFilePolicy { $0.status(fileSync: fileSync, otherBusy: otherBusy, observedAt: request.seconds(observedAt), now: request.seconds(ContinuousClock.now)) }
    }
    fileprivate func fileBaseURL(_ raw: String, observedAt: ContinuousClock.Instant, lifetime ticket: UUID) {
        guard let request = fileRequest, active, ticket == lifetime, request.lifetime == ticket, request.link == linkEpoch,
              validDevice(request.device) else { return }
bluetoothLog("file mode base URL received")
        updateFilePolicy { $0.baseURL(raw, observedAt: request.seconds(observedAt), now: request.seconds(ContinuousClock.now)) }
    }
    fileprivate func fileActionResult(_ code: UInt32, observedAt: ContinuousClock.Instant, lifetime ticket: UUID) {
        guard let request = fileRequest, active, ticket == lifetime, request.lifetime == ticket, request.link == linkEpoch,
              validDevice(request.device) else { return }
bluetoothLog("file mode action result=\(code)")
        updateFilePolicy { $0.actionResult(code: code, observedAt: request.seconds(observedAt), now: request.seconds(ContinuousClock.now)) }
    }

    private struct LiveRequest {
        let id: UUID
        let device: UUID
        let lifetime: UUID
        let link: UUID
        let start: ContinuousClock.Instant
        let ssid: String
        let password: String
        let receive: @MainActor (GlassesLiveLinkEvent) -> Void
        var policy = GlassesLiveLinkPolicy()
        func seconds(_ time: ContinuousClock.Instant) -> TimeInterval {
            let parts = start.duration(to: time).components
            return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
    }
    private var liveRequest: LiveRequest?
    private var livePoll: Task<Void, Never>?
    private var blockedLiveLink: UUID?
    private var lastLiveStatus: (mode: Bool, observedAt: ContinuousClock.Instant)?
    func retirePreviousLiveLink() async -> Bool {
        if let request = liveRequest {
            LiveDiagnostics.record("driver retiring previous live session")
            closeLiveLink(owner: request.id)
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while liveRequest?.id == request.id && ContinuousClock.now < deadline {
                if Task.isCancelled { return false }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard liveRequest == nil else { return false }
        }
        let queryStarted = ContinuousClock.now
        sdk.readRunningStatus()
        let queryDeadline = queryStarted.advanced(by: .seconds(2))
        while (lastLiveStatus == nil || lastLiveStatus!.observedAt < queryStarted) && ContinuousClock.now < queryDeadline {
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let status = lastLiveStatus, status.observedAt >= queryStarted else {
            return blockedLiveLink != linkEpoch
        }
        if !status.mode {
            blockedLiveLink = nil
            return true
        }
        LiveDiagnostics.record("driver exiting orphaned glasses live mode")
        sdk.setLiveStreamExit()
        let exitDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < exitDeadline {
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 200_000_000)
            sdk.readRunningStatus()
            if let status = lastLiveStatus, status.observedAt > queryStarted, !status.mode {
                blockedLiveLink = nil
                return true
            }
        }
        LiveDiagnostics.record("driver orphaned glasses live mode did not exit")
        return false
    }
    func isLiveDeviceCurrent(_ device: UUID) -> Bool {
        let current = validDevice(device)
#if DEBUG
        if !current {
            NSLog("[TanosiLive] device check active=%d bluetooth=%d selected=%d peripheral=%d",
                  active ? 1 : 0, bluetooth == .ready ? 1 : 0,
                  readyPeripheral == device ? 1 : 0,
                  connectedM08Discovery()?.remotePeripheral.identifier == device ? 1 : 0)
        }
#endif
        return current
    }
    func openLiveLink(device: UUID, owner: UUID, ssid: String, password: String,
        receive: @escaping @MainActor (GlassesLiveLinkEvent) -> Void) throws {
        guard validDevice(device) else { throw GlassesLiveLinkFailure.disconnected }
        guard visualRequest == nil, blockedVisualLink != linkEpoch, storedRequest == nil, blockedStoredLink != linkEpoch, liveRequest == nil, fileRequest == nil, mediaRequest == nil, captureOwner == nil else {
            LiveDiagnostics.record("driver live busy visual=\(visualRequest != nil) stored=\(storedRequest != nil) live=\(liveRequest != nil) file=\(fileRequest != nil) media=\(mediaRequest != nil) capture=\(captureOwner != nil)")
            throw GlassesLiveLinkFailure.busy
        }
        guard blockedLiveLink != linkEpoch, blockedFileLink != linkEpoch, blockedMediaLink != linkEpoch else { throw GlassesLiveLinkFailure.reconnectRequired }
        guard (1...32).contains(ssid.utf8.count), (8...63).contains(password.utf8.count),
              ssid.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }), password.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw GlassesLiveLinkFailure.rejected
        }
        liveRequest = LiveRequest(id: owner, device: device, lifetime: lifetime, link: linkEpoch,
            start: ContinuousClock.now, ssid: ssid, password: password, receive: receive)
        livePoll = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard let self, let request = self.liveRequest, request.id == owner else { return }
                guard self.validDevice(request.device), request.link == self.linkEpoch, request.lifetime == self.lifetime else {
                    self.interruptLiveLink(sendExit: false); return
                }
                self.updateLivePolicy { $0.tick(now: request.seconds(ContinuousClock.now)) }
            }
        }
        sdk.readRunningStatus()
    }
    func closeLiveLink(owner: UUID) {
        guard let request = liveRequest, request.id == owner else { return }
        updateLivePolicy { $0.close(now: request.seconds(ContinuousClock.now)) }
    }
    private func updateLivePolicy(_ update: (inout GlassesLiveLinkPolicy) -> [GlassesLiveLinkPolicy.Action]) {
        guard var request = liveRequest else { return }
        let actions = update(&request.policy); liveRequest = request
        // Send the scoped retirement before notifying observers: an observer
        // may synchronously suspend the driver from a failure callback.
        let commands = actions.filter { if case .event = $0 { return false }; return true }
        let events = actions.filter { if case .event = $0 { return true }; return false }
        for action in commands + events {
            guard liveRequest?.id == request.id else { return }
            switch action {
            case .readStatus, .enter, .exit:
                guard validDevice(request.device), request.link == linkEpoch, request.lifetime == lifetime else {
                    interruptLiveLink(sendExit: false); return
                }
                switch action {
                case .readStatus: sdk.readRunningStatus()
            case .enter:
#if DEBUG
                NSLog("[TanosiLive] requested glasses camera")
#endif
                sdk.setLiveStreamEnter(wifiCtrl: CRPWifiCtrl(mode: .startAp, ssid: request.ssid, password: request.password, channel: 0))
                case .exit: sdk.setLiveStreamExit()
                default: break
                }
            case .event(let event):
                if case .closed(let confirmed) = event {
                    if !confirmed { blockedLiveLink = request.link }
                    liveRequest = nil; livePoll?.cancel(); livePoll = nil
                }
                request.receive(event)
            }
        }
    }
    private func interruptLiveLink(sendExit: Bool) {
        guard let request = liveRequest else { return }
LiveDiagnostics.record("driver live link disconnected")
        if sendExit, validDevice(request.device), request.link == linkEpoch, request.lifetime == lifetime {
            closeLiveLink(owner: request.id)
        }
        updateLivePolicy { $0.disconnected() }
    }
    fileprivate func liveStatus(livingMode: Bool, otherBusy: Bool, observedAt: ContinuousClock.Instant, lifetime ticket: UUID) {
        if active, ticket == lifetime { lastLiveStatus = (livingMode, observedAt) }
        guard let request = liveRequest, active, ticket == lifetime, request.lifetime == ticket, request.link == linkEpoch,
              validDevice(request.device) else { return }
if request.policy.phase == .ready && (!livingMode || otherBusy) {
    LiveDiagnostics.record("glasses status changed live=\(livingMode) busy=\(otherBusy)")
}
#if DEBUG
        NSLog("[TanosiLive] glasses status live=%d busy=%d", livingMode ? 1 : 0, otherBusy ? 1 : 0)
#endif
        updateLivePolicy { $0.status(livingMode: livingMode, otherBusy: otherBusy, observedAt: request.seconds(observedAt), now: request.seconds(ContinuousClock.now)) }
    }
    fileprivate func liveStreamURL(_ raw: String, observedAt: ContinuousClock.Instant, lifetime ticket: UUID) {
        guard let request = liveRequest, active, ticket == lifetime, request.lifetime == ticket, request.link == linkEpoch,
              validDevice(request.device) else { return }
        let endpoint = try? M08LiveEndpoint.normalized(raw)
        let normalized = endpoint?.url.absoluteString ?? raw
#if DEBUG
        NSLog("[TanosiLive] glasses video address received valid=%d", endpoint == nil ? 0 : 1)
#endif
        updateLivePolicy { $0.streamURL(normalized, observedAt: request.seconds(observedAt), now: request.seconds(ContinuousClock.now)) }
    }
    fileprivate func liveActionResult(_ code: UInt32, observedAt: ContinuousClock.Instant, lifetime ticket: UUID) {
        guard let request = liveRequest, active, ticket == lifetime, request.lifetime == ticket, request.link == linkEpoch,
              validDevice(request.device) else { return }
        LiveDiagnostics.record("glasses live action result code=\(code)")
#if DEBUG
        NSLog("[TanosiLive] glasses action result=%u", code)
#endif
        updateLivePolicy { $0.actionResult(code: code, observedAt: request.seconds(observedAt), now: request.seconds(ContinuousClock.now)) }
    }

    func isMediaDeviceCurrent(_ device: UUID) -> Bool { validDevice(device) }
    func mediaSettings(device: UUID, request: UUID, desired: GlassesVideoSettings?,
        complete: @escaping @MainActor (Result<GlassesVideoSettings, GlassesMediaFailure>) -> Void) throws {
        guard validDevice(device) else { throw GlassesMediaFailure.disconnected }
        guard visualRequest == nil, blockedVisualLink != linkEpoch, storedRequest == nil, blockedStoredLink != linkEpoch, mediaRequest == nil, fileRequest == nil, liveRequest == nil, captureOwner == nil else { throw GlassesMediaFailure.busy }
        guard blockedMediaLink != linkEpoch, blockedFileLink != linkEpoch, blockedLiveLink != linkEpoch else { throw GlassesMediaFailure.reconnectRequired }
        if let desired, !desired.selectable { throw GlassesMediaFailure.write }
        mediaRequest = MediaRequest(id: request, device: device, lifetime: lifetime, link: linkEpoch,
            started: ContinuousClock.now, desired: desired, complete: complete)
        sdk.readRunningStatus()
    }
    func cancelMediaSettings(request: UUID) {
        guard let pending = mediaRequest, pending.id == request else { return }
        // SDK has one uncorrelated getVideoConfig callback slot. An unanswered
        // request cannot safely be replaced on this same physical connection.
        blockedMediaLink = pending.link; mediaRequest = nil
    }
    fileprivate func mediaStatus(busy: Bool, observedAt: ContinuousClock.Instant, lifetime ticket: UUID) {
        guard active, lifetime == ticket else { return }
        if let device = readyPeripheral, validDevice(device) { receiver?(.mediaBusy(device: device, value: busy)) }
        guard var pending = mediaRequest, active, lifetime == ticket, pending.lifetime == ticket,
              pending.link == linkEpoch, observedAt >= pending.started, validDevice(pending.device) else { return }
        if busy {
            if !pending.waitingForStatus { blockedMediaLink = linkEpoch }
            finishMedia(.failure(.busy)); return
        }
        guard pending.waitingForStatus else { return }
        pending.waitingForStatus = false; mediaRequest = pending
        if let value = pending.desired {
            sdk.setVideoConfig(videoConfig: CRPVideoConfig(fps: UInt32(value.fps), maxDuration: UInt32(value.seconds)))
        }
        let request = pending.id
        sdk.getVideoConfig { [weak self] config in
            let actual = GlassesVideoSettings(seconds: Int(config.maxDuration), fps: Int(config.fps))
            Task { @MainActor in
                guard let self, let current = self.mediaRequest, current.id == request,
                      self.active, self.lifetime == ticket, current.link == self.linkEpoch,
                      self.validDevice(current.device) else { return }
                self.finishMedia(actual.validReadback ? .success(actual) : .failure(.read))
            }
        }
    }
    private func finishMedia(_ result: Result<GlassesVideoSettings, GlassesMediaFailure>) {
        guard let pending = mediaRequest else { return }
        mediaRequest = nil; pending.complete(result)
    }

    func activate(receive: @escaping @MainActor (LiveGlassesEvent) -> Void) {
        interruptFileLink(sendExit: true)
        interruptLiveLink(sendExit: true)
        if let pending = mediaRequest { cancelMediaSettings(request: pending.id); pending.complete(.failure(.disconnected)) }
        interruptCapture(.interrupted)
        captureRelay.close(); captureRelay = VendorCaptureRelay()
        pcmRelay.close()
        pcmRelay = VendorPCMRelay()
        invalidateStoredConnection()
        lifetime = UUID(); let ticket = lifetime
        lastPhysicalDialogueStart = nil; physicalDialogueStatus = false; physicalDialogueOffSince = nil; lastFirmwareExitRequest = nil; lastAppCaptureCommand = nil; lastFirmwareAIStart = nil
        physicalExitPending = false; physicalExitConfirmed = false
        scanTicket = nil; sdkScanStartedTicket = nil; sdkBluetoothReady = false
        receiver = receive; active = true
        do {
            if audioScratch == nil {
                let documents = scratchDocuments ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let scratch = try VendorAudioScratch(documentsDirectory: documents)
                // Before the first access to the SDK singleton, recover old files.
                try scratch.prepare(); audioScratch = scratch
            } else { try audioScratch?.protectExisting() }
        } catch {
            receive(.preparationFailed); return
        }
        let delegate = VendorDelegateProxy(owner: self, lifetime: ticket, pcmRelay: pcmRelay, captureRelay: captureRelay, visualRelay: visualRelay)
        proxy = delegate
        // 안경의 클래식 블루투스 연결 알림(`02 18`)은 SDK 로그 콜백으로만 온다. 출시 빌드에서도 켠다 (#366, #397).
        // 앱의 로그 출력은 receiveSDKLog 안에서 DEBUG일 때만 한다.
        sdk.showLog = true
        sdk.delegate = delegate
        bluetoothLog("activate; SDK delegate installed")
        monitorScratch(ticket: ticket)
        // Read Bluetooth power independently; this central never scans/connects.
        // The vendor delegate need not repeat its initial state after resume.
        powerObserver.onState = { [weak self] state in self?.powerChanged(state) }
        if monitor == nil {
            monitor = CBCentralManager(delegate: powerObserver, queue: .main,
                options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
        observeLink()
        if let monitor { powerChanged(monitor.state) }
    }

    func scan(id: UUID) {
        guard active, bluetooth == .ready else { return }
        scanTicket = id; discoveries = [:]
        startSDKScan(id)
    }

    private func startSDKScan(_ id: UUID) {
        guard active, bluetooth == .ready,
              scanTicket == id, sdkScanStartedTicket != id else { return }
        if let connected = connectedM08Discovery() {
            scanTicket = nil
            readyPeripheral = connected.remotePeripheral.identifier
            applyVideoOrientationIfReady()
            receiver?(.link(.connected, device: row(connected)))
            return
        }
        sdkScanStartedTicket = id; let ticket = lifetime
        // iPhone 시스템이 안경 BLE를 이미 잡고 있으면 안경이 광고를 멈춰 검색에 나오지 않는다 (#366).
        // 시스템에 연결된 M08을 검색 결과에 먼저 넣어, 눌러서 바로 연결할 수 있게 한다.
        let systemConnected = sdk.connectedPeripherial()
            .filter { $0.state != .connected && SupportedGlassesModel.matches($0.name) }
            .map { CRPDiscovery(remotePeripheral: $0, mac: "") }
        if !systemConnected.isEmpty {
            bluetoothLog("system-connected M08 listed; count=\(systemConnected.count)")
            acceptDiscoveries(systemConnected, scan: id)
        }
        bluetoothLog("starting SDK scan")
        sdk.scan(10, progressHandler: { [weak self] rows in
            Task { @MainActor in
                guard let self, self.active, self.lifetime == ticket, self.scanTicket == id else { return }
                self.acceptDiscoveries(rows, scan: id)
            }
        }, completionHandler: { [weak self] rows, error in
            Task { @MainActor in
                guard let self, self.active, self.lifetime == ticket, self.scanTicket == id else { return }
                if let rows { self.acceptDiscoveries(rows, scan: id) }
                self.scanTicket = nil; self.sdkScanStartedTicket = nil
                self.bluetoothLog("SDK scan finished; results=\(rows?.count ?? 0), M08=\(self.discoveries.count), error=\(error)")
                self.receiver?(.scanFinished(scan: id, succeeded: error == .none))
            }
        })
    }

    func stopScan() {
        scanTicket = nil
        if sdkScanStartedTicket != nil { sdk.interruptScan() }
        sdkScanStartedTicket = nil
    }

    func connect(id: UUID) {
        guard active, bluetooth == .ready, let discovery = discoveries[id] else { return }
        if let connected = connectedM08Discovery() {
            readyPeripheral = connected.remotePeripheral.identifier
            applyVideoOrientationIfReady()
            receiver?(.link(.connected, device: row(connected)))
            return
        }
        readyPeripheral = nil
        pendingReconnect = discovery
        bluetoothLog("connecting user-selected M08 discovery through SDK")
        sdk.connect(discovery)
        // SDK connect() returning is not proof of connection; wait for didState.
    }

    func observeLink() {
        observeCurrentLink()
    }

    private func observeCurrentLink() {
        guard active else { return }
        if let connected = connectedM08Discovery() {
            let device = row(connected)
            readyPeripheral = device.id
            applyVideoOrientationIfReady()
            restartCameraPhotoObserverIfNeeded(for: device.id)
            receiver?(.link(.connected, device: device)); return
        }
        guard let current = sdk.currentCRPDiscovery else {
            invalidateStoredConnection()
            interruptCapture()
            pcmRelay.close()
            receiver?(.link(.disconnected, device: nil)); return
        }
        guard SupportedGlassesModel.matches(advertisedName(of: current)) else {
            readyPeripheral = nil
            receiver?(.link(.disconnected, device: nil)); return
        }
        let device = row(current)
        let state = current.remotePeripheral.state
        if state == .connected {
            readyPeripheral = device.id
            applyVideoOrientationIfReady()
            restartCameraPhotoObserverIfNeeded(for: device.id)
            receiver?(.link(.connected, device: device))
        } else if state == .disconnected {
            invalidateStoredConnection()
            interruptFileLink(sendExit: false); interruptLiveLink(sendExit: false); interruptCapture(); linkEpoch = UUID(); blockedCaptureDevice = nil
            pcmRelay.close(); readyPeripheral = nil; receiver?(.link(.disconnected, device: device))
        } else {
            receiver?(.link(.connecting, device: device))
        }
    }
    private func restartCameraPhotoObserverIfNeeded(for device: UUID) {
        guard cameraPhotoObserver == nil,
              let previous = cameraObserverResume,
              previous.target.device == device,
              controlSnapshot().target == previous.target else { return }
        cameraObserverResume = nil
        _ = observeVisualPhotos(target: previous.target, receive: previous.receive)
    }

    func readInformation(device: UUID, request: UUID) {
        guard validDevice(device) else { return }
        readTicket = request; let ticket = lifetime
        sdk.readRunningStatus()
        sdk.getBattery { [weak self] info in
            let percent = Int(info.lvl); let charging = info.charging; let voltage = Int(info.volt)
            Task { @MainActor in
                guard let self, self.validRead(device, request, ticket) else { return }
                guard (0...100).contains(percent) else {
                    self.readTicket = nil
                    self.receiver?(.information(request: request, device: device, value: .init(
                        batteryPercent: percent, charging: charging, batteryVoltageMillivolts: voltage,
                        bluetoothFirmware: "", cameraFirmware: "")))
                    return
                }
                self.batterySample = (.init(device: device, connection: self.controlConnectionEpoch), percent, ContinuousClock.now)
                // Battery is the required live status. Publish it before the
                // optional firmware reads so a slow/missing firmware callback
                // cannot hide battery percentage, charging state, or voltage.
                self.receiver?(.information(request: request, device: device, value: .init(
                    batteryPercent: percent, charging: charging, batteryVoltageMillivolts: voltage,
                    bluetoothFirmware: "", cameraFirmware: "")))
                self.sdk.getJLSoftver { [weak self] version in
                    let bluetoothVersion = String(version.ver.prefix(120))
                    Task { @MainActor in
                        guard let self, self.validRead(device, request, ticket) else { return }
                        self.sdk.getQZSoftver { [weak self] cameraVersion in
                            let camera = String(cameraVersion.ver.prefix(120))
                            Task { @MainActor in
                                guard let self, self.validRead(device, request, ticket) else { return }
                                self.readTicket = nil
                                self.receiver?(.firmware(request: request, device: device,
                                    bluetooth: bluetoothVersion, camera: camera))
                            }
                        }
                    }
                }
            }
        }
    }
    func cancelRead() { readTicket = nil }
    /// 안경이 보는 클래식 블루투스(소리·마이크) 연결 상태를 읽는다 (#414). 1=붙음, 0=끊김. 상태를 바꾸는 명령은 보내지 않는다.
    func readAudioLink() {
        guard active, let device = readyPeripheral, validDevice(device) else { return }
        let ticket = lifetime
        sdk.getBtConnectType { [weak self] info in
            let raw = info.type.rawValue
            Task { @MainActor in
                guard let self, self.active, self.lifetime == ticket, self.readyPeripheral == device else { return }
                self.bluetoothLog("bt classic connected=\(raw)")
                self.receiver?(.audioLink(device: device, connected: raw == 1))
            }
        }
    }
    /// Callback admission only. The future transport owner must confirm command
    /// mode/start and serialized stop before using this; never label bind as ready.
    func bindPCM(device: UUID, channel: GlassesPCMChannel,
                 receive: @escaping @MainActor (GlassesPCMFrame) -> Void,
                 failure: @escaping @MainActor (GlassesPCMFailure) -> Void) -> UUID? {
        guard visualRequest == nil, blockedVisualLink != linkEpoch, storedRequest == nil, blockedStoredLink != linkEpoch, captureOwner == nil, fileRequest == nil, liveRequest == nil, blockedLiveLink != linkEpoch, blockedFileLink != linkEpoch, validDevice(device) else { return nil }
        return pcmRelay.bind(channel: channel, receive: receive, fail: failure)
    }
    func unbindPCM(_ id: UUID) { pcmRelay.close(id: id) }
    var conversationCaptureAvailable: Bool {
        guard visualRequest == nil, blockedVisualLink != linkEpoch,
              storedRequest == nil, blockedStoredLink != linkEpoch, captureOwner == nil,
              mediaRequest == nil, fileRequest == nil, liveRequest == nil,
              blockedLiveLink != linkEpoch, blockedFileLink != linkEpoch,
              let device = readyPeripheral, validDevice(device), blockedCaptureDevice != device else { return false }
        return true
    }
    func openCapture(receive: @escaping @MainActor (GlassesCaptureEvent) -> Void) throws -> UUID {
        try openCapture(recovering: false, receive: receive)
    }
    var requiresCaptureResynchronization: Bool {
        guard let device = readyPeripheral else { return false }
        return blockedCaptureDevice == device
    }
    func openCapture(recovering: Bool, receive: @escaping @MainActor (GlassesCaptureEvent) -> Void) throws -> UUID {
        guard visualRequest == nil, blockedVisualLink != linkEpoch, storedRequest == nil, blockedStoredLink != linkEpoch, captureOwner == nil, mediaRequest == nil, fileRequest == nil, liveRequest == nil, blockedLiveLink != linkEpoch, blockedFileLink != linkEpoch, let device = readyPeripheral, validDevice(device),
              blockedCaptureDevice != device || recovering else { throw VoiceFailure.interrupted }
        pcmRelay.close()
        let id = captureRelay.bind(receive)
        captureOwner = id; captureDevice = device; captureLinkEpoch = linkEpoch; captureReceiver = receive
        return id
    }
    func sendCapture(_ command: GlassesCaptureCommand, owner: UUID) throws {
        guard captureOwner == owner, let device = captureDevice, validDevice(device),
              let action = CRPAudioAction(rawValue: command.rawValue) else { throw VoiceFailure.interrupted }
        // Only the two reviewed DNS actions are expressible by this Core enum.
        // #366: 안경의 "오디오 시작"이 앱 명령의 응답일 수 있는 것은 마이크 켜기 뒤뿐이다. 끄기 명령까지 기록했더니
        // (로그 12-04 15:36) 대기모드 종료 버튼 직후 펌웨어 AI가 혼자 다시 켜진 신호를 끄기 1.8초 뒤라는 이유로 앱 응답으로 보고
        // 다시 끄지 않았다. 펌웨어 AI가 안경 오디오를 잡은 채 "대화를 종료합니다."를 틀어 앞부분이 들리지 않았다.
        lastAppCaptureCommand = command == .start ? .now : nil
        sdk.setAudioCtrl(model: CRPAudioCtrl(action: action))
    }
    func closeCapture(owner: UUID, stopObserved: Bool) {
        guard captureOwner == owner else { return }
        if !stopObserved, captureLinkEpoch == linkEpoch { blockedCaptureDevice = captureDevice }
        else if blockedCaptureDevice == captureDevice { blockedCaptureDevice = nil }
        captureRelay.close(id: owner); captureOwner = nil; captureDevice = nil; captureLinkEpoch = nil; captureReceiver = nil
        // No purge here: quiet callbacks do not prove the private decoder drained.
    }
    /// #393: link loss reports `.glassesDisconnected` so the user sees glasses guidance
    /// instead of a generic audio message; app lifecycle stops keep `.interrupted`.
    private func interruptCapture(_ failure: VoiceFailure = .glassesDisconnected) {
        guard captureOwner != nil else { return }
        captureReceiver?(.fault(failure))
    }
    /// Capture owner calls only after its SDK stop/decoder-quiescence barrier.
    func purgeStoppedAudioScratch() throws {
        guard let audioScratch else { throw VendorAudioScratchFailure.storage }
        _ = try audioScratch.purge()
    }
    private func monitorScratch(ticket: UUID) {
        scratchMonitor?.cancel()
        scratchMonitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard let self, self.active, self.lifetime == ticket else { return }
                do { try self.audioScratch?.protectExisting() }
                catch { self.receiver?(.preparationFailed); return }
            }
        }
    }
    func suspend() {
        interruptFileLink(sendExit: true)
        interruptLiveLink(sendExit: true)
        // Notify while the link is still usable so the capture owner can dispatch
        // its scoped stop. Missing response is later latched as an unobserved stop.
        interruptCapture(.interrupted); captureRelay.close()
        if let pending = mediaRequest { cancelMediaSettings(request: pending.id); pending.complete(.failure(.disconnected)) }
        pcmRelay.close()
        scratchMonitor?.cancel(); scratchMonitor = nil
        invalidateStoredConnection()
        active = false; lifetime = UUID(); receiver = nil
        lastPhysicalDialogueStart = nil; physicalDialogueStatus = false; physicalDialogueOffSince = nil; lastFirmwareExitRequest = nil; lastAppCaptureCommand = nil; lastFirmwareAIStart = nil
        physicalExitPending = false; physicalExitConfirmed = false
        clearCameraPhotoObserver()
        cancelRead(); stopScan()
        readyPeripheral = nil
        // Keep SDK identity and physical pairing. It has no documented safe
        // disconnect method; remove() means unbinding, not foreground cleanup.
    }

    fileprivate func stateChanged(raw: Int, lifetime ticket: UUID) {
        guard active, lifetime == ticket, let state = CRPState(rawValue: raw) else { return }
        bluetoothLog("SDK link state=\(state)")
        if state == .connected || state == .syncSuccess,
           let current = sdk.currentCRPDiscovery, current.remotePeripheral.state == .connected {
            readyPeripheral = current.remotePeripheral.identifier
            if state == .syncSuccess { videoOrientationAppliedDevice = nil }
        }
        if state == .disconnected || state == .unbind {
            pendingReconnect = nil
            videoOrientationAppliedDevice = nil
            cameraObserverConnectionLost()
            invalidateStoredConnection()
            interruptFileLink(sendExit: false); interruptLiveLink(sendExit: false); interruptCapture(); pcmRelay.close(); readyPeripheral = nil; cancelRead()
            linkEpoch = UUID(); blockedCaptureDevice = nil
        }
        observeCurrentLink()
    }

    fileprivate func vendorBluetoothChanged(raw: Int, lifetime ticket: UUID) {
        guard active, lifetime == ticket, let state = CRPBluetoothState(rawValue: raw) else { return }
        bluetoothLog("SDK Bluetooth state=\(state)")
        if state == .poweredOn {
            sdkBluetoothReady = true
            if let monitor { powerChanged(monitor.state) }
            return
        }
        if sdkBluetoothReady { reconnectAttemptedForLifetime = nil }
        sdkBluetoothReady = false
        if monitor?.state == .poweredOn {
            bluetoothLog("ignoring SDK non-ready state while CoreBluetooth remains poweredOn")
            return
        }
        let wasReady = bluetooth == .ready
        switch state {
        case .unauthorized: bluetooth = .denied
        case .poweredOff: bluetooth = .poweredOff
        case .unsupported: bluetooth = .unsupported
        default: bluetooth = .unknown
        }
        if bluetooth != .ready {
            if wasReady { reconnectAttemptedForLifetime = nil }
            invalidateStoredConnection(); interruptFileLink(sendExit: false); interruptLiveLink(sendExit: false); interruptCapture(); pcmRelay.close(); readyPeripheral = nil
        }
        receiver?(.bluetooth(bluetooth))
    }
    private func powerChanged(_ state: CBManagerState) {
        guard active else { return }
        bluetoothLog("CoreBluetooth state=\(state), SDK ready=\(sdkBluetoothReady)")
        let wasReady = bluetooth == .ready
        switch state {
        case .poweredOn: bluetooth = .ready
        case .poweredOff: bluetooth = .poweredOff
        case .unauthorized: bluetooth = .denied
        case .unsupported: bluetooth = .unsupported
        default: bluetooth = .unknown
        }
        if bluetooth != .ready {
            if state == .poweredOff || state == .unauthorized || state == .unsupported { sdkBluetoothReady = false }
            if wasReady { reconnectAttemptedForLifetime = nil }
            invalidateStoredConnection(); interruptFileLink(sendExit: false); interruptLiveLink(sendExit: false); interruptCapture(); pcmRelay.close(); readyPeripheral = nil
        }
        receiver?(.bluetooth(bluetooth))
        if bluetooth == .ready, let scanTicket { startSDKScan(scanTicket) } else if bluetooth == .ready, sdkBluetoothReady, reconnectAttemptedForLifetime != lifetime {
            reconnectAttemptedForLifetime = lifetime
            // Wait for both Bluetooth managers before asking the SDK to restore its saved binding.
            if scanTicket == nil, connectedM08Discovery() == nil {
                let paired = sdk.connectedPeripherial().filter { SupportedGlassesModel.matches($0.name) }
                if paired.count == 1, paired[0].state == .disconnected {
                    bluetoothLog("connecting already paired M08 through SDK")
                    let discovery = CRPDiscovery(remotePeripheral: paired[0], mac: "")
                    pendingReconnect = discovery
                    sdk.connect(discovery)
                } else {
                    bluetoothLog("requesting SDK saved-connection restore")
                    sdk.reConnet()
                }
            }
            observeLink()
        }
    }
    private func validDevice(_ id: UUID) -> Bool {
        active && bluetooth == .ready && readyPeripheral == id && connectedM08Discovery()?.remotePeripheral.identifier == id
    }
    private func validRead(_ device: UUID, _ request: UUID, _ ticket: UUID) -> Bool {
        lifetime == ticket && readTicket == request && validDevice(device)
    }
    func readBatteryForAlert(device: UUID, receive: @escaping @MainActor (Int, Bool) -> Void) {
        guard validDevice(device) else { return }
        let ticket = lifetime
        sdk.getBattery { [weak self] info in
            let percent = Int(info.lvl), charging = info.charging
            Task { @MainActor in
                guard let self, self.lifetime == ticket, self.validDevice(device),
                      (0...100).contains(percent) else { return }
                self.batterySample = (.init(device: device, connection: self.controlConnectionEpoch),
                                      percent, ContinuousClock.now)
                receive(percent, charging)
            }
        }
    }
    private func row(_ value: CRPDiscovery) -> NearbyGlasses {
        let name = advertisedName(of: value)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return NearbyGlasses(id: value.remotePeripheral.identifier,
            name: name.isEmpty ? "이름 없는 안경" : name, rssi: value.RSSI)
    }
    private func advertisedName(of discovery: CRPDiscovery) -> String? {
        let names = [discovery.localName, discovery.kCABAdvidataLocalName, discovery.remotePeripheral.name]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return names.first(where: SupportedGlassesModel.matches) ?? names.first
    }
    /// The SDK may already hold a connected peripheral while its last discovery
    /// object is absent or stale. Reuse that connection instead of reconnecting.
    private func connectedM08Discovery() -> CRPDiscovery? {
        if let current = sdk.currentCRPDiscovery,
           current.remotePeripheral.state == .connected,
           SupportedGlassesModel.matches(advertisedName(of: current)) {
            return current
        }
        guard let peripheral = sdk.connectedPeripherial().first(where: {
            $0.state == .connected && SupportedGlassesModel.matches($0.name)
        }) else { return nil }
        return CRPDiscovery(remotePeripheral: peripheral, mac: "")
    }
    private func acceptDiscoveries(_ values: [CRPDiscovery], scan: UUID) {
        var rows: [NearbyGlasses] = []
        for value in values {
            guard SupportedGlassesModel.matches(advertisedName(of: value)) else { continue }
            let device = row(value)
            guard discoveries[device.id] != nil || discoveries.count < 64 else { continue }
            discoveries[device.id] = value; rows.append(device)
        }
        receiver?(.discovered(scan: scan, devices: rows))
    }
}

private final class VendorDelegateProxy: NSObject, CRPManagerDelegate {
    private weak var owner: VendorGlassesDriver?
    private let lifetime: UUID
    private let pcmRelay: VendorPCMRelay
    private let captureRelay: VendorCaptureRelay
    private let visualRelay: VendorVisualPhotoRelay
    init(owner: VendorGlassesDriver, lifetime: UUID, pcmRelay: VendorPCMRelay, captureRelay: VendorCaptureRelay, visualRelay: VendorVisualPhotoRelay) {
        self.owner = owner; self.lifetime = lifetime; self.pcmRelay = pcmRelay; self.captureRelay = captureRelay; self.visualRelay = visualRelay
    }
    func didState(_ state: CRPState) {
        let raw = state.rawValue; let ticket = lifetime
        Task { @MainActor [weak owner] in owner?.stateChanged(raw: raw, lifetime: ticket) }
    }
    func didBluetoothState(_ state: CRPBluetoothState) {
        let raw = state.rawValue; let ticket = lifetime
        Task { @MainActor [weak owner] in owner?.vendorBluetoothChanged(raw: raw, lifetime: ticket) }
    }
    func receiveOTA(state: CRPOTAState) {}
    func receiveAudioState(_ state: CRPAudioCtrl) {
        let action = state.action.rawValue
        #if DEBUG
        NSLog("[TanosiBLE] SDK audio action=%ld", action)
        #endif
        let ticket = lifetime
        Task { @MainActor [weak owner] in owner?.physicalAudioAction(action, lifetime: ticket) }
        assert(CRPAudioAction.audioStart.rawValue != GlassesCaptureCommand.start.rawValue)
        assert(CRPAudioAction.audioStop.rawValue != GlassesCaptureCommand.stop.rawValue)
        // Firmware AI dialogue stop can arrive after DNS capture starts; it is not a DNS failure.
        if action != CRPAudioAction.audioStop.rawValue &&
           action != CRPAudioAction.audioStart.rawValue &&
           action != CRPAudioAction.audioCancel.rawValue {
            captureRelay.push(.state(action))
        }
        if action == CRPAudioAction.audioStart.rawValue {
            Task { @MainActor [weak owner] in owner?.physicalAudioStartReceived(lifetime: ticket) }
        }
    }
    func receiveAudioData(frameIndex: Int, data: Data) {
        pcmRelay.push(channel: .dialogue, index: frameIndex, data: data)
        captureRelay.push(.otherAudio)
        guard !data.isEmpty else { return }
        let ticket = lifetime
        Task { @MainActor [weak owner] in owner?.physicalConversationAudioReceived(lifetime: ticket) }
    }
    func receiveAIGreetingWord(_ intention: CRPAiDialogueIntention) {
        let type = intention.type.rawValue, ticket = lifetime
        #if DEBUG
        NSLog("[TanosiBLE] SDK AI greeting intention=%ld", type)
        #endif
        // The SDK declares ordinary AI intent as raw value 0; this binary does not import its case name.
        guard type == 0 else { return }
        Task { @MainActor [weak owner] in
            guard let owner else { return }
            owner.physicalConversationStarted(lifetime: ticket, signal: .firmwareAI(settled: owner.firmwareAISettled()))
        }
    }
    func receiveTranslateAudioData(frameIndex: Int, data: Data) {
        pcmRelay.push(channel: .translation, index: frameIndex, data: data)
        captureRelay.push(.pcm(index: frameIndex, data: data))
    }
    func receiveActionResult(actionResult: CRPActionResult) {
        let code = actionResult.code; let observedAt = ContinuousClock.now; let ticket = lifetime
        Task { @MainActor [weak owner] in
            owner?.fileActionResult(code, observedAt: observedAt, lifetime: ticket)
            owner?.liveActionResult(code, observedAt: observedAt, lifetime: ticket)
        }
    }
    func receiveFileBaseUrl(fileUrlBase: CRPFileUrlBase) {
        let raw = fileUrlBase.urlBase; let observedAt = ContinuousClock.now; let ticket = lifetime
        Task { @MainActor [weak owner] in
            owner?.fileBaseURL(raw, observedAt: observedAt, lifetime: ticket)
            owner?.liveStreamURL(raw, observedAt: observedAt, lifetime: ticket)
        }
    }
    func receiveAirecognitionImageData(data: Data) {
        #if DEBUG
        NSLog("[TanosiBLE] SDK camera image callback; bytes=%ld", data.count)
        #endif
        visualRelay.push(data,lifetime:lifetime)
    }
    func receiveACKError(errorCode: CRPACKError) {
        // Kept in release builds: a rejected command can end a live interpretation capture.
        NSLog("[TanosiBLE] SDK ACK error code=%ld", errorCode.rawValue)
        let observedAt = ContinuousClock.now; let ticket = lifetime
        Task { @MainActor [weak owner] in
            owner?.fileActionResult(UInt32(errorCode.rawValue), observedAt: observedAt, lifetime: ticket)
            owner?.liveActionResult(UInt32(errorCode.rawValue), observedAt: observedAt, lifetime: ticket)
        }
        // The SDK does not say which command failed; often it is a file, live or settings
        // request. The capture policy decides whether this ends the translation capture.
        captureRelay.push(.commandError)
    }
    func receiveRunningStatus(status: CRPRunningStatus) {
        let takingPhoto = status.takePicture
        let aiDialogue = status.aiDialogue
        let otherBusy = status.takePicture || status.aiVisual || status.audioRecording || status.videoRecording ||
            status.livingMode || status.simuInterpretation || status.aiDialogue || status.slaveOta || status.jieliOta
// M08E can leave takePicture true after saving; it cannot gate later file imports.
let fileOtherBusy = status.aiVisual || status.audioRecording || status.videoRecording ||
status.livingMode || status.simuInterpretation || status.aiDialogue || status.slaveOta || status.jieliOta
        let videoRecording = status.videoRecording
        let storedOtherBusy = status.takePicture || status.aiVisual || status.audioRecording || status.fileSync ||
            status.livingMode || status.simuInterpretation || status.aiDialogue || status.slaveOta || status.jieliOta
        let fileSync = status.fileSync
        let livingMode = status.livingMode
        let liveOtherBusy = status.takePicture || status.aiVisual ||
            status.fileSync || status.slaveOta || status.jieliOta
        // The glasses' microphone work (a TANOCI AI conversation, its wake word standby, the button's AI dialogue).
        // It ends a YouTube live, but not the time machine (#337): the conversation keeps running with it.
        let liveAudioBusy = status.audioRecording || status.simuInterpretation || status.aiDialogue
        let visualOtherBusy = status.audioRecording || status.videoRecording || status.fileSync || status.livingMode ||
            status.simuInterpretation || status.aiDialogue || status.slaveOta || status.jieliOta
        let observedAt = ContinuousClock.now; let ticket = lifetime
        Task { @MainActor [weak owner] in
            owner?.physicalDialogueStatusChanged(aiDialogue, lifetime: ticket)
            let allowRecording = owner?.allowsVideoRecordingDuringLive == true
            owner?.cameraShutterStatus(takingPhoto: takingPhoto, fileSync: fileSync, lifetime: ticket)
            owner?.visualStatus(takingPhoto:takingPhoto,aiVisual:status.aiVisual,otherBusy:visualOtherBusy,observedAt:observedAt,lifetime:ticket)
            owner?.storedStatus(recording: videoRecording, otherBusy: storedOtherBusy, observedAt: observedAt, lifetime: ticket)
            owner?.mediaStatus(busy: otherBusy || fileSync, observedAt: observedAt, lifetime: ticket)
owner?.fileStatus(fileSync: fileSync, otherBusy: fileOtherBusy, observedAt: observedAt, lifetime: ticket)
            owner?.liveStatus(livingMode: livingMode || (allowRecording && videoRecording),
                              otherBusy: liveOtherBusy || ((videoRecording || liveAudioBusy) && !allowRecording),
                              observedAt: observedAt, lifetime: ticket)
        }
    }
    func deviceClearPair() {
        #if DEBUG
        NSLog("[TanosiBLE] SDK device pair info cleared")
        #endif
    }
    func receiveButtonTouch(_ value: CRPKeyEventReport) {
        let key = value.key.rawValue, action = value.action.rawValue, ticket = lifetime
        #if DEBUG
        NSLog("[TanosiBLE] physical key=%ld action=%ld", key, action)
        #endif
        Task { @MainActor [weak owner] in owner?.physicalButtonTouch(key: key, action: action, lifetime: ticket) }
    }
    func receiveSDKLog(_ logStr: String) {
        // 안경의 클래식 블루투스 연결 상태 알림이다(버튼 신호 아님, #397). SDK는 이 패킷을 해석하지 않아 원문으로만 알 수 있다.
        if logStr.contains("nsdata = 4d 59 02 00 02 18 08 0") {
            let ticket = lifetime, connected = logStr.contains("nsdata = 4d 59 02 00 02 18 08 01")
            Task { @MainActor [weak owner] in owner?.classicBluetoothLinkChanged(connected: connected, lifetime: ticket) }
        }
        #if DEBUG
        let value = logStr.lowercased()
        // SDK 로그는 연결·오류·시간 초과처럼 원인 분석에 필요한 줄만 남긴다 (#365). 1초마다 오는 상태 조회,
        // 오디오 프레임(초당 10여 줄), 전송 대기열 줄까지 모두 찍어 콘솔이 읽을 수 없을 만큼 많았다.
        let useful = ["connect", "error", "fail", "超时", "timeout", "willrestorestate", "voicewakeup", "02 00 02 18"]
        // #366 진단: 안경이 보낸 패킷 원문은 음성 데이터(03 06)만 빼고 남긴다.
        let packet = value.range(of: "nsdata = 4d 59 ").map { String(value[$0.upperBound...].prefix(11)) }
        let rawPacket = packet.map { !$0.hasSuffix("03 06") } ?? false
        guard rawPacket || useful.contains(where: { value.contains($0) }) else { return }
        // Wi-Fi 비밀번호 등이 든 줄은 가린다.
        if ["pwd", "password", "passwd", "ssid", "token", "key"].contains(where: { value.contains($0) }) {
            NSLog("[TanosiBLE] SDK log (redacted, %d chars)", logStr.count)
        } else {
            NSLog("[TanosiBLE] SDK log: %@", String(logStr.prefix(220)))
        }
        #endif
    }
}

private final class BluetoothPowerObserver: NSObject, CBCentralManagerDelegate {
    var onState: (@MainActor (CBManagerState) -> Void)?
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor [weak self] in self?.onState?(state) }
    }
}
#else
@MainActor final class VendorGlassesDriver: LiveGlassesDriver, GlassesCapturePort, GlassesMediaSettingsPort, GlassesFileLinkPort, GlassesLiveLinkPort, GlassesVisualPhotoPort, GlassesVoiceWakePort {
    var allowsVideoRecordingDuringLive = false
    var onPhysicalConversationStart: (@MainActor () -> Bool)?
    /// 대화가 진행 중인지 (#366). 대화 중에만 앱 마이크 시작 신호를 무시한다. 대기모드는 예전 처리를 그대로 쓴다.
    var isPhysicalConversationRunning: (@MainActor () -> Bool)?
    /// 대화 중이거나 대기모드일 때 왼쪽 버튼을 누르면 대화를 끝낸다 (#366). 끝냈으면 true.
    var onPhysicalConversationStop: (@MainActor (PhysicalButtonSignal) -> Bool)?
    var onPhysicalCameraButton: (@MainActor (_ video: Bool) -> Void)?
    var available: Bool { false }
    var cameraPhotoPollingAllowed: @MainActor () -> Bool = { true }
    func isVoiceWakeTargetCurrent(_ target: GlassesControlTarget) -> Bool { false }
    func readVoiceWake(target: GlassesControlTarget, request: UUID, complete: @escaping @MainActor (Result<Bool, GlassesVoiceWakeFailure>) -> Void) throws { throw GlassesVoiceWakeFailure.disconnected }
    func writeVoiceWake(target: GlassesControlTarget, enabled: Bool) throws { throw GlassesVoiceWakeFailure.disconnected }
    func cancelVoiceWake(request: UUID) {}
    func visualPhoto(target: GlassesControlTarget) async throws -> Data { throw GlassesVisualPhotoFailure.unavailable }
    func observeVisualPhotos(target: GlassesControlTarget, receive: @escaping @MainActor @Sendable (GlassesCameraEvent) -> Void) -> UUID? { nil }
    func stopObservingVisualPhotos(_ id: UUID) {}
    func controlSnapshot() -> GlassesControlSnapshot { .init(target: nil) }
    func setCameraPrivacyLocked(_ value: Bool) {}
    func setVideoOrientation(_ orientation: CameraOrientation) {}
    func storedControl(target: GlassesControlTarget, action: GlassesControlAction,
                       settings: GlassesVideoSettings, orientation: CameraOrientation) async throws -> GlassesControlDispatch { .unavailable }
    func activate(receive: @escaping @MainActor (LiveGlassesEvent) -> Void) {}
    func scan(id: UUID) {}
    func stopScan() {}
    func connect(id: UUID) {}
    func observeLink() {}
    func readInformation(device: UUID, request: UUID) {}
    func readBatteryForAlert(device: UUID, receive: @escaping @MainActor (Int, Bool) -> Void) {}
    func cancelRead() {}
    func readAudioLink() {}
    func suspend() {}
    func isFileDeviceCurrent(_ device: UUID) -> Bool { false }
    func openFileLink(device: UUID, owner: UUID, ssid: String, password: String,
        receive: @escaping @MainActor (GlassesFileLinkEvent) -> Void) throws { throw GlassesFileLinkFailure.disconnected }
    func closeFileLink(owner: UUID) {}
    func isLiveDeviceCurrent(_ device: UUID) -> Bool { false }
    func openLiveLink(device: UUID, owner: UUID, ssid: String, password: String,
        receive: @escaping @MainActor (GlassesLiveLinkEvent) -> Void) throws { throw GlassesLiveLinkFailure.disconnected }
    func closeLiveLink(owner: UUID) {}
    func isMediaDeviceCurrent(_ device: UUID) -> Bool { false }
    func mediaSettings(device: UUID, request: UUID, desired: GlassesVideoSettings?,
        complete: @escaping @MainActor (Result<GlassesVideoSettings, GlassesMediaFailure>) -> Void) throws { throw GlassesMediaFailure.disconnected }
    func cancelMediaSettings(request: UUID) {}
    var conversationCaptureAvailable: Bool { false }
    var requiresCaptureResynchronization: Bool { false }
    func openCapture(receive: @escaping @MainActor (GlassesCaptureEvent) -> Void) throws -> UUID { throw VoiceFailure.audioUnavailable }
    func sendCapture(_ command: GlassesCaptureCommand, owner: UUID) throws { throw VoiceFailure.audioUnavailable }
    func closeCapture(owner: UUID, stopObserved: Bool) {}
}
#endif
