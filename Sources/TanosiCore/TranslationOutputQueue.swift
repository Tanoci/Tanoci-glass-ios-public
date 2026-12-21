import Foundation

public enum TranslationOutputRoute: Hashable, Sendable { case phone, glasses }
public enum TranslationOutputFailure: Error, Equatable, Sendable { case timeout, routeOrPlayback, closed }

@MainActor public protocol TranslationPhysicalSpeaker: AnyObject {
    /// Rendered PCM16/24k/mono bytes, excluding cancelled buffers. Never queued bytes.
    var playedPCMBytes: Int { get }
    /// Reports physical render activity. Preparing or enqueuing alone is not playback.
    var onPlayback: (@MainActor (Bool) -> Void)? { get set }
    func begin(responseID: String) async throws
    func append(responseID: String, pcm: Data) -> Bool
    func finish(responseID: String) async throws
    func mute(_ value: Bool)
    /// Unblocks pending begin/finish calls. It must not change another owner's route.
    func stop()
    /// A cancellation-independent barrier: returns only after this player's physical
    /// output has stopped and released its resources. Must be idempotent.
    func release() async
}

/// Shared bounded output queue. Phone speech takes priority over glasses speech.
/// Route plus provider ID is the identity. A cancelled direction cannot retire
/// another direction with the same provider ID. Caller must await close before
/// releasing audio ownership to another feature.
@MainActor public final class TranslationOutputQueue {
    private struct Key: Hashable { let route: TranslationOutputRoute; let id: String }
    private final class Turn {
        let key: Key
        let stream: AsyncStream<Data>
        let continuation: AsyncStream<Data>.Continuation
        var accepted = 0
        var bufferedPCM = Data()
        var ended = false
        var cancelled = false
var resumeAfterWearer = false
        /// Already partly heard: the rest of a sentence cut off by the other direction or the
        /// wearer speaking. Dropping it would end that sentence mid-word, so it never gives way.
        var interrupted = false
        init(_ key: Key) {
            self.key = key
            (stream, continuation) = AsyncStream<Data>.makeStream()
        }
    }
    public private(set) var active = false
    public private(set) var closed = false
    public private(set) var draining = false
    public private(set) var failure: TranslationOutputFailure?
    public var pendingCount: Int { turns.count }
    public var outstandingPCMBytes: Int {
        let accepted = turns.values.reduce(0) { $0 + $1.accepted }
        // A cancelled active turn has already freed its own capacity. Its previous
        // played count must not discount bytes belonging to a waiting direction.
        guard let turn = currentTurn, turns[turn.key] === turn, let speaker = current else { return accepted }
        return max(0, accepted - min(turn.accepted, max(0, speaker.playedPCMBytes)))
    }
    private let factory: @MainActor (TranslationOutputRoute) throws -> any TranslationPhysicalSpeaker
    private let onFailure: @MainActor (TranslationOutputFailure) -> Void
    private let onPlayback: @MainActor (TranslationOutputRoute, String, Bool) -> Void
    private let waitNanoseconds: UInt64
    private let turnNanoseconds: UInt64
    private let tailNanoseconds: UInt64
    private var turns: [Key: Turn] = [:]
    private var pending: [Turn] = []
private var preferredNext: Key?
    private var terminal: Set<Key> = []
    private var terminalOrder: [Key] = []
    private var current: (any TranslationPhysicalSpeaker)?
    private var currentTurn: Turn?
    private var worker: Task<Void, Never>?
    private var muted = false
    private var rendering = false
    private var playbackFinished = false
private var glassesHeld = false
    /// A sentence whose route or player fails loses only its own sound; captions and the next sentence go on (#408).
    /// This holds however many fail in a row: while the glasses' Bluetooth audio is gone (often for a while when the
    /// phone is locked) every glasses sentence fails, and ending the queue then ended the whole interpretation. The
    /// audio session restores the route on its own. Only a sentence stuck past the whole-turn limit closes the queue.
    /// A sentence skipped because its playback failed, while the queue itself keeps running.
    public var onTurnFailure: (@MainActor (TranslationOutputRoute, TranslationOutputFailure) -> Void)?

