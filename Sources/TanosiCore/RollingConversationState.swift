import Foundation

public enum RollingConversationSummary {
    public static let maximumUnits = 120
    public static func prompt(previous: String?, user: String, answer: String) -> String {
        var text = "아래 대화 상태를 갱신해 한 문단으로 다시 쓰세요.\n120자 이내. 설명 없이 갱신된 상태만 출력하세요.\n남길 것: 사용자가 말한 사실과 정한 것, 지금 화제.\n버릴 것: 인사, 비서가 되물은 내용, 비서가 제안한 것, 이미 끝난 일.\n\n"
        if let previous = usable(previous) { text += "이전 상태: \(previous)\n" }
        return text + "사용자: \(MeetingMemoryContext.prefix(user, units: 200))\n비서: \(MeetingMemoryContext.prefix(answer, units: 200))"
    }
    public static func usable(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !ConversationMemorySnapshot.containsControl(text) else { return nil }; return text
    }
    public static func clean(_ raw: String) -> String? {
        guard usable(raw) != nil else { return nil }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["갱신된 상태:", "상태:"] { if text.hasPrefix(prefix) { text.removeFirst(prefix.count) } }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard text.utf16.count >= 8 else { return nil }
        guard text.utf16.count > maximumUnits else { return text }
        let cut = MeetingMemoryContext.prefix(text, units: maximumUnits)
        if let stop = cut.lastIndex(where: { ".!?다요".contains($0) }), cut[..<stop].utf16.count >= 8 {
            return String(cut[...stop])
        }
        return cut
    }
}

/// One rolling state, separate from immutable conversation records. Malformed,
/// legacy, future, expired or evaluation bytes are ignored without rewriting.
@MainActor public final class RollingConversationStateStore {
    private struct Entry: Codable {
        let version: Int, summary: String, updatedAt: Date, origin: String
    }
    private let read: @MainActor () -> Data?, write: @MainActor (Data?) -> Void, now: @MainActor () -> Date
    private let origin: String
    public init(read: @escaping @MainActor () -> Data?, write: @escaping @MainActor (Data?) -> Void,
                evaluation: Bool = false, now: @escaping @MainActor () -> Date = { Date() }) {
        self.read = read; self.write = write; self.now = now; origin = evaluation ? "evaluation" : "conversation"
    }
    public func load() -> String? {
        guard let data = read(), data.count <= 8_192, let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.version == 1, entry.origin == origin, entry.updatedAt.timeIntervalSince1970.isFinite,
              entry.updatedAt.timeIntervalSince1970 > 0 else { return nil }
        let age = now().timeIntervalSince(entry.updatedAt)
        guard age.isFinite, (0...86_400).contains(age) else { return nil }
        return RollingConversationSummary.usable(entry.summary)
    }
    @discardableResult public func save(_ summary: String) -> Bool {
        let date = now()
        guard RollingConversationSummary.usable(summary) != nil, summary.utf16.count <= 120,
              date.timeIntervalSince1970.isFinite, date.timeIntervalSince1970 > 0,
              let bytes = try? JSONEncoder().encode(Entry(version: 1, summary: summary, updatedAt: date, origin: origin)) else { return false }
        write(bytes); return true
    }
    public func clear() { write(nil) }
    /// Android's local voice loader prefers the eligible state to older topics.
    /// Main online voice intentionally continues to use its record projection.
    public func applying(to memory: ConversationMemorySnapshot) -> ConversationMemorySnapshot {
        .init(recent: memory.recent, olderTopics: load() ?? RollingConversationSummary.usable(memory.olderTopics))
    }
}

/// Debounced local inference owns its request. Cancellation never releases the
/// physical busy flag early or invokes a global engine cancellation handle.
@MainActor public final class RollingConversationStateUpdater {
    private let store: RollingConversationStateStore
    private let generate: @Sendable (String) async throws -> String?
    private let sleep: @Sendable (UInt64) async throws -> Void
    private var pending: Task<Void, Never>?, revision = UUID()
    public private(set) var isGenerating = false
    public init(store: RollingConversationStateStore, generate: @escaping @Sendable (String) async throws -> String?,
                sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
        self.store = store; self.generate = generate; self.sleep = sleep
    }
    public func onTurnCompleted(user: String, answer: String) {
        cancelPending(); let ticket = revision
        pending = Task { [self] in
            defer { if ticket == revision { pending = nil } }
            do {
                try await sleep(4_000_000_000); try Task.checkCancellation()
                guard ticket == revision else { return }
                _ = await updateNow(user: user, answer: answer)
            } catch { /* A new utterance retires this scheduled summary. */ }
        }
    }
    @discardableResult public func updateNow(user: String, answer: String) async -> String? {
        guard !Task.isCancelled, !isGenerating,
              RollingConversationSummary.usable(user) != nil, RollingConversationSummary.usable(answer) != nil else { return nil }
        let ticket = revision; isGenerating = true; defer { isGenerating = false }
        let prompt = RollingConversationSummary.prompt(previous: store.load(), user: user, answer: answer)
        do {
            let raw = try await generate(prompt); try Task.checkCancellation()
            guard ticket == revision, let raw, let summary = RollingConversationSummary.clean(raw), store.save(summary) else { return nil }
            return summary
        } catch { return nil }
    }
    public func cancelPending() { revision = UUID(); pending?.cancel(); pending = nil }
    public func reset() { cancelPending(); store.clear() }
}
