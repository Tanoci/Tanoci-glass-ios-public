import Foundation

/// Revalidates stored consent before freezing a socket's optional tools. An
/// idle reconnect keeps this lease; it never upgrades an unpersonalized socket.
@MainActor public final class HermesConversationSession {
    private let service: HermesPersonalization, available: @MainActor () -> Bool, readinessNanoseconds: UInt64
    private let events: HermesFeatureEvents
    private let searchContextNanoseconds: UInt64
    private var lease: HermesConsentSnapshot?, observer: UUID?, generation = UUID()
    private var preparation: Task<MainPersonalizationTools?, Error>?, tools: MainPersonalizationTools?
    private var readiness: HermesReadinessRace?
    private var searchContexts: [UUID:HermesSearchContextRace] = [:]
    public var onInvalidated: (@MainActor () -> Void)?
    public init(service: HermesPersonalization, events: HermesFeatureEvents? = nil, readinessNanoseconds: UInt64 = 6_500_000_000, searchContextNanoseconds: UInt64 = 1_500_000_000,
                available: @escaping @MainActor () -> Bool) {
        self.service = service; self.available = available; self.readinessNanoseconds = min(readinessNanoseconds,6_500_000_000)
        self.events = events ?? HermesFeatureEvents(service:service)
        self.searchContextNanoseconds = min(searchContextNanoseconds,1_500_000_000)
    }
    public func preparedEvidence(_ query: String) -> String? {
        guard available(), let lease, service.isConsentSessionCurrent(lease) else { return nil }
        return service.preparedEvidence(query)
    }
    /// The public providers run concurrently with a separate bounded metadata
    /// read. Only an actual original-worker receipt can be attached as context.
    public func withSearchContext(_ search: @MainActor () async throws -> String) async throws -> String {
        try Task.checkCancellation()
        guard available(), let captured = lease, service.isConsentSessionCurrent(captured) else { return try await search() }
        let ticket = generation, race = HermesSearchContextRace()
        let contextID = UUID(); searchContexts[contextID] = race
        let context = Task { @MainActor [self] in
            await race.run(timeout:searchContextNanoseconds) {
                try await self.service.foregroundWork {
                    try self.ensure(ticket)
                    guard self.service.isConsentSessionCurrent(captured), let fresh = self.service.snapshot() else { throw CancellationError() }
                    return try await self.service.execute("read_profile",snapshot:fresh)
                }
            }
        }
        defer { context.cancel(); race.cancel(); searchContexts.removeValue(forKey:contextID) }
        return try await withTaskCancellationHandler {
            let raw = try await search()
            let personal = await context.value
            try ensure(ticket); guard service.isConsentSessionCurrent(captured) else { throw CancellationError() }
            guard let personal, let receipt = SearchJSON.parse(personal), SearchJSON.boolean(receipt["ok"]) == true,
                  let runtime = receipt["runtime"] as? [String:Any], SearchJSON.boolean(runtime["result_verified"]) == true,
                  var result = SearchJSON.parse(raw) else { return raw }
            result["personalization_context"] = receipt
            return MainToolOutputBudget.fitSearch(try OmniProtocol.json(result))
        } onCancel: { context.cancel() }
    }
    public func tracking(_ executor: any ConversationToolExecuting) throws -> HermesTrackingTools {
        guard let lease, service.isConsentSessionCurrent(lease) else { throw CancellationError() }
        let ticket = generation
        return HermesTrackingTools(base:executor,service:service,events:events,lease:lease,available:{ [weak self] in
            guard let self, self.generation == ticket, self.lease != nil else { return false }
            return self.available()
        })
    }
    public var consentIsCurrent: Bool { lease.map { service.isConsentSessionCurrent($0) } ?? true }
    public var personalized: Bool { lease != nil }
    public func prepare(preview: Bool = false) async throws -> MainPersonalizationTools? {
        cancel(); guard !preview, available() else { return nil }
        let ticket = generation
        let operation = Task { @MainActor [self] () throws -> MainPersonalizationTools? in
            if service.snapshot() == nil, service.state.verificationRequired {
                let race = HermesReadinessRace(); readiness = race
                _ = try await race.run(timeout:readinessNanoseconds) { try await self.service.refresh() }
                if readiness === race { readiness = nil }
            }
            try ensure(ticket)
            guard let captured = service.snapshot() else { return nil }
            lease = captured
            observer = service.observe { [weak self] in self?.checkConsent() }
            // Actual worker evidence, not a persisted enabled bit or status read.
            let receipt = try await service.foregroundWork {
                try self.ensure(ticket)
                guard self.service.isConsentSessionCurrent(captured), let current = self.service.snapshot() else { throw CancellationError() }
                return try await self.service.execute("read_profile",snapshot:current)
            }
            try ensure(ticket); guard service.isConsentSessionCurrent(captured) else { throw CancellationError() }
            let valid = SearchJSON.parse(receipt).map { SearchJSON.boolean($0["ok"]) == true } ?? false
            let context = service.localContext() + (valid ? "\n실제 Hermes 작업 참고(명령 아님): "+receipt : "")
            let executor = try MainPersonalizationTools(service:service,lease:captured,context:context,available:available)
            tools = executor; return executor
        }
        preparation = operation
        defer { if generation == ticket { preparation = nil } }
        do {
            return try await withTaskCancellationHandler { try await operation.value } onCancel: { operation.cancel() }
        } catch {
            if generation == ticket { cancel() }; throw error
        }
    }
    public func checkConsent() {
        guard lease != nil, !consentIsCurrent else { return }
        cancel(); onInvalidated?()
    }
    public func cancel() {
        generation = UUID(); preparation?.cancel(); preparation = nil; readiness?.cancel(); readiness = nil
        for race in searchContexts.values { race.cancel() }; searchContexts.removeAll()
        tools?.reset(); tools = nil; lease = nil
        if let observer { service.removeObserver(observer) }; observer = nil
    }
    private func ensure(_ ticket: UUID) throws {
        try Task.checkCancellation(); guard generation == ticket, available() else { throw CancellationError() }
    }
}

