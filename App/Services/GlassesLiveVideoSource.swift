import ActivityKit
import Foundation
import UIKit
import AVFoundation
import Combine
import FirebaseAuth
import TanosiCore

/// Private raw-video input to the face-protection stage. The public preview
/// must consume the protected stage's output, never this source's pixel buffers.
@MainActor final class GlassesLiveVideoSource {
    enum Event { case frame(GlassesDecodedFrame), discontinuity, failed(GlassesStreamFailure) }
    private enum Phase { case idle, opening, running, closing, closed }
    private let connection: GlassesLiveConnection
    private var decoder: GlassesH264Decoder?
    private var phase: Phase = .idle
    private var receive: (@MainActor (Event) -> Void)?
    private var firstFrame: CheckedContinuation<Void, Error>?
    private var firstFrameDeadline: Task<Void, Never>?
    private var cleanup: Task<Bool, Never>?
    private var startupError: Error?

    init(port: any GlassesLiveLinkPort, activities: ActivityCoordinator) {
        connection = GlassesLiveConnection(port: port, activities: activities)
    }
    /// Completes on the first actual VideoToolbox output, not SDK/RTSP success.
    /// This does not mean a face was detected or privacy protection is ready.
    func start(device: UUID, receive: @escaping @MainActor (Event) -> Void) async throws {
        try Task.checkCancellation()
        guard phase == .idle else { throw GlassesStreamFailure.lostStream }
        phase = .opening; self.receive = receive
        decoder = GlassesH264Decoder { [weak self] in self?.decoded($0) }
        connection.onFailure = { [weak self] error in self?.fail(error) }
        do {
            try await withTaskCancellationHandler {
                try await connection.open(device: device) { [weak self] event in
                    guard let self, self.phase == .opening || self.phase == .running else { return }
                    switch event {
                    case .video(let input): self.decoder?.submit(input)
                    case .negotiated, .retired: break
                    case .failed(let failure): self.fail(failure)
                    }
                }
                try Task.checkCancellation()
                if let startupError { throw startupError }
                if phase == .running { return }
                guard phase == .opening else { throw CancellationError() }
                firstFrameDeadline = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                    guard let self, self.phase == .opening else { return }
                    self.fail(GlassesStreamFailure.lostStream)
                }
                try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in firstFrame = waiter }
            } onCancel: {
                Task { @MainActor [weak self] in self?.beginStop(error: CancellationError()) }
            }
        } catch {
            beginStop(error: error)
            throw error
        }
    }
    func stop() async -> Bool {
        if phase == .idle { phase = .closed; return true }
        beginStop(error: CancellationError())
        return await cleanup?.value ?? false
    }
    private func decoded(_ event: GlassesH264Decoder.Event) {
        guard phase == .opening || phase == .running else { return }
        switch event {
        case .frame(let frame):
            if phase == .opening {
#if DEBUG
                NSLog("[TanosiLive] first glasses video frame decoded")
#endif
                phase = .running; firstFrameDeadline?.cancel(); firstFrameDeadline = nil
                let waiter = firstFrame; firstFrame = nil; waiter?.resume()
            }
            receive?(.frame(frame))
        case .discontinuity: receive?(.discontinuity)
        case .failed(let failure): fail(failure)
        }
    }
    private func fail(_ error: Error) {
        guard phase == .opening || phase == .running else { return }
        let callback = receive
        beginStop(error: error)
        callback?(.failed(error as? GlassesStreamFailure ?? .lostStream))
    }
    private func beginStop(error: Error) {
        guard phase == .opening || phase == .running else { return }
        startupError = error; phase = .closing; receive = nil
        firstFrameDeadline?.cancel(); firstFrameDeadline = nil
        let waiter = firstFrame; firstFrame = nil; waiter?.resume(throwing: error)
        cleanup = Task { [self] in
            // Reject incoming frames first, then drain the decoder before
            // releasing the physical source and its glasses-media lease.
            await decoder?.close(); decoder = nil
            let confirmed = await connection.close()
            phase = .closed
            return confirmed
        }
    }
}

