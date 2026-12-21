import Foundation

/// Android requires eight seconds of simultaneous HFP/video before publishing.
/// A privacy-black frame can prove video liveness, but cannot open this gate.
public struct LiveBroadcastPreflight {
    public enum State: Equatable, Sendable { case waiting, ready, failed }
    public private(set) var state: State = .waiting
    private var firstPCM: Double?
    private var lastPCM: Double?
    private var lastVideo: Double?
    private var privacyReady = false
    private var previousNow: Double?
    public init() {}
    public mutating func audio(capturedAt: Double, now: Double) {
        guard validate(now), valid(capturedAt, now: now, maximumAge: 0.5),
              lastPCM == nil || capturedAt > lastPCM! else { state = .failed; return }
        if firstPCM == nil { firstPCM = now }
        lastPCM = capturedAt
    }
    public mutating func video(receivedAt: Double, privacyReady: Bool, now: Double) {
        guard validate(now), valid(receivedAt, now: now, maximumAge: 1.5),
              lastVideo == nil || receivedAt >= lastVideo! else { state = .failed; return }
        lastVideo = receivedAt; self.privacyReady = privacyReady
    }
    public mutating func blockPrivacy() { privacyReady = false }
    public mutating func tick(now: Double) -> State {
        guard validate(now), state != .failed else { state = .failed; return state }
        guard let firstPCM else { return state }
        if let lastPCM, now - lastPCM >= 4 { state = .failed; return state }
        guard now - firstPCM >= 8 else { return state }
        guard let video = lastVideo, now - video < 1, let audio = lastPCM, now - audio < 4 else {
            state = .failed; return state
        }
        state = privacyReady ? .ready : .waiting
        return state
    }
    private mutating func validate(_ now: Double) -> Bool {
        guard state != .failed, now.isFinite, now >= 0, previousNow == nil || now >= previousNow! else { return false }
        previousNow = now; return true
    }
    private func valid(_ value: Double, now: Double, maximumAge: Double) -> Bool {
        value.isFinite && value >= 0 && value <= now && now - value <= maximumAge
    }
}
