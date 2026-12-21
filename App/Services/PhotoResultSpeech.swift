@preconcurrency import AVFoundation
import TanosiCore

/// Korean system speech, at the default rate, on the current media output.
/// PhotoSpeechSession owns the speaker lease until this adapter fully retires.
@MainActor final class PhotoResultSpeech: NSObject, PhotoSpeechPort, AVSpeechSynthesizerDelegate {
    private var synthesizer: AVSpeechSynthesizer?
    private var utterance: AVSpeechUtterance?
    private var started: (@MainActor () -> Void)?
    private var receivedFinish = false
    private var stopRequested = false
    private var failure: PhotoSpeechFailure?
    private var mediaReset = false
    private var observers: [NSObjectProtocol] = []
    private var generation = UUID()

    func play(_ plan: PhotoSpeechPlan, started: @escaping @MainActor () -> Void) async throws {
        guard synthesizer == nil else { throw PhotoSpeechFailure.busy }
        try Task.checkCancellation()
        guard let voice = AVSpeechSynthesisVoice(language: plan.language) else { throw PhotoSpeechFailure.unavailable }
        let ticket = UUID(); generation = ticket
        let synth = AVSpeechSynthesizer(), audio = AVAudioSession.sharedInstance()
        synthesizer = synth; self.started = started
        receivedFinish = false; stopRequested = false; failure = nil; mediaReset = false
        synth.usesApplicationAudioSession = true; synth.delegate = self
        installObservers(ticket: ticket)
        var activated = false
        var outcome: (any Error)?
        do {
            try audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
            try audio.setActive(true); activated = true
            let deadline = ProcessInfo.processInfo.systemUptime + 1_200
            for text in plan.chunks {
                try requireActive()
                let phrase = AVSpeechUtterance(string: text); utterance = phrase
                phrase.voice = voice; phrase.rate = AVSpeechUtteranceDefaultSpeechRate
                receivedFinish = false; synth.speak(phrase)
                let phraseDeadline = min(deadline, ProcessInfo.processInfo.systemUptime + 120)
                while !receivedFinish {
                    try requireActive()
                    guard ProcessInfo.processInfo.systemUptime < phraseDeadline else { throw PhotoSpeechFailure.timedOut }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                try requireActive()
            }
        } catch { outcome = error }
        // Cancellation is a request, not proof that the audio device is free.
        synth.stopSpeaking(at: .immediate)
        while !mediaReset && (synth.isSpeaking || synth.isPaused) { await retirementPause() }
        synth.delegate = nil; utterance = nil; self.started = nil
        if activated, !mediaReset {
            while true {
                do { try audio.setActive(false, options: .notifyOthersOnDeactivation); break }
                catch {
                    if outcome == nil { outcome = PhotoSpeechFailure.unavailable }
                    if mediaReset { break }
                    await retirementPause()
                }
            }
        }
        // A reset destroys the previous audio objects. Discard them; only a new
        // explicit analysis can create a fresh synth/category/session afterward.
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
        synthesizer = nil; generation = UUID()
        if let failure, outcome == nil { outcome = failure }
        if stopRequested, outcome == nil { outcome = CancellationError() }
        if let outcome { throw outcome }
    }
    func stop() { stopRequested = true; synthesizer?.stopSpeaking(at: .immediate) }
    func speechSynthesizer(_ source: AVSpeechSynthesizer, didStart phrase: AVSpeechUtterance) {
        guard synthesizer === source, utterance === phrase, !stopRequested, failure == nil else { return }
        let callback = started; started = nil; callback?()
    }
    func speechSynthesizer(_ source: AVSpeechSynthesizer, didFinish phrase: AVSpeechUtterance) {
        guard synthesizer === source, utterance === phrase else { return }; receivedFinish = true
    }
    func speechSynthesizer(_ source: AVSpeechSynthesizer, didCancel phrase: AVSpeechUtterance) {
        guard synthesizer === source, utterance === phrase else { return }
        if !stopRequested, failure == nil { failure = .interrupted }
    }
    private func requireActive() throws {
        try Task.checkCancellation()
        if let failure { throw failure }
        if stopRequested { throw CancellationError() }
    }
    private func interrupt(reset: Bool = false) {
        mediaReset = mediaReset || reset; failure = .interrupted
        synthesizer?.stopSpeaking(at: .immediate)
    }
    private func installObservers(ticket: UUID) {
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notice in
            guard let raw = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            Task { @MainActor in guard let self, self.generation == ticket else { return }; self.interrupt() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notice in
            guard let raw = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
            Task { @MainActor in guard let self, self.generation == ticket else { return }; self.interrupt() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in guard let self, self.generation == ticket else { return }; self.interrupt(reset: true) }
        })
    }
    private func retirementPause() async {
        await Task { try? await Task.sleep(nanoseconds: 100_000_000) }.value
    }
}