/// Records the same compressed RTSP stream before and after the shutter signal.
/// The glasses' own recording remains independent; this file is the time-machine result.
@MainActor final class TimeMachineCaptureModel: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isStopping = false
    @Published private(set) var isRecording = false
    @Published private(set) var isSaving = false
    @Published private(set) var bufferedSeconds = 0
    @Published private(set) var activationProgress = 0.0
    @Published private(set) var message = "안경을 연결한 뒤 타임머신을 켜 주세요."

    private var connection: GlassesLiveConnection?
    private var closingTask: Task<Bool, Never>?
    private var buffer = try! RollingVideoBuffer(windowMicroseconds: 30_000_000,
                                                 maximumBytes: 96 * 1_024 * 1_024, maximumFrames: 2_400)
    private var sps: Data?
    private var pps: Data?
    private var format: CMVideoFormatDescription?
    private var previousTimestamp: UInt32?
    private var elapsedTicks: Int64 = 0
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var outputURL: URL?
    private var clipOrigin: Int64 = 0
    private var queued: [EncodedVideoFrame] = []
    private var queuedBytes = 0
    private var finishWaiter: CheckedContinuation<URL, Error>?
    private var stopping = false
    private var drainTask: Task<Void, Never>?
    private var generation = UUID()
    /// Finished clips waiting for the phone to be unlocked: the gallery files are complete-protected (#392).
    private var lockedClips: [URL] = []
    private var storingLockedClips = false
    var onSaved: (@MainActor (UUID) async -> Void)?
    /// A clip finished while the phone was locked. It is stored once the phone is unlocked (#392).
    var onDeferredUntilUnlock: (@MainActor () async -> Void)?
    /// A clip kept while locked was stored in the gallery.
    var onStoredLater: (@MainActor (UUID) async -> Void)?

    /// Glasses video is already arriving (not just connecting). Only then does it keep running in the background (#392).
    var receivingVideo: Bool { isActive && (previousTimestamp != nil || isRecording || isSaving) }

    /// Where the glasses video connection is (#392). Shown on the screen and in the Live Activity.
    enum Link: Equatable { case glasses, wifi, waitingForWiFi, reconnecting, video }
    @Published private(set) var link: Link = .glasses
    /// The glasses refuse the camera because Claude's voice chat holds their microphone (#436). The screen keeps
    /// one short instruction while this is true, instead of switching between "connecting" messages.
    @Published private(set) var micBusy = false
    /// When the clip being recorded started (the Live Activity shows the elapsed time).
    @Published private(set) var clipStartedAt: Date?
    /// Finished clips kept until the phone is unlocked.
    @Published private(set) var clipsWaitingForUnlock = 0
    private var device: UUID?
    private var makeConnection: (() -> GlassesLiveConnection)?
    private var retryTask: Task<Void, Never>?
    /// The previous connection, still closing while the next one waits to start.
    private var previousClose: Task<Bool, Never>?
    private var failedAttempts = 0
    /// When the glasses first refused because another app holds them as its microphone/speaker (#436).
    private var audioWaitStarted: ContinuousClock.Instant?
    private var releasedOtherAudio = false

    func start(device: UUID, makeConnection: @escaping () -> GlassesLiveConnection) {
        guard !isActive, !isSaving, !isStopping else { return }
        guard Auth.auth().currentUser != nil else { message = "영상을 저장하려면 로그인해 주세요."; return }
        self.device = device; self.makeConnection = makeConnection; failedAttempts = 0
        audioWaitStarted = nil; releasedOtherAudio = false; micBusy = false
        isActive = true; message = "안경 카메라를 연결하고 있어요."
        connect()
    }

    private func connect() {
        guard isActive, let device, let makeConnection else { return }
        let ticket = UUID(); generation = ticket
        // A clip still being written needs its video format; only the buffered frames are dropped then.
        if isSaving { resetFrames() } else { resetStream() }
        link = .glasses
        let source = makeConnection(); connection = source
        source.onFailure = { [weak self] error in
            guard let self, self.generation == ticket else { return }
            self.connectionLost(error)
        }
        source.onJoiningWiFi = { [weak self] in
            guard let self, self.generation == ticket, self.link == .glasses || self.link == .reconnecting else { return }
            self.link = .wifi
        }
        Task { [weak self] in
            do {
                try await source.open(device: device) { [weak self] event in
                    guard let self, self.generation == ticket else { return }
                    self.receive(event)
                }
            } catch {
                guard let self, self.generation == ticket else { return }
                self.connectionLost(error)
            }
        }
    }

    /// The glasses video stopped while the time machine is on (#392). It connects again instead of turning off,
    /// unless the glasses themselves are gone. In the background iOS may refuse to join the glasses Wi-Fi:
    /// it then waits for Wi-Fi, trying now and then, and at once when TANOCI is opened.
    private func connectionLost(_ error: Error) {
        guard isActive else { return }
        let linkFailure = error as? GlassesLiveLinkFailure
        let wifiFailure = error as? GlassesHotspotFailure
        let foreground = UIApplication.shared.applicationState == .active
        // The glasses refuse the camera (task conflict) while another app, e.g. a Claude voice chat, uses them as
        // its Bluetooth microphone and speaker (#436). Ask that app to let go, then keep trying for up to 3 minutes
        // so the time machine starts as soon as the glasses are free, instead of turning off at 0%.
        if linkFailure == .busy, Self.glassesAudioInUse() || Self.releasedRecently {
            let started = audioWaitStarted ?? ContinuousClock.now; audioWaitStarted = started
            // Only when another app holds the audio: TANOCI's own conversation may run beside the time machine (#337).
            let session = AVAudioSession.sharedInstance()
            if !releasedOtherAudio, foreground, session.isOtherAudioPlaying || session.secondaryAudioShouldBeSilencedHint {
                releasedOtherAudio = true; Self.releaseOtherAudio()
            }
            if ContinuousClock.now - started < .seconds(180) {
                micBusy = true
                retry(after: .seconds(3), text: Self.micBusyText)
                return
            }
            let app = ClaudeBridgeClient.shared
            fail("\(app.voiceAppSubject) 안경 마이크를 계속 써서 타임머신을 껐어요. \(app.voiceAppName) 음성 대화를 끄고 다시 켜 주세요."); return
        }
        if linkFailure == .disconnected || linkFailure == .lowBattery || linkFailure == .busy {
            fail(linkFailure == .disconnected ? "안경 연결이 끊겨 타임머신을 껐어요." : "타임머신을 껐어요. " + (linkFailure?.message ?? "")); return
        }
        if wifiFailure == .denied { fail("안경 Wi-Fi 연결을 허용해야 타임머신을 쓸 수 있어요."); return }
        let waitForWiFi = wifiFailure == .background
        if !waitForWiFi { failedAttempts += 1 }
        if foreground, failedAttempts > 3 { fail("안경 영상 연결이 계속 끊겨 타임머신을 껐어요. 잠시 뒤 다시 켜 주세요."); return }
        // In the background it kept trying forever and showed 0% while the glasses refused every start (#436).
        // About 5 minutes of tries (30 s apart after the first few) is enough for a short drop.
        if failedAttempts > 12 { fail("안경 영상 연결이 계속 안 돼 타임머신을 껐어요. 안경을 다시 연결한 뒤 켜 주세요."); return }
        if isRecording { abortClip("연결이 끊겨 이번 촬영은 저장하지 못했어요.") }
        generation = UUID()
        let source = connection; connection = nil
        let earlier = previousClose
        previousClose = Task { _ = await earlier?.value; return await source?.close() ?? true }
        if isSaving { resetFrames() } else { resetStream() }
        link = waitForWiFi ? .waitingForWiFi : .reconnecting
        if !isSaving {
            message = waitForWiFi ? "와이파이 연결 대기 중이에요. 타노시를 열면 바로 이어서 연결해요." : "안경 카메라를 다시 연결하고 있어요."
        }
        // 백그라운드 Wi-Fi 연결은 6~9초 만에 붙기도 한다(기기 로그): 10초마다 다시 시도한다.
        let delay: Duration = waitForWiFi ? .seconds(10) : !foreground && failedAttempts > 3 ? .seconds(30) : .seconds(3)
        retryTask?.cancel()
        retryTask = Task { [weak self, waitForWiFi] in
            let until = ContinuousClock.now.advanced(by: delay)
            while ContinuousClock.now < until {
                if waitForWiFi, UIApplication.shared.applicationState == .active { break }
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
            }
            // A Wi-Fi join is only handled once the app is fully active; give it a moment after opening.
            if waitForWiFi, UIApplication.shared.applicationState == .active { try? await Task.sleep(for: .milliseconds(500)) }
            _ = await self?.previousClose?.value
            guard let self, !Task.isCancelled, self.isActive else { return }
            self.retryTask = nil; self.previousClose = nil
            self.connect()
        }
    }

    /// Closes this attempt and opens a new one after `delay`, without counting it as a failure.
    private func retry(after delay: Duration, text: String) {
        if isRecording { abortClip("연결이 끊겨 이번 촬영은 저장하지 못했어요.") }
        generation = UUID()
        let source = connection; connection = nil
        let earlier = previousClose
        previousClose = Task { _ = await earlier?.value; return await source?.close() ?? true }
        if isSaving { resetFrames() } else { resetStream() }
        link = .reconnecting
        if !isSaving { message = text }
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            if Task.isCancelled { return }
            _ = await self?.previousClose?.value
            guard let self, !Task.isCancelled, self.isActive else { return }
            self.retryTask = nil; self.previousClose = nil
            self.connect()
        }
    }

    /// The phone's audio goes through Bluetooth glasses as microphone or speaker, or another app is playing.
    private static func glassesAudioInUse() -> Bool {
        let session = AVAudioSession.sharedInstance()
        let bluetooth: Set<AVAudioSession.Port> = [.bluetoothHFP, .bluetoothA2DP, .bluetoothLE]
        let route = session.currentRoute
        return session.isOtherAudioPlaying || session.secondaryAudioShouldBeSilencedHint
            || (route.inputs + route.outputs).contains { bluetooth.contains($0.portType) }
    }

    /// Briefly takes the audio session without mixing, which interrupts the other app's voice chat and frees the
    /// glasses' microphone and speaker, then gives it back. TANOCI's own settings are restored right after.
    /// The glasses can take a few seconds to drop the other app's Bluetooth audio after it is interrupted.
    private static var lastRelease: ContinuousClock.Instant?
    private static var releasedRecently: Bool { lastRelease.map { ContinuousClock.now - $0 < .seconds(30) } ?? false }

    /// Names the AI app that asked for the time machine (Claude, ChatGPT or Gemini), or "다른 앱" (#442).
    static var micBusyText: String { "\(ClaudeBridgeClient.shared.voiceAppName) 음성 대화를 끄면 바로 시작돼요." }

    static func releaseOtherAudio() {
        lastRelease = ContinuousClock.now
        let session = AVAudioSession.sharedInstance()
        let category = session.category, mode = session.mode, options = session.categoryOptions
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch { LiveDiagnostics.record("time machine audio release failed") }
        try? session.setCategory(category, mode: mode, options: options)
        LiveDiagnostics.record("time machine released other audio")
    }

    @discardableResult func stop() -> Task<Bool, Never>? {
        guard isActive else { return closingTask }
        generation = UUID(); isActive = false; isStopping = true
        retryTask?.cancel(); retryTask = nil
        if isRecording || isSaving { abortClip("촬영이 중단되어 영상을 저장하지 않았어요.") }
        let source = connection; connection = nil
        let earlier = previousClose; previousClose = nil
        let closing = Task { [weak self] in
            let previous = await earlier?.value ?? true
            let closed = await source?.close() ?? true
            self?.isStopping = false
            self?.closingTask = nil
            return previous && closed
        }
        closingTask = closing
        resetStream(); link = .glasses
        message = "타임머신을 껐어요."
        return closing
    }

    func startClip() {
        guard isActive, !isRecording, !isSaving, let snapshot = buffer.snapshot(),
              !snapshot.frames.isEmpty, let format else {
            message = "이전 영상이 준비될 때까지 기다려 주세요."; return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tanoci-time-machine-\(UUID().uuidString).mp4")
        var newWriter: AVAssetWriter?
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            newWriter = writer
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw GlassesStreamFailure.unsupportedVideo }
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? GlassesStreamFailure.unsupportedVideo }
            // Not .complete: a clip recorded with the phone locked must still be written (#392).
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                  ofItemAtPath: url.path)
            writer.startSession(atSourceTime: .zero)
            self.writer = writer; self.input = input; outputURL = url
            clipOrigin = snapshot.originMicroseconds; isRecording = true; clipStartedAt = .now
            queued = snapshot.frames; queuedBytes = snapshot.frames.reduce(0) { $0 + $1.data.count }
            buffer.reset(); bufferedSeconds = 0; activationProgress = 0
            drain()
            message = "이전 영상부터 이어 촬영 중이에요. 다시 누르면 저장합니다."
        } catch {
            newWriter?.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            message = "동영상 파일을 시작하지 못했어요."
        }
    }

    func stopClip() {
        guard isRecording, !isSaving else { return }
        isRecording = false; isSaving = true; clipStartedAt = nil
        message = "영상을 저장하고 있어요."
        Task { [weak self] in
            guard let self else { return }
            do {
                let file = try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<URL, Error>) in
                    finishWaiter = waiter; stopping = true; drain()
                }
                // The gallery cannot be written while the phone is locked: keep the clip until it is unlocked (#392).
                if !UIApplication.shared.isProtectedDataAvailable {
                    lockedClips.append(file); clipsWaitingForUnlock = lockedClips.count
                    isSaving = false; message = "화면 잠금을 풀면 타임머신 영상을 갤러리에 저장해요."
                    await onDeferredUntilUnlock?()
                    return
                }
                let id = try await Self.store(file)
                isSaving = false; message = "타임머신 영상을 갤러리에 저장했어요."
                await onSaved?(id)
            } catch {
                isSaving = false; message = "영상을 저장하지 못했어요. 다시 촬영해 주세요."
            }
        }
    }

    /// Stores the clips kept while the phone was locked (#392). Called when the phone is unlocked or the app returns.
    func storeLockedClips() {
        guard !storingLockedClips, !lockedClips.isEmpty, UIApplication.shared.isProtectedDataAvailable else { return }
        storingLockedClips = true
        Task { [weak self] in
            while let self, UIApplication.shared.isProtectedDataAvailable, !self.lockedClips.isEmpty {
                let file = self.lockedClips.removeFirst()
                defer { self.clipsWaitingForUnlock = self.lockedClips.count }
                do {
                    let id = try await Self.store(file)
                    await self.onStoredLater?(id)
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    if !self.isActive { self.message = "잠금 중 촬영한 타임머신 영상을 저장하지 못했어요." }
                }
            }
            self?.storingLockedClips = false
        }
    }

    private static func store(_ file: URL) async throws -> UUID {
        let scratch = try await CaptureLibrary.scratch.downloadURL()
        try FileManager.default.moveItem(at: file, to: scratch)
        do {
            let metadata = try await CaptureMediaInspector().inspect(scratch, name: "time-machine.mp4")
            let size = try scratch.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            return try await CaptureLibrary.store.accept(temporary: scratch, sourceName: "time-machine.mp4",
                                                         format: metadata.format, byteCount: Int64(size),
                                                         durationMillis: metadata.durationMillis, playbackReady: metadata.playbackReady).id
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
    }

    func physicalRecordingChanged(_ recording: Bool) {
        if recording { startClip() }
        else if isRecording { stopClip() }
    }

    private func receive(_ event: GlassesRTSPReceiver.Event) {
        guard isActive, !isSaving else { return }
        switch event {
        case .negotiated:
            activationProgress = max(activationProgress, 0.15); link = .video; failedAttempts = 0; micBusy = false; audioWaitStarted = nil
        case .retired: break
        case .failed: connectionLost(GlassesStreamFailure.lostStream)
        case .video(.discontinuity):
            if isRecording { abortClip("영상이 끊겨 이번 촬영은 저장하지 못했어요. 다시 촬영해 주세요.") }
            else { message = "영상 연결을 다시 준비하고 있어요." }
            resetStream()
        case .video(.parameterSets(let sets)):
            for set in sets {
                guard let kind = set.first.map({ $0 & 31 }) else { continue }
                if (kind == 7 && sps != nil && sps != set) || (kind == 8 && pps != nil && pps != set), isRecording {
                    abortClip("영상 형식이 바뀌어 이번 촬영은 저장하지 못했어요.")
                }
                if kind == 7, sps != set { sps = set; resetFrames() }
                if kind == 8, pps != set { pps = set; resetFrames() }
            }
            if let sps, let pps { format = Self.makeFormat(sps: sps, pps: pps) }
        case .video(.accessUnit(let unit)):
            guard format != nil else { return }
            let timestamp = unit.timestamp
            if let previousTimestamp {
                let delta = timestamp &- previousTimestamp
                guard delta > 0, delta <= 180_000 else {
                    if isRecording { abortClip("영상 시간 정보가 끊겨 이번 촬영은 저장하지 못했어요.") }
                    resetFrames()
                    return
                }
                elapsedTicks += Int64(delta)
            }
            previousTimestamp = timestamp
            let frame = EncodedVideoFrame(data: unit.avcc, presentationTimeMicroseconds: elapsedTicks * 1_000_000 / 90_000,
                                          isKeyFrame: unit.isKeyFrame)
            if isRecording {
                let rebased = frame.presentationTimeMicroseconds - clipOrigin
                guard rebased >= 0 else { return }
                enqueue(EncodedVideoFrame(data: frame.data, presentationTimeMicroseconds: rebased, isKeyFrame: frame.isKeyFrame))
            } else if !isSaving {
                do {
                    try buffer.append(frame)
                    bufferedSeconds = min(30, Int(buffer.durationMicroseconds / 1_000_000))
                    activationProgress = max(activationProgress, min(1, 0.2 + Double(bufferedSeconds) / 30 * 0.8))
                    message = bufferedSeconds == 30
                        ? "촬영하면 이전 30초부터 이어서 저장해요."
                        : "지금 촬영해도 쌓인 영상을 앞에 붙여 저장해요."
                } catch { resetFrames(); message = "영상 버퍼를 다시 준비하고 있어요." }
            }
        }
    }

    private func enqueue(_ frame: EncodedVideoFrame) {
        guard queuedBytes <= 128 * 1_024 * 1_024 - frame.data.count else {
            abortClip("영상 저장이 지연되어 이번 촬영은 저장하지 못했어요."); return
        }
        queued.append(frame); queuedBytes += frame.data.count
        drain()
    }

    private func drain() {
        guard let input, let writer else { return }
        if writer.status == .failed {
            abortClip("영상 파일을 기록하지 못했어요."); return
        }
        while input.isReadyForMoreMediaData, !queued.isEmpty {
            let frame = queued.removeFirst(); queuedBytes -= frame.data.count
            guard let format, let sample = Self.sample(frame, format: format), input.append(sample) else {
                abortClip("영상 파일에 프레임을 기록하지 못했어요."); return
            }
        }
        if !queued.isEmpty, drainTask == nil {
            drainTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(20))
                guard let self, !Task.isCancelled else { return }
                self.drainTask = nil
                self.drain()
            }
        }
        guard stopping, queued.isEmpty, let url = outputURL else { return }
        stopping = false; input.markAsFinished()
        writer.finishWriting { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let waiter = self.finishWaiter; self.finishWaiter = nil
                if writer.status == .completed { waiter?.resume(returning: url) }
                else {
                    try? FileManager.default.removeItem(at: url)
                    waiter?.resume(throwing: writer.error ?? GlassesStreamFailure.unsupportedVideo)
                }
                self.writer = nil; self.input = nil; self.outputURL = nil
            }
        }
    }

    private func fail(_ text: String) {
        if isRecording || isSaving { abortClip(text) }
        micBusy = false; stop(); message = text
    }
    private func abortClip(_ text: String) {
        drainTask?.cancel(); drainTask = nil
        writer?.cancelWriting()
        if let outputURL { try? FileManager.default.removeItem(at: outputURL) }
        finishWaiter?.resume(throwing: GlassesStreamFailure.lostStream)
        finishWaiter = nil; writer = nil; input = nil; outputURL = nil
        queued.removeAll(); queuedBytes = 0; stopping = false
        isRecording = false; isSaving = false; clipStartedAt = nil; message = text
    }
    private func resetFrames() { buffer.reset(); previousTimestamp = nil; elapsedTicks = 0; bufferedSeconds = 0; activationProgress = 0 }
    private func resetStream() { resetFrames(); sps = nil; pps = nil; format = nil }

    private static func makeFormat(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var description: CMVideoFormatDescription?
        let status = sps.withUnsafeBytes { spsBytes in
            pps.withUnsafeBytes { ppsBytes in
                let pointers = [spsBytes.baseAddress!.assumingMemoryBound(to: UInt8.self), ppsBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)]
                let sizes = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { p in
                    sizes.withUnsafeBufferPointer { s in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2,
                            parameterSetPointers: p.baseAddress!, parameterSetSizes: s.baseAddress!, nalUnitHeaderLength: 4,
                            formatDescriptionOut: &description)
                    }
                }
            }
        }
        guard status == noErr, let description else { return nil }
        let size = CMVideoFormatDescriptionGetDimensions(description)
        guard size.width > 0, size.height > 0, size.width <= 4_096, size.height <= 4_096,
              Int64(size.width) * Int64(size.height) <= 8_847_360 else { return nil }
        return description
    }

    private static func sample(_ frame: EncodedVideoFrame, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: frame.data.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: frame.data.count,
            flags: 0, blockBufferOut: &block) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = frame.data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: frame.data.count)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: frame.presentationTimeMicroseconds, timescale: 1_000_000), decodeTimeStamp: .invalid)
        var size = frame.data.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample) == noErr else { return nil }
        if !frame.isKeyFrame,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sample!, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_NotSync as String] = true
        }
        return sample
    }
}

