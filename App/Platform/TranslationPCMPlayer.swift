import AVFoundation
import Foundation
import TanosiCore

/// Coalesces actual mixer-render notices before crossing to MainActor. No audio
/// samples leave the render callback and no per-buffer unbounded Task queue is made.
private final class TranslationRenderMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var scheduled = false
    private var closed = false
    private let receive: @MainActor () -> Void
    init(receive: @escaping @MainActor () -> Void) { self.receive = receive }
    func rendered() {
        lock.lock()
        guard !closed && !scheduled else { lock.unlock(); return }
        scheduled = true; lock.unlock()
        Task { @MainActor [weak self] in self?.drain() }
    }
    @MainActor private func drain() {
        lock.lock(); scheduled = false; let stopped = closed; lock.unlock()
        if !stopped { receive() }
    }
    func close() { lock.lock(); closed = true; lock.unlock() }
}

/// A single turn's 24kHz PCM16 player. Session/microphone ownership belongs to
/// TranslationAudioSession. This object never activates/deactivates the shared
/// AVAudioSession or guesses which Bluetooth peripheral is the glasses.
@MainActor final class TranslationPCMPlayer: TranslationPhysicalSpeaker {
    var onPlayback: (@MainActor (Bool) -> Void)?
    private(set) var playedPCMBytes = 0
    private enum Phase { case idle, preparing, playing, finishing, stopped }
    private var phase: Phase = .idle
    private var generation = UUID()
    private var responseID: String?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var renderMailbox: TranslationRenderMailbox?
    private var tapInstalled = false
    private var rendered = false
    private var muted = false
    private var enhanced = false
    private let speechEnhancementEnabled: @MainActor () -> Bool
    private var pending: [UUID: Int] = [:]
    private var pendingBytes = 0
    private var finishing: CheckedContinuation<Void, Error>?
    private var monitor: Task<Void, Never>?
    private var outputFormat: AVAudioFormat?
    private let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private let prepareRoute: @MainActor () async throws -> AVAudioEngine
    private let routeIsValid: @MainActor () -> Bool
    private let onFailure: @MainActor () -> Void

