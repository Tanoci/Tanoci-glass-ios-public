@preconcurrency import AVFoundation
@preconcurrency import CoreGraphics
@preconcurrency import CoreMedia
@preconcurrency import CoreVideo
@preconcurrency import HaishinKit
@preconcurrency import RTMPHaishinKit
import Logboard
import VideoToolbox
import Foundation
import TanosiCore

enum LivePublishFailure: Error, Equatable {
    case invalidTarget, rejected, connection, media, encoderStalled, overloaded, stopped
    var retryable: Bool { self == .connection || self == .encoderStalled || self == .overloaded }
    var message: String {
        switch self {
        case .rejected: return "송출 서버가 연결을 거절했어요. 서버 주소와 스트림 키를 확인해 주세요."
        case .invalidTarget: return "송출 서버 주소와 스트림 키 설정을 확인해 주세요."
        case .media: return "영상·음성 인코더를 준비하거나 유지하지 못했어요."
        case .encoderStalled: return "영상 인코더가 멈춰 송출 연결을 다시 준비하고 있어요."
        case .overloaded: return "인터넷 연결이 송출 속도를 유지하지 못했어요."
        case .connection: return "송출 서버에 연결하지 못했어요. 인터넷 연결을 확인해 주세요."
        case .stopped: return "방송 연결을 종료했어요."
        }
    }
}

