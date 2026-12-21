import AVFoundation
import Foundation
import TanosiCore

/// Built-in phone microphone only. Recording has no playback node or speaker
/// route and never reconfigures itself automatically after an interruption.
@MainActor final class PhoneMeetingAudio {
    private var engine = AVAudioEngine()
    private var mailbox: MicrophoneMailbox?
    private var ownsSession = false
    private var tapInstalled = false
    private var observers: [NSObjectProtocol] = []
    func requestPermission() async -> Bool {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined:
            return await withCheckedContinuation { continuation in session.requestRecordPermission { continuation.resume(returning: $0) } }
        @unknown default: return false
        }
    }
    func start(onPCM: @escaping @MainActor (Data) -> Void, onFailure: @escaping @MainActor (VoiceFailure) -> Void) throws {
        stop()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [])
        try session.setActive(true); ownsSession = true
        do {
            guard let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { throw VoiceFailure.audioUnavailable }
            try session.setPreferredInput(mic)
            engine = AVAudioEngine()
            let input = engine.inputNode; let format = input.outputFormat(forBus: 0)
            guard (8_000...192_000).contains(format.sampleRate), (1...2).contains(format.channelCount),
                  let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
                  let converter = AVAudioConverter(from: format, to: target) else { throw VoiceFailure.audioUnavailable }
            let bridge = MicrophoneMailbox(deliver: onPCM, fail: onFailure); mailbox = bridge
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                guard buffer.frameLength <= 8_192 else { bridge.reject(.audioUnavailable); return }
                let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16_000 / format.sampleRate) + 128)
                guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { bridge.reject(.audioUnavailable); return }
                var supplied = false; var error: NSError?
                let status = converter.convert(to: output, error: &error) { _, state in
                    if supplied { state.pointee = .noDataNow; return nil }
                    supplied = true; state.pointee = .haveData; return buffer
                }
                guard error == nil, status != .error else { bridge.reject(.audioUnavailable); return }
                guard output.frameLength > 0, let pointer = output.audioBufferList.pointee.mBuffers.mData else { return }
                let data = Data(bytes: pointer, count: Int(output.frameLength) * 2)
                for offset in stride(from: 0, to: data.count, by: 3_200) {
                    bridge.push(data.subdata(in: offset..<min(offset + 3_200, data.count)))
                }
            }
            tapInstalled = true; engine.prepare(); try engine.start()
            guard session.currentRoute.inputs.contains(where: { $0.uid == mic.uid }) else { throw VoiceFailure.audioUnavailable }
            for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification, AVAudioSession.mediaServicesWereResetNotification] {
                let routeChange = name == AVAudioSession.routeChangeNotification
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.ownsSession else { return }
                        if routeChange, AVAudioSession.sharedInstance().currentRoute.inputs.contains(where: { $0.uid == mic.uid }),
                           self.engine.inputNode.outputFormat(forBus: 0) == format { return }
                        onFailure(.interrupted)
                    }
                })
            }
        } catch { stop(); throw error }
    }
    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers.removeAll()
        mailbox?.close(); mailbox = nil
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        engine.stop()
        if ownsSession { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); ownsSession = false }
    }
}