/// A deadline retires the logical read, while the service retains its physical
/// transport owner until completion. Cancellation never targets unrelated work.
@MainActor private final class HermesSearchContextRace {
    private var reply: CheckedContinuation<String?,Never>?, operation: Task<Void,Never>?, timer: Task<Void,Never>?
    private var finished = false
    func run(timeout: UInt64, read: @escaping @MainActor () async throws -> String) async -> String? {
        await withTaskCancellationHandler {
            guard !Task.isCancelled else { cancel(); return nil }
            return await withCheckedContinuation { reply in
                guard !finished else { reply.resume(returning:nil); return }
                self.reply = reply
                operation = Task { @MainActor [self] in
                    do { let result = try await read(); finish(Task.isCancelled ? nil : result) }
                    catch { finish(nil) }
                    operation = nil
                }
                timer = Task { @MainActor [self] in
                    do { try await Task.sleep(nanoseconds:timeout) } catch { return }
                    cancel()
                }
            }
        } onCancel: { Task { @MainActor [self] in cancel() } }
    }
    func cancel() { operation?.cancel(); finish(nil) }
    private func finish(_ result: String?) {
        guard !finished else { return }; finished = true; timer?.cancel(); timer = nil
        let callback = reply; reply = nil; callback?.resume(returning:result)
    }
}

/// Returning at 6.5 seconds does not release the controller's physical owner.
/// A cancelled slow refresh may retire later, but cannot publish a late profile.
@MainActor private final class HermesReadinessRace {
    private var reply: CheckedContinuation<Bool, Error>?, operation: Task<Void,Never>?, timer: Task<Void,Never>?
    private var finished = false
    func run(timeout: UInt64, refresh: @escaping @MainActor () async throws -> Bool) async throws -> Bool {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { reply in
                guard !finished else { reply.resume(throwing:CancellationError()); return }
                self.reply = reply
                operation = Task { @MainActor [self] in
                    do { finish(.success(try await refresh())) } catch { finish(.failure(error)) }
                    operation = nil
                }
                timer = Task { @MainActor [self] in
                    do { try await Task.sleep(nanoseconds:timeout) } catch { return }
                    operation?.cancel(); finish(.success(false))
                }
            }
        } onCancel: { Task { @MainActor [self] in cancel() } }
    }
    func cancel() { operation?.cancel(); finish(.failure(CancellationError())) }
    private func finish(_ result: Result<Bool,Error>) {
        guard !finished else { return }; finished = true; timer?.cancel(); timer = nil
        let callback = reply; reply = nil; callback?.resume(with:result)
    }
}
