import Foundation
import TanosiCore

@MainActor protocol LiveHotspotJoining: AnyObject {
    func join(owner: UUID, ssid: String, password: String, receive: @escaping @MainActor (GlassesHotspot.Event) -> Void) throws
    func join(owner: UUID, ssid: String, password: String, quick: Bool,
              receive: @escaping @MainActor (GlassesHotspot.Event) -> Void) throws
    func close(owner: UUID)
}
extension LiveHotspotJoining {
    func join(owner: UUID, ssid: String, password: String, quick: Bool,
              receive: @escaping @MainActor (GlassesHotspot.Event) -> Void) throws {
        try join(owner: owner, ssid: ssid, password: password, receive: receive)
    }
}
extension GlassesHotspot: LiveHotspotJoining {}
@MainActor protocol LiveRTSPReceiving: AnyObject {
    func start(endpoint: GlassesRTSPEndpoint, receive: @escaping @MainActor (GlassesRTSPReceiver.Event) -> Void) throws
    func stop()
}
extension GlassesRTSPReceiver: LiveRTSPReceiving {}

/// Owns SDK LIVE + temporary Wi-Fi + RTSP until physical retirement. Each
/// instance is single-use. Opening confirms protocol negotiation only; the
/// consumer still has to decode, protect and observe fresh video before publish.
@MainActor final class GlassesLiveConnection {
    private enum Phase { case idle, opening, ready, closing, closed }
    private let port: any GlassesLiveLinkPort
    private let activities: ActivityCoordinator
    private let feature: AppFeature
    private let hotspot: any LiveHotspotJoining
    private let stream: any LiveRTSPReceiving
private let hotspotDelayNanoseconds: UInt64
    /// Join the glasses Wi-Fi without waiting for iOS to join on its own (time machine, #392).
    private let quickWiFi: Bool
    private let owner = UUID()
    private var phase: Phase = .idle
    private var device: UUID?
    private var lease: ActivityLease?
    private var continuation: CheckedContinuation<Void, Error>?
    private var receive: (@MainActor (GlassesRTSPReceiver.Event) -> Void)?
    private var endpoint: GlassesRTSPEndpoint?
    private var sdkStarted = false
    private var sdkClosed = true
    private var sdkStopConfirmed = true
    private var hotspotStarted = false
private var hotspotJoined = false
    private var hotspotRetired = true
private var hotspotDelay: Task<Void, Never>?
    private var streamStarted = false
    private var streamRetired = true
    private var ssid = ""
    private var password = ""
    private var deadline: ContinuousClock.Instant?
    private var deadlineTask: Task<Void, Never>?
    private var cleanupTask: Task<Bool, Never>?
    var onFailure: (@MainActor (Error) -> Void)?
    var onClosed: (@MainActor () -> Void)?
    /// The glasses are in LIVE mode and the phone starts joining their Wi-Fi (#392: shown as "Wi-Fi 연결 중").
    var onJoiningWiFi: (@MainActor () -> Void)?

