@preconcurrency import AVFoundation
@preconcurrency import Speech
import Foundation
import TanosiCore

/// Owns a single microphone stream shared by the AAC writer and recognizer.
/// Recognition failure never deletes or terminates the recording file.
@MainActor final class PhoneVoiceMemoAudio: VoiceMemoCapturing {
    private var engine: AVAudioEngine?
    private var sink: VoiceMemoAudioSink?
    private var tapInstalled = false
    private var ownsSession = false
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var recognitionFinished = false
    private var generation = UUID()
    private var observers: [NSObjectProtocol] = []
    private var output: URL?
    private var teardown: Task<Void, Never>?

    func requestMicrophonePermission() async -> Bool {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined: return await withCheckedContinuation { reply in session.requestRecordPermission { reply.resume(returning: $0) } }
        @unknown default: return false
        }
    }
    func start(to file: URL, onTranscript: @escaping @MainActor (String) -> Void,
               onWarning: @escaping @MainActor (String) -> Void,
               onFailure: @escaping @MainActor () -> Void) async throws {
        guard !ownsSession, engine == nil, teardown == nil,
              !FileManager.default.fileExists(atPath: file.path),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else { throw VoiceFailure.audioUnavailable }
        let authorization: SFSpeechRecognizerAuthorizationStatus
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            authorization = await withCheckedContinuation { reply in SFSpeechRecognizer.requestAuthorization { reply.resume(returning: $0) } }
        } else { authorization = SFSpeechRecognizer.authorizationStatus() }
        try Task.checkCancellation()
        generation = UUID(); let ticket = generation
        recognitionFinished = false; output = file
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true); ownsSession = true
            guard let microphone = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { throw VoiceFailure.audioUnavailable }
            try session.setPreferredInput(microphone)
            let engine = AVAudioEngine(); self.engine = engine
            let input = engine.inputNode, format = input.outputFormat(forBus: 0)
            guard (8_000...192_000).contains(format.sampleRate), (1...2).contains(format.channelCount),
                  let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 1, interleaved: false),
                  let converter = AVAudioConverter(from: format, to: target) else { throw VoiceFailure.audioUnavailable }
            if authorization == .authorized, let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ko-KR")), recognizer.isAvailable {
                self.recognizer = recognizer
                let request = SFSpeechAudioBufferRecognitionRequest(); self.request = request
                request.shouldReportPartialResults = true
                request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
                recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    let text = result.map { String($0.bestTranscription.formattedString.prefix(100_000)) }
                    let final = result?.isFinal == true, failed = error != nil
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == ticket else { return }
                        if let text { onTranscript(text) }
                        if final || failed { self.recognitionFinished = true; self.sink?.endRecognition() }
                        if failed { onWarning("음성인식을 마치지 못했습니다. 녹음 파일은 계속 저장됩니다.") }
                    }
                }
            } else { onWarning("음성인식을 사용할 수 없어 녹음 파일만 저장됩니다.") }
            let sink = try VoiceMemoAudioSink(file: file, request: request) {
                Task { @MainActor [weak self] in guard let self, self.generation == ticket else { return }; onFailure() }
            }
            self.sink = sink
            if recognitionFinished { sink.endRecognition() }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                guard buffer.frameLength <= 8_192 else { sink.reject(); return }
                let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 44_100 / format.sampleRate) + 128)
                guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { sink.reject(); return }
                var supplied = false; var conversionError: NSError?
                let status = converter.convert(to: converted, error: &conversionError) { _, state in
                    if supplied { state.pointee = .noDataNow; return nil }
                    supplied = true; state.pointee = .haveData; return buffer
                }
                guard conversionError == nil, status != .error else { sink.reject(); return }
                if converted.frameLength > 0 { sink.enqueue(converted) }
            }
            tapInstalled = true; engine.prepare(); try engine.start()
            guard session.currentRoute.inputs.contains(where: { $0.uid == microphone.uid }) else { throw VoiceFailure.audioUnavailable }
            for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification, AVAudioSession.mediaServicesWereResetNotification] {
                let routeChanged = name == AVAudioSession.routeChangeNotification
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == ticket, self.ownsSession else { return }
                        if routeChanged, session.currentRoute.inputs.contains(where: { $0.uid == microphone.uid }),
                           self.engine?.inputNode.outputFormat(forBus: 0) == format { return }
                        onFailure()
                    }
                })
            }
        } catch { await close(); throw error }
    }
    /// Finish and finalize the file before returning. A task cancellation still
    /// drains writes and retires AVAudioSession; callers retain their lease.
    func finish() async throws -> Int64 {
        let file = output
        await close(waitForRecognition: true)
        guard let file else { throw VoiceFailure.audioUnavailable }
        try CompleteMediaContainer.validateISOFile(file)
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration), tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty, duration.seconds.isFinite, duration.seconds > 0,
              duration.seconds < Double(Int64.max) / 1_000 else { throw VoiceFailure.audioUnavailable }
        return max(1, Int64(duration.seconds * 1_000))
    }
    func close(waitForRecognition: Bool = false) async {
        if let teardown { await teardown.value; return }
        teardown = Task { [self] in
            observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
            if tapInstalled { engine?.inputNode.removeTap(onBus: 0); tapInstalled = false }
            engine?.stop(); engine = nil
            if let sink { await sink.close() } else { request?.endAudio() }
            sink = nil
            if waitForRecognition, recognition != nil {
                let deadline = ProcessInfo.processInfo.systemUptime + 1.5
                while !recognitionFinished, ProcessInfo.processInfo.systemUptime < deadline {
                    await Task { try? await Task.sleep(nanoseconds: 20_000_000) }.value
                }
            }
            generation = UUID(); recognition?.cancel(); recognition = nil; request = nil; recognizer = nil
            if ownsSession {
                while true {
                    do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); break }
                    catch { await Task { try? await Task.sleep(nanoseconds: 100_000_000) }.value }
                }
                ownsSession = false
            }
            output = nil
        }
        await teardown?.value; teardown = nil
    }
}