/// A single RTMPS attempt. Its only image input is already privacy-materialized.
/// The caller must pass the video/HFP preflight before calling start.
@MainActor final class LiveRTMPSPublisher {
    enum Event { case accepted, bitrate(Int), failed(LivePublishFailure) }
    private enum Phase { case idle, opening, publishing, closing, closed }
    private var phase: Phase = .idle
    private var connection: RTMPConnection?
    private var stream: RTMPStream?
    private var opening: Task<Void, Error>?
    private var openingWatch: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var videoPump: Task<Void, Never>?
    private var audioPump: Task<Void, Never>?
    private var silencePump: Task<Void, Never>?
    private var healthWatch: Task<Void, Never>?
    private var statusTasks: [Task<Void, Never>] = []
    private var latest: ProtectedLiveFrame?
    private struct AudioPacket { let pcm16k: Data; let capturedAt: Double }
    private enum AudioMode { case live, silence, awaitingFresh }
    private var audioMode: AudioMode = .live
    private var audio: [AudioPacket] = []
    private var outputSampleIndex: Int64 = 0
    private var hasFirstAudio = false
    private var lastAudioTime: Double?
    private var lastVideoTime: Double?
    private var receive: (@MainActor (Event) -> Void)?
    private let pixels = LivePublishPixels()
    private let openingTimeout: TimeInterval
    private let openingPollNanoseconds: UInt64
    init(openingTimeout: TimeInterval = 30, openingPollNanoseconds: UInt64 = 100_000_000) {
        self.openingTimeout = openingTimeout; self.openingPollNanoseconds = openingPollNanoseconds
    }
    private static let muteLibraryLogs: Void = {
        // Error/status responses may contain the publish name. Disable appenders
        // before creating a connection, including Debug builds.
        for name in [kHaishinKitIdentifier, kRTMPHaishinKitIdentifier] {
            let logger = LBLogger.with(name); logger.level = .error; logger.appender = NullAppender.shared
        }
    }()
    func start(target: LivePublishTarget, receive: @escaping @MainActor (Event) -> Void) async throws {
        guard phase == .idle else { throw LivePublishFailure.stopped }
        guard LiveStreamTargetPolicy.normalizeIngest(target.ingest) == target.ingest,
              LiveStreamTargetPolicy.normalizeKey(target.streamKey) == target.streamKey else { throw LivePublishFailure.invalidTarget }
        _ = Self.muteLibraryLogs
        phase = .opening; self.receive = receive
        let connection = RTMPConnection(timeout: 15, requestTimeout: 5_000)
        let stream = RTMPStream(connection: connection)
        self.connection = connection; self.stream = stream
        let monitor = LivePublishNetworkMonitor { [weak self] report, failed in
            Task { @MainActor [weak self] in
                guard let self, self.phase == .publishing else { return }
                if failed {
                    LiveDiagnostics.record("rtmps network strategy reported overload")
                    self.fail(.overloaded)
                }
                else { self.receive?(.bitrate(max(0, report.currentBytesOutPerSecond) / 125)) }
            }
        }
        let task = Task { [self] in
            defer { openingWatch?.cancel() }
            do {
                try await stream.setVideoSettings(VideoCodecSettings(videoSize: CGSize(width: 960, height: 540),
                    bitRate: 2_000_000, profileLevel: kVTProfileLevel_H264_Baseline_AutoLevel as String,
                    maxKeyFrameIntervalDuration: 2, allowFrameReordering: false, expectedFrameRate: 24))
                try await stream.setAudioSettings(AudioCodecSettings(bitRate: 128_000, sampleRate: 44_100, format: .aac))
            } catch { throw LivePublishFailure.media }
            await stream.setVideoInputBufferCounts(1)
            await stream.setBitRateStrategy(monitor)
            try requireOpening()
            // Key is the publish name, never part of connection URL or log output.
            _ = try await connection.connect(target.ingest)
            try requireOpening()
            _ = try await stream.publish(target.streamKey)
            try requireOpening()
            phase = .publishing
            watchStatus(connection, stream)
            watchMedia(connection, stream)
            receive(.accepted) // Server publish ACK, not evidence of video delivery.
            startVideoPump()
        }
        opening = task
        openingWatch = Task { [weak self] in
            let started = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                guard let self, self.phase == .opening || self.phase == .closing else { return }
                if self.phase == .closing || ProcessInfo.processInfo.systemUptime - started >= self.openingTimeout {
                    self.phase = .closing; self.receive = nil; self.opening?.cancel()
                    // HaishinKit's TCP timeout does not cover a stalled RTMP
                    // handshake. close() rejects its pre-TCP state, so retry as
                    // the socket advances; never wait for connect before closing.
                    try? await connection.close()
                }
                do { try await Task.sleep(nanoseconds: self.openingPollNanoseconds) } catch { return }
            }
        }
        try await withTaskCancellationHandler {
            do { try await task.value; try Task.checkCancellation() }
            catch {
                let failure = Task.isCancelled ? LivePublishFailure.stopped : Self.classify(error)
                await close(); throw failure
            }
        } onCancel: { [weak self] in Task { @MainActor [weak self] in await self?.close() } }
    }
    func video(_ frame: ProtectedLiveFrame) {
        guard phase == .opening || phase == .publishing else { return }
        latest = frame.plan.blockFrame ? nil : frame
    }
    func blockVideo() { latest = nil }
    func pcm(_ packet: LiveHFPPacket) {
        guard phase == .publishing, audioMode != .silence else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard packet.pcm16k.count == 640, packet.capturedAt.isFinite, packet.capturedAt <= now,
              now - packet.capturedAt <= 0.5 else {
            LiveDiagnostics.record("rtmps audio packet discarded invalid or stale")
            return
        }
        // A newly opened HFP input may initially overlap the last silence tick.
        // Discard that overlap instead of moving the encoder's clock backwards.
        if audioMode == .awaitingFresh, let lastAudioTime, packet.capturedAt <= lastAudioTime { return }
        guard lastAudioTime == nil || packet.capturedAt > lastAudioTime! else {
            LiveDiagnostics.record("rtmps audio packet discarded out of order")
            return
        }
        audioMode = .live
        enqueueAudio(AudioPacket(pcm16k: packet.pcm16k, capturedAt: packet.capturedAt))
    }
    /// Explicit recovery silence only after server acceptance. It never stands
    /// in for the real HFP first-PCM/coexistence preflight before publication.
    func setAudioRecovery(_ enabled: Bool) {
        guard phase == .publishing else { return }
        if !enabled {
            guard audioMode == .silence else { return }
            audioMode = .awaitingFresh; silencePump?.cancel()
            return
        }
        guard audioMode != .silence else { return }
        audioMode = .silence; audio.removeAll(); silencePump?.cancel()
        silencePump = Task { [weak self] in
            guard let self else { return }
            var next = max(ProcessInfo.processInfo.systemUptime, (self.lastAudioTime ?? 0) + 0.02)
            let silence = Data(repeating: 0, count: 640)
            while !Task.isCancelled, self.phase == .publishing, self.audioMode == .silence {
                let now = ProcessInfo.processInfo.systemUptime
                if now < next {
                    do { try await Task.sleep(nanoseconds: max(1, UInt64((next - now) * 1_000_000_000))) } catch { return }
                    continue
                }
                // Do not build a catch-up backlog after a long scheduler pause.
                if now - next > 0.1 { next = now }
                self.enqueueAudio(AudioPacket(pcm16k: silence, capturedAt: next))
                next += 0.02
            }
        }
    }
    private func enqueueAudio(_ packet: AudioPacket) {
        guard phase == .publishing else { return }
        if audio.count >= 25 {
            audio.removeFirst()
            LiveDiagnostics.record("rtmps audio queue dropped oldest packet")
        }
        lastAudioTime = packet.capturedAt; audio.append(packet)
        if audioPump == nil {
            audioPump = Task { [weak self] in await self?.drainAudio() }
        }
    }
    func close() async {
        if let closing { await closing.value; return }
        phase = .closing; receive = nil; latest = nil; audio.removeAll()
        opening?.cancel(); videoPump?.cancel(); audioPump?.cancel(); silencePump?.cancel(); healthWatch?.cancel()
        statusTasks.forEach { $0.cancel() }; statusTasks.removeAll()
        closing = Task { [self] in
            // openingWatch keeps requesting transport close while connect is
            // pending. Retain ownership until that operation has actually ended,
            // then close again to retire any late handshake/publish completion.
            _ = await opening?.result
            openingWatch?.cancel(); await openingWatch?.value; openingWatch = nil
            await videoPump?.value; await silencePump?.value; await audioPump?.value; await healthWatch?.value
            if let connection { try? await connection.close() }
            self.stream = nil; self.connection = nil; opening = nil
            videoPump = nil; audioPump = nil; silencePump = nil; healthWatch = nil; phase = .closed
        }
        await closing?.value
    }
    private func requireOpening() throws {
        try Task.checkCancellation()
        guard phase == .opening else { throw LivePublishFailure.stopped }
    }
    private func startVideoPump() {
        videoPump = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 41_666_667) } catch { return }
                guard let self, self.phase == .publishing else { return }
                // First video and audio use the same host-time origin because
                // HaishinKit establishes each track's RTMP timestamp independently.
                if self.hasFirstAudio { await self.sendVideo(at: ProcessInfo.processInfo.systemUptime) }
            }
        }
    }
    private func sendVideo(at time: Double) async {
        guard phase == .publishing, let stream, lastVideoTime == nil || time > lastVideoTime! else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let frame = latest.flatMap { value -> ProtectedLiveFrame? in
            guard value.sourceReceivedAt.isFinite, value.sourceReceivedAt <= now,
                  now - value.sourceReceivedAt <= 1.5, !value.plan.blockFrame else { return nil }
            return value
        }
        do {
            let sample = try pixels.sample(frame?.image, at: time)
            lastVideoTime = time
            await stream.append(sample)
        } catch {
            LiveDiagnostics.record("rtmps video sample creation failed")
            fail(.media)
        }
    }
    private func drainAudio() async {
        defer { audioPump = nil }
        while phase == .publishing, !Task.isCancelled, !audio.isEmpty {
            let packet = audio.removeFirst()
            guard ProcessInfo.processInfo.systemUptime - packet.capturedAt <= 0.5,
                  let stream, let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320),
                  let data = buffer.int16ChannelData?[0] else {
            LiveDiagnostics.record("rtmps audio buffer creation failed")
            fail(.media); return
        }
            packet.pcm16k.withUnsafeBytes { bytes in
                UnsafeMutableRawPointer(data).copyMemory(from: bytes.baseAddress!, byteCount: 640)
            }
            buffer.frameLength = 320
            if !hasFirstAudio {
                await sendVideo(at: packet.capturedAt)
                guard phase == .publishing else { return }
                hasFirstAudio = true
            }
            let sampleIndex = outputSampleIndex
            outputSampleIndex += 320
            await stream.append(buffer, when: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: packet.capturedAt),
                sampleTime: sampleIndex, atRate: 16_000))
        }
    }
    private func watchStatus(_ connection: RTMPConnection, _ stream: RTMPStream) {
        statusTasks = [Task { [weak self] in
            for await status in await connection.status {
                guard !Task.isCancelled else { return }
                if status.code != RTMPConnection.Code.connectSuccess.rawValue {
                    LiveDiagnostics.record("rtmps connection status=\(status.code)")
                    self?.fail(Self.statusFailure(status.code) ?? .connection)
                }
            }
        }, Task { [weak self] in
            for await status in await stream.status {
                guard !Task.isCancelled else { return }
                if status.level == "error" || status.code == RTMPStream.Code.unpublishSuccess.rawValue ||
                    status.code == RTMPStream.Code.publishIdle.rawValue {
                    LiveDiagnostics.record("rtmps stream status=\(status.code)")
                    self?.fail(Self.statusFailure(status.code) ?? .connection)
                }
            }
        }]
    }
    private func watchMedia(_ connection: RTMPConnection, _ stream: RTMPStream) {
        healthWatch = Task { [weak self] in
            var lastEncodedFrame = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard let self, self.phase == .publishing else { return }
                let connected = await connection.connected
                let fps = await stream.currentFPS
                guard self.phase == .publishing else { return }
            if !connected {
                LiveDiagnostics.record("rtmps health disconnected")
                self.fail(.connection); return
            }
                let now = ProcessInfo.processInfo.systemUptime
                if fps > 0 { lastEncodedFrame = now }
            else if now - lastEncodedFrame >= 10 {
                LiveDiagnostics.record("rtmps health no encoded video for 10s input=\(self.lastVideoTime != nil) audio=\(self.hasFirstAudio)")
                self.fail(.encoderStalled); return
            }
            }
        }
    }
    private func fail(_ failure: LivePublishFailure) {
        guard phase == .publishing else { return }
        LiveDiagnostics.record("rtmps failed reason=\(failure)")
        phase = .closing; latest = nil; audio.removeAll()
        receive?(.failed(failure)); receive = nil
        Task { await close() }
    }
    private static func statusFailure(_ code: String) -> LivePublishFailure? {
        switch code {
        case RTMPConnection.Code.connectRejected.rawValue, RTMPConnection.Code.callProhibited.rawValue,
             RTMPStream.Code.connectRejected.rawValue, RTMPStream.Code.publishBadName.rawValue,
             RTMPStream.Code.recordNoAccess.rawValue: return .rejected
        case RTMPConnection.Code.connectInvalidApp.rawValue: return .invalidTarget
        default: return nil
        }
    }
    private static func classify(_ error: Error) -> LivePublishFailure {
        if let failure = error as? LivePublishFailure { return failure }
        if let error = error as? RTMPConnection.Error {
            switch error {
            case .requestFailed(let response): return response.status.flatMap { statusFailure($0.code) } ?? .connection
            case .unsupportedCommand: return .invalidTarget
            default: return .connection
            }
        }
        if let error = error as? RTMPStream.Error {
            switch error {
            case .requestFailed(let response): return response.status.flatMap { statusFailure($0.code) } ?? .connection
            case .unsupportedCodec: return .media
            default: return .connection
            }
        }
        return .connection
    }
}

