import Foundation

public enum TranslationSpeechOutput: Equatable, Sendable {
    case pcm(responseID: String, data: Data)
    case responseDone(responseID: String, status: TranslationResponseStatus)
}
public enum TranslationSpeechAction: Equatable, Sendable {
    case approved(TranslationEvent)
    case suppressedNonKoreanAudio
    case revoked(responseID: String)
    case outputFailure
}
public struct TranslationSpeechAppendResult: Equatable, Sendable {
    public let accepted: Bool
    public let actions: [TranslationSpeechAction]
}

private struct SpeechIndex<Value: Sendable>: Sendable {
    private var values: [String: Value] = [:]
    private var order: [String] = []
    subscript(_ key: String) -> Value? { values[key] }
    var keys: [String] { order }
    mutating func set(_ key: String, _ value: Value) {
        if values[key] == nil { order.append(key) }; values[key] = value
        if order.count > 200 { values.removeValue(forKey: order.removeFirst()) }
    }
    mutating func remove(_ key: String) { values.removeValue(forKey: key); order.removeAll { $0 == key } }
}

/// One partner-input → Korean-output lane. Serial owner required. Call advance
/// with a monotonic clock even when the socket is quiet. The synchronous sink
/// must return true only after PCM is accepted by the physical output queue.
/// Live interpretation uses waitForFinalTranscript=false, matching Android;
/// late rejection cancels queued samples but cannot retract already heard sound.
public struct TranslationKoreanSpeechGate: Sendable {
    public let waitForFinalTranscript: Bool
    public let maxBufferedBytes: Int
    public let maxPendingResponses: Int
    public private(set) var bufferedBytes = 0
    public private(set) var closed = false
    public private(set) var failed = false
    public var pendingCount: Int { responses.count }
    private struct Response: Sendable {
        var chunks: [Data] = []
        var verdict: Bool?
        var doneStatus: TranslationResponseStatus?
        var emitted = false
        var firstAudio: Int64?
        var doneAt: Int64?
    }
    private var responses: [String: Response] = [:]
    private var audioOrder: [String] = []
    private var approved = SpeechIndex<Bool>()
    private var rejected = SpeechIndex<Bool>()
    private var completed = SpeechIndex<TranslationResponseStatus>()
    private var rejectedSources = SpeechIndex<Bool>()
    private var sourceByOutput = SpeechIndex<String>()
    private var outputByResponse = SpeechIndex<String>()
    private var audioFinals = SpeechIndex<TranslationEvent>()
    private var failureNotified = false
    private var notifications: [TranslationSpeechAction] = []

    public init(waitForFinalTranscript: Bool = true, maxBufferedBytes: Int = 1_440_000, maxPendingResponses: Int = 8) {
        precondition(maxBufferedBytes > 0 && maxPendingResponses > 0)
        self.waitForFinalTranscript = waitForFinalTranscript
        self.maxBufferedBytes = maxBufferedBytes; self.maxPendingResponses = maxPendingResponses
    }
    public func isApproved(_ responseID: String) -> Bool { !closed && !failed && approved[responseID] == true && rejected[responseID] != true }
    public func completedStatus(_ responseID: String) -> TranslationResponseStatus? { completed[responseID] }
    public func approvedFinal(_ responseID: String) -> TranslationEvent? { isApproved(responseID) ? audioFinals[responseID] : nil }
public mutating func suppress(_ responseID: String, sink: (TranslationSpeechOutput) -> Bool) -> [TranslationSpeechAction] {
guard !closed, !responseID.isEmpty else { return [] }
reject(responseID, sink: sink)
return drain(notifyFailure: false)
}

