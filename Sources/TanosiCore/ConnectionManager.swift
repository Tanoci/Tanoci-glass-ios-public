import Foundation

public enum LinkState: String, Equatable, Sendable {
    case disconnected, connecting, connected, failed, unsupported
}

public struct ConnectionSnapshot: Equatable, Sendable {
    public var control: LinkState = .disconnected
    public var audio: LinkState = .disconnected
    public var media: LinkState = .disconnected
    public init() {}
}

public enum GlassesEvent: Equatable {
    case controlReady, audioReady, mediaReady, disconnected, failed
}

@MainActor public protocol GlassesTransport: AnyObject {
    var isSupported: Bool { get }
    func connect(receive: @escaping @MainActor (GlassesEvent) -> Void)
    func disconnect()
}

/// The sole connection owner. Every attempt gets a generation; a prior callback
/// cannot resurrect any link after cancellation/retry/disconnection.
@MainActor public final class ConnectionManager {
    public private(set) var snapshot = ConnectionSnapshot()
    public private(set) var attempts = 0
    public var onChange: (@MainActor () -> Void)?
    private var generation = UUID()
    private let transport: any GlassesTransport
    private let maximumAttempts: Int
    private var deadline: Task<Void, Never>?

    public init(transport: any GlassesTransport, maximumAttempts: Int = 3) {
        self.transport = transport
        self.maximumAttempts = max(1, maximumAttempts)
    }

    public func connect() {
        guard snapshot.control == .disconnected || snapshot.control == .failed else { return }
        guard attempts < maximumAttempts else { return }
        guard transport.isSupported else {
            snapshot.control = .unsupported; onChange?(); return
        }
        attempts += 1
        generation = UUID()
        let ticket = generation
        snapshot = ConnectionSnapshot()
        snapshot.control = .connecting
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
            guard let self, self.generation == ticket, self.snapshot.control == .connecting else { return }
            self.receive(.failed, ticket: ticket)
        }
        onChange?()
        transport.connect { [weak self] event in self?.receive(event, ticket: ticket) }
    }

    public func disconnect() {
        generation = UUID() // Fence before synchronous vendor callbacks.
        deadline?.cancel(); deadline = nil
        snapshot = ConnectionSnapshot()
        attempts = 0
        transport.disconnect()
        onChange?()
    }

    private func receive(_ event: GlassesEvent, ticket: UUID) {
        guard ticket == generation else { return }
        switch event {
        case .controlReady:
            guard snapshot.control == .connecting else { return }
            deadline?.cancel(); deadline = nil
            snapshot.control = .connected
        case .audioReady:
            guard snapshot.control == .connected else { return }
            snapshot.audio = .connected
        case .mediaReady:
            guard snapshot.control == .connected else { return }
            snapshot.media = .connected
        case .disconnected, .failed:
            generation = UUID()
            deadline?.cancel(); deadline = nil
            snapshot = ConnectionSnapshot()
            snapshot.control = event == .failed ? .failed : .disconnected
            transport.disconnect()
        }
        onChange?()
    }
}

@MainActor public final class UnavailableGlassesTransport: GlassesTransport {
    public var isSupported: Bool { false }
    public init() {}
    public func connect(receive: @escaping @MainActor (GlassesEvent) -> Void) {}
    public func disconnect() {}
}

/// Manual callback control also lets tests deliver deliberately stale events.
@MainActor public final class FakeGlassesTransport: GlassesTransport {
    public var isSupported: Bool { true }
    public private(set) var connectCount = 0
    public private(set) var disconnectCount = 0
    private var receivers: [@MainActor (GlassesEvent) -> Void] = []
    public init() {}
    public func connect(receive: @escaping @MainActor (GlassesEvent) -> Void) {
        connectCount += 1; receivers.append(receive)
    }
    public func disconnect() { disconnectCount += 1 }
    public func emit(_ event: GlassesEvent, attempt: Int? = nil) {
        let index = attempt ?? (receivers.count - 1)
        guard receivers.indices.contains(index) else { return }
        receivers[index](event)
    }
}