private struct LivePublishNetworkMonitor: StreamBitRateStrategy {
    let mamimumVideoBitRate = 2_000_000
    let mamimumAudioBitRate = 128_000
    let report: @Sendable (NetworkMonitorReport, Bool) -> Void
    init(report: @escaping @Sendable (NetworkMonitorReport, Bool) -> Void) { self.report = report }
    func adjustBitrate(_ event: NetworkMonitorEvent, stream: some StreamConvertible) async {
        switch event {
        case .status(let value), .publishInsufficientBWOccured(let value):
            report(value, value.currentQueueBytesOut > 2 * 1024 * 1024)
        case .reset: break
        }
    }
}

/// Fixed 540p output with opaque black bars. Never receives a decoded raw frame.
private final class LivePublishPixels {
    func sample(_ image: CGImage?, at time: Double) throws -> CMSampleBuffer {
        var pixel: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true]
        guard CVPixelBufferCreate(kCFAllocatorDefault, 960, 540, kCVPixelFormatType_32BGRA,
            attributes as CFDictionary, &pixel) == kCVReturnSuccess, let pixel else { throw LivePublishFailure.media }
        try LiveCPUBitmap.draw(image, into: pixel)
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel,
            formatDescriptionOut: &format) == noErr, let format else { throw LivePublishFailure.media }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 24),
            presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 90_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel,
            formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { throw LivePublishFailure.media }
        return sample
    }
}