    init(port: any GlassesLiveLinkPort, activities: ActivityCoordinator, feature: AppFeature = .live,
     hotspot: (any LiveHotspotJoining)? = nil, stream: (any LiveRTSPReceiving)? = nil,
     hotspotDelayNanoseconds: UInt64 = 5_000_000_000, quickWiFi: Bool = false) {
        self.port = port; self.activities = activities; self.feature = feature
        self.hotspot = hotspot ?? GlassesHotspot.shared
        self.stream = stream ?? GlassesRTSPReceiver()
self.hotspotDelayNanoseconds = hotspotDelayNanoseconds
        self.quickWiFi = quickWiFi
    }
    func open(device: UUID, receive: @escaping @MainActor (GlassesRTSPReceiver.Event) -> Void) async throws {
        try Task.checkCancellation()
        guard phase == .idle, port.isLiveDeviceCurrent(device) else { throw GlassesLiveLinkFailure.disconnected }
        guard await port.retirePreviousLiveLink() else { throw GlassesLiveLinkFailure.reconnectRequired }
        try Task.checkCancellation()
        // Keep the bounded log across retries so the last broadcast failure
        // remains available after a preview reconnects.
        LiveDiagnostics.record("live open requested")
        let credentials = try GlassesMediaConnection.fileCredentials()
        let waitUntil = ContinuousClock.now.advanced(by: .seconds(10))
        while true {
            try Task.checkCancellation()
            do { lease = try activities.acquire(feature, resources: [.glassesMedia]); break }
            catch ActivityFailure.busy where ContinuousClock.now < waitUntil {
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        self.device = device; self.receive = receive; phase = .opening
        // Reuse the AP identity already proven by this device's media import.
        ssid = credentials.ssid
        password = credentials.password
        let limit = ContinuousClock.now.advanced(by: .seconds(80)); deadline = limit
        deadlineTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: limit) } catch { return }
            self?.beginShutdown(error: GlassesLiveLinkFailure.timeout)
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                guard !Task.isCancelled, phase == .opening else {
                    waiter.resume(throwing: CancellationError()); beginShutdown(error: CancellationError()); return
                }
                continuation = waiter; sdkStarted = true; sdkClosed = false
                do {
                    try port.openLiveLink(device: device, owner: owner, ssid: ssid, password: password) { self.linkEvent($0) }
                } catch {
                    sdkStarted = false; sdkClosed = true; beginShutdown(error: error)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.beginShutdown(error: CancellationError()) }
        }
    }
    /// Always await close, also after open throws. No teardown success is
    /// manufactured while a native socket cancellation receipt is outstanding.
    func close() async -> Bool {
        if phase == .idle { phase = .closed; onClosed?(); onClosed = nil; return true }
        beginShutdown(error: CancellationError(), announce: false)
        return await cleanupTask?.value ?? (streamRetired && sdkClosed && sdkStopConfirmed && hotspotRetired)
    }
    private func linkEvent(_ event: GlassesLiveLinkEvent) {
        switch event {
case .hotspotReady:
LiveDiagnostics.record("glasses live mode ready")
guard phase == .opening, openingIsCurrent else {
if phase == .opening { beginShutdown(error: GlassesLiveLinkFailure.timeout) }; return
}
scheduleHotspotJoin()
        case .opened(let value):
            guard phase == .opening, endpoint == nil, openingIsCurrent else {
                if phase == .opening { beginShutdown(error: GlassesLiveLinkFailure.timeout) }; return
            }
#if DEBUG
            NSLog("[TanosiLive] glasses LIVE endpoint received")
            LiveDiagnostics.record("glasses rtsp endpoint received")
#endif
endpoint = value
scheduleHotspotJoin()
startStreamIfReady()
        case .failed(let failure): beginShutdown(error: failure)
        case .closed(let confirmed):
            sdkClosed = true; sdkStopConfirmed = confirmed
            if phase == .opening || phase == .ready { beginShutdown(error: GlassesLiveLinkFailure.interrupted) }
        }
    }
