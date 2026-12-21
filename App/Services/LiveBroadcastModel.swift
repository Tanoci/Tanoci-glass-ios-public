import Foundation
import Combine
import TanosiCore

@MainActor protocol LiveBroadcastVideo: AnyObject {
    func start(device: UUID) async throws
    func select(_ mode: BroadcastPrivacy)
    func refreshPrivacy()
    func close() async -> Bool
}
extension GlassesProtectedLiveSource: LiveBroadcastVideo {}
@MainActor protocol LiveBroadcastAudio: AnyObject {
    func start(receive: @escaping @MainActor (GlassesLiveAudio.Event) -> Void) async throws
    func close() async
}
extension GlassesLiveAudio: LiveBroadcastAudio {}
@MainActor protocol LiveBroadcastPublishing: AnyObject {
    func start(target: LivePublishTarget, receive: @escaping @MainActor (LiveRTMPSPublisher.Event) -> Void) async throws
    func video(_ frame: ProtectedLiveFrame)
    func blockVideo()
    func pcm(_ packet: LiveHFPPacket)
    func setAudioRecovery(_ enabled: Bool)
    func close() async
}
extension LiveRTMPSPublisher: LiveBroadcastPublishing {}

/// Application-owned live session survives screen changes. Factory callbacks are
/// attempt-bound; retiring attempts cannot update or stop their replacements.
@MainActor final class LiveBroadcastModel: ObservableObject {
    enum Phase: Equatable { case idle, video, audio, checking, connecting, publishing, reconnecting, stopping, failed }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var message = "스트림 키를 저장한 뒤 송출을 시작해 주세요."
    @Published private(set) var previewEnabled = false
    @Published private(set) var preview: ProtectedLiveFrame?
    @Published private(set) var privacyBlocked = true
    @Published private(set) var audioReady = false
    @Published private(set) var bitrate = 0
    private var currentDevice: () -> UUID? = { nil }
    private var makeVideo: ((BroadcastPrivacy, @escaping @MainActor (GlassesProtectedLiveSource.Event) -> Void) -> any LiveBroadcastVideo)?
    private let makeAudio: () -> any LiveBroadcastAudio
    private let makePublisher: () -> any LiveBroadcastPublishing
    private let resolveTarget: () throws -> LivePublishTarget
    private let now: () -> Double
    private let pollNanoseconds: UInt64
    private let audioRetryNanoseconds: UInt64
    private let networkRetryNanoseconds: UInt64
    private let videoRetryNanoseconds: [UInt64]
    private var source: (any LiveBroadcastVideo)?
    private var microphone: (any LiveBroadcastAudio)?
    private var publisher: (any LiveBroadcastPublishing)?
    private var latest: ProtectedLiveFrame?
    private var gate = LiveBroadcastPreflight()
    private var generation = UUID()
    private var videoGeneration = UUID()
    private var videoRecovery: Task<Void, Never>?
    private var videoIncidentStarted: Double?
    private var selectedPrivacy: BroadcastPrivacy = .allFaces
    private var presenterReselectionRequired = false
    private var sourceDevice: UUID?
    private var audioGeneration = UUID()
    private var audioRecovery: Task<Void, Never>?
    private var publisherGeneration = UUID()
    private var publishTarget: LivePublishTarget?
    private var networkRecovery: Task<Void, Never>?
    private var networkAttempts = 0
    private var networkAttemptStarted: Double?
    private var startup: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    private var cleanup: Task<Void, Never>?
    private var previewSource: (any LiveBroadcastVideo)?
    private var previewStartup: Task<Void, Never>?
    private var previewWatch: Task<Void, Never>?
    private var previewCleanup: Task<Bool, Never>?
    private var previewGeneration = UUID()
    @Published private var previewTransitioning = false
    private var previewTransition: Task<Void, Never>?
    var preparingPreview: Bool { previewTransitioning || previewCleanup != nil }
    var isPreparingBroadcast: Bool {
        if previewTransitioning { return true }
        switch phase {
        case .video, .audio, .checking, .connecting: return true
        default: return false
        }
    }
    var showsBroadcastScreen: Bool {
        isPreparingBroadcast || phase == .publishing || phase == .reconnecting
    }
    var active: Bool { phase != .idle && phase != .failed }
    var publishing: Bool { phase == .publishing }
    /// Source ownership starts after real video/HFP coexistence preflight.
    /// This is separate from `publishing`, which requires a server ACK.
    var maintainsBroadcast: Bool { phase == .connecting || phase == .publishing || phase == .reconnecting }
    var statusLabel: String {
        if phase == .idle && previewEnabled { return preview == nil ? "미리보기 연결 중" : "미리보기" }
        switch phase {
        case .idle: return "대기"
        case .publishing: return "송출 중"
        case .reconnecting: return "재연결 중"
        case .failed: return "실패"
        case .stopping: return "종료 중"
        default: return "연결 중"
        }
    }
    init(activities: ActivityCoordinator,
         makeAudio: (() -> any LiveBroadcastAudio)? = nil,
         makePublisher: (() -> any LiveBroadcastPublishing)? = nil,
         resolveTarget: (() throws -> LivePublishTarget)? = nil,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         pollNanoseconds: UInt64 = 100_000_000,
         audioRetryNanoseconds: UInt64 = 1_500_000_000,
         networkRetryNanoseconds: UInt64 = 2_000_000_000,
         videoRetryNanoseconds: [UInt64] = [250_000_000, 2_000_000_000, 5_000_000_000]) {
        self.makeAudio = makeAudio ?? { GlassesLiveAudio(activities: activities) }
        self.makePublisher = makePublisher ?? { LiveRTMPSPublisher() }
        self.resolveTarget = resolveTarget ?? { try LiveStreamSettings.shared.resolve() }
        self.now = now; self.pollNanoseconds = pollNanoseconds; self.audioRetryNanoseconds = audioRetryNanoseconds
        self.networkRetryNanoseconds = networkRetryNanoseconds
        self.videoRetryNanoseconds = videoRetryNanoseconds.count == 3 ? videoRetryNanoseconds : [250_000_000, 2_000_000_000, 5_000_000_000]
    }
    func configure(currentDevice: @escaping () -> UUID?,
        makeVideo: @escaping (BroadcastPrivacy, @escaping @MainActor (GlassesProtectedLiveSource.Event) -> Void) -> any LiveBroadcastVideo) {
        guard !active else { return }; self.currentDevice = currentDevice; self.makeVideo = makeVideo
    }
    func begin(mode: BroadcastPrivacy) {
        if previewSource != nil || previewCleanup != nil {
            guard !previewTransitioning else { return }
            previewTransitioning = true
            let showPreview = previewEnabled
            previewTransition = Task { [weak self] in
                guard let self else { return }
                let retired = await self.stopPreviewSource()
                self.previewTransitioning = false
                self.previewTransition = nil
                guard !Task.isCancelled else { return }
                guard retired else {
                    self.phase = .failed
                    self.message = "안경 미리보기 종료를 확인하지 못했어요. 안경을 다시 연결해 주세요."
                    return
                }
                self.setPreview(showPreview)
                self.begin(mode: mode)
            }
            return
        }
        guard !active, cleanup == nil else { return }
        guard let device = currentDevice(), let makeVideo else {
            phase = .failed; message = "실제 안경을 먼저 연결해 주세요."; return
        }
        let target: LivePublishTarget
        do { target = try resolveTarget() }
        catch { phase = .failed; message = (error as? LiveStreamTargetFailure)?.message ?? "송출 설정을 읽지 못했어요."; return }
        generation = UUID(); audioGeneration = UUID(); let ticket = generation
        videoGeneration = UUID(); let videoTicket = videoGeneration
        sourceDevice = device; selectedPrivacy = mode; presenterReselectionRequired = false; videoIncidentStarted = nil
        publisherGeneration = UUID(); publishTarget = target; networkAttempts = 0; networkAttemptStarted = nil
        gate = LiveBroadcastPreflight(); latest = nil; preview = nil; privacyBlocked = true
        audioReady = false; bitrate = 0; phase = .video; message = "안경 방송 영상을 연결하고 있어요."
        let video = makeVideo(mode) { [weak self] event in self?.videoEvent(event, ticket: ticket, videoTicket: videoTicket) }
        source = video
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isCurrent(ticket) else { return }
                if self.currentDevice() != device { self.fail("안경 연결이 끊겨 방송을 종료합니다.", ticket: ticket); return }
                if let started = self.videoIncidentStarted, self.now() - started >= 120 {
                    self.fail("안경 영상 복구 시간이 초과되어 방송을 종료합니다. 안경 연결을 확인해 주세요.", ticket: ticket); return
                }
                if let started = self.networkAttemptStarted, self.now() - started >= 20 {
                    self.fail("유튜브 재연결 응답이 오래 없어 방송을 종료합니다.", ticket: ticket); return
                }
                if let latest = self.latest, self.now() - latest.sourceReceivedAt > 1.5 {
                    self.blockPrivacy()
                }
                do { try await Task.sleep(nanoseconds: self.pollNanoseconds) } catch { return }
            }
        }
        startup = Task { [weak self] in
            guard let self else { return }
            do {
                try await video.start(device: device)
                LiveDiagnostics.record("broadcast video ready")
                try self.require(ticket)
                self.phase = .audio; self.message = "안경 마이크 입력을 확인하고 있어요."
                let microphone = self.makeAudio(); self.microphone = microphone
                let audioTicket = self.audioGeneration
                LiveDiagnostics.record("broadcast audio starting")
                try await microphone.start { [weak self] event in self?.audioEvent(event, ticket: ticket, audioTicket: audioTicket) }
                LiveDiagnostics.record("broadcast audio ready")
                try self.require(ticket)
                self.phase = .checking; self.message = "안경 영상과 마이크가 함께 유지되는지 확인하고 있어요."
                let deadline = self.now() + 30
                while true {
                    try self.require(ticket)
                    let state = self.gate.tick(now: self.now())
                    if state == .ready { break }
                    if state == .failed || self.now() >= deadline {
                        throw LiveStartupFailure.preflight
                    }
                    try await Task.sleep(nanoseconds: self.pollNanoseconds)
                }
                try self.require(ticket)
                self.phase = .connecting; self.message = "송출 서버에 연결하고 있어요."
                let publisher = self.makePublisher(); self.publisher = publisher
                let publisherTicket = self.publisherGeneration
                try await publisher.start(target: target) { [weak self] event in
                    self?.publisherEvent(event, ticket: ticket, publisherTicket: publisherTicket)
                }
                try self.require(ticket)
                // This contract requires the transport's publish ACK event. A
                // method return alone must not invent a successful broadcast.
                guard self.publishing || self.networkRecovery != nil else { throw LiveStartupFailure.transport }
                if let latest = self.latest { publisher.video(latest) }
            } catch {
                guard self.isCurrent(ticket) else { return }
                if self.phase == .reconnecting, self.networkRecovery != nil { return }
                if self.phase == .connecting, let failure = error as? LivePublishFailure, failure.retryable {
                    self.recoverNetwork(ticket: ticket); return
                }
                let detail: String
                if let failure = error as? LivePublishFailure {
                    detail = failure.message
                } else if let failure = error as? LiveHFPFailure, failure == .permissionDenied {
                    detail = "안경 마이크 사용 권한이 없습니다. 설정에서 마이크 권한을 허용해 주세요."
                } else if error is LiveHFPFailure {
                    detail = "M08 계열 안경 마이크를 확인하지 못해 방송을 시작하지 않습니다."
                } else if error as? LiveStartupFailure == .preflight {
                    detail = "안경 영상·마이크 또는 얼굴 보호 준비를 확인하지 못해 방송을 시작하지 않았어요."
                } else if let failure = error as? GlassesLiveLinkFailure {
                    detail = failure.message
                } else if let failure = error as? GlassesHotspotFailure {
                    detail = failure.message
                } else if let failure = error as? GlassesStreamFailure {
                    detail = failure.message
                } else if error is ActivityFailure {
                    detail = "다른 기능이 안경이나 마이크를 사용 중이에요. 해당 기능을 종료한 뒤 다시 시도해 주세요."
                } else { detail = "방송 연결을 완료하지 못했어요. 안경과 인터넷 연결을 확인해 주세요." }
                self.fail(detail, ticket: ticket)
            }
        }
    }
    func stop(reason: String? = nil) async {
        previewTransition?.cancel()
        if previewSource != nil || previewCleanup != nil { await stopPreviewSource() }
        previewTransition = nil; previewTransitioning = false
        if let cleanup { await cleanup.value; return }
        guard active || source != nil || microphone != nil || publisher != nil else { return }
        generation = UUID(); audioGeneration = UUID(); phase = .stopping; message = "방송 연결을 종료하고 있어요."
        videoGeneration = UUID(); videoRecovery?.cancel(); videoRecovery = nil
        videoIncidentStarted = nil; sourceDevice = nil
        audioRecovery?.cancel(); audioRecovery = nil
        publisherGeneration = UUID(); networkRecovery?.cancel(); networkRecovery = nil
        publishTarget = nil; networkAttemptStarted = nil
        startup?.cancel(); startup = nil; watch?.cancel(); watch = nil
        latest = nil; preview = nil; privacyBlocked = true; audioReady = false; bitrate = 0
        publisher?.blockVideo()
        let video = source, audio = microphone, transport = publisher
        cleanup = Task { [self] in
            let networkStop = Task { await transport?.close() }
            // Retire HFP before leaving the glasses LIVE mode, as Android does.
            await audio?.close()
            let confirmed = await video?.close() ?? true
            await networkStop.value
            source = nil; microphone = nil; publisher = nil
            if !confirmed {
                phase = .failed; message = "안경 방송 종료를 확인하지 못했어요. 안경을 다시 연결한 뒤 시도해 주세요."
            } else if let reason { phase = .failed; message = reason }
            else { phase = .idle; message = "방송을 종료했어요." }
        }
        await cleanup?.value; cleanup = nil
    }
    func setPreview(_ enabled: Bool) {
        previewEnabled = enabled
        if enabled, let latest, !privacyBlocked, now() - latest.sourceReceivedAt <= 1.5 { preview = latest }
        else { preview = nil }
        if !enabled, previewSource != nil { Task { await stopPreviewSource() } }
    }
    func startPreview(mode: BroadcastPrivacy) {
        guard !preparingPreview else { return }
        if active || previewSource != nil { setPreview(true); return }
        guard cleanup == nil else { message = "이전 방송을 종료하고 있어요."; return }
        guard let device = currentDevice(), let makeVideo else {
            phase = .failed; message = "실제 안경을 먼저 연결해 주세요."; return
        }
        phase = .idle
        setPreview(true)
        privacyBlocked = true
        message = "안경 방송 미리보기를 연결하고 있어요."
        previewGeneration = UUID()
        let ticket = previewGeneration
        let video = makeVideo(mode) { [weak self] event in
            guard let self, self.previewGeneration == ticket, self.previewEnabled else { return }
            switch event {
            case .frame(let frame):
                let fresh = frame.sourceReceivedAt.isFinite && frame.sourceReceivedAt <= self.now() && self.now() - frame.sourceReceivedAt <= 1.5
                self.privacyBlocked = !fresh || frame.plan.blockFrame
                self.preview = self.privacyBlocked ? nil : frame
                if !self.privacyBlocked { self.message = "안경 방송 미리보기 준비됨" }
            case .blocked:
                self.privacyBlocked = true; self.preview = nil
            case .failed(let failure):
                self.phase = .failed
                self.message = failure.message
                Task { await self.stopPreviewSource() }
            }
        }
        previewSource = video
        previewWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.previewGeneration == ticket else { return }
                if self.currentDevice() != device {
                    self.phase = .failed
                    self.message = "안경 연결이 끊겨 미리보기를 종료했어요."
                    await self.stopPreviewSource()
                    return
                }
                if let preview = self.preview, self.now() - preview.sourceReceivedAt > 1.5 {
                    self.preview = nil; self.privacyBlocked = true
                }
                do { try await Task.sleep(nanoseconds: self.pollNanoseconds) } catch { return }
            }
        }
        previewStartup = Task { [weak self] in
            do { try await video.start(device: device) }
            catch {
                guard let self, self.previewGeneration == ticket else { return }
                self.phase = .failed
            if let failure = error as? GlassesLiveLinkFailure { self.message = failure.message }
            else if let failure = error as? GlassesHotspotFailure { self.message = failure.message }
            else if let failure = error as? GlassesStreamFailure { self.message = failure.message }
            else { self.message = "안경 미리보기를 시작하지 못했어요. 연결을 확인해 주세요." }
                await self.stopPreviewSource()
            }
        }
    }
    @discardableResult private func stopPreviewSource() async -> Bool {
        if let previewCleanup {
            let retired = await previewCleanup.value
            while self.previewCleanup != nil { await Task.yield() }
            return retired
        }
        previewGeneration = UUID()
        previewWatch?.cancel(); previewWatch = nil
        preview = nil; privacyBlocked = true; previewEnabled = false
        let video = previewSource
        previewCleanup = Task { await video?.close() ?? true }
        let retired = await previewCleanup?.value ?? true
        previewStartup?.cancel(); previewStartup = nil
        previewSource = nil; previewCleanup = nil
        return retired
    }
    func selectPrivacy(_ mode: BroadcastPrivacy) {
        selectedPrivacy = mode; presenterReselectionRequired = false
        blockPrivacy(); source?.select(mode); previewSource?.select(mode)
    }
    private func blockPrivacy() {
        latest = nil; preview = nil; privacyBlocked = true; gate.blockPrivacy(); publisher?.blockVideo()
    }
    private func videoEvent(_ event: GlassesProtectedLiveSource.Event, ticket: UUID, videoTicket: UUID) {
        guard isCurrent(ticket), videoGeneration == videoTicket else { return }
        switch event {
        case .frame(let frame):
            let fresh = frame.sourceReceivedAt.isFinite && frame.sourceReceivedAt <= now() && now() - frame.sourceReceivedAt <= 1.5
            guard fresh, !presenterReselectionRequired else { blockPrivacy(); return }
            guard phase != .reconnecting else { return }
            if !maintainsBroadcast { gate.video(receivedAt: frame.sourceReceivedAt, privacyReady: !frame.plan.blockFrame, now: now()) }
            privacyBlocked = frame.plan.blockFrame; latest = frame.plan.blockFrame ? nil : frame
            preview = previewEnabled ? latest : nil
            if frame.plan.blockFrame { publisher?.blockVideo() } else { publisher?.video(frame) }
        case .blocked: blockPrivacy()
        case .failed:
            if maintainsBroadcast { recoverVideo(ticket: ticket) }
            else { fail("안경 영상 연결이 끊겨 방송을 종료합니다.", ticket: ticket) }
        }
    }
    private func recoverVideo(ticket: UUID) {
        guard isCurrent(ticket), maintainsBroadcast, let device = sourceDevice, let makeVideo else { return }
        LiveDiagnostics.record("broadcast video recovery started")
        // A new camera/tracker cannot inherit the old presenter's identity.
        // Only an explicit privacy selection can authorize a new presenter.
        videoGeneration = UUID(); presenterReselectionRequired = selectedPrivacy == .centerPresenter
        blockPrivacy(); audioGeneration = UUID(); audioReady = false
        audioRecovery?.cancel(); audioRecovery = nil
        publisher?.setAudioRecovery(true)
        message = "안경 영상을 복구하고 있어요. 방송은 검정 화면과 무음으로 유지합니다."
        guard videoRecovery == nil else { return }
        videoIncidentStarted = now()
        let previousVideo = source, previousAudio = microphone
        videoRecovery = Task { [weak self] in
            guard let self else { return }
            // HFP must fully release its route before SDK LIVE can be enabled
            // again. Await both physical owners, not just a cancellation flag.
            await previousAudio?.close()
            let retired = await previousVideo?.close() ?? true
            guard self.isCurrent(ticket), !Task.isCancelled else { return }
            guard retired else { self.failVideoRetirement(ticket); return }
            for delay in self.videoRetryNanoseconds {
                do {
                    try self.require(ticket)
                    guard self.currentDevice() == device, let started = self.videoIncidentStarted,
                          self.now() - started < 120 else { throw CancellationError() }
                    try await Task.sleep(nanoseconds: delay); try self.require(ticket)
                    guard self.currentDevice() == device, let currentStart = self.videoIncidentStarted,
                          self.now() - currentStart < 120 else { throw CancellationError() }
                } catch {
                    if self.isCurrent(ticket), !Task.isCancelled { self.fail("안경 영상 복구를 계속할 수 없어 방송을 종료합니다.", ticket: ticket) }
                    return
                }
                self.videoGeneration = UUID(); let videoTicket = self.videoGeneration
                let video = makeVideo(self.selectedPrivacy) { [weak self] event in
                    self?.videoEvent(event, ticket: ticket, videoTicket: videoTicket)
                }
                self.source = video
                do {
                    // The adapter returns only after an actually decoded frame;
                    // SDK ACK, RTSP URL and PLAY success do not reset the budget.
                    try await video.start(device: device); try self.require(ticket)
                    guard self.videoGeneration == videoTicket else { throw LiveStartupFailure.video }
                    self.videoIncidentStarted = nil; self.videoRecovery = nil
                    self.recoverAudio(ticket: ticket)
                    if self.presenterReselectionRequired {
                        self.message = "안경 영상이 돌아왔어요. 중앙 모델을 다시 지정해 주세요."
                    }
                    return
                } catch {
                    guard self.isCurrent(ticket), !Task.isCancelled else { return }
                    self.videoGeneration = UUID(); self.blockPrivacy()
                    let confirmed = await video.close()
                    guard self.isCurrent(ticket), !Task.isCancelled else { return }
                    guard confirmed else { self.failVideoRetirement(ticket); return }
                }
            }
            self.fail("안경 영상을 여러 번 복구하지 못했어요. 안경을 다시 연결해 주세요.", ticket: ticket)
        }
    }
    private func failVideoRetirement(_ ticket: UUID) {
        fail("안경 방송 종료를 확인하지 못했어요. 안경을 다시 연결한 뒤 시도해 주세요.", ticket: ticket)
    }
    private func audioEvent(_ event: GlassesLiveAudio.Event, ticket: UUID, audioTicket: UUID) {
        guard isCurrent(ticket), audioGeneration == audioTicket else { return }
        switch event {
        case .pcm(let packet):
            audioReady = true
            if !maintainsBroadcast { gate.audio(capturedAt: packet.capturedAt, now: now()) }
            if audioRecovery != nil { publisher?.setAudioRecovery(false) }
            publisher?.pcm(packet)
        case .failed(let failure):
            if failure == .permissionDenied {
                fail("안경 마이크 사용 권한이 없어 방송을 종료합니다.", ticket: ticket)
            } else if maintainsBroadcast {
                audioGeneration = UUID(); audioReady = false
                publisher?.setAudioRecovery(true)
                recoverAudio(ticket: ticket)
            } else { fail("안경 마이크 입력이 끊겨 방송을 종료합니다.", ticket: ticket) }
        }
    }
    private func recoverAudio(ticket: UUID) {
        guard isCurrent(ticket), maintainsBroadcast, videoRecovery == nil, audioRecovery == nil else { return }
        message = "안경 마이크를 다시 연결하고 있어요. 방송은 무음으로 유지합니다."
        let previous = microphone
        audioRecovery = Task { [weak self] in
            guard let self else { return }
            // Never acquire a new HFP/audio-session lease before the previous
            // input's actual close barrier, including callbacks and deactivation.
            await previous?.close()
            while self.isCurrent(ticket), self.maintainsBroadcast, !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: self.audioRetryNanoseconds); try self.require(ticket) }
                catch { return }
                let microphone = self.makeAudio(); self.microphone = microphone
                self.audioGeneration = UUID(); let audioTicket = self.audioGeneration
                do {
                    try await microphone.start { [weak self] event in
                        self?.audioEvent(event, ticket: ticket, audioTicket: audioTicket)
                    }
                    try self.require(ticket)
                    guard self.audioGeneration == audioTicket, self.audioReady else { throw LiveHFPFailure.stale }
                    self.audioRecovery = nil
                    self.message = self.presenterReselectionRequired ? "안경 영상과 마이크가 돌아왔어요. 중앙 모델을 다시 지정해 주세요." :
                        (self.publishing ? "안경 마이크가 돌아왔어요. 같은 방송을 계속합니다." : "안경 마이크가 돌아왔어요. 유튜브 연결을 기다립니다.")
                    return
                } catch {
                    // A pending OS permission callback may outlive stop. The
                    // adapter close fence rejects it; it cannot mutate a new run.
                    guard self.isCurrent(ticket), !Task.isCancelled else { return }
                    self.audioGeneration = UUID(); self.audioReady = false
                    self.publisher?.setAudioRecovery(true)
                    await microphone.close()
                    guard self.isCurrent(ticket), !Task.isCancelled else { return }
                    if error as? LiveHFPFailure == .permissionDenied {
                        self.fail("안경 마이크 사용 권한이 없어 방송을 종료합니다.", ticket: ticket); return
                    }
                }
            }
        }
    }
    private func publisherEvent(_ event: LiveRTMPSPublisher.Event, ticket: UUID, publisherTicket: UUID) {
        guard isCurrent(ticket), publisherGeneration == publisherTicket else { return }
        switch event {
        case .accepted:
            guard phase == .connecting || phase == .reconnecting else { return }
            LiveDiagnostics.record("broadcast publish accepted")
            let recovered = phase == .reconnecting
            phase = .publishing; networkAttemptStarted = nil; networkAttempts = 0
            if recovered { blockPrivacy(); source?.refreshPrivacy() }
            if !audioReady { publisher?.setAudioRecovery(true) }
            message = recovered ? "유튜브 연결이 돌아왔어요. 영상 보호를 다시 확인합니다." : "송출 서버가 방송 연결을 확인했어요."
        case .bitrate(let value): bitrate = max(0, value)
        case .failed(let failure):
            LiveDiagnostics.record("broadcast publish failure=\(failure)")
            switch failure {
            case .connection, .encoderStalled, .overloaded:
                if maintainsBroadcast || phase == .connecting { recoverNetwork(ticket: ticket) }
                else { fail("송출 서버 연결을 유지하지 못해 방송을 종료합니다.", ticket: ticket) }
            default: fail(failure.message, ticket: ticket)
            }
        }
    }
    private func recoverNetwork(ticket: UUID) {
        guard isCurrent(ticket), maintainsBroadcast || phase == .connecting, let target = publishTarget else { return }
        publisherGeneration = UUID(); phase = .reconnecting; bitrate = 0; blockPrivacy()
        message = "유튜브 연결을 복구하고 있어요. 안경 영상과 마이크 연결을 유지합니다."
        guard networkRecovery == nil else { return }
        networkRecovery = Task { [weak self] in
            guard let self else { return }
            while self.isCurrent(ticket), self.phase == .reconnecting, !Task.isCancelled {
                guard self.networkAttempts < 8 else {
                    self.fail("유튜브 연결을 여러 번 복구하지 못했어요. 네트워크와 스트림 키를 확인해 주세요.", ticket: ticket); return
                }
                self.networkAttempts += 1; self.networkAttemptStarted = self.now()
                // The old publisher must finish closing before a replacement
                // can open. The key remains private to this logical session.
                await self.publisher?.close()
                do { try self.require(ticket); try await Task.sleep(nanoseconds: self.networkRetryNanoseconds); try self.require(ticket) }
                catch { return }
                let publisher = self.makePublisher(); self.publisher = publisher
                self.publisherGeneration = UUID(); let publisherTicket = self.publisherGeneration
                do {
                    try await publisher.start(target: target) { [weak self] event in
                        self?.publisherEvent(event, ticket: ticket, publisherTicket: publisherTicket)
                    }
                    try self.require(ticket)
                    guard self.publisherGeneration == publisherTicket, self.phase == .publishing else { throw LiveStartupFailure.transport }
                    self.networkRecovery = nil; return
                } catch {
                    guard self.isCurrent(ticket) else { return }
                    if let failure = error as? LivePublishFailure, !failure.retryable {
                        self.fail(failure.message, ticket: ticket); return
                    }
                    self.publisherGeneration = UUID(); self.phase = .reconnecting; self.blockPrivacy()
                    await publisher.close()
                }
            }
        }
    }
    private func isCurrent(_ ticket: UUID) -> Bool { generation == ticket && active && phase != .stopping }
    private func require(_ ticket: UUID) throws {
        try Task.checkCancellation(); guard isCurrent(ticket) else { throw CancellationError() }
    }
    private func fail(_ reason: String, ticket: UUID) {
        guard isCurrent(ticket) else { return }
        LiveDiagnostics.record("broadcast stopped reason=\(reason)")
        // Invalidate immediately, before the asynchronous retirement task runs.
        generation = UUID(); blockPrivacy(); phase = .stopping
        Task { await stop(reason: reason) }
    }
}
private enum LiveStartupFailure: Error { case preflight, transport, video }
