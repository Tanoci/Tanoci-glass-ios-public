import Foundation

public struct HermesHTTPRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum Endpoint: String, Sendable { case enroll, status, profile, consent, events, interests, delete, tools }
    public let endpoint: Endpoint, bearer: String?, body: Data
    public var url: URL { URL(string:HermesProtocol.baseURL+"/"+endpoint.rawValue)! }
    public var maximumResponseBytes: Int { HermesProtocol.maximumResponseBytes }
    public var description: String { "HermesHTTPRequest(\(endpoint.rawValue), credential=[redacted], body=[withheld])" }
    public var debugDescription: String { description }
    // Only the typed controller builds requests. Callers cannot attach raw
    // utterances, locations or arbitrary fields to this private transport.
    fileprivate init(_ endpoint: Endpoint, token: String?, fields: [String: Any]) throws {
        guard (endpoint == .enroll && token == nil) || (endpoint != .enroll && token.map { SearchPattern.full($0,#"hp2_[A-Za-z0-9_-]{43}"#) } == true) else { throw HermesProtocolFailure.invalidArguments }
        self.endpoint = endpoint; bearer = token
        body = try JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys,.withoutEscapingSlashes])
        guard body.count <= 4_096 else { throw HermesProtocolFailure.invalidArguments }
    }
}
public struct HermesHTTPResponse: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let status: Int, body: Data
    public init(status: Int, body: Data = Data()) { self.status = status; self.body = body }
    public var description: String { "HermesHTTPResponse(status=\(status), body=[withheld])" }
    public var debugDescription: String { description }
}
/// Sanitized transport categories. Invalid responses must never be treated as
/// a temporary outage when deciding whether an existing consent stays usable.
public enum HermesTransportFailure: Error, Equatable, Sendable { case transport, invalidResponse, timeout }
public protocol HermesTransport: Sendable {
    /// Request-local, no redirects/cookies/cache; cancel physical I/O when the
    /// task is cancelled. Responses are bounded to maximumResponseBytes.
    func post(_ request: HermesHTTPRequest) async throws -> HermesHTTPResponse
}
@MainActor public protocol HermesCredentialStoring: AnyObject {
    func readRecord() throws -> Data?
    func writeRecord(_ data: Data) throws
    func removeRecord() throws
    func hasFootprint() throws -> Bool
    func markFootprint() throws
}
public struct HermesPersonalizationState: Sendable {
    public let paired: Bool, enabled: Bool, searchDomainLearning: Bool, busy: Bool, storageUnavailable: Bool
    public let pendingServerOff: Bool, pendingServerDelete: Bool, credentialExpired: Bool, verificationRequired: Bool
    public let credentialExpiresAtMS: Int64?, runtimeMode: String?, featureCounts: [String: Int], confirmedInterests: [String]
    public let preparedSources: [HermesPreparedSource], message: String?
}

private struct HermesLocalRecord: Codable, Equatable {
    var token: String, installationID: String, expiresAtMS: Int64, context: HermesRequestContext
    var enabled: Bool, pending: String?, pendingRequestID: String?, generation: UUID
    var featureCounts: [String: Int], confirmedInterests: [String], searchDomainLearning: Bool
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 65_536 else { throw HermesProtocolFailure.invalidResponse }
        let value = try JSONDecoder().decode(Self.self,from:data)
        guard SearchPattern.full(value.token,#"hp2_[A-Za-z0-9_-]{43}"#), UUID(uuidString:value.installationID) != nil,
              value.expiresAtMS > 0, value.context.authEpoch >= 1, value.context.consentRevision >= 0, value.context.dataEpoch >= 0,
              value.pending == nil || ["off","delete"].contains(value.pending!),
              (value.pending == nil) == (value.pendingRequestID == nil), value.pendingRequestID.map(HermesProtocol.validRequestID) ?? true,
              value.pending == nil || !value.enabled, Set(value.featureCounts.keys).isSubset(of:HermesProtocol.features),
              value.featureCounts.values.allSatisfy({ (0...100_000).contains($0) }),
              Set(value.confirmedInterests).count == value.confirmedInterests.count,
              Set(value.confirmedInterests).isSubset(of:HermesProtocol.interests) else { throw HermesProtocolFailure.invalidResponse }
        return value
    }
    func profile(sources: [HermesPreparedSource]) -> HermesServerProfile {
        .init(enabled:enabled,installationID:installationID,token:nil,expiresAtMS:expiresAtMS,context:context,
              featureCounts:featureCounts,confirmedInterests:confirmedInterests,preparedSources:sources)
    }
}

