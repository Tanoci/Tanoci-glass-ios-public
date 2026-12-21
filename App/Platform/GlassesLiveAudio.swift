@preconcurrency import AVFoundation
import Foundation
import TanosiCore

/// Single-attempt HFP capture. Owns both audio resources because iOS changes
/// input and output together. Start returns only after a real complete PCM packet.
@MainActor final class GlassesLiveAudio {
    enum Event { case pcm(LiveHFPPacket), failed(LiveHFPFailure) }
    private enum Phase { case idle, preparing, capturing, active, closing, closed }
    private var phase: Phase = .idle
    private let activities: ActivityCoordinator
    private var lease: ActivityLease?
    private var engine: AVAudioEngine?
    private var ingress: LiveHFPIngress?
    private var tapInstalled = false
    private var ownsSession = false
    private var expected: LiveHFPPort?
    private var packetizer = LiveHFPPacketizer()
    private var observers: [NSObjectProtocol] = []
    private var watchdog: Task<Void, Never>?
    private var cleanup: Task<Void, Never>?
    private var first: CheckedContinuation<Void, Error>?
    private var lastPCM: Double?
    private var receive: (@MainActor (Event) -> Void)?
    init(activities: ActivityCoordinator) { self.activities = activities }

    func start(receive: @escaping @MainActor (Event) -> Void) async throws {
        guard phase == .idle else { throw LiveHFPFailure.stopped }
        phase = .preparing; self.receive = receive
        try await withTaskCancellationHandler {
            do {
                lease = try activities.acquire(.live, resources: [.microphone, .speaker])
                let session = AVAudioSession.sharedInstance()
                let permitted: Bool
                switch session.recordPermission {
                case .granted: permitted = true
                case .undetermined:
                    permitted = await withCheckedContinuation { reply in session.requestRecordPermission { reply.resume(returning: $0) } }
                default: permitted = false
                }
                try requirePreparing()
                guard permitted else { throw LiveHFPFailure.permissionDenied }
                try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetooth])
                try session.setPreferredSampleRate(8_000)
                try session.setPreferredIOBufferDuration(0.02)
                try session.setActive(true); ownsSession = true
                let ports = session.availableInputs ?? []
                let selected = try LiveHFPRoutingPolicy.select(ports.map(liveHFPPort))
                expected = selected
                guard let input = ports.first(where: { $0.uid == selected.uid }) else { throw LiveHFPFailure.missing }
                try session.setPreferredInput(input); try session.overrideOutputAudioPort(.none)
                let deadline = ProcessInfo.processInfo.systemUptime + 4
                while !liveHFPRouteMatches(session, selected) {
                    try requirePreparing()
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw LiveHFPFailure.routeChanged }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                try requirePreparing()
                let engine = AVAudioEngine(); self.engine = engine
                let node = engine.inputNode, format = node.outputFormat(forBus: 0)
                guard format.channelCount == 1, (8_000...48_000).contains(format.sampleRate),
                      let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false),
                      let converter = AVAudioConverter(from: format, to: target) else { throw LiveHFPFailure.invalidPCM }
                let ingress = LiveHFPIngress(converter: converter, input: format, output: target,
                    routeMatches: { liveHFPRouteMatches(session, selected) }, wake: { [weak self] in
                        Task { @MainActor [weak self] in self?.drain() }
                    })
                self.ingress = ingress
                for name in [AVAudioSession.routeChangeNotification, AVAudioSession.interruptionNotification,
                             AVAudioSession.mediaServicesWereResetNotification, .AVAudioEngineConfigurationChange] {
                    let isRoute = name == AVAudioSession.routeChangeNotification
                    observers.append(NotificationCenter.default.addObserver(forName: name,
                        object: name == .AVAudioEngineConfigurationChange ? engine : nil, queue: nil) { _ in
                        // Seal queued PCM on the notifying thread before UI scheduling.
                        if isRoute && liveHFPRouteMatches(session, selected) { return }
                        ingress.reject(.routeChanged)
                    })
                }
                node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in ingress.capture(buffer, at: time) }
                tapInstalled = true; engine.prepare(); try engine.start()
                guard liveHFPRouteMatches(session, selected) else { throw LiveHFPFailure.routeChanged }
                phase = .capturing
                let firstDeadline = ProcessInfo.processInfo.systemUptime + 4
                watchdog = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        guard !Task.isCancelled, let self else { return }
                        let now = ProcessInfo.processInfo.systemUptime
                        guard self.phase == .capturing || self.phase == .active else { return }
                        if !liveHFPRouteMatches(session, selected) || self.engine?.isRunning != true ||
                            self.engine?.inputNode.outputFormat(forBus: 0) != format {
                            self.fail(.routeChanged); return
                        }
                        if let last = self.lastPCM {
                            if now - last >= 4 { self.fail(.stale); return }
                        } else if now >= firstDeadline { self.fail(.stale); return }
                    }
                }
                try await withCheckedThrowingContinuation { reply in first = reply }
                try Task.checkCancellation()
                guard phase == .active else { throw LiveHFPFailure.stopped }
            } catch { await close(); throw error }
        } onCancel: { [weak self] in Task { @MainActor [weak self] in await self?.close() } }
    }
    func close() async {
        if let cleanup { await cleanup.value; return }
        phase = .closing; receive = nil
        first?.resume(throwing: LiveHFPFailure.stopped); first = nil
        watchdog?.cancel(); watchdog = nil
        ingress?.seal()
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
        if tapInstalled { engine?.inputNode.removeTap(onBus: 0); tapInstalled = false }
        engine?.stop(); engine = nil
        cleanup = Task { [self] in
            await ingress?.waitForCaptureRetirement(); ingress = nil
            if ownsSession {
                // Keep the resource lease while iOS still reports deactivation failure.
                while true {
                    do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); break }
                    catch { await Task { try? await Task.sleep(nanoseconds: 100_000_000) }.value }
                }
                ownsSession = false
            }
            if let lease { activities.release(lease); self.lease = nil }
            expected = nil; phase = .closed
        }
        await cleanup?.value
    }
    private func requirePreparing() throws {
        try Task.checkCancellation()
        guard phase == .preparing else { throw LiveHFPFailure.stopped }
    }
    private func drain() {
        guard phase == .capturing || phase == .active, let ingress, let expected else { return }
        let batch = ingress.inbox.drain()
        if let error = batch.failure { fail(error); return }
        for chunk in batch.chunks {
            guard phase == .capturing || phase == .active else { return }
            guard liveHFPRouteMatches(AVAudioSession.sharedInstance(), expected) else { fail(.routeChanged); return }
            do {
                let packets = try packetizer.append(chunk, now: ProcessInfo.processInfo.systemUptime)
                for packet in packets {
                    guard phase == .capturing || phase == .active else { return }
                    lastPCM = packet.capturedAt
                    if phase == .capturing { phase = .active; first?.resume(); first = nil }
                    receive?(.pcm(packet))
                }
            } catch { fail((error as? LiveHFPFailure) ?? .invalidPCM); return }
        }
    }
    private func fail(_ error: LiveHFPFailure) {
        guard phase == .capturing || phase == .active else { return }
        phase = .closing; ingress?.seal()
        first?.resume(throwing: error); first = nil
        receive?(.failed(error)); receive = nil
        Task { await close() }
    }
}