/// A bounded serial writer removes disk/recognizer work from the real-time tap.
/// Every enqueued buffer is newly allocated by the converter and never reused.
private final class VoiceMemoAudioSink: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "tanoci.voice-memo.writer")
    private var pending = 0, accepting = true, reported = false
    private var file: AVAudioFile?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var samples: Int64 = 0
    private let failure: @Sendable () -> Void
    init(file url: URL, request: SFSpeechAudioBufferRecognitionRequest?, failure: @escaping @Sendable () -> Void) throws {
        self.file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000], commonFormat: .pcmFormatFloat32, interleaved: false)
        self.request = request; self.failure = failure
        // The user starts recording after unlocking. Keep this app-private
        // recovery file writable/readable when the screen locks mid-recording.
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
    }
    func enqueue(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        guard accepting else { lock.unlock(); return }
        guard pending < 32 else { lock.unlock(); reject(); return }
        pending += 1
        // Queue insertion stays under the lock, so close's barrier cannot pass
        // a buffer that was already admitted by the audio tap.
        queue.async { [self] in
            defer { lock.lock(); pending -= 1; lock.unlock() }
            do {
                guard let file else { return }
                try file.write(from: buffer); samples += Int64(buffer.frameLength)
                request?.append(buffer)
                if samples >= 44_100 * 7_200 { reject() }
            } catch { reject() }
        }
        lock.unlock()
    }
    func reject() {
        lock.lock(); accepting = false; let notify = !reported; reported = true; lock.unlock()
        if notify { failure() }
    }
    func endRecognition() { queue.async { [self] in request?.endAudio(); request = nil } }
    func close() async {
        await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
            lock.lock(); accepting = false
            queue.async { [self] in
                request?.endAudio(); request = nil
                // Releasing the last writer finalizes the AAC container before
                // the continuation allows the draft to be inspected/published.
                file = nil; reply.resume()
            }
            lock.unlock()
        }
    }
}
