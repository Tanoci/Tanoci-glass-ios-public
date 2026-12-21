import Foundation

public enum TranslationStartupNotice: String, Hashable, Sendable {
    case preparing = "translation_preparing", partnerGuide = "translation_partner_guide"
    case ready = "translation_ready", partnerStart = "translation_partner_start"
}

@MainActor public final class TranslationNoticeConsumption {
    fileprivate var consumed: Set<TranslationStartupNotice> = []
    public init() {}
}

/// 24kHz/mono PCM16 notices, played only before input admission.
/// All callers share a serial release barrier; each kind is consumed once per run.
/// No TTS/network call, phone fallback, or per-user audio is stored here.
@MainActor public final class TranslationStartupNotices {
    private let load: @MainActor (TranslationStartupNotice) async throws -> Data
    private let makeSpeaker: @MainActor () throws -> any TranslationPhysicalSpeaker
    private let makePhoneSpeaker: (@MainActor () throws -> any TranslationPhysicalSpeaker)?
    private let timeoutNanoseconds: UInt64
    private let tailNanoseconds: UInt64
    private let consumption: TranslationNoticeConsumption
    private var audible = true
    private var closed = false
    private var interrupted = false
    private var speaker: (any TranslationPhysicalSpeaker)?
    private var active: (id: UUID, task: Task<Bool, Never>)?
    private var prepared: [TranslationStartupNotice: Task<Data, Error>] = [:]
    private var speechWaiters: [UUID: CheckedContinuation<Data, Error>] = [:]
    /// Acoustic tail still owed after a shortened gap, if no notice follows it.
    private var owedTailNanoseconds: UInt64 = 0

