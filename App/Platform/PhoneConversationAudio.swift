import AVFoundation
import UIKit
import Foundation
import TanosiCore

@MainActor final class PhoneConversationAudio {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var mailbox: MicrophoneMailbox?
    private var tapInstalled = false
    private var ownsSession = false
    private var sessionEpoch = UUID()
    private var outputUID: String?, microphoneUID: String?
    private var pendingOutputUID: String?
    var onOutputAvailable: (@MainActor ()->Void)?
    var outputNeedsResolution: Bool { pendingOutputUID != nil }
    private var failure: (@MainActor (VoiceFailure)->Void)?
    private(set) var inputResumeAfter: Double = 0
    var isPlaying: Bool { queuedPlaybackBytes > 0 }
    var availablePlaybackBytes: Int { max(0,192_000-queuedPlaybackBytes) }
    func suppressMicrophone(_ value: Bool) { mailbox?.suppress(value) }
    private var observers: [NSObjectProtocol] = []
    private var playbackEpoch = UUID()
    private var queuedPlaybackBytes = 0
    private var enhanced = false
    private let speechEnhancementEnabled: @MainActor () -> Bool
    init(speechEnhancementEnabled: @escaping @MainActor () -> Bool = { GlassesSpeechOutputPreference.isEnhanced() }) {
        self.speechEnhancementEnabled = speechEnhancementEnabled
    }
    func beginResponse() { enhanced = outputUID != nil && speechEnhancementEnabled() }
    private let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!

