import Foundation

public enum ConversationState: String, Equatable, Sendable {
    case idle, preparing, ready, responding, failed
}

public enum ConversationEvent {
    case sessionUpdated, inputReady, outputReady
    case responseStarted(String), audio(responseID: String, byteCount: Int)
    case responseFinished(String), responseCancelled(String), failed
}

@MainActor public protocol RealtimeTransport: AnyObject {
    func start(receive: @escaping @MainActor (ConversationEvent) -> Void)
    func stop()
}

/// No microphone or WebSocket in this first milestone. A future adapter must
/// emit sessionUpdated only after the provider ack, and input/output readiness
/// only after the actual audio route is ready.
@MainActor public final class ConversationSession {
    public private(set) var state: ConversationState = .idle
    public private(set) var acceptedAudioBytes = 0
    public private(set) var readyCount = 0
    public var onChange: (@MainActor () -> Void)?
    public var onReady: (@MainActor () -> Void)?
    private let transport: any RealtimeTransport
    private var generation = UUID()
    private var providerReady = false
    private var inputReady = false
    private var outputReady = false
    private var activeResponse: String?
    private var seenResponses = Set<String>()
    private var deadline: Task<Void, Never>?

    public init(transport: any RealtimeTransport) { self.transport = transport }

    public func start() {
        guard state == .idle || state == .failed else { return }
        generation = UUID()
        let ticket = generation
        providerReady = false; inputReady = false; outputReady = false
        activeResponse = nil; seenResponses.removeAll()
        acceptedAudioBytes = 0; readyCount = 0; state = .preparing
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
            self?.preparationTimedOut(ticket: ticket)
        }
        onChange?()
        transport.start { [weak self] event in self?.receive(event, ticket: ticket) }
    }

    public func stop() {
        generation = UUID()
        deadline?.cancel(); deadline = nil
        state = .idle; activeResponse = nil; seenResponses.removeAll()
        providerReady = false; inputReady = false; outputReady = false
        transport.stop(); onChange?()
    }

    private func preparationTimedOut(ticket: UUID) {
        guard generation == ticket, state == .preparing else { return }
        fail()
    }

    private func fail() {
        generation = UUID()
        deadline?.cancel(); deadline = nil
        state = .failed; activeResponse = nil
        transport.stop(); onChange?()
    }

    private func receive(_ event: ConversationEvent, ticket: UUID) {
        guard ticket == generation, state != .idle, state != .failed else { return }
        switch event {
        case .sessionUpdated: providerReady = true
        case .inputReady: inputReady = true
        case .outputReady: outputReady = true
        case .responseStarted(let id):
            guard state == .ready, !id.isEmpty, !seenResponses.contains(id) else { return }
            // Bound session bookkeeping. Restart explicitly rather than evicting
            // duplicate guards and accidentally replaying an old response.
            guard seenResponses.count < 1_024 else { fail(); return }
            seenResponses.insert(id); activeResponse = id; state = .responding
        case .audio(let id, let count):
            guard state == .responding, activeResponse == id,
                  count > 0, count <= 48_000, count.isMultiple(of: 2) else { return }
            guard acceptedAudioBytes <= Int.max - count else { fail(); return }
            acceptedAudioBytes += count // Receipt only; never claims audible playback.
        case .responseFinished(let id), .responseCancelled(let id):
            guard activeResponse == id else { return }
            activeResponse = nil; state = .ready
        case .failed: fail(); return
        }
        if state == .preparing && providerReady && inputReady && outputReady {
            deadline?.cancel(); deadline = nil
            state = .ready; readyCount += 1; onReady?()
        }
        onChange?()
    }
}

@MainActor public final class FakeRealtimeTransport: RealtimeTransport {
    public private(set) var startCount = 0
    public private(set) var stopCount = 0
    private var receivers: [@MainActor (ConversationEvent) -> Void] = []
    public init() {}
    public func start(receive: @escaping @MainActor (ConversationEvent) -> Void) {
        startCount += 1; receivers.append(receive)
    }
    public func stop() { stopCount += 1 }
    public func emit(_ event: ConversationEvent, session: Int? = nil) {
        let index = session ?? (receivers.count - 1)
        guard receivers.indices.contains(index) else { return }
        receivers[index](event)
    }
}