/// Private installation consent and typed server operations. Network work is
/// serialized through actual retirement; revocation takes effect immediately
/// before awaiting either disk or server acknowledgement.
@MainActor public final class HermesPersonalization {
    private struct HTTPFailure: Error { let status: Int }
    private enum Failure: Error { case busy, unavailable, stale, denied }
    private let store: any HermesCredentialStoring, transport: any HermesTransport, now: @MainActor () -> Int64
    private var record: HermesLocalRecord?, sources: [HermesPreparedSource] = [], gate = HermesVerificationGate()
    private var storageUnavailable = false, footprint = false, message: String?, runtimeMode: String?
    private var owner: UUID?, cancelOwner: (() -> Void)?, retired: [CheckedContinuation<Void, Never>] = []
    private var observers: [UUID: @MainActor () -> Void] = [:]
    private var foregroundUsers = Set<UUID>()
    var acceptsFeatureEvents: Bool { foregroundUsers.isEmpty && owner == nil }
    /// A requested tool waits for physical metadata retirement. Keep background
    /// events behind it until its fresh snapshot and actual request complete.
    func foregroundWork<Value>(_ action: @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let id = UUID(); foregroundUsers.insert(id)
        defer { foregroundUsers.remove(id); publish() }
        while owner != nil {
            await withCheckedContinuation { retired.append($0) }
            try Task.checkCancellation()
        }
        try Task.checkCancellation(); return try await action()
    }
    public var onChange: (@MainActor () -> Void)?
    public func observe(_ change: @escaping @MainActor () -> Void) -> UUID { let id = UUID(); observers[id] = change; return id }
    public func removeObserver(_ id: UUID) { observers.removeValue(forKey:id) }
    public init(store: any HermesCredentialStoring, transport: any HermesTransport,
                now: @escaping @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970*1_000) }) {
        self.store = store; self.transport = transport; self.now = now
        do { footprint = try store.hasFootprint(); if let data = try store.readRecord() { record = try .decode(data); footprint = true } }
        catch { storageUnavailable = true; footprint = true }
    }
    public var state: HermesPersonalizationState {
        let active = snapshot() != nil, value = record, time = now()
        return .init(paired:value != nil,enabled:active,searchDomainLearning:active && value?.searchDomainLearning == true,
            busy:owner != nil,storageUnavailable:storageUnavailable,pendingServerOff:value?.pending == "off",pendingServerDelete:value?.pending == "delete",
            credentialExpired:value.map { $0.expiresAtMS <= time } ?? false,
            verificationRequired:value.map { $0.enabled && $0.pending == nil && !active && $0.expiresAtMS > time } ?? false,
            credentialExpiresAtMS:value?.expiresAtMS,runtimeMode:active ? runtimeMode : nil,
            featureCounts:active ? value!.featureCounts : [:],confirmedInterests:active ? value!.confirmedInterests : [],
            preparedSources:active ? sources.filter { HermesProtocol.validateSource($0,nowMS:time) } : [],message:message)
    }
    public var hasPriorEnrollmentFootprint: Bool { footprint || record != nil || storageUnavailable }
    public func localStopIsPersisted() -> Bool {
        guard !storageUnavailable else { return false }
        guard let record else { return true }
        guard !record.enabled, let data = try? store.readRecord(), let saved = try? HermesLocalRecord.decode(data) else { return false }
        return !saved.enabled && saved.token == record.token && saved.installationID == record.installationID
    }
    public func snapshot() -> HermesConsentSnapshot? {
        guard !storageUnavailable, let value = record, gate.active(enabled:value.enabled,pending:value.pending,expiresAtMS:value.expiresAtMS,nowMS:now()) else { return nil }
        return .init(context:value.context,generation:value.generation)
    }
    public func isCurrent(_ lease: HermesConsentSnapshot) -> Bool { snapshot() == lease }
    public func isConsentSessionCurrent(_ lease: HermesConsentSnapshot) -> Bool { snapshot().map { lease.sameConsentLease(as:$0) } ?? false }
    public func localContext() -> String { guard snapshot() != nil, let record else { return "" }; return HermesProtocol.localContext(record.profile(sources:[])) }
    public func preparedEvidence(_ query: String) -> String? {
        guard let captured = snapshot(), let result = HermesPreparedEvidence.evidence(query,sources:state.preparedSources,nowMS:now()), isCurrent(captured) else { return nil }
        return result
    }
    public func cancelCurrentOperation() { cancelOwner?() }

    /// Invoke only after the explicit app consent button, never during rendering.
    public func consentAndEnable() async throws -> Bool {
        guard !storageUnavailable else { return false }
        return try await perform(failure:"개인화 연결·동의를 완료하지 못했어요. 서버 상태를 확인해 주세요.") {
            if self.record == nil { try await self.enroll() }
            return try await self.enable(learnSearchDomains:true)
        }
    }
    public func pair() async throws -> Bool {
        guard !storageUnavailable, record == nil else { return false }
        return try await perform(failure:"기기 연결을 완료하지 못했어요. 연결 상태를 확인해 주세요.") {
            try await self.enroll(); return true
        }
    }
    private func enroll() async throws {
        try store.markFootprint(); footprint = true
        let profile = try HermesProtocol.parseProfile(await request(.enroll,token:nil,fields:[:]),nowMS:now(),enrollment:true)
        guard !profile.enabled, profile.featureCounts.isEmpty, profile.confirmedInterests.isEmpty, profile.preparedSources.isEmpty,
              let token = profile.token, record == nil else { throw Failure.stale }
        try save(.init(token:token,installationID:profile.installationID,expiresAtMS:profile.expiresAtMS,context:profile.context,
            enabled:false,pending:nil,pendingRequestID:nil,generation:UUID(),featureCounts:[:],confirmedInterests:[],searchDomainLearning:false))
    }
    public func refresh() async throws -> Bool {
        guard !storageUnavailable else { return false }
        return try await perform(failure:"개인화 상태를 새로고침하지 못했어요.") {
            if self.record?.pending != nil { return try await self.completePending() }
            guard let before = self.record else { return false }
            let status = try HermesProtocol.parseProfile(await self.request(.status,token:before.token,fields:[:]),nowMS:self.now())
            guard self.matches(before,status), before.enabled || !status.enabled else { throw Failure.stale }
            if !status.enabled { try self.accept(before,status); return true }
            let profile = try HermesProtocol.parseProfile(await self.request(.profile,token:before.token,fields:["context":status.context.json]),nowMS:self.now())
            guard profile.enabled, profile.installationID == status.installationID, profile.context == status.context,
                  profile.expiresAtMS == status.expiresAtMS else { throw Failure.stale }
            try self.accept(before,profile,verified:true); return true
        }
    }
    public func setEnabled(_ enabled: Bool, learnSearchDomains: Bool = false) async throws -> Bool {
        if !enabled { return try await revoke("off") }
        guard !storageUnavailable else { return false }
        return try await perform(failure:"개인화를 켜지 못했어요. 서버 상태를 확인해 주세요.") {
            try await self.enable(learnSearchDomains:learnSearchDomains)
        }
    }
    private func enable(learnSearchDomains: Bool) async throws -> Bool {
        try Task.checkCancellation()
        guard let before = record, before.pending == nil, before.expiresAtMS > now() else { return false }
        var fields: [String: Any] = ["enabled":true,"request_id":UUID().uuidString,"context":before.context.json]
        if learnSearchDomains || before.searchDomainLearning { fields["learn_search_domains"] = true }
        let profile = try HermesProtocol.parseProfile(await request(.consent,token:before.token,fields:fields),nowMS:now())
        guard profile.enabled else { throw Failure.denied }
        try accept(before,profile,verified:true,learnSearchDomains:learnSearchDomains); runtimeMode = nil; publish(); return true
    }
    public func delete() async throws -> Bool { try await revoke("delete") }
    private func revoke(_ operation: String) async throws -> Bool {
        guard var next = record else {
            let enrollmentUncertain = owner != nil; cancelOwner?()
            if operation == "delete", enrollmentUncertain {
                message = "등록 처리 결과를 아직 확인할 수 없어 서버 삭제를 확인하지 못했어요."; publish(); return false
            }
            return !storageUnavailable
        }
        if next.pending == "delete" && operation == "off" { return false }
        if next.pending != operation { next.pendingRequestID = UUID().uuidString }
        next.pending = operation; next.enabled = false; next.generation = UUID(); next.featureCounts = [:]; next.confirmedInterests = []
        record = next; gate.invalidate(); sources = []; runtimeMode = nil; message = nil; publish()
        // Disk failure never restores in-memory authority. Preserve credentials
        // and still attempt server revocation; a restart starts unverified.
        do { try store.writeRecord(JSONEncoder().encode(next)) }
        catch { message = "개인화는 이 세션에서 중지했지만 중지 설정을 기기에 저장하지 못했어요. 서버 중지 확인이 필요합니다."; publish() }
        cancelOwner?()
        while owner != nil { await withCheckedContinuation { retired.append($0) } }
        try Task.checkCancellation()
        return try await perform(failure:operation == "delete" ? "이 기기에서는 사용을 멈췄지만 서버 삭제는 아직 확인되지 않았어요. 다시 시도해 주세요." : "이 기기에서는 껐지만 서버 정리는 아직 확인되지 않았어요. 다시 시도해 주세요.") {
            try await self.completePending()
        }
    }
    public func setConfirmedInterests(_ values: Set<String>, requestID: String = UUID().uuidString, required: HermesConsentSnapshot? = nil) async throws -> Bool {
        guard values.isSubset(of:HermesProtocol.interests), HermesProtocol.validRequestID(requestID) else { return false }
        return try await activeMutation(.interests,requestID:requestID,required:required) { before in
            guard values.isDisjoint(with:["sports","fishing","music"]) || before.searchDomainLearning else { throw Failure.denied }
            return ["interests":values.sorted()]
        }
    }
    public func rememberConfirmedInterest(_ interest: String, snapshot: HermesConsentSnapshot, requestID: String = UUID().uuidString) async throws -> Bool {
        guard isCurrent(snapshot), HermesProtocol.interests.contains(interest), let record else { return false }
        return try await setConfirmedInterests(Set(record.confirmedInterests).union([interest]),requestID:requestID,required:snapshot)
    }
    public func recordFeature(_ feature: String, snapshot: HermesConsentSnapshot, requestID: String = UUID().uuidString, searchDomain: String? = nil) async throws -> Bool {
        guard HermesProtocol.features.subtracting(HermesProtocol.searchDomains).contains(feature), HermesProtocol.validRequestID(requestID),
              searchDomain == nil || (feature == "public_search" && HermesProtocol.searchDomains.contains(searchDomain!)) else { return false }
        return try await activeMutation(.events,requestID:requestID,required:snapshot,consentOnly:true) { before in
            var fields: [String: Any] = ["feature":feature]
            if let searchDomain, before.searchDomainLearning { fields["search_domain"] = searchDomain }; return fields
        }
    }
    private func activeMutation(_ endpoint: HermesHTTPRequest.Endpoint, requestID: String, required: HermesConsentSnapshot?, consentOnly: Bool = false,
                                fields: @escaping (HermesLocalRecord) throws -> [String: Any]) async throws -> Bool {
        try await perform(failure:"개인화 변경을 저장하지 못했어요.") {
            guard self.snapshot() != nil, let before = self.record,
                  required.map({ consentOnly ? self.isConsentSessionCurrent($0) : self.isCurrent($0) }) ?? true else { return false }
            var body = try fields(before); body["request_id"] = requestID; body["context"] = before.context.json
            let profile = try HermesProtocol.parseProfile(await self.request(endpoint,token:before.token,fields:body),nowMS:self.now())
            try self.accept(before,profile); return self.snapshot() != nil
        }
    }
    public func execute(_ action: String, snapshot: HermesConsentSnapshot, requestID: String = UUID().uuidString) async throws -> String {
        guard ["read_profile","prepare_sources"].contains(action), HermesProtocol.validRequestID(requestID), isCurrent(snapshot) else { return Self.failure }
        var result = Self.failure
        _ = try await perform(failure:"개인화 자료를 확인하지 못했어요.") {
            guard self.isCurrent(snapshot), let before = self.record else { return false }
            let body: [String: Any] = ["action":action,"request_id":requestID,"context":before.context.json,"runtime":HermesProtocol.runtime]
            let raw: Data
            do { raw = try await self.request(.tools,token:before.token,fields:body) }
            catch let error as HTTPFailure where ![401,403,409].contains(error.status) {
                self.message = "개인화 자료를 확인하지 못했어요."; self.publish(); return false
            }
            catch let error as HermesTransportFailure where error == .transport || error == .timeout {
                self.message = "개인화 자료를 확인하지 못했어요."; self.publish(); return false
            }
            let receipt = try HermesProtocol.parseTool(raw,action:action,nowMS:self.now(),expectedWorkID:requestID)
            try self.accept(before,receipt.profile)
            guard self.isConsentSessionCurrent(snapshot) else { throw Failure.stale }
            self.runtimeMode = receipt.runtime?.mode; self.publish()
            result = try HermesProtocol.modelSafeProfile(receipt.profile,action:action,status:receipt.status,executed:receipt.executed,runtime:receipt.runtime); return true
        }
        return result
    }
    private static let failure = "{\"ok\":false,\"error\":\"personalization_unavailable\"}"

    private func completePending() async throws -> Bool {
        guard var before = record, let pending = before.pending else { return true }
        let endpoint: HermesHTTPRequest.Endpoint = pending == "delete" ? .delete : .consent
        func body(_ value: HermesLocalRecord) throws -> [String: Any] {
            guard let id = value.pendingRequestID else { throw Failure.stale }
            var fields: [String: Any] = ["request_id":id,"context":value.context.json]
            if pending == "off" { fields["enabled"] = false }; return fields
        }
        let raw: Data
        do { raw = try await request(endpoint,token:before.token,fields:body(before)) }
        catch let error as HTTPFailure where error.status == 409 {
            let status = try HermesProtocol.parseProfile(await request(.status,token:before.token,fields:[:]),nowMS:now())
            guard matches(before,status), record?.generation == before.generation, record?.pending == pending else { throw Failure.stale }
            before.context = status.context; before.expiresAtMS = status.expiresAtMS; before.pendingRequestID = UUID().uuidString
            try save(before) // Remains disabled and pending; status never renews consent.
            raw = try await request(endpoint,token:before.token,fields:body(before))
        }
        guard record?.generation == before.generation, record?.pending == pending else { throw Failure.stale }
        if pending == "delete" {
            guard let receipt = try? JSONSerialization.jsonObject(with:raw) as? [String: Any],
                  SearchJSON.boolean(receipt["ok"]) == true, receipt["status"] as? String == "deleted", SearchJSON.boolean(receipt["deleted"]) == true else { throw Failure.stale }
            try store.removeRecord(); record = nil; sources = []; gate.invalidate(); runtimeMode = nil; message = nil; publish(); return true
        }
        let profile = try HermesProtocol.parseProfile(raw,nowMS:now())
        guard !profile.enabled else { throw Failure.stale }; try accept(before,profile,clearPending:true); return true
    }
    private func matches(_ before: HermesLocalRecord, _ profile: HermesServerProfile) -> Bool {
        profile.installationID == before.installationID && profile.context.authEpoch >= before.context.authEpoch &&
        profile.context.consentRevision >= before.context.consentRevision && profile.context.dataEpoch >= before.context.dataEpoch
    }
    private func accept(_ before: HermesLocalRecord, _ profile: HermesServerProfile, verified: Bool = false, clearPending: Bool = false, learnSearchDomains: Bool = false) throws {
        guard var next = record, next.generation == before.generation, next.token == before.token,
              matches(before,profile), clearPending || next.pending == nil else { throw Failure.stale }
        next.expiresAtMS = profile.expiresAtMS; next.context = profile.context; next.enabled = !clearPending && profile.enabled
        if clearPending { next.pending = nil; next.pendingRequestID = nil }
        next.featureCounts = clearPending ? [:] : profile.featureCounts; next.confirmedInterests = clearPending ? [] : profile.confirmedInterests
        if learnSearchDomains { next.searchDomainLearning = true }
        try save(next); sources = clearPending ? [] : profile.preparedSources
        if !next.enabled { gate.invalidate(); runtimeMode = nil }
        else if verified { gate.confirm() }; publish()
    }
    private func save(_ next: HermesLocalRecord) throws { try store.writeRecord(JSONEncoder().encode(next)); record = next; message = nil; publish() }
    private func request(_ endpoint: HermesHTTPRequest.Endpoint, token: String?, fields: [String: Any]) async throws -> Data {
        try Task.checkCancellation()
        let response = try await transport.post(.init(endpoint,token:token,fields:fields))
        try Task.checkCancellation()
        guard response.status == 200 else { throw HTTPFailure(status:response.status) }
        guard response.body.count <= HermesProtocol.maximumResponseBytes else { throw HermesProtocolFailure.invalidResponse }; return response.body
    }
    private func perform(failure: String, action: @escaping @MainActor () async throws -> Bool) async throws -> Bool {
        try Task.checkCancellation(); guard owner == nil else { return false }
        let id = UUID(); owner = id; let task = Task { try await action() }; cancelOwner = { task.cancel() }; publish()
        defer {
            if owner == id { owner = nil; cancelOwner = nil; let waiters = retired; retired = []; publish(); waiters.forEach { $0.resume() } }
        }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch is CancellationError { throw CancellationError() }
        catch { gate.invalidate(); runtimeMode = nil; message = failure; publish(); return false }
    }
    private func publish() { onChange?(); Array(observers.values).forEach { $0() } }
}
