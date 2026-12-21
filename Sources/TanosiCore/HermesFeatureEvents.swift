import Foundation

/// Local-only classification. Only the fixed enum is sent to Hermes, never the
/// question, arguments, tool result, contact, coordinates or provider content.
public enum MainSearchInterestSignal {
    public static func domain(_ query: String) -> String? {
        guard PublicSearchQueryPolicy.allowed(query), !MainSearchPolicy.definitelyDirect(query),
              !SearchPattern.has(query,#"["“”‘’]|친구|아들|딸|배우자|다른 사람|보유|샀|계좌|내 주식|내 저장소|private"#) else { return nil }
        var domains = Set<String>()
        if SearchPattern.has(query,"깃허브|github") { domains.insert("github_search") }
        if SearchPattern.has(query,"야구|축구|농구|배구|프로야구|스포츠|KBO|MLB|NBA|프리미어리그") { domains.insert("sports_search") }
        if SearchPattern.has(query,"낚시|물때|조석|어종|fishing") { domains.insert("fishing_search") }
        if SearchPattern.has(query,"음악|작곡|music|text.to.music") { domains.insert("music_search") }
        if domains.contains("github_search"), domains.isSubset(of:["github_search","music_search"]) { return "github_search" }
        return domains.count == 1 ? domains.first : nil
    }
}

/// App-owned, bounded in-memory metadata queue. Finishing a native tool never
/// waits for metadata IO. A completed action may be counted after voice/audio
/// handoff, but off/delete/expiry invalidates its captured consent authority.
@MainActor public final class HermesFeatureEvents {
    private struct Event { let feature: String, domain: String?, requestID: String, lease: HermesConsentSnapshot }
    private let service: HermesPersonalization
    private var queue: [Event] = [], active: Event?, observer: UUID?, worker: Task<Void,Never>?
    public init(service: HermesPersonalization) { self.service = service }
    public var pendingCount: Int { queue.count + (active == nil ? 0 : 1) }
    @discardableResult public func submit(feature: String, domain: String?, lease: HermesConsentSnapshot) -> Bool {
        guard service.isConsentSessionCurrent(lease), pendingCount < 64,
              HermesProtocol.features.subtracting(HermesProtocol.searchDomains).contains(feature),
              domain == nil || (feature == "public_search" && HermesProtocol.searchDomains.contains(domain!)) else { return false }
        let allowedDomain = service.state.searchDomainLearning ? domain : nil
        queue.append(Event(feature:feature,domain:allowedDomain,requestID:UUID().uuidString,lease:lease))
        if observer == nil { observer = service.observe { [weak self] in self?.changed() } }
        changed(); return true
    }
    private func changed() {
        queue.removeAll { !service.isConsentSessionCurrent($0.lease) }
        if let active, !service.isConsentSessionCurrent(active.lease) { worker?.cancel() }
        guard worker == nil else { return }
        guard !queue.isEmpty else {
            if let observer { service.removeObserver(observer) }; observer = nil; return
        }
        guard service.acceptsFeatureEvents else { return }
        worker = Task { @MainActor [self] in
            // Another settings operation may acquire the controller between
            // scheduling and running. Its retirement publication will retry.
            guard service.acceptsFeatureEvents else { worker = nil; return }
            guard !queue.isEmpty else { worker = nil; changed(); return }
            let event = queue.removeFirst(); active = event
            _ = try? await service.recordFeature(event.feature,snapshot:event.lease,requestID:event.requestID,searchDomain:event.domain)
            active = nil; worker = nil; changed()
        }
    }
}

/// Wrap the final communication router so rejected phone/SMS substitutions do
/// not become search signals. Reset fences unfinished tools; accepted metadata
/// is independent of audio retirement and remains subject to consent checks.
@MainActor public final class HermesTrackingTools: ConversationToolExecuting {
    public var configuration: OmniToolConfiguration { base.configuration }
    private let base: any ConversationToolExecuting, service: HermesPersonalization, events: HermesFeatureEvents
    private let lease: HermesConsentSnapshot, available: @MainActor () -> Bool
    private var generation = UUID(), counted = Set<String>()
    public init(base: any ConversationToolExecuting, service: HermesPersonalization, events: HermesFeatureEvents,
                lease: HermesConsentSnapshot, available: @escaping @MainActor () -> Bool) {
        self.base = base; self.service = service; self.events = events; self.lease = lease; self.available = available
    }
    public func reset() { generation = UUID(); counted = []; base.reset() }
    public func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard available(), service.isConsentSessionCurrent(lease) else { throw CancellationError() }
        let ticket = generation, outputs = try await base.execute(calls:calls,input:input)
        try Task.checkCancellation()
        guard generation == ticket, available(), service.isConsentSessionCurrent(lease) else { throw CancellationError() }
        // Malformed or uncorrelated output cannot authorize a metadata write.
        guard !input.itemID.isEmpty, input.itemID.utf16.count <= 256, !calls.isEmpty, calls.count <= 16,
              Set(calls.map(\.callID)).count == calls.count, outputs.count == calls.count,
              Set(outputs.map(\.callID)) == Set(calls.map(\.callID)) else { return outputs }
        for call in calls {
            guard let output = outputs.first(where:{$0.callID == call.callID}),
                  let feature = Self.feature(call,receipt:output.json) else { continue }
            let key = input.itemID+"|"+feature
            guard counted.count < 1_024, counted.insert(key).inserted else { continue }
            let domain = feature == "public_search" && service.state.searchDomainLearning ? MainSearchInterestSignal.domain(input.transcript) : nil
            events.submit(feature:feature,domain:domain,lease:lease)
        }
        return outputs
    }
    static func feature(_ call: OmniToolCall, receipt: String) -> String? {
        let feature: String
        switch call.name {
        case "public_search","inspect_view","current_weather","current_location","navigate_place": feature = call.name
        case "phone_action": feature = "phone"
        case "control_glasses":
            guard let action = SearchJSON.parse(call.arguments)?["action"] as? String,
                  ["photo","start_recording","stop_recording"].contains(action) else { return nil }; feature = "camera"
        case "set_clock":
            guard let kind = SearchJSON.parse(call.arguments)?["kind"] as? String, ["timer","alarm"].contains(kind) else { return nil }; feature = kind
        case "open_feature":
            guard let kind = SearchJSON.parse(call.arguments)?["feature"] as? String, ["translation","camera"].contains(kind) else { return nil }; feature = kind
        default: return nil
        }
        guard let value = SearchJSON.parse(receipt) else { return nil }
        let rejectedSearch: Set<String> = ["public_query_required","search_subject_required","search_not_needed","search_not_required","invalid_arguments","explicit_intent_unconfirmed","communication_requires_phone_action"]
        let acceptedLookup = feature == "public_search" && !rejectedSearch.contains(value["error"] as? String ?? "")
        return SearchJSON.boolean(value["ok"]) == true || acceptedLookup ? feature : nil
    }
}
