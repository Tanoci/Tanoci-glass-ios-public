@preconcurrency import Network
import Foundation
import TanosiCore

/// Bounded, device-local diagnostics for the interval when joining the glasses
/// Wi-Fi disconnects Xcode's wireless debugger. Never records URLs or frames.
enum LiveDiagnostics {
    private static let lock = NSLock()
    private static var url: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("live-diagnostics.txt")
    }
    static func reset() {
        #if DEBUG
        lock.lock(); defer { lock.unlock() }
        if let url { try? Data().write(to: url, options: .atomic) }
        #endif
    }
    static func record(_ event: String) {
        #if DEBUG
        lock.lock(); defer { lock.unlock() }
        guard let url else { return }
        var data = (try? Data(contentsOf: url)) ?? Data()
        data.append(contentsOf: (event + "\n").utf8)
        if data.count > 16_384 { data = Data(data.suffix(16_384)) }
        try? data.write(to: url, options: .atomic)
        #endif
    }
}

/// Network.framework adapter for a single owned glasses Wi-Fi connection.
/// This produces compressed video, not rendered/privacy-protected frames.
/// The owner must keep its glasses/Wi-Fi lease until `retired` is delivered.
@MainActor final class GlassesRTSPReceiver {
    enum Event {
        case negotiated(GlassesVideoTrack)
        case video(H264RTPEvent)
        case failed(GlassesStreamFailure)
        case retired
    }
    private final class Attempt {
        let id = UUID()
        let connection: NWConnection
        var protocolSession: GlassesRTSPSession
        let receive: @MainActor (Event) -> Void
        var watchdog: Task<Void, Never>?
        var cancelling = false
        var failureReported = false
        var ready = false
        var lastVideoAt: TimeInterval?
        let startedAt = ProcessInfo.processInfo.systemUptime
        init(endpoint: GlassesRTSPEndpoint, connection: NWConnection, receive: @escaping @MainActor (Event) -> Void) {
            self.connection = connection; protocolSession = GlassesRTSPSession(endpoint: endpoint); self.receive = receive
        }
    }
    private var attempt: Attempt?
    private let queue = DispatchQueue(label: "com.tanoci.glasses.rtsp", qos: .userInitiated)

    func start(endpoint: GlassesRTSPEndpoint, receive: @escaping @MainActor (Event) -> Void) throws {
        guard attempt == nil, let port = NWEndpoint.Port(rawValue: UInt16(endpoint.port)) else { throw GlassesStreamFailure.lostStream }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: parameters)
        let next = Attempt(endpoint: endpoint, connection: connection, receive: receive)
        attempt = next; let id = next.id
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in self?.changed(state, id: id) }
        }
        next.watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                self?.tick(id: id)
            }
        }
        connection.start(queue: queue)
    }
    /// Repeated stop is harmless. Cancellation is acknowledged by the NW
    /// terminal state, not a guessed timer or merely requesting cancellation.
    func stop() {
        guard let current = attempt, !current.cancelling else { return }
        guard current.ready else { cancel(current); return }
        do { try handle(current.protocolSession.stop(now: now), current: current) }
        catch { cancel(current) }
    }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private func changed(_ state: NWConnection.State, id: UUID) {
        guard let current = attempt, current.id == id else { return }
        switch state {
        case .ready:
            guard !current.cancelling, !current.ready else { return }
            current.ready = true
            do {
                try handle(current.protocolSession.start(now: now), current: current)
                read(current)
            } catch { fail(current, error: error) }
        case .failed: fail(current, error: GlassesStreamFailure.lostStream)
        case .cancelled:
            current.watchdog?.cancel(); current.watchdog = nil
            current.connection.stateUpdateHandler = nil
            attempt = nil
            current.receive(.retired)
        default: break // Waiting stays bounded by the startup watchdog.
        }
    }
    private func read(_ current: Attempt) {
        guard attempt === current, !current.cancelling else { return }
        let id = current.id
        // Exactly one receive is outstanding; do not queue unbounded video on
        // the main actor while the downstream frame processor is busy.
        current.connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            Task { @MainActor [weak self] in
                guard let self, let current = self.attempt, current.id == id, !current.cancelling else { return }
                do {
                    if let data, !data.isEmpty { try self.handle(current.protocolSession.receive(data, now: self.now), current: current) }
                    if current.cancelling { return }
                    if error != nil || complete { throw GlassesStreamFailure.lostStream }
                    self.read(current)
                } catch { self.fail(current, error: error) }
            }
        }
    }
    private func handle(_ events: [GlassesRTSPEvent], current: Attempt) throws {
        for event in events {
            guard attempt === current, !current.cancelling else { return }
            switch event {
            case .send(let data):
                let id = current.id
                current.connection.send(content: data, completion: .contentProcessed { [weak self] error in
                    guard error != nil else { return }
                    Task { @MainActor [weak self] in
                        guard let self, let active = self.attempt, active.id == id else { return }
                        self.fail(active, error: GlassesStreamFailure.lostStream)
                    }
                })
            case .negotiated(let track):
                current.lastVideoAt = now
                current.receive(.negotiated(track))
            case .video(let event):
                // A consumer may synchronously stop from the negotiated/frame
                // callback while this same TCP read still contains more events.
                guard current.protocolSession.phase == .playing else { continue }
                if case .accessUnit = event { current.lastVideoAt = now }
                current.receive(.video(event))
            case .stopped: cancel(current)
            }
        }
    }
    private func tick(id: UUID) {
        guard let current = attempt, current.id == id, !current.cancelling else { return }
        do {
            if !current.ready {
                if now - current.startedAt >= 12 { throw GlassesStreamFailure.lostStream }
                return
            }
            try handle(current.protocolSession.tick(now: now), current: current)
            if current.protocolSession.phase == .playing, let lastVideoAt = current.lastVideoAt, now - lastVideoAt >= 10 {
                throw GlassesStreamFailure.lostStream
            }
        } catch { fail(current, error: error) }
    }
    private func fail(_ current: Attempt, error: Error) {
        guard attempt === current, !current.cancelling else { return }
        if !current.failureReported {
            current.failureReported = true
#if DEBUG
            NSLog("[TanosiLive] RTSP failed phase=%@ ready=%d error=%@",
                  String(describing: current.protocolSession.phase), current.ready ? 1 : 0,
                  String(describing: error))
            LiveDiagnostics.record("rtsp failed phase=\(current.protocolSession.phase) ready=\(current.ready) mode=\(current.protocolSession.track?.packetizationMode ?? -1) nal=\(current.protocolSession.lastNALType.map(Int.init) ?? -1) failure=\(error as? GlassesStreamFailure ?? .lostStream)")
#endif
            current.receive(.failed(error as? GlassesStreamFailure ?? .lostStream))
        }
        cancel(current)
    }
    private func cancel(_ current: Attempt) {
        guard attempt === current, !current.cancelling else { return }
        current.cancelling = true; current.watchdog?.cancel(); current.watchdog = nil
        current.connection.cancel()
    }
}