    public init(load: @escaping @MainActor (TranslationStartupNotice) async throws -> Data,
                makeSpeaker: @escaping @MainActor () throws -> any TranslationPhysicalSpeaker,
                makePhoneSpeaker: (@MainActor () throws -> any TranslationPhysicalSpeaker)? = nil,
                consumption: TranslationNoticeConsumption? = nil,
                timeoutNanoseconds: UInt64 = 7_000_000_000, tailNanoseconds: UInt64 = 250_000_000) {
        self.load = load; self.makeSpeaker = makeSpeaker; self.makePhoneSpeaker = makePhoneSpeaker
        self.consumption = consumption ?? TranslationNoticeConsumption()
        self.timeoutNanoseconds = timeoutNanoseconds; self.tailNanoseconds = tailNanoseconds
    }
    public func setAudible(_ value: Bool) {
        audible = value
        if !value { interrupted = true; speaker?.stop(); cancelPrepared() }
    }
    /// Starts synthesizing every notice that this run can still play, so each
    /// one is ready when its turn comes instead of waiting for TTS in between.
    public func prepare(_ kinds: [TranslationStartupNotice] = [.preparing, .partnerGuide, .partnerStart]) {
        guard !closed, audible else { return }
        for kind in kinds where prepared[kind] == nil && !consumption.consumed.contains(kind) {
            prepared[kind] = Task { [load] in try await load(kind) }
        }
    }
    public func cancel() {
        closed = true; interrupted = true; speaker?.stop(); active?.task.cancel(); cancelPrepared()
    }
    /// Cancels every synthesis (prefetch or retry) and releases its waiters at
    /// once, so playback never waits for a cancelled TTS call to return.
    private func cancelPrepared() {
        prepared.values.forEach { $0.cancel() }; prepared = [:]
        let waiters = speechWaiters.values; speechWaiters = [:]
        waiters.forEach { $0.resume(throwing: CancellationError()) }
    }
    private func pcm(for kind: TranslationStartupNotice) async throws -> Data {
        if let task = prepared[kind] {
            do { return try await speech(task, kind: kind) } catch {
                // A failed prefetch is retried once in place; cancellation is not.
                try Task.checkCancellation()
                guard !closed, audible, !task.isCancelled else { throw error }
            }
        }
        guard !closed, audible else { throw CancellationError() }
        let task = Task { [load] in try await load(kind) }
        prepared[kind] = task
        return try await speech(task, kind: kind)
    }
    /// Awaits a registered synthesis. Muting or closing resumes the waiter
    /// immediately; the cancelled load itself finishes cooperatively.
    private func speech(_ task: Task<Data, Error>, kind: TranslationStartupNotice) async throws -> Data {
        defer { if prepared[kind] == task { prepared[kind] = nil } }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            speechWaiters[id] = continuation
            Task { @MainActor [self] in
                let result = await task.result
                speechWaiters.removeValue(forKey: id)?.resume(with: result)
            }
        }
    }
    public func release() async { if let active { _ = await active.task.value } }
    /// Waits out the rest of the acoustic tail when the partner guide's short
    /// gap was not followed by the partner start, before input is admitted.
    public func settleTail() async {
        let delay = owedTailNanoseconds; owedTailNanoseconds = 0
        guard delay > 0 else { return }
        await Task { @MainActor in try? await Task.sleep(nanoseconds: delay) }.value
    }
    @discardableResult public func play(_ kind: TranslationStartupNotice) async -> Bool {
        guard !closed, consumption.consumed.insert(kind).inserted else { return false }
        while let active { _ = await active.task.value }
        guard !closed, audible, !Task.isCancelled else { return false }
        let id = UUID(); interrupted = false
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            let result = await perform(kind, id: id)
            if active?.id == id { active = nil }
            return result
        }
        active = (id, task)
        return await withTaskCancellationHandler(operation: { await task.value }, onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        })
    }
    private func perform(_ kind: TranslationStartupNotice, id: UUID) async -> Bool {
        var began = false; var completed = false
        var owned: (any TranslationPhysicalSpeaker)?
        var deadline: Task<Void, Never>?
        do {
            try Task.checkCancellation()
            guard !closed, audible else { return false }
            let pcm = try await self.pcm(for: kind)
            let maximumPCMBytes = kind == .partnerGuide ? 576_000 : 336_000
            guard !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count <= maximumPCMBytes else { return false }
            let player: any TranslationPhysicalSpeaker
            if kind == .partnerGuide || kind == .partnerStart {
                guard let makePhoneSpeaker else { return false }
                player = try makePhoneSpeaker()
            } else {
                player = try makeSpeaker()
            }
            owned = player; speaker = player
            let responseID = "startup-" + kind.rawValue + "-" + id.uuidString
            try await player.begin(responseID: responseID); began = true
            owedTailNanoseconds = 0
            guard !closed, !interrupted, audible, !Task.isCancelled else { throw TranslationOutputFailure.closed }
            for offset in stride(from: 0, to: pcm.count, by: 9_600) {
                guard !closed, !interrupted, audible, !Task.isCancelled,
                      player.append(responseID: responseID, pcm: pcm.subdata(in: offset..<min(offset + 9_600, pcm.count))) else {
                    throw TranslationOutputFailure.closed
                }
            }
            deadline = Task { @MainActor [weak self, player] in
                guard let self else { return }
                let delay = kind == .partnerGuide ? max(timeoutNanoseconds, 12_000_000_000) : timeoutNanoseconds
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
                guard active?.id == id else { return }
                interrupted = true; player.stop()
            }
            try await player.finish(responseID: responseID)
            completed = player.playedPCMBytes == pcm.count && !interrupted && !closed && audible && !Task.isCancelled
        } catch { completed = false }
        deadline?.cancel()
        owned?.stop()
        await owned?.release()
        // The partner guide is followed by the partner start on the same phone
        // speaker, so it needs only a short gap. Glasses (A2DP) notices and the
        // last notice before input admission keep the full acoustic tail.
        let tail = kind == .partnerGuide ? min(tailNanoseconds, 120_000_000) : tailNanoseconds
        if began { owedTailNanoseconds = tailNanoseconds - tail }
        if began, tail > 0 {
            let delay = tail
            // Detached cancellation state, same actor; partial/muted notices still
            // need their acoustic tail before either microphone can be admitted.
            await Task { @MainActor in try? await Task.sleep(nanoseconds: delay) }.value
        }
        speaker = nil
        return completed && !interrupted && !closed && audible
    }
}