    init(prepareRoute: @escaping @MainActor () async throws -> AVAudioEngine,
         routeIsValid: @escaping @MainActor () -> Bool,
         speechEnhancementEnabled: @escaping @MainActor () -> Bool = { false },
         onFailure: @escaping @MainActor () -> Void) {
        self.prepareRoute = prepareRoute; self.routeIsValid = routeIsValid; self.onFailure = onFailure
        self.speechEnhancementEnabled = speechEnhancementEnabled
    }
    func begin(responseID: String) async throws {
        guard phase == .idle, !responseID.isEmpty else { throw TranslationOutputFailure.routeOrPlayback }
        phase = .preparing; self.responseID = responseID; let ticket = generation
        enhanced = speechEnhancementEnabled()
        do {
            let engine = try await prepareRoute()
            guard ticket == generation && phase == .preparing && !Task.isCancelled && routeIsValid() else { throw TranslationOutputFailure.closed }
            guard engine.isRunning else { throw TranslationOutputFailure.routeOrPlayback }
            let player = AVAudioPlayerNode()
            self.engine = engine; self.player = player
            engine.attach(player); engine.connect(player, to: engine.mainMixerNode, format: pcmFormat)
            player.volume = muted ? 0 : 1
            let mailbox = TranslationRenderMailbox { [weak self] in
                guard let self, self.generation == ticket, self.phase == .playing || self.phase == .finishing,
                      self.pendingBytes > 0, self.routeIsValid() else { return }
                if !self.rendered {
                    self.rendered = true
                    #if DEBUG
                    NSLog("[Translation] translated PCM rendered by active output route")
                    #endif
                    self.onPlayback?(true)
                }
            }
            renderMailbox = mailbox
            // A nonzero mixer render proves more than scheduleBuffer/isPlaying.
            // It still cannot prove acoustic audibility or identify the listener.
            engine.mainMixerNode.installTap(onBus: 0, bufferSize: 256, format: nil) { buffer, _ in
                guard buffer.frameLength > 0, buffer.frameLength <= 8_192,
                      let channels = buffer.floatChannelData else { return }
                let frames = Int(buffer.frameLength)
                for channel in 0..<min(Int(buffer.format.channelCount), 2) {
                    for index in 0..<frames where abs(channels[channel][index]) > 0.000001 { mailbox.rendered(); return }
                }
            }
            tapInstalled = true
            guard routeIsValid(), engine.isRunning else { throw TranslationOutputFailure.routeOrPlayback }
            outputFormat = engine.outputNode.outputFormat(forBus: 0); phase = .playing
            monitor = Task { [weak self] in
                var invalidSince: Double?
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                    guard let self, self.generation == ticket, self.phase != .stopped else { return }
                    let valid = self.routeIsValid() && self.engine?.isRunning == true &&
                        self.engine?.outputNode.outputFormat(forBus: 0) == self.outputFormat
                    if valid {
                        invalidSince = nil
                    } else {
                        let now = ProcessInfo.processInfo.systemUptime
                        if invalidSince == nil { invalidSince = now }
                        // Bluetooth output can briefly renegotiate its route and
                        // engine format while iOS restores the selected device.
                        if now - (invalidSince ?? now) >= 8 { self.fail(); return }
                    }
                }
            }
        } catch { stop(); throw error }
    }
    func append(responseID: String, pcm: Data) -> Bool {
        guard phase == .playing, self.responseID == responseID, routeIsValid(), let engine, engine.isRunning,
              let player, !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count <= 1_440_000 - pendingBytes else { return false }
        let ticket = generation
        // 100ms completion granularity returns the real consumed backlog budget
        // during a long response; a single 30s provider chunk cannot hide progress.
        for offset in stride(from: 0, to: pcm.count, by: 4_800) {
            let bytes = min(4_800, pcm.count - offset); let frames = bytes / 2
            guard let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(frames)),
                  let samples = buffer.floatChannelData?[0] else { fail(); return false }
            buffer.frameLength = AVAudioFrameCount(frames)
            pcm.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                for index in 0..<frames {
                    let position = offset + index * 2
                    let sample = UInt16(source[position]) | (UInt16(source[position + 1]) << 8)
                    let value = Int16(bitPattern: sample)
                    samples[index] = Float(enhanced ? GlassesSpeechLoudness.sample(value) : value) / 32_768
                }
            }
            let id = UUID(); pending[id] = bytes; pendingBytes += bytes
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.completed(id, generation: ticket) }
            }
        }
        if !player.isPlaying { player.play() }
        return true
    }
    func finish(responseID: String) async throws {
        guard phase == .playing, self.responseID == responseID, routeIsValid() else { throw TranslationOutputFailure.routeOrPlayback }
        phase = .finishing
        if pending.isEmpty { return }
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { finishing = $0 }
        }, onCancel: { [weak self] in Task { @MainActor in self?.stop() } })
    }
    func mute(_ value: Bool) { muted = value; player?.volume = value ? 0 : 1 }
    func stop() {
        guard phase != .stopped else { return }
        phase = .stopped; generation = UUID(); monitor?.cancel(); monitor = nil
        renderMailbox?.close(); renderMailbox = nil
        let waiter = finishing; finishing = nil
        if tapInstalled { engine?.mainMixerNode.removeTap(onBus: 0); tapInstalled = false }
        player?.stop()
        pending = [:]; pendingBytes = 0; rendered = false; onPlayback?(false)
        waiter?.resume(throwing: TranslationOutputFailure.closed)
    }
    func release() async {
        // AVAudioPlayerNode.stop is synchronous. Cancel the
        // callback generation before stopping so a stop completion is never counted
        // as played data. The shared engine and microphone remain active for the
        // other input lane; only this upstream player node is disconnected.
        stop()
        if let player { engine?.disconnectNodeOutput(player); engine?.detach(player) }
        player = nil; engine = nil; outputFormat = nil
    }
    private func completed(_ id: UUID, generation ticket: UUID) {
        guard generation == ticket, phase == .playing || phase == .finishing, let bytes = pending.removeValue(forKey: id) else { return }
        guard routeIsValid(), engine?.isRunning == true else { fail(); return }
        pendingBytes -= bytes; playedPCMBytes += bytes
        if pending.isEmpty {
            rendered = false; onPlayback?(false)
            let waiter = finishing; finishing = nil; waiter?.resume()
        }
    }
    private func fail() { guard phase != .stopped else { return }; stop(); onFailure() }
}
