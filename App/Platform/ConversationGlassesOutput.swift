import AVFoundation
import UIKit
import Foundation
import TanosiCore

/// Main-conversation 24kHz playback to an explicitly resolved A2DP route.
/// SDK capture is separate: this owner installs no phone microphone tap and
/// never substitutes the phone speaker when the selected route disappears.
@MainActor final class ConversationGlassesOutput {
    private enum Phase { case idle, preparing, active, retiring }
    private var phase: Phase = .idle
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var ownsSession = false
    private var outputUID: String?
    private var generation = UUID(), playbackEpoch = UUID()
    private var routeReconciliation: Task<Void, Never>?
    private var queuedBytes = 0
    private var playbackDeadline: Double = 0
    private var enhanced = false
    private let speechEnhancementEnabled: @MainActor () -> Bool
    // #432: 이어폰 모드에서는 작은 안경 스피커용 음량 보정을 하지 않는다.
    init(speechEnhancementEnabled: @escaping @MainActor () -> Bool = { GlassesSpeechOutputPreference.isEnhanced() && !EarphoneOutputPreference.isEnabled() }) {
        self.speechEnhancementEnabled = speechEnhancementEnabled
    }
    func beginResponse() { enhanced = outputUID != nil && speechEnhancementEnabled() }
    private var observers: [NSObjectProtocol] = []
    private var onFailure: (@MainActor (VoiceFailure)->Void)?
    private let format = AVAudioFormat(standardFormatWithSampleRate:24_000,channels:1)!
    private(set) var inputResumeAfter: Double = 0
    var isPlaying: Bool { queuedBytes > 0 }
    var availablePlaybackBytes: Int { max(0,192_000-queuedBytes) }
    func isReady(outputUID: String?) -> Bool {
        phase == .active && engine.isRunning && self.outputUID == outputUID && routeMatches
    }

