import Foundation

struct CameraPhotoCountEdge {
    private var previous: UInt32?
    /// 지난 확인 뒤 늘어난 사진 수 (#365). 대화 중처럼 확인을 쉬는 동안 여러 장 찍으면 한 번에 여러 장이 늘어난다.
    mutating func addedPhotos(_ count: UInt32) -> UInt32 {
        defer { previous = count }
        guard let previous, count > previous else { return 0 }
        return count - previous
    }
}

/// Snapshot at SDK callback ingress, before hopping to MainActor. Cancellation
/// disarms synchronously; a queued image keeps its original owner/lifetime.
final class VendorVisualPhotoRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var owner: UUID?, lifetime: UUID?
    private var receive: (@MainActor @Sendable (UUID, Data?, Int, ContinuousClock.Instant) -> Void)?
    private var observer: UUID?, observerLifetime: UUID?
    private var observerReceive: (@MainActor @Sendable (UUID, Data?, Int, ContinuousClock.Instant) -> Void)?
    func arm(owner: UUID, lifetime: UUID, receive: @escaping @MainActor @Sendable (UUID, Data?, Int, ContinuousClock.Instant) -> Void) {
        lock.lock(); defer { lock.unlock() }; self.owner = owner; self.lifetime = lifetime; self.receive = receive
    }
    func observe(owner: UUID, lifetime: UUID, receive: @escaping @MainActor @Sendable (UUID, Data?, Int, ContinuousClock.Instant) -> Void) {
        lock.lock(); defer { lock.unlock() }; observer = owner; observerLifetime = lifetime; observerReceive = receive
    }
    func disarmObserver(owner expected: UUID? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard expected == nil || observer == expected else { return }
        observer = nil; observerLifetime = nil; observerReceive = nil
    }
    func disarm(owner expected: UUID? = nil) {
        lock.lock(); defer { lock.unlock() }
        if expected == nil || owner == expected { owner = nil; lifetime = nil; receive = nil }
        if expected == nil || observer == expected { observer = nil; observerLifetime = nil; observerReceive = nil }
    }
    func push(_ data: Data, lifetime ticket: UUID) {
        lock.lock()
        let id: UUID, callback: (@MainActor @Sendable (UUID, Data?, Int, ContinuousClock.Instant) -> Void)?
        if lifetime == ticket, let owner, let receive { id = owner; callback = receive }
        else if observerLifetime == ticket, let observer, let observerReceive { id = observer; callback = observerReceive }
        else { lock.unlock(); return }
        owner = nil; lifetime = nil; receive = nil; observer = nil; observerLifetime = nil; observerReceive = nil
        let observed = ContinuousClock.now, count = data.count
        let snapshot: Data? = (4...12_000_000).contains(count) ? data.withUnsafeBytes { Data(bytes:$0.baseAddress!,count:$0.count) } : nil
        lock.unlock()
        Task { @MainActor in callback?(id,snapshot,count,observed) }
    }
}
