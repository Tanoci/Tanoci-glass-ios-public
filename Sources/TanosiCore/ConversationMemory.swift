import Foundation

public struct CompletedConversationTurn: Equatable, Sendable {
    public let responseID: String, input: OmniToolInput, answer: String
}
public struct ConversationMemoryMessage: Equatable, Sendable {
    public let user: Bool, text: String
    public init(user: Bool, text: String) { self.user = user; self.text = text }
}
/// Android RecordsRepository projection: latest 24 records, reject the entire
/// malformed pair before selecting four recent pairs and twelve older topics.
public struct ConversationMemorySnapshot: Equatable, Sendable {
    public let recent: [ConversationMemoryMessage], olderTopics: String?
    public static let empty = Self(recent:[],olderTopics:nil)
    public static func project(_ records: [LibraryRecord]) -> Self {
        let recent = records.filter { $0.kind == .aiConversation && $0.createdAt.timeIntervalSince1970.isFinite }
            .sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }.suffix(24)
            .filter { !containsControl($0.transcript) && !containsControl($0.summary) }
        let messages = recent.suffix(4).flatMap { [ConversationMemoryMessage(user:true,text:$0.transcript),.init(user:false,text:$0.summary)] }
        let topics = recent.dropLast(4).suffix(12).map {
            MeetingMemoryContext.prefix($0.transcript.replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression).trimmingCharacters(in:.whitespacesAndNewlines),units:56)
        }.filter { !$0.isEmpty }.joined(separator:" · ")
        return .init(recent:messages,olderTopics:topics.isEmpty ? nil : "이전 대화에서 이어진 주제: " + topics)
    }
    public var toolText: String { (olderTopics ?? "") + "\n" + Self.format(recent) }
    public static func format(_ messages: [ConversationMemoryMessage]) -> String {
        messages.map { ($0.user ? "User: " : "Assistant: ") + $0.text }.joined(separator:"\n")
    }
    static func containsControl(_ text: String) -> Bool {
        SearchPattern.has(text,#"<\||\|>|</?(?:think|analysis|reasoning|channel)(?:[>\s|]|$)|<(?:start_of_turn|end_of_turn|end_of_text|fim_suffix|eos|bos)(?:>|$)"#)
    }
    public static func reference(_ text: String) -> String {
        guard !containsControl(text) else { return "" }
        var result: [Unicode.Scalar] = [], size = 0
        for scalar in text.unicodeScalars.reversed() {
            let units = scalar.value > 0xffff ? 2 : 1
            guard size+units <= 6_000 else { break }; size += units; result.append(scalar)
        }
        return String(String.UnicodeScalarView(result.reversed()))
    }
}