extension TimeMachineCaptureModel {
    /// What the Live Activity shows now (#392); nil while the time machine is off.
    var activityState: TimeMachineActivityAttributes.ContentState? {
        if isSaving { return .init(status: .saving) }
        guard isActive else { return nil }
        if isRecording { return .init(status: .recording, recordingStartedAt: clipStartedAt) }
        switch link {
        case .glasses: return .init(status: .connecting)
        case .wifi: return .init(status: .joiningWiFi)
        case .waitingForWiFi: return .init(status: .waitingForWiFi)
        case .reconnecting: return .init(status: .reconnecting)
        case .video:
            guard activationProgress < 1 else { return .init(status: .ready) }
            // Whole 5% steps keep the number of Live Activity updates small.
            return .init(status: .preparing, percent: min(95, Int(activationProgress * 20) * 5))
        }
    }
}

/// The time machine on the Lock Screen and in the Dynamic Island (#392), like the AI conversation's (#383).
/// Its "촬영" / "촬영 종료" / "끄기" buttons run the same startClip / stopClip / stop as the screen's buttons.
/// iOS only starts an activity while TANOCI is on screen; the time machine is always turned on there.
@MainActor final class TimeMachineLiveActivity {
    private typealias State = TimeMachineActivityAttributes.ContentState
    private enum Wanted: Equatable { case none, show(State), finish(State?) }
    private let capture: TimeMachineCaptureModel
    private var activity: Activity<TimeMachineActivityAttributes>?
    private var wanted: Wanted = .none
    private var applied: Wanted = .none
    private var working = false
    private var refreshScheduled = false
    /// iOS refused to start the activity (TANOCI was not on screen); tried again on a later change.
    private var requestRefused = false
    private var watch: AnyCancellable?
    private var observers: [NSObjectProtocol] = []