private func scheduleHotspotJoin() {
guard phase == .opening, !hotspotStarted, hotspotDelay == nil else { return }
if hotspotDelayNanoseconds == 0 { startHotspotIfNeeded(); return }
hotspotDelay = Task { [weak self, hotspotDelayNanoseconds] in
do { try await Task.sleep(nanoseconds: hotspotDelayNanoseconds) } catch { return }
self?.startHotspotIfNeeded()
}
}
private func startHotspotIfNeeded() {
guard phase == .opening, !hotspotStarted else { return }
hotspotStarted = true; hotspotRetired = false
onJoiningWiFi?()
do { try hotspot.join(owner: owner, ssid: ssid, password: password, quick: quickWiFi) { self.hotspotEvent($0) } }
catch { hotspotStarted = false; hotspotRetired = true; beginShutdown(error: error) }
password = ""
}
    private func hotspotEvent(_ event: GlassesHotspot.Event) {
        switch event {
        case .joined:
guard phase == .opening, openingIsCurrent else {
if phase == .opening { beginShutdown(error: GlassesLiveLinkFailure.timeout) }; return
}
#if DEBUG
            NSLog("[TanosiLive] glasses Wi-Fi joined")
            LiveDiagnostics.record("glasses wifi joined")
#endif
hotspotJoined = true
startStreamIfReady()
case .failed(let failure): beginShutdown(error: failure)
case .retired:
hotspotRetired = true
if phase == .opening || phase == .ready { beginShutdown(error: GlassesHotspotFailure.lost) }
}
}
private func startStreamIfReady() {
guard phase == .opening, hotspotJoined, !streamStarted, let endpoint else { return }
guard openingIsCurrent else { beginShutdown(error: GlassesLiveLinkFailure.timeout); return }
            LiveDiagnostics.record("rtsp connection starting")
            streamStarted = true; streamRetired = false
            do { try stream.start(endpoint: endpoint) { self.streamEvent($0) } }
            catch { streamStarted = false; streamRetired = true; beginShutdown(error: error) }
    }
    private func streamEvent(_ event: GlassesRTSPReceiver.Event) {
        switch event {
        case .negotiated:
            guard phase == .opening, openingIsCurrent else {
                if phase == .opening { beginShutdown(error: GlassesLiveLinkFailure.timeout) }; return
            }
#if DEBUG
            NSLog("[TanosiLive] glasses video negotiated")
            LiveDiagnostics.record("rtsp video negotiated")
#endif
            phase = .ready; deadlineTask?.cancel(); deadlineTask = nil
            let waiter = continuation; continuation = nil
            receive?(event); waiter?.resume()
        case .video:
            guard phase == .ready, let device, port.isLiveDeviceCurrent(device) else { return }
            receive?(event)
        case .failed(let failure): beginShutdown(error: failure)
        case .retired:
            streamRetired = true
            if phase == .opening || phase == .ready { beginShutdown(error: GlassesStreamFailure.lostStream) }
        }
    }
    private var openingIsCurrent: Bool {
        guard let deadline, ContinuousClock.now < deadline, let device else { return false }
        return port.isLiveDeviceCurrent(device)
    }
    private func beginShutdown(error: Error, announce: Bool = true) {
        guard phase == .opening || phase == .ready else { return }
#if DEBUG
        let reason: String
        if let failure = error as? GlassesLiveLinkFailure { reason = "glasses.\(failure)" }
        else if let failure = error as? GlassesHotspotFailure { reason = "wifi.\(failure)" }
        else if let failure = error as? GlassesStreamFailure { reason = "video.\(failure)" }
        else { reason = "cancelled" }
        NSLog("[TanosiLive] camera connection stopped at %@: %@", String(describing: phase), reason)
LiveDiagnostics.record("live stopped phase=\(phase) reason=\(reason)")
#endif
        let wasReady = phase == .ready
phase = .closing; deadlineTask?.cancel(); deadlineTask = nil
hotspotDelay?.cancel(); hotspotDelay = nil; password = ""
        let waiter = continuation; continuation = nil
        receive = nil
        cleanupTask = Task { [self] in
            // Do not remove the network beneath a socket that is still owned.
            if streamStarted, !streamRetired { stream.stop() }
            while !streamRetired { try? await Task.sleep(nanoseconds: 50_000_000) }
            if sdkStarted, !sdkClosed { port.closeLiveLink(owner: owner) }
            if hotspotStarted, !hotspotRetired { hotspot.close(owner: owner) }
            let limit = ContinuousClock.now.advanced(by: .seconds(10))
            while (!sdkClosed || !hotspotRetired) && ContinuousClock.now < limit {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            let confirmed = sdkClosed && sdkStopConfirmed && hotspotRetired
            // The driver link latch / process-wide hotspot latch prevents a new
            // operation from bypassing an unconfirmed physical retirement.
            if let lease { activities.release(lease); self.lease = nil }
            phase = .closed; endpoint = nil; ssid = ""; onFailure = nil; onJoiningWiFi = nil
            onClosed?(); onClosed = nil
            return confirmed
        }
        waiter?.resume(throwing: error)
        if wasReady, announce { onFailure?(error) }
    }
}