private func liveHFPPort(_ port: AVAudioSessionPortDescription) -> LiveHFPPort {
    LiveHFPPort(uid: port.uid, name: port.portName, isHFP: port.portType == .bluetoothHFP)
}
private func liveHFPRouteMatches(_ session: AVAudioSession, _ expected: LiveHFPPort) -> Bool {
    let route = session.currentRoute
    return LiveHFPRoutingPolicy.matches(expected: expected, inputs: route.inputs.map(liveHFPPort), outputs: route.outputs.map(liveHFPPort))
}

/// Tap work is drained before releasing audio ownership. The callback retains
/// its converter and freshly allocated buffer; no borrowed PCM crosses threads.
private final class LiveHFPIngress: @unchecked Sendable {
    let inbox = LiveHFPInbox()
    private let converter: AVAudioConverter
    private let input: AVAudioFormat
    private let output: AVAudioFormat
    private let routeMatches: @Sendable () -> Bool
    private let wake: @Sendable () -> Void
    private let lock = NSLock()
    private var accepting = true
    private var capturing = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(converter: AVAudioConverter, input: AVAudioFormat, output: AVAudioFormat,
         routeMatches: @escaping @Sendable () -> Bool, wake: @escaping @Sendable () -> Void) {
        self.converter = converter; self.input = input; self.output = output
        self.routeMatches = routeMatches; self.wake = wake
    }
    func capture(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        lock.lock()
        guard accepting else { lock.unlock(); return }
        guard !capturing else { lock.unlock(); reject(.overflow); return }
        capturing = true; lock.unlock()
        defer { finished() }
        guard routeMatches(), buffer.format == input, time.isHostTimeValid,
              buffer.frameLength > 0, Double(buffer.frameLength) / input.sampleRate <= 0.2 else { reject(.invalidPCM); return }
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16_000 / input.sampleRate) + 128)
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { reject(.invalidPCM); return }
        var supplied = false; var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true; state.pointee = .haveData; return buffer
        }
        guard error == nil, status != .error, routeMatches() else { reject(.invalidPCM); return }
        guard converted.frameLength > 0 else { return }
        guard converted.frameLength <= 3_200, let samples = converted.int16ChannelData?[0] else { reject(.invalidPCM); return }
        let chunk = LiveCapturedPCM(data: Data(bytes: samples, count: Int(converted.frameLength) * 2),
            capturedAt: AVAudioTime.seconds(forHostTime: time.hostTime))
        if inbox.push(chunk) { wake() }
    }
    func reject(_ error: LiveHFPFailure) { if inbox.reject(error) { wake() } }
    func seal() { lock.lock(); accepting = false; lock.unlock(); inbox.close() }
    func waitForCaptureRetirement() async {
        await withCheckedContinuation { reply in
            lock.lock()
            if capturing { waiters.append(reply); lock.unlock() }
            else { lock.unlock(); reply.resume() }
        }
    }
    private func finished() {
        lock.lock(); capturing = false; let replies = waiters; waiters = []; lock.unlock()
        replies.forEach { $0.resume() }
    }
}