    func start(outputUID: String,onFailure: @escaping @MainActor (VoiceFailure)->Void) async throws {
        guard !outputUID.isEmpty, outputUID.utf8.count <= 1024 else { throw VoiceFailure.audioUnavailable }
        try await startResolved(outputUID:outputUID,onFailure:onFailure)
    }
    /// Playback-only text reply. A non-speaker OS route is never substituted.
    func startPhone(onFailure: @escaping @MainActor (VoiceFailure)->Void) async throws {
        try await startResolved(outputUID:nil,onFailure:onFailure)
    }
    private func startResolved(outputUID: String?,onFailure: @escaping @MainActor (VoiceFailure)->Void) async throws {
        guard phase == .idle, !ownsSession else { throw VoiceFailure.busy }
        try Task.checkCancellation()
        phase = .preparing; generation = UUID(); let ticket = generation
        self.outputUID = outputUID; self.onFailure = onFailure
        do {
            let session = AVAudioSession.sharedInstance()
            // iOS는 백그라운드에서 다른 앱 소리를 끊는(non-mixable) 세션을 켤 수 없다(AVAudioSession '!int').
            // 안경 버튼으로 백그라운드에서 시작할 때는 섞어 재생(mixWithOthers)으로 켠다 (#365).
            let background = UIApplication.shared.applicationState != .active
            try session.setCategory(.playback,mode:.default,options:background ? [.mixWithOthers] : [])
            do { try session.setActive(true) } catch {
                #if DEBUG
                NSLog("[TanosiVoice] glasses output activate failed background=%d error=%@", background ? 1 : 0, String(describing: error))
                #endif
                throw error
            }
            ownsSession = true
            // The OS chooses the route. A BLE UUID/display name does not select
            // an A2DP device, so the caller must supply the confirmed output UID.
            for attempt in 0...100 {
                try requireCurrent(ticket)
                if routeMatches { break }
                guard attempt < 100 else { throw VoiceFailure.audioUnavailable }
                try await Task.sleep(nanoseconds:20_000_000)
            }
            engine = AVAudioEngine(); player = AVAudioPlayerNode()
            engine.attach(player); engine.connect(player,to:engine.mainMixerNode,format:format)
            engine.prepare(); try engine.start()
            try requireCurrent(ticket)
            guard routeMatches else { throw VoiceFailure.audioUnavailable }
            phase = .active; beginResponse(); player.play()
            for name in [AVAudioSession.routeChangeNotification,AVAudioSession.interruptionNotification,
                         AVAudioSession.mediaServicesWereResetNotification,.AVAudioEngineConfigurationChange] {
                let routeChange = name == AVAudioSession.routeChangeNotification
                observers.append(NotificationCenter.default.addObserver(forName:name,
                    object:name == .AVAudioEngineConfigurationChange ? engine : nil,queue:.main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == ticket, self.phase == .active else { return }
                        if routeChange, self.routeMatches, self.engine.isRunning { return }
                        if routeChange {
                            self.scheduleRouteReconciliation(ticket: ticket)
                        } else {
                            self.fail(.interrupted)
                        }
                    }
                })
            }
        } catch {
            if generation == ticket { _ = stop() }
            throw error
        }
    }
    func play(_ pcm: Data) throws {
        guard phase == .active else {
            throw VoiceFailure.audioUnavailable
        }
        guard (engine.isRunning && routeMatches) || routeReconciliation != nil else {
            fail(.interrupted)
            throw VoiceFailure.audioUnavailable
        }
        guard !pcm.isEmpty, pcm.count.isMultiple(of:2), pcm.count <= 48_000 else { throw VoiceFailure.audioUnavailable }
        guard pcm.count <= availablePlaybackBytes else { throw VoiceFailure.overloaded }
        let count = pcm.count/2
        guard let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(count)),
              let samples = buffer.floatChannelData?[0] else { throw VoiceFailure.audioUnavailable }
        buffer.frameLength = AVAudioFrameCount(count)
        pcm.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for index in 0..<count {
                let value = UInt16(bytes[index*2]) | (UInt16(bytes[index*2+1])<<8)
                let sample = Int16(bitPattern:value)
                samples[index] = Float(enhanced ? GlassesSpeechLoudness.sample(sample) : sample)/32_768
            }
        }
        let ticket = generation, epoch = playbackEpoch, size = pcm.count
        queuedBytes += size; inputResumeAfter = .infinity
        playbackDeadline = ProcessInfo.processInfo.systemUptime + Double(queuedBytes) / 48_000 + 5
        player.scheduleBuffer(buffer,completionCallbackType:.dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == ticket, self.playbackEpoch == epoch, self.phase == .active else { return }
                self.queuedBytes = max(0,self.queuedBytes-size)
                if self.queuedBytes == 0 {
                    self.playbackDeadline = 0
                    self.inputResumeAfter = ProcessInfo.processInfo.systemUptime + 0.2
                }
            }
        }
    }
    func interruptOutput() {
        inputResumeAfter = ProcessInfo.processInfo.systemUptime + 0.2
        playbackDeadline = 0
        playbackEpoch = UUID(); queuedBytes = 0; player.stop()
        if phase == .active, engine.isRunning, routeMatches { player.play() }
    }
    func recoverStalledPlayback(at now: Double) -> Bool {
        guard phase == .active, queuedBytes > 0, now.isFinite,
              playbackDeadline > 0, now >= playbackDeadline else { return false }
        interruptOutput()
        return true
    }
    /// Retains AVAudioSession while a borrowed navigation cue retires.
    func stopDevicesKeepingSession() {
        routeReconciliation?.cancel(); routeReconciliation = nil
        generation = UUID(); playbackEpoch = UUID(); queuedBytes = 0; inputResumeAfter = 0; playbackDeadline = 0
        observers.forEach(NotificationCenter.default.removeObserver); observers = []
        onFailure = nil; player.stop(); engine.stop()
        phase = ownsSession ? .retiring : .idle
    }
    @discardableResult func stop() -> Bool {
        stopDevicesKeepingSession()
        if ownsSession {
            do { try AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
            catch { return false }
            ownsSession = false
        }
        outputUID = nil; phase = .idle; return true
    }
    private var routeMatches: Bool {
        guard ownsSession else { return false }
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if outputUID == nil { return outputs.count == 1 && outputs[0].portType == .builtInSpeaker }
        return outputs.count == 1 && outputs[0].portType == .bluetoothA2DP && outputs[0].uid == outputUID
    }
    private func scheduleRouteReconciliation(ticket: UUID) {
        routeReconciliation?.cancel()
        routeReconciliation = Task { @MainActor [weak self] in
            // #393: 안경 블루투스가 잠깐 흔들리면 스피커 경로도 잠시 사라진다. 바로 끝내지 않고
            // 최대 8초 동안 같은 안경 스피커가 돌아오는지 기다린 뒤에만 안경 끊김으로 끝낸다.
            var waited = 0
            while true {
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
                guard let self, self.generation == ticket, self.phase == .active else { return }
                if self.routeMatches { break }
                waited += 1
                if waited >= 16 {
                    self.routeReconciliation = nil
                    self.fail(.glassesDisconnected)
                    return
                }
            }
            guard let self, self.generation == ticket, self.phase == .active else { return }
            if !self.engine.isRunning {
                do {
                    self.engine.prepare()
                    try self.engine.start()
                    self.player.play()
                } catch {
                    self.routeReconciliation = nil
                    self.fail(.interrupted)
                    return
                }
            }
            self.routeReconciliation = nil
        }
    }
    private func requireCurrent(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard generation == ticket, phase == .preparing else { throw VoiceFailure.interrupted }
    }
    private func fail(_ error: VoiceFailure) {
        guard phase == .active else { return }
        let notify = onFailure; stopDevicesKeepingSession(); notify?(error)
    }
}