/// App-owned persistence survives a voice screen handoff. Only a completed and
/// drained pair is accepted; preview, communication and Google Places stay out.
@MainActor public final class ConversationMemory {
    private let repository: any LibraryRepository, now: () -> Date
private let persistent: Bool
private var transientHistories: [UUID: [ConversationMemoryMessage]] = [:]
    private let stateUpdater: RollingConversationStateUpdater?
    private var generation = UUID(), turnID: String?, preview = true, excluded = false
    private var conversationSessionID = UUID()
    private var conversationMode: ConversationRecordMode = .text
    private var voiceTranscriptItemID: String?
    private var voiceTranscriptResolved = true
    private var canonicalVoiceTranscript: String?
    private var candidate: CompletedConversationTurn?, acceptedID: String?, capturedPhotoJPEG: Data?
    private var history: [ConversationMemoryMessage] = [], queue: [LibraryRecord] = []
    private var writer: Task<Void,Never>?
    public var onSaved: (@MainActor () -> Void)?, onFailure: (@MainActor () -> Void)?
    /// 지금은 기록 파일을 쓸 수 없는 때인지 (#366). iPhone이 잠겨 있으면 보호된 기록 파일을 읽고 쓸 수 없다.
    /// true면 실패로 알리지 않고 저장할 대화를 남겨 두었다가 `resumeDeferredWrites()`에서 다시 저장한다.
    public var savingBlocked: (@MainActor () -> Bool)?
    private var deferred = false
    /// 잠금이 풀리는 등 다시 저장할 수 있게 되면 미뤄 둔 대화를 저장한다 (#366).
    public func resumeDeferredWrites() {
        guard deferred else { return }
        deferred = false; drain()
    }
    public var pendingWrites: Int { queue.count + (writer == nil ? 0 : 1) }
    public var sessionID: UUID { conversationSessionID }
    public var reference: String { ConversationMemorySnapshot.reference(ConversationMemorySnapshot.format(history)) }
public init(repository: any LibraryRepository, now: @escaping () -> Date = Date.init, stateUpdater: RollingConversationStateUpdater? = nil, persistent: Bool = true) {
self.repository = repository; self.now = now; self.stateUpdater = stateUpdater; self.persistent = persistent
}
    public func begin(
        preview: Bool,
        mode: ConversationRecordMode = .text,
        includeHistory: Bool = true,
        continuingSessionID: UUID? = nil
    ) async throws -> ConversationMemorySnapshot {
        stateUpdater?.cancelPending(); stop(); self.preview = preview
        conversationSessionID = continuingSessionID ?? UUID(); conversationMode = mode
        voiceTranscriptItemID = nil; voiceTranscriptResolved = true; canonicalVoiceTranscript = nil
        let ticket = generation
        guard !preview else { return .empty }
        if !persistent {
            history = includeHistory ? transientHistories[conversationSessionID] ?? [] : []
            transientHistories[conversationSessionID] = history
            return .init(recent: history, olderTopics: nil)
        }
        // A rapid stop/start must see the pair already accepted by the previous
        // socket, even if its app-owned file write is still retiring.
        while pendingWrites > 0 {
            try await Task.sleep(nanoseconds:10_000_000)
            guard ticket == generation else { throw CancellationError() }
        }
        try Task.checkCancellation(); guard ticket == generation else { throw CancellationError() }
        guard includeHistory else {
            history = []
            return .empty
        }
        // #399: iPhone이 잠겨 있으면 보호된 기록 파일(library-v1.json)을 읽을 수 없다. 예전에는 여기서 오류가 나서
        // 잠금 상태에서 안경 버튼으로 시작한 대화가 인사 전에 끝났다. 지난 기록 없이 시작하고, 저장은 savingBlocked가 미뤄 준다.
        if savingBlocked?() == true {
            history = []
            return .empty
        }
        let records = try await repository.load().records
        let selectedRecords = continuingSessionID.map { sessionID in
            records.filter { ($0.conversationSessionID ?? $0.id) == sessionID }
        } ?? records
        let result = ConversationMemorySnapshot.project(selectedRecords)
        try Task.checkCancellation(); guard ticket == generation else { throw CancellationError() }
        history = result.recent; return result
    }
    public func read() async throws -> String {
        if !persistent { return ConversationMemorySnapshot.format(history) }
        return ConversationMemorySnapshot.project(try await repository.load().records).toolText
    }
    public func stop() {
        if !persistent && !preview {
            transientHistories[conversationSessionID] = history
        }
        generation = UUID(); preview = true; turnID = nil; candidate = nil; acceptedID = nil; capturedPhotoJPEG = nil; excluded = false; history = []
        voiceTranscriptItemID = nil; voiceTranscriptResolved = true; canonicalVoiceTranscript = nil
        // Already accepted writes belong to the app, not the old socket.
    }
    /// A deleted conversation's ID must not be reused by a later `begin` that falls back to the current session.
    public func forgetSession(_ id: UUID) {
        transientHistories[id] = nil
        if conversationSessionID == id { conversationSessionID = UUID() }
    }
    public func clearTransientHistory() {
        guard !persistent else { return }
        transientHistories = [:]; history = []
    }
    public func receive(_ actions: [OmniAction], from machine: OmniProtocol, playbackBusy: Bool, communicationPending: Bool) {
        guard !preview else { return }
        if actions.contains(.speechStarted) {
            if !playbackBusy {
                if voiceTranscriptItemID != nil && !voiceTranscriptResolved { voiceTranscriptResolved = true }
                acceptCandidate()
            }
            stateUpdater?.cancelPending()
            candidate = nil; acceptedID = nil; capturedPhotoJPEG = nil; excluded = communicationPending; turnID = machine.currentTurnItemID
            voiceTranscriptItemID = conversationMode == .voice ? turnID : nil
            voiceTranscriptResolved = voiceTranscriptItemID == nil; canonicalVoiceTranscript = nil
        }
        guard machine.currentTurnItemID == turnID, turnID != nil else { candidate = nil; return }
        if actions.contains(where:{ if case .receiptRejected = $0 { return true }; return false }) { excluded = true }
        candidate = machine.completedTurn
        if let candidate, MainCommunicationTools.intent(candidate.input.transcript) != nil { excluded = true }
        // The caller polls after dispatching all audio actions; a verified receipt
        // can start playback in the same packet that completed the response.
    }
    public func resolveVoiceTranscript(itemID: String, text: String?) {
        guard !preview, conversationMode == .voice, voiceTranscriptItemID == itemID else { return }
        let value = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        canonicalVoiceTranscript = value?.isEmpty == false ? value : nil
        voiceTranscriptResolved = true
    }
    public func observeTools(calls: [OmniToolCall], outputs: [OmniToolOutput]) {
        guard !preview, turnID != nil else { return }
        if calls.contains(where:{ $0.name == "phone_action" }) { excluded = true }
        let searchIDs = Set(calls.filter { $0.name == "public_search" }.map(\.callID))
        for output in outputs where searchIDs.contains(output.callID) {
            if let value = SearchJSON.parse(output.json), value["provider"] as? String == "google_places", SearchJSON.boolean(value["ok"]) == true { excluded = true }
        }
    }
    public func poll(playbackBusy: Bool) { if !preview, !playbackBusy { acceptCandidate() } }
    public func attachCapturedPhoto(_ jpeg: Data, inputID: String) {
        guard !preview, turnID == inputID, (4...150_000).contains(jpeg.count) else { return }
        capturedPhotoJPEG = jpeg
    }
    public func recordQuickAction(user: String, answer: String) {
        guard !preview,
              !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !ConversationMemorySnapshot.containsControl(user),
              !ConversationMemorySnapshot.containsControl(answer) else { return }
        persistTurn(user: user, answer: answer, photoJPEG: nil)
    }
    private func acceptCandidate() {
        guard !excluded, let value = candidate, value.responseID != acceptedID,
              voiceTranscriptItemID != value.input.itemID || voiceTranscriptResolved else { return }
        let user = voiceTranscriptItemID == value.input.itemID ? canonicalVoiceTranscript ?? value.input.transcript : value.input.transcript
        guard !user.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              !value.answer.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              !ConversationMemorySnapshot.containsControl(user), !ConversationMemorySnapshot.containsControl(value.answer) else { return }
        acceptedID = value.responseID
        stateUpdater?.onTurnCompleted(user: user, answer: value.answer)
        persistTurn(user: user, answer: value.answer, photoJPEG: capturedPhotoJPEG)
    }
    private func persistTurn(user: String, answer: String, photoJPEG: Data?) {
        history.append(contentsOf:[.init(user:true,text:user),.init(user:false,text:answer)])
        history = Array(history.suffix(20))
        if !persistent { transientHistories[conversationSessionID] = history; return }
        let prefix = MeetingMemoryContext.prefix(user,units:32)
        let record = LibraryRecord(createdAt:now(),kind:.aiConversation,
            title:prefix.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "AI 대화" : prefix,
            transcript:user,summary:answer,
            conversationSessionID:conversationSessionID,conversationMode:conversationMode,
            conversationPhotoJPEG:photoJPEG)
        guard record.isValidForStorage, queue.count < 64 else { onFailure?(); return }
        queue.append(record); drain()
    }
    private func drain() {
        guard writer == nil, !deferred, !queue.isEmpty else { return }
        if savingBlocked?() == true { deferred = true; return }
        let record = queue.removeFirst()
        writer = Task { @MainActor [self] in
            do { try await repository.saveRecord(record); onSaved?() }
            catch {
                // 저장 중에 잠겼으면 실패로 알리지 않고 다시 저장할 때까지 남겨 둔다 (#366).
                if savingBlocked?() == true { queue.insert(record, at: 0); deferred = true; writer = nil; return }
                #if DEBUG
                print("[ConversationMemory] save failed: \(error)")
                #endif
                onFailure?()
            }
            writer = nil; drain()
        }
    }
}