    init(capture: TimeMachineCaptureModel) {
        self.capture = capture
        // An activity left by a previous launch no longer follows anything.
        Task { for leftover in Activity<TimeMachineActivityAttributes>.activities { await leftover.end(nil, dismissalPolicy: .immediate) } }
        // The model publishes on the main actor.
        watch = capture.objectWillChange.sink { [weak self] _ in MainActor.assumeIsolated { self?.scheduleRefresh() } }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .startTimeMachineClip, object: nil, queue: .main) { [weak capture] _ in
                Task { @MainActor in
                    guard let capture, capture.isActive, !capture.isRecording, !capture.isSaving else { return }
                    capture.startClip()
                }
            },
            center.addObserver(forName: .finishTimeMachineClip, object: nil, queue: .main) { [weak capture] _ in
                Task { @MainActor in capture?.stopClip() }
            },
            center.addObserver(forName: .stopTimeMachine, object: nil, queue: .main) { [weak self, weak capture] _ in
                Task { @MainActor in
                    guard let capture else { return }
                    if capture.isActive { _ = capture.stop() } else { self?.finish(nil) }
                }
            },
        ]
    }

    /// The clip was saved (or kept until unlock): show that for a moment, then let the activity go.
    func showFinished(_ status: TimeMachineActivityAttributes.Status) { finish(State(status: status)) }

    private func finish(_ state: State?) {
        wanted = .finish(state); apply()
    }

    private func scheduleRefresh() {
        // objectWillChange fires before the new value is set and on every video frame: read once on the next turn.
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            if let state = self.capture.activityState {
                if self.requestRefused, UIApplication.shared.applicationState == .active { self.requestRefused = false; self.applied = .none }
                self.wanted = .show(state)
            } else if case .finish = self.wanted {
                return
            } else {
                self.wanted = .finish(nil)
            }
            self.apply()
        }
    }

    private var alive: Bool {
        guard let activity else { return false }
        return activity.activityState != .ended && activity.activityState != .dismissed
    }

    private func apply() {
        guard !working else { return }
        working = true
        Task { [weak self] in
            while let self, self.wanted != self.applied {
                let next = self.wanted; self.applied = next
                await self.perform(next)
            }
            self?.working = false
        }
    }

    private func perform(_ next: Wanted) async {
        switch next {
        case .none: return
        case .show(let state):
            if let activity, alive {
                await activity.update(ActivityContent(state: state, staleDate: nil)); return
            }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            do {
                requestRefused = false
                activity = try Activity.request(attributes: TimeMachineActivityAttributes(),
                                                content: ActivityContent(state: state, staleDate: nil), pushType: nil)
            } catch {
                // Refused in the background: tried again on the next change, and it goes through once TANOCI is opened.
                activity = nil; requestRefused = true
                NSLog("[TanosiTimeMachine] #392 live activity request failed: %@", String(describing: error))
            }
        case .finish(let state):
            guard let finished = activity else { return }
            activity = nil
            if let state {
                await finished.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(8)))
            } else {
                await finished.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
