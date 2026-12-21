import Foundation

/// One scheduled MainActor drain, with a byte cap BEFORE scheduling. A blocked
/// UI cannot accumulate an unbounded number of microphone Task closures.
public final class MicrophoneMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [Data] = []
    private var bytes = 0
    private var scheduled = false
    private var closed = false
    private var suppressed = false
    private var revision: UInt64 = 0
    private var failure: VoiceFailure?
    private let deliver: @MainActor (Data) -> Void
    private let fail: @MainActor (VoiceFailure) -> Void
    private let maxBufferedBytes: Int
    public init(maxBufferedBytes: Int = 32_000, deliver: @escaping @MainActor (Data) -> Void,
                fail: @escaping @MainActor (VoiceFailure) -> Void) {
        self.maxBufferedBytes = maxBufferedBytes; self.deliver = deliver; self.fail = fail
    }
    public func captureTicket() -> UInt64? {
        lock.lock(); defer { lock.unlock() }
        return !closed && !suppressed ? revision : nil
    }
    public func push(_ data: Data, capturedAt ticket: UInt64? = nil) {
        lock.lock()
        guard !closed, !suppressed, ticket == nil || ticket == revision else { lock.unlock(); return }
        if data.count > 3_200 { failure = .audioUnavailable }
        else {
            // A short MainActor stall must not terminate a live interpretation.
            // Keep only the newest real-time window when the mailbox is full.
            while bytes + data.count > maxBufferedBytes || chunks.count >= 128 {
                guard let dropped = chunks.first else { break }
                chunks.removeFirst(); bytes -= dropped.count
            }
            chunks.append(data); bytes += data.count
        }
        let launch = !scheduled; scheduled = true
        lock.unlock()
        if launch { Task { @MainActor [weak self] in self?.drain() } }
    }
    public func reject(_ reason: VoiceFailure) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        failure = reason
        let launch = !scheduled; scheduled = true
        lock.unlock()
        if launch { Task { @MainActor [weak self] in self?.drain() } }
    }
    public func close() { lock.lock(); closed = true; chunks.removeAll(); bytes = 0; lock.unlock() }
    @MainActor public func flush() { drain() }
    public func suppress(_ value: Bool) {
        lock.lock(); suppressed = value; revision &+= 1; chunks.removeAll(); bytes = 0; lock.unlock()
    }
    @MainActor private func drain() {
        lock.lock()
        let values = chunks; let failed = failure; let stopped = closed; let ticket = revision
        chunks.removeAll(); bytes = 0; scheduled = false; failure = nil
        lock.unlock()
        guard !stopped else { return }
        if let failed { close(); fail(failed); return }
        for value in values {
            lock.lock(); let allowed = !closed && !suppressed && revision == ticket; lock.unlock()
            guard allowed else { return }; deliver(value)
        }
    }
}