    public mutating func append(responseID id: String, pcm: Data, nowMilliseconds: Int64, sink: (TranslationSpeechOutput) -> Bool) -> TranslationSpeechAppendResult {
        expire(nowMilliseconds, sink: sink)
        let accepted: Bool
        if closed || failed || id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pcm.isEmpty || pcm.count % 2 != 0 { accepted = false }
        else if rejected[id] == true || completed[id] != nil { accepted = true }
        else if !ensureResponse(id) || pcm.count > maxBufferedBytes - bufferedBytes { failed = true; clearBuffered(); accepted = false }
        else {
            responses[id]?.chunks.append(pcm); bufferedBytes += pcm.count
            if responses[id]?.firstAudio == nil { responses[id]?.firstAudio = max(0, nowMilliseconds) }
            if !audioOrder.contains(id) { audioOrder.append(id) }
            accepted = pump(sink)
        }
        return .init(accepted: accepted, actions: drain(notifyFailure: !accepted && !closed))
    }
    public mutating func responseDone(_ id: String, status: TranslationResponseStatus, nowMilliseconds: Int64, sink: (TranslationSpeechOutput) -> Bool) -> [TranslationSpeechAction] {
        expire(nowMilliseconds, sink: sink)
        if !closed && !failed && !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && completed[id] == nil {
            completed.set(id, status)
            if responses[id] != nil {
                responses[id]?.doneStatus = status; responses[id]?.doneAt = max(0, nowMilliseconds)
                if status != .completed { reject(id, sink: sink) }
            }
        }
        let success = !failed && pump(sink)
        return drain(notifyFailure: !success && !closed)
    }
    /// Observe before filtering an event with the language gate, passing that
    /// gate's decision so exact rejected-source relationships remain visible.
    public mutating func observe(_ event: TranslationEvent, sourceAdmitted: Bool = true, nowMilliseconds: Int64, sink: (TranslationSpeechOutput) -> Bool) -> [TranslationSpeechAction] {
        guard !closed && !failed else { return [] }
        expire(nowMilliseconds, sink: sink)
        switch event {
        case .source(let item, _, _, _, _):
            if !sourceAdmitted && !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { rejectedSources.set(item, true) }
        case .sourceLinked(let source, let output):
            if !source.isEmpty && !output.isEmpty { sourceByOutput.set(output, source) }
        case .responseLinked(let id, let item), .audio(let id, let item, _): link(id, item)
        case .translated(let id, let item, let text, let final, let spoken, _):
            link(id, item)
            if !waitForFinalTranscript && !final && spoken && !id.isEmpty && rejected[id] != true && TranslationKoreanTarget.hasContradictoryCompletedClause(text) {
                notifications.append(.suppressedNonKoreanAudio); reject(id, sink: sink)
            }
            if final && spoken && !id.isEmpty && rejected[id] != true {
                let clean = TranslationKoreanTarget.isClean(text)
                if clean && approved[id] == true { audioFinals.set(id, event); notifications.append(.approved(event)) }
                if !clean && approved[id] == true { notifications.append(.suppressedNonKoreanAudio); reject(id, sink: sink) }
                if responses[id] == nil && completed[id] == nil && rejected[id] != true { _ = ensureResponse(id) }
                if responses[id] != nil && rejected[id] != true {
                    if responses[id]?.verdict == true && !clean { notifications.append(.suppressedNonKoreanAudio); reject(id, sink: sink) }
                    else {
                        responses[id]?.verdict = clean
                        if clean { audioFinals.set(id, event) }
                        else { notifications.append(.suppressedNonKoreanAudio); reject(id, sink: sink) }
                    }
                }
            }
        default: break
        }
        for id in Set(responses.keys).union(approved.keys).sorted() {
            if let source = outputByResponse[id].flatMap({ sourceByOutput[$0] }), rejectedSources[source] == true { reject(id, sink: sink) }
        }
        if failed { clearBuffered() }
        let success = !failed && pump(sink)
        return drain(notifyFailure: !success)
    }
    public mutating func advance(nowMilliseconds: Int64, sink: (TranslationSpeechOutput) -> Bool) -> [TranslationSpeechAction] {
        guard !closed && !failed else { return [] }
        expire(nowMilliseconds, sink: sink)
        return drain(notifyFailure: !pump(sink))
    }
    public mutating func close() {
        closed = true; responses = [:]; audioOrder = []; bufferedBytes = 0
        approved = .init(); rejected = .init(); completed = .init(); rejectedSources = .init()
        sourceByOutput = .init(); outputByResponse = .init(); audioFinals = .init(); notifications = []
    }
    private mutating func ensureResponse(_ id: String) -> Bool {
        if responses[id] != nil { return true }
        guard responses.count < maxPendingResponses else { return false }
        responses[id] = Response(verdict: waitForFinalTranscript ? nil : true); return true
    }
    private mutating func link(_ id: String, _ item: String) {
        if !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { outputByResponse.set(id, item) }
    }
    private mutating func pump(_ sink: (TranslationSpeechOutput) -> Bool) -> Bool {
        guard !closed && !failed else { return !failed }
        for id in audioOrder {
            guard var response = responses[id] else { audioOrder.removeAll { $0 == id }; continue }
            guard let verdict = response.verdict else { return true }
            if !verdict { reject(id, sink: sink); continue }
            for chunk in response.chunks {
                guard sink(.pcm(responseID: id, data: chunk)) else { failed = true; clearBuffered(); return false }
                bufferedBytes -= chunk.count; response.emitted = true
            }
            response.chunks = []
            if response.emitted && approved[id] != true {
                approved.set(id, true)
                if let final = audioFinals[id] { notifications.append(.approved(final)) }
            }
            if let status = response.doneStatus {
                if response.emitted { _ = sink(.responseDone(responseID: id, status: status)) }
                responses.removeValue(forKey: id); audioOrder.removeAll { $0 == id }
            } else { responses[id] = response }
        }
        for id in responses.keys.sorted() where !audioOrder.contains(id) && responses[id]?.doneStatus != nil { responses.removeValue(forKey: id) }
        return true
    }
    private mutating func expire(_ now: Int64, sink: (TranslationSpeechOutput) -> Bool) {
        guard !closed && !failed else { return }
        for id in responses.keys.sorted() {
            guard let response = responses[id], response.verdict == nil else { continue }
            let doneExpired = response.doneAt.map { now >= $0 && now - $0 >= 2_000 } ?? false
            let audioExpired = response.firstAudio.map { now >= $0 && now - $0 >= 10_000 } ?? false
            if doneExpired || audioExpired { reject(id, sink: sink) }
        }
    }
    private mutating func reject(_ id: String, sink: (TranslationSpeechOutput) -> Bool) {
        if let response = responses.removeValue(forKey: id) { bufferedBytes -= response.chunks.reduce(0) { $0 + $1.count } }
        if approved[id] == true { _ = sink(.responseDone(responseID: id, status: .cancelled)); notifications.append(.revoked(responseID: id)) }
        audioOrder.removeAll { $0 == id }; approved.remove(id); audioFinals.remove(id); rejected.set(id, true)
    }
    private mutating func clearBuffered() {
        for id in responses.keys { responses[id]?.chunks = [] }; bufferedBytes = 0
    }
    private mutating func drain(notifyFailure: Bool) -> [TranslationSpeechAction] {
        var result = notifications.filter { action in
            if case .approved(let event) = action, case .translated(let id, _, _, _, _, _) = event { return isApproved(id) }
            return true
        }
        notifications = []
        if notifyFailure && !failureNotified { failureNotified = true; result.append(.outputFailure) }
        return result
    }
}
