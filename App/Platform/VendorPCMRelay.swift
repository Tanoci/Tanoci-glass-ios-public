import Foundation
import TanosiCore

/// Shared by the single SDK delegate and its MainActor owner. Binding a receiver
/// only admits callbacks; it does not send a hardware command or prove capture.
/// The transport owner must establish the SDK start/stop barrier separately.
final class VendorPCMRelay: @unchecked Sendable {
    private final class Binding: @unchecked Sendable {
        let id = UUID()
        let inbox: GlassesPCMInbox
        let receive: @MainActor (GlassesPCMFrame) -> Void
        let fail: @MainActor (GlassesPCMFailure) -> Void
        init(channel: GlassesPCMChannel, receive: @escaping @MainActor (GlassesPCMFrame) -> Void,
             fail: @escaping @MainActor (GlassesPCMFailure) -> Void) {
            inbox = GlassesPCMInbox(channel: channel); self.receive = receive; self.fail = fail
        }
    }
    private let lock = NSLock()
    private var binding: Binding?

    @MainActor @discardableResult
    func bind(channel: GlassesPCMChannel, receive: @escaping @MainActor (GlassesPCMFrame) -> Void,
              fail: @escaping @MainActor (GlassesPCMFailure) -> Void) -> UUID {
        let next = Binding(channel: channel, receive: receive, fail: fail)
        lock.lock()
        binding?.inbox.close(); binding = next
        lock.unlock()
        return next.id
    }
    func close(id: UUID? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard let current = binding, id == nil || current.id == id else { return }
        current.inbox.close(); binding = nil
    }
    func push(channel: GlassesPCMChannel, index: Int, data: Data) {
        lock.lock()
        let target = binding
        let launch = target?.inbox.push(channel: channel, index: index, data: data) == true
        lock.unlock()
        // Data is retained only in the bounded inbox, never in a per-frame Task.
        guard launch, let target else { return }
        Task { @MainActor [weak self] in self?.drain(target) }
    }
    private func isCurrent(_ target: Binding) -> Bool {
        lock.lock(); defer { lock.unlock() }; return binding === target
    }
    @MainActor private func drain(_ target: Binding) {
        guard isCurrent(target) else { return }
        let batch = target.inbox.drain()
        if let error = batch.failure {
            guard isCurrent(target) else { return }
            close(id: target.id); target.fail(error); return
        }
        for frame in batch.frames {
            // A receiver may synchronously stop/rebind on the first frame.
            guard isCurrent(target) else { return }
            target.receive(frame)
        }
    }
}