    func requestPermission() async -> Bool {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined:
            return await withCheckedContinuation { continuation in
                session.requestRecordPermission { continuation.resume(returning: $0) }
            }
        @unknown default: return false
        }
    }
    func start(outputUID: String? = nil, onPCM: @escaping @MainActor (Data) -> Void, onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws {
        try Task.checkCancellation()
        if let outputUID, outputUID.isEmpty || outputUID.utf8.count > 1024 { throw VoiceFailure.audioUnavailable }
        guard stop() else { throw VoiceFailure.audioUnavailable }
        let sessionTicket = sessionEpoch
        self.outputUID = outputUID; failure = onFailure
        do {
            let session = AVAudioSession.sharedInstance()
            // Keep the built-in microphone while using the normal speaker output mode.
            // iOS는 백그라운드(잠금 포함)에서 다른 앱 소리를 끊는(non-mixable) 세션을 켤 수 없다(AVAudioSession '!int').
            // 호출어·안경 버튼으로 백그라운드에서 시작할 때는 섞어 재생(mixWithOthers)으로 켠다 (#366).
            let background = UIApplication.shared.applicationState != .active
            var options: AVAudioSession.CategoryOptions = outputUID == nil ? [.defaultToSpeaker,.allowBluetoothA2DP] : [.allowBluetoothA2DP]
            if background { options.insert(.mixWithOthers) }
            try session.setCategory(.playAndRecord, mode: .default, options: options)
            try session.setActive(true); ownsSession = true
            guard let microphone = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { throw VoiceFailure.audioUnavailable }
            microphoneUID = microphone.uid
            try session.setPreferredInput(microphone)
            try session.overrideOutputAudioPort(outputUID == nil ? .speaker : .none)
            for attempt in 0...100 {
                try Task.checkCancellation()
                guard sessionEpoch == sessionTicket else { throw VoiceFailure.interrupted }
                if routeMatches { break }
                guard attempt < 100 else { throw VoiceFailure.audioUnavailable }
                try await Task.sleep(nanoseconds:20_000_000)
            }
            if #available(iOS 18.2, *), session.isEchoCancelledInputAvailable {
                try? session.setPrefersEchoCancelledInput(true)
            }
            engine = AVAudioEngine(); player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
            let input = engine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.sampleRate >= 8_000, inputFormat.sampleRate <= 192_000,
                  inputFormat.channelCount > 0, inputFormat.channelCount <= 2,
                  let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
                  let converter = AVAudioConverter(from: inputFormat, to: target) else { throw VoiceFailure.audioUnavailable }
            let bridge = MicrophoneMailbox(deliver: { [weak self] data in
                guard let self, self.sessionEpoch == sessionTicket, self.ownsSession else { return }
                guard self.engine.isRunning else { self.fail(.interrupted); return }
                if !self.routeMatches, !self.observeAvailableOutput(inputFormat:inputFormat) {
                    self.fail(.interrupted); return
                }
                onPCM(data)
            }, fail: { [weak self] error in
                guard let self, self.sessionEpoch == sessionTicket else { return }; self.fail(error)
            })
            mailbox = bridge
            input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
                guard let captureTicket = bridge.captureTicket() else { return }
                guard buffer.frameLength <= 8_192 else { bridge.reject(.audioUnavailable); return }
                let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16_000 / inputFormat.sampleRate) + 128)
                guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
                    bridge.reject(.audioUnavailable); return
                }
                var supplied = false
                var error: NSError?
                let status = converter.convert(to: converted, error: &error) { _, inputStatus in
                    if supplied { inputStatus.pointee = .noDataNow; return nil }
                    supplied = true; inputStatus.pointee = .haveData; return buffer
                }
                guard error == nil, status != .error else { bridge.reject(.audioUnavailable); return }
                let audio = converted.audioBufferList.pointee.mBuffers
                guard converted.frameLength > 0, let pointer = audio.mData else { return }
                let data = Data(bytes: pointer, count: Int(converted.frameLength) * 2)
                for offset in stride(from: 0, to: data.count, by: 3_200) {
                    bridge.push(data.subdata(in: offset..<min(offset + 3_200, data.count)), capturedAt: captureTicket)
                }
            }
            tapInstalled = true
            engine.prepare(); try engine.start(); beginResponse(); player.play()
            try Task.checkCancellation()
            guard sessionEpoch == sessionTicket, routeMatches else { throw VoiceFailure.audioUnavailable }
            for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                         AVAudioSession.mediaServicesWereResetNotification, .AVAudioEngineConfigurationChange] {
                let isRouteChange = name == AVAudioSession.routeChangeNotification
                observers.append(NotificationCenter.default.addObserver(forName: name, object: name == .AVAudioEngineConfigurationChange ? engine : nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.ownsSession, self.sessionEpoch == sessionTicket else { return }
                        // Ignore delayed setup notifications when the negotiated
                        // phone route and converter input format are unchanged.
                        if isRouteChange {
                            let format = self.engine.inputNode.outputFormat(forBus: 0)
                            if self.routeMatches, self.engine.isRunning, format == inputFormat {
                                if self.pendingOutputUID != nil { self.pendingOutputUID = nil; self.onOutputAvailable?() }
                                return
                            }
                            if self.observeAvailableOutput(inputFormat:inputFormat) { return }
                        }
                        self.fail(.interrupted)
                    }
                })
            }
        } catch {
            if sessionEpoch == sessionTicket { _ = stop() }
            throw error
        }
    }
    /// An OS-selected A2DP device appearing between answers is only a candidate.
    /// Keep the chosen built-in mic; output remains blocked until the next
    /// response resolves identity. A playing answer never moves halfway through.
    private func observeAvailableOutput(inputFormat: AVAudioFormat) -> Bool {
        guard ownsSession, outputUID == nil, queuedPlaybackBytes == 0, engine.isRunning,
              engine.inputNode.outputFormat(forBus:0) == inputFormat, let microphoneUID else { return false }
        let route = AVAudioSession.sharedInstance().currentRoute
        guard route.inputs.count == 1, route.inputs[0].portType == .builtInMic, route.inputs[0].uid == microphoneUID,
              route.outputs.count == 1, route.outputs[0].portType == .bluetoothA2DP,
              !route.outputs[0].uid.isEmpty, route.outputs[0].uid.utf8.count <= 1024 else { return false }
        let candidate = route.outputs[0].uid
        if pendingOutputUID != candidate { pendingOutputUID = candidate; onOutputAvailable?() }
        return true
    }
    private var routeMatches: Bool {
        guard ownsSession, let microphoneUID else { return false }
        let route = AVAudioSession.sharedInstance().currentRoute
        guard route.inputs.count == 1, route.inputs[0].portType == .builtInMic,
              route.inputs[0].uid == microphoneUID, route.outputs.count == 1 else { return false }
        if let outputUID { return route.outputs[0].portType == .bluetoothA2DP && route.outputs[0].uid == outputUID }
        return route.outputs[0].portType == .builtInSpeaker
    }
    private func fail(_ error: VoiceFailure) {
        let notify = failure; stopDevicesKeepingSession(); notify?(error)
    }
    func play(_ pcm: Data) throws {
        guard engine.isRunning, routeMatches else { fail(.interrupted); throw VoiceFailure.audioUnavailable }
        guard pcm.count > 0, pcm.count.isMultiple(of: 2), pcm.count <= 48_000 else { throw VoiceFailure.audioUnavailable }
        guard queuedPlaybackBytes + pcm.count <= 192_000 else { throw VoiceFailure.overloaded }
        let count = pcm.count / 2
        guard let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(count)),
              let samples = buffer.floatChannelData?[0] else { throw VoiceFailure.audioUnavailable }
        buffer.frameLength = AVAudioFrameCount(count)
        pcm.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for index in 0..<count {
                let value = UInt16(bytes[index * 2]) | (UInt16(bytes[index * 2 + 1]) << 8)
                let sample = Int16(bitPattern: value)
                samples[index] = Float(enhanced ? GlassesSpeechLoudness.sample(sample) : sample) / 32_768
            }
        }
        let epoch = playbackEpoch; let byteCount = pcm.count
        queuedPlaybackBytes += byteCount; inputResumeAfter = .infinity
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playbackEpoch == epoch else { return }
                self.queuedPlaybackBytes = max(0, self.queuedPlaybackBytes - byteCount)
                if self.queuedPlaybackBytes == 0 { self.inputResumeAfter = ProcessInfo.processInfo.systemUptime + 0.2 }
            }
        }
    }
    func interruptOutput() {
        if queuedPlaybackBytes > 0 { inputResumeAfter = ProcessInfo.processInfo.systemUptime + 0.2 }
        playbackEpoch = UUID(); queuedPlaybackBytes = 0; player.stop()
        if engine.isRunning { player.play() }
    }
    @discardableResult func stop() -> Bool {
        stopDevicesKeepingSession()
        if ownsSession {
            do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); ownsSession = false }
            catch { return false }
        }
        return true
    }
    /// Used after conversation termination while TTS still uses the shared
    /// session. Capture/player stop immediately; deactivation waits for TTS.
    func stopDevicesKeepingSession() {
        sessionEpoch = UUID(); outputUID = nil; microphoneUID = nil; pendingOutputUID = nil; failure = nil; inputResumeAfter = 0
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers.removeAll()
        mailbox?.close(); mailbox = nil
        playbackEpoch = UUID(); queuedPlaybackBytes = 0
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        player.stop(); engine.stop()
    }
}
