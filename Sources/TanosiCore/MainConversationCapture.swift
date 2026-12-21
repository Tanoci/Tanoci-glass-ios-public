import Foundation

public enum MainConversationInputLink: Equatable, Sendable {
    case phone, connecting, unavailable, glasses(UUID)
}
public enum MainConversationInputFailure: Error, Equatable, Sendable { case glassesNotReady }

/// Android MainOmniAudioRoute waits only for an already pending BLE connection.
/// A failed/pending attempt must never silently select the phone microphone.
public enum MainConversationInputSelection {
    @MainActor public static func select(
        read: @MainActor () -> MainConversationInputLink,
        pause: @Sendable () async throws -> Void = { try await Task.sleep(nanoseconds:200_000_000) }
    ) async throws -> MainConversationInputLink {
        try Task.checkCancellation()
        let initial = read()
        if initial == .unavailable { throw MainConversationInputFailure.glassesNotReady }
        guard initial == .connecting else { return initial }
        for _ in 0..<30 {
            try await pause(); try Task.checkCancellation()
            switch read() {
            case .connecting: continue
            case .phone, .unavailable: throw MainConversationInputFailure.glassesNotReady
            case .glasses(let id): return .glasses(id)
            }
        }
        throw MainConversationInputFailure.glassesNotReady
    }
}

/// One main-conversation input owner. Reuses the reviewed SDK DNS translation
/// channel, never dialogue playback audio or the phone microphone. A tool may
/// suspend input, await its transport barrier, use glassesMedia, then explicitly
/// resume the same connected target with a fresh capture instance.
/// The App still owns output routing and the microphone/speaker lease.
@MainActor public final class MainConversationGlassesInput {
    public enum Phase: Equatable, Sendable { case idle, starting, active, suspending, suspended, closing, closed }
    public private(set) var phase: Phase = .idle
    public private(set) var failure: VoiceFailure?
    public private(set) var target: UUID?
    public var ownsMedia: Bool { lease.map(activities.owns) ?? false }
    private let activities: ActivityCoordinator
    private let currentTarget: @MainActor () -> UUID?
    private let makeCapture: @MainActor () -> any TranslationGlassesInput
    private var lease: ActivityLease?
    private var capture: (any TranslationGlassesInput)?
    private var startup: Task<Void,Error>?
    private var retirement: Task<Void,Never>?
    private var closeRequested = false
    private var generation = UUID()
    private var suppressed = false
    private var firstPCMObserved = false
    private var pendingPCM: [Data] = []
    private var pendingBytes = 0
    private var onPCM: (@MainActor (Data)->Void)?
    private var onFailure: (@MainActor (VoiceFailure)->Void)?

    public init(activities: ActivityCoordinator,currentTarget: @escaping @MainActor () -> UUID?,
                makeCapture: @escaping @MainActor () -> any TranslationGlassesInput) {
        self.activities = activities; self.currentTarget = currentTarget; self.makeCapture = makeCapture
    }
    public func start(target: UUID,onPCM: @escaping @MainActor (Data)->Void,
                      onFailure: @escaping @MainActor (VoiceFailure)->Void) async throws {
        guard phase == .idle else { throw VoiceFailure.busy }
        self.target = target; self.onPCM = onPCM; self.onFailure = onFailure
        try await open()
    }
    /// Suppressed PCM is discarded, never saved for a later response/socket.
    public func suppress(_ value: Bool) {
        suppressed = value
        if value { pendingPCM = []; pendingBytes = 0 }
    }
    public func suspend() async {
        guard phase != .idle && phase != .closed && phase != .suspended else { return }
        await beginRetirement(closing:false).value
    }
    public func resume() async throws {
        guard phase == .suspended, retirement == nil, !closeRequested else { throw VoiceFailure.busy }
        try await open()
    }
    /// This barrier survives cancellation of its caller. Native SDK uncertainty
    /// remains represented by GlassesTranslationCapture/VendorGlassesDriver;
    /// waiting here does not invent a private decoder-drained receipt.
    public func stop() async {
        guard phase != .closed else { return }
        await beginRetirement(closing:true).value
    }
    private func open() async throws {
        try Task.checkCancellation()
        guard let target, target == currentTarget(), !closeRequested else {
            await stop(); throw VoiceFailure.interrupted
        }
        do { lease = try activities.acquire(.conversation,resources:[.glassesMedia]) }
        catch { throw VoiceFailure.busy }
        phase = .starting; generation = UUID(); let ticket = generation
        firstPCMObserved = false; pendingPCM = []; pendingBytes = 0
        let input = makeCapture(); capture = input
        let operation = Task { @MainActor [weak self] in
            try await input.start(onPCM:{ [weak self] data in self?.receive(data,ticket:ticket) },
                onFailure:{ [weak self] error in self?.fail(error,ticket:ticket) })
        }
        startup = operation
        do {
            try await withTaskCancellationHandler { try await operation.value } onCancel: {
                operation.cancel()
                Task { @MainActor [weak self] in
                    guard let self, self.generation == ticket else { return }
                    _ = self.beginRetirement(closing:true)
                }
            }
            try Task.checkCancellation()
            guard generation == ticket, phase == .starting, target == currentTarget(), ownsMedia,
                  firstPCMObserved else { throw failure ?? VoiceFailure.interrupted }
            startup = nil; phase = .active
            let buffered = pendingPCM; pendingPCM = []; pendingBytes = 0
            for data in buffered {
                guard generation == ticket, phase == .active, !suppressed else { break }
                receive(data,ticket:ticket)
            }
        } catch {
            // A deliberate tool suspension already owns retirement. Do not turn
            // its late cancelled start into a request to close the new owner.
            if generation == ticket { await beginRetirement(closing:true).value }
            else if let retirement { await retirement.value }
            throw error
        }
    }
    private func receive(_ data: Data,ticket: UUID) {
        guard ticket == generation, phase == .starting || phase == .active else { return }
        guard target != nil, currentTarget() == target, ownsMedia else { fail(.interrupted,ticket:ticket); return }
        guard !data.isEmpty, data.count.isMultiple(of:2), data.count <= 3_200 else { fail(.audioUnavailable,ticket:ticket); return }
        firstPCMObserved = true
        guard !suppressed else { return }
        if phase == .starting {
            guard pendingBytes <= 32_000-data.count, pendingPCM.count < 32 else { fail(.overloaded,ticket:ticket); return }
            pendingPCM.append(data); pendingBytes += data.count
        } else { onPCM?(data) }
    }
    private func fail(_ error: VoiceFailure,ticket: UUID) {
        guard generation == ticket, phase == .starting || phase == .active, failure == nil else { return }
        failure = error
        let notify = onFailure
        _ = beginRetirement(closing:true) // Seal synchronously, before notifying.
        notify?(error)
    }
    private func beginRetirement(closing: Bool) -> Task<Void,Never> {
        closeRequested = closeRequested || closing
        if let retirement { if closeRequested { phase = .closing }; return retirement }
        generation = UUID(); phase = closeRequested ? .closing : .suspending
        pendingPCM = []; pendingBytes = 0
        let input = capture, opening = startup
        opening?.cancel()
        let task = Task { @MainActor [self] in
            await input?.stop()
            // A transport that returns from stop before its start unwinds still
            // owns this lease; neither callbacks nor start completion may escape.
            _ = try? await opening?.value
            capture = nil; startup = nil
            if let lease { activities.release(lease); self.lease = nil }
            phase = closeRequested ? .closed : .suspended
            if closeRequested { target = nil; onPCM = nil; onFailure = nil }
            retirement = nil
        }
        retirement = task; return task
    }
}
