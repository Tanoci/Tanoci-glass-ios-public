import Foundation
import TanosiCore

/// Preserves arrival order across SDK control and PCM callbacks with one bounded
/// mailbox and one scheduled MainActor drain. Never retains PCM in per-frame Tasks.
final class VendorCaptureRelay: @unchecked Sendable {
    private final class Binding: @unchecked Sendable {
        let id = UUID()
        let inbox = GlassesCaptureInbox()
        let receive: @MainActor (GlassesCaptureEvent) -> Void
        init(_ receive: @escaping @MainActor (GlassesCaptureEvent) -> Void) { self.receive = receive }
    }
    private let lock = NSLock()
    private var binding: Binding?
    @MainActor func bind(_ receive: @escaping @MainActor (GlassesCaptureEvent) -> Void) -> UUID {
        let next = Binding(receive)
        lock.lock(); binding?.inbox.close(); binding = next; lock.unlock()
        return next.id
    }
    func close(id: UUID? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard let current = binding, id == nil || current.id == id else { return }
        current.inbox.close(); binding = nil
    }
    func push(_ event: GlassesCaptureEvent) {
        lock.lock(); let target = binding; let launch = target?.inbox.push(event) == true; lock.unlock()
        guard launch, let target else { return }
        Task { @MainActor [weak self] in self?.drain(target) }
    }
    private func current(_ value: Binding) -> Bool { lock.lock(); defer { lock.unlock() }; return binding === value }
    @MainActor private func drain(_ target: Binding) {
        guard current(target) else { return }
        let events = target.inbox.drain()
        for event in events {
            guard current(target) else { return }; target.receive(event)
        }
    }
}