    public init(factory: @escaping @MainActor (TranslationOutputRoute) throws -> any TranslationPhysicalSpeaker,
                onFailure: @escaping @MainActor (TranslationOutputFailure) -> Void,
                onPlayback: @escaping @MainActor (TranslationOutputRoute, String, Bool) -> Void = { _, _, _ in },
                waitNanoseconds: UInt64 = 15_000_000_000, turnNanoseconds: UInt64 = 180_000_000_000,
                tailNanoseconds: UInt64 = 120_000_000) {
        self.factory = factory; self.onFailure = onFailure; self.onPlayback = onPlayback
        self.waitNanoseconds = waitNanoseconds; self.turnNanoseconds = turnNanoseconds; self.tailNanoseconds = tailNanoseconds
    }
    public func audible(on route: TranslationOutputRoute) -> Bool { active && rendering && !muted && currentTurn?.key.route == route }
    @discardableResult public func append(route: TranslationOutputRoute, responseID: String, pcm: Data) -> Bool {
        guard !closed && !draining, !responseID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { return false }
        let key = Key(route: route, id: responseID)
        if terminal.contains(key) { return true }
        // Speech can arrive faster than it plays (both people talking, or the glasses held while the
        // wearer speaks). Drop the oldest sentences that have not started instead of failing the whole
        // interpretation; captions and history keep their text.
        dropOldestWaiting(keeping: key, incoming: pcm.count)
        // Nothing older was left to drop: a waiting sentence that keeps growing (one response
        // carrying many sentences) stops at the route limit too. Its first audio always fits,
        // and a turn already playing or already partly heard is never held to it.
        if let waiting = turns[key], waiting !== currentTurn, !waiting.interrupted, !waiting.cancelled,
           waitingBytes(on: route) + pcm.count > Self.waitingLimitPerRoute { return false }
        guard pcm.count <= 1_440_000 - outstandingPCMBytes else { return false }
        let turn: Turn
let firstChunk = turns[key] == nil
        if let existing = turns[key] { turn = existing }
        else {
            guard turns.count < 8 else { return false }
            turn = Turn(key); turns[key] = turn; pending.append(turn)
        }
        guard !turn.ended else { return false }
        guard case .enqueued = turn.continuation.yield(pcm) else { return false }
        turn.accepted += pcm.count
        turn.bufferedPCM.append(pcm)
if firstChunk, let currentTurn, currentTurn.key.route != route {
preferredNext = key
interruptCurrentForNewRoute()
}
        if worker == nil { worker = Task { [weak self] in guard let self else { return }; await self.run() } }
        return true
    }
    /// Waiting (not yet started) speech kept per route: 15 seconds of 24 kHz PCM16.
    /// Older speech is no use in a live conversation, and it delays everything after it.
    public static let waitingLimitPerRoute = 720_000
    private func waitingBytes(on route: TranslationOutputRoute) -> Int {
        pending.reduce(0) { $1.key.route == route && !$1.cancelled && !$1.interrupted ? $0 + $1.accepted : $0 }
    }
    /// A route over its own waiting limit gives up only its own oldest speech; a full shared
    /// budget gives up the oldest waiting speech of either route.
    private func dropOldestWaiting(keeping key: Key, incoming: Int) {
        while true {
            let routeFull = waitingBytes(on: key.route) + incoming > Self.waitingLimitPerRoute
            let sharedFull = incoming > 1_440_000 - outstandingPCMBytes || (turns[key] == nil && turns.count >= 8)
            guard routeFull || sharedFull, let oldest = pending.first(where: {
                $0.key != key && $0 !== currentTurn && !$0.interrupted && (sharedFull || $0.key.route == key.route)
            }) else { return }
            #if DEBUG
            NSLog("[Translation] output backlog full: dropped a waiting %@ sentence of %ld bytes",
                  oldest.key.route == .glasses ? "glasses" : "phone", oldest.accepted)
            #endif
            remember(oldest.key)
            oldest.cancelled = true; oldest.ended = true; oldest.continuation.finish()
            pending.removeAll { $0 === oldest }; retire(oldest)
            if preferredNext == oldest.key { preferredNext = nil }
        }
    }
private func interruptCurrentForNewRoute() {
guard let turn = currentTurn, let speaker = current, !turn.cancelled, !playbackFinished else { return }
        let played = min(turn.accepted, max(0, speaker.playedPCMBytes))
        let remaining = Data(turn.bufferedPCM.dropFirst(played))
        let resumed = Turn(turn.key)
        resumed.accepted = remaining.count; resumed.bufferedPCM = remaining; resumed.ended = turn.ended
        resumed.interrupted = true
resumed.resumeAfterWearer = turn.resumeAfterWearer || (turn.key.route == .glasses && (glassesHeld || preferredNext?.route == .phone))
        if !remaining.isEmpty { resumed.continuation.yield(remaining) }
        if resumed.ended { resumed.continuation.finish() }
        if !remaining.isEmpty || !resumed.ended {
            turns[turn.key] = resumed; pending.insert(resumed, at: 0)
        } else { retire(turn) }
        turn.cancelled = true; turn.continuation.finish(); speaker.stop()
    }
public func holdGlasses() {
guard !closed else { return }
glassesHeld = true
if currentTurn?.key.route == .glasses { interruptCurrentForNewRoute() }
}
public func releaseGlasses() {
guard glassesHeld else { return }
glassesHeld = false
if worker == nil && !pending.isEmpty {
worker = Task { [weak self] in guard let self else { return }; await self.run() }
}
}
    public func responseDone(route: TranslationOutputRoute, responseID: String, status: TranslationResponseStatus) {
        let key = Key(route: route, id: responseID)
        guard !closed, !(terminal.contains(key) && status == .completed) else { return }
        remember(key)
        guard let turn = turns[key] else { return }
        turn.ended = true; turn.continuation.finish()
if status != .completed && !(status == .cancelled && turn.resumeAfterWearer && !turn.bufferedPCM.isEmpty) {
            turn.cancelled = true; pending.removeAll { $0 === turn }
            if currentTurn === turn { current?.stop() }
            retire(turn)
        }
    }
    public func cancelLane(_ route: TranslationOutputRoute) {
        for key in turns.keys.filter({ $0.route == route }) { responseDone(route: route, responseID: key.id, status: .cancelled) }
    }
    public func mute(_ value: Bool) {
        muted = value; current?.mute(value)
        if let turn = currentTurn { onPlayback(turn.key.route, turn.key.id, active && rendering && !value) }
    }
    public func drain() async throws {
        draining = true
releaseGlasses()
        await worker?.value
        if let failure { throw failure }
        if closed { throw TranslationOutputFailure.closed }
    }
    public func close() async {
        closed = true
        stopAll(); worker?.cancel()
        await worker?.value
turns = [:]; terminal = []; terminalOrder = []; currentTurn = nil; current = nil; preferredNext = nil
        active = false; rendering = false
    }
    private func run() async {
        while !closed && !pending.isEmpty {
if glassesHeld && !pending.contains(where: { $0.key.route == .phone }) { break }
let index = preferredNext.flatMap { preferred in pending.firstIndex(where: { $0.key == preferred }) }
    ?? pending.firstIndex(where: { $0.key.route == .phone }) ?? 0
            let turn = pending.remove(at: index)
if preferredNext == turn.key { preferredNext = nil }
            if !turn.cancelled { await play(turn) }
        }
        worker = nil
    }
    private func play(_ turn: Turn) async {
        let speaker: any TranslationPhysicalSpeaker
        do { speaker = try factory(turn.key.route) }
        catch {
            // The audio is being restored: skip this sentence's sound instead of ending interpretation (#408).
            retire(turn); onTurnFailure?(turn.key.route, .routeOrPlayback); return
        }
        current = speaker; currentTurn = turn; active = true; rendering = false; playbackFinished = false
        speaker.onPlayback = { [weak self, weak turn] rendering in
            guard let self, let turn, self.currentTurn === turn else { return }
            guard !rendering || (!self.closed && !turn.cancelled) else { return }
            self.rendering = rendering
            self.onPlayback(turn.key.route, turn.key.id, rendering && !self.muted)
        }
        speaker.mute(muted)
        let totalDeadline = deadline(after: turnNanoseconds, turn: turn, closeQueue: true)
        var caught: TranslationOutputFailure?
        var played = false
        do {
            try await speaker.begin(responseID: turn.key.id)
            var iterator = turn.stream.makeAsyncIterator()
            while !turn.cancelled && !closed {
                let idleDeadline = deadline(after: waitNanoseconds, turn: turn, closeQueue: false)
                let pcm = await iterator.next(); idleDeadline.cancel()
                guard !turn.cancelled && !closed, let pcm else { break }
                guard speaker.append(responseID: turn.key.id, pcm: pcm) else { throw TranslationOutputFailure.routeOrPlayback }
            }
            if !turn.cancelled && !closed {
                try await speaker.finish(responseID: turn.key.id)
                if !turn.cancelled && !closed {
                    playbackFinished = true; played = true
                    await speaker.release()
                    if !turn.cancelled && !closed { try await Task.sleep(nanoseconds: tailNanoseconds) }
                }
            }
        } catch {
            if !turn.cancelled && !closed { caught = error as? TranslationOutputFailure ?? .routeOrPlayback }
        }
        speaker.stop()
        // Even if the worker was cancelled, the release contract remains a barrier.
        await speaker.release()
        totalDeadline.cancel(); speaker.onPlayback = nil
        if currentTurn === turn { current = nil; currentTurn = nil; playbackFinished = false }
        retire(turn); active = false; rendering = false
        onPlayback(turn.key.route, turn.key.id, false)
        if let caught {
            // A whole-turn timeout still closes the queue; a route or player failure skips only this sentence.
            if caught != .timeout, !closed { onTurnFailure?(turn.key.route, caught) } else { fail(caught) }
        }
    }
    private func deadline(after nanoseconds: UInt64, turn: Turn, closeQueue: Bool) -> Task<Void, Never> {
        Task { [weak self, weak turn] in
            do { try await Task.sleep(nanoseconds: nanoseconds) } catch { return }
            guard let self, let turn, self.currentTurn === turn, !turn.cancelled, !self.closed else { return }
            if closeQueue {
                self.fail(.timeout); self.worker?.cancel()
            } else {
                // A provider can omit response.done after an otherwise valid
                // sentence. Retire that turn so the next sentence can play.
                self.responseDone(route: turn.key.route, responseID: turn.key.id, status: .cancelled)
            }
        }
    }
    private func retire(_ turn: Turn) { if turns[turn.key] === turn { turns.removeValue(forKey: turn.key) } }
    private func remember(_ key: Key) {
        if terminal.insert(key).inserted { terminalOrder.append(key) }
        if terminalOrder.count > 200 { terminal.remove(terminalOrder.removeFirst()) }
    }
    private func stopAll() {
        current?.stop()
        for turn in turns.values { turn.cancelled = true; turn.continuation.finish() }
        // An active cancelled turn may already have retired from the dictionary.
        currentTurn?.cancelled = true; currentTurn?.continuation.finish(); pending = []; preferredNext = nil
    }
    private func fail(_ reason: TranslationOutputFailure) {
        guard !closed else { return }
        closed = true; failure = reason; stopAll(); onFailure(reason)
    }
}
