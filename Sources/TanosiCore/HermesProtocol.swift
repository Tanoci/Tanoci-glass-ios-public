import Foundation

public enum HermesProtocolFailure: Error, Sendable { case invalidResponse, invalidArguments }

public struct HermesRequestContext: Equatable, Codable, Sendable {
    public let authEpoch: Int64, consentRevision: Int64, dataEpoch: Int64
    public init(authEpoch: Int64, consentRevision: Int64, dataEpoch: Int64) {
        self.authEpoch = authEpoch; self.consentRevision = consentRevision; self.dataEpoch = dataEpoch
    }
    public var json: [String: Any] { ["auth_epoch":authEpoch,"consent_revision":consentRevision,"data_epoch":dataEpoch] }
}

public struct HermesPreparedSource: Equatable, Sendable {
    public let sector: String, title: String, url: String, text: String, checkedAt: String
    public let expiresAtMS: Int64, license: String, termsURL: String, attribution: String, licenseNotice: String?
    var json: [String: Any] {
        var value: [String: Any] = ["sector":sector,"title":title,"url":url,"text":text,"checked_at":checkedAt,
            "expires_at_ms":expiresAtMS,"license":license,"terms_url":termsURL,"attribution":attribution]
        if let licenseNotice { value["license_notice"] = licenseNotice }; return value
    }
}

/// Only the explicitly model-safe projection may enter a voice prompt. In
/// particular this private profile is NOT the anonymous corpus lease.
public struct HermesServerProfile: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let enabled: Bool, installationID: String, token: String?, expiresAtMS: Int64
    public let context: HermesRequestContext, featureCounts: [String: Int]
    public let confirmedInterests: [String], preparedSources: [HermesPreparedSource]
    public var description: String { "HermesServerProfile(<redacted>)" }
    public var debugDescription: String { description }
}

public struct HermesRuntimeReceipt: Equatable, Sendable {
    public let mode: String, nativeTools: [String], workID: String
    public static let commit = "f97608f178d1ffeca59860195ab7da295f7c8e5f"
    public var json: [String: Any] {
        ["mode":mode,"version":"0.21.5","commit":Self.commit,"decision_provider":"tanosi_external_typed",
         "planner_model_calls":0,"native_tools":nativeTools,"memory_store":"hermes.MemoryStore",
         "session_store":"hermes.SessionDB","work_id":workID,"result_verified":true]
    }
    static func parse(_ object: [String: Any], expectedWorkID: String?) throws -> Self {
        guard Set(object.keys) == Set(["mode","version","commit","decision_provider","planner_model_calls",
                                      "native_tools","memory_store","session_store","work_id","result_verified"]),
              let mode = object["mode"] as? String, ["original_agent_external_driver","original_tool_runtime"].contains(mode),
              object["version"] as? String == "0.21.5", object["commit"] as? String == commit,
              object["decision_provider"] as? String == "tanosi_external_typed",
              HermesProtocol.integer(object["planner_model_calls"]) == 0,
              object["memory_store"] as? String == "hermes.MemoryStore", object["session_store"] as? String == "hermes.SessionDB",
              SearchJSON.boolean(object["result_verified"]) == true,
              let tools = object["native_tools"] as? [String], (1...4).contains(tools.count), Set(tools).count == tools.count,
              tools.contains("memory"), Set(tools).isSubset(of:["memory","session_search"]),
              let id = object["work_id"] as? String, HermesProtocol.validRequestID(id),
              expectedWorkID == nil || expectedWorkID == id else { throw HermesProtocolFailure.invalidResponse }
        return .init(mode:mode,nativeTools:tools,workID:id)
    }
}

public struct HermesToolResult: Sendable {
    public let action: String, status: String, executed: Bool, profile: HermesServerProfile, runtime: HermesRuntimeReceipt?
}

/// Port of Android's fixed private-personalization wire contract. No transport,
/// enrollment or consent is triggered by constructing or parsing these values.
public enum HermesProtocol {
    public static let baseURL = CorpusSearchContract.baseURL + "/api/hermes"
    public static let maximumResponseBytes = 65_536, runtime = "qwen_external_v1"
    public static let searchDomains: Set<String> = ["sports_search","fishing_search","music_search","github_search"]
    public static let features: Set<String> = Set(["public_search","inspect_view","current_weather","current_location",
        "navigate_place","translation","camera","phone","timer","alarm"]).union(searchDomains)
    public static let interests: Set<String> = ["tech","arts","shopping","news","people","travel","finance","sports","fishing","music"]
    public static func validRequestID(_ value: String) -> Bool { SearchPattern.full(value,#"[A-Za-z0-9_-]{1,128}"#) }

    public static func parseProfile(_ data: Data, nowMS: Int64, enrollment: Bool = false) throws -> HermesServerProfile {
        try profile(object(data),nowMS:nowMS,enrollment:enrollment)
    }
    private static func profile(_ value: [String: Any], nowMS: Int64, enrollment: Bool) throws -> HermesServerProfile {
        var keys: Set<String> = ["ok","installation_id","expires_at_ms","enabled","auth_epoch","consent_revision",
            "data_epoch","feature_counts","confirmed_interests","prepared_sources"]
        if enrollment { keys.insert("token") }
        guard validClock(nowMS), Set(value.keys) == keys, SearchJSON.boolean(value["ok"]) == true,
              let enabled = SearchJSON.boolean(value["enabled"]), let expires = integer(value["expires_at_ms"]),
              expires > nowMS, expires <= nowMS + 91 * 86_400_000,
              let auth = integer(value["auth_epoch"]), auth >= 1, let consent = integer(value["consent_revision"]), consent >= 0,
              let epoch = integer(value["data_epoch"]), epoch >= 0, let rawCounts = value["feature_counts"] as? [String: Any],
              Set(rawCounts.keys).isSubset(of:features), let rawSources = value["prepared_sources"] as? [[String: Any]],
              rawSources.count <= ReviewedPublicSources.maxPreparedSources else { throw HermesProtocolFailure.invalidResponse }
        let installation = try text(value,"installation_id",64)
        guard UUID(uuidString:installation) != nil else { throw HermesProtocolFailure.invalidResponse }
        var counts: [String: Int] = [:]
        for (key,value) in rawCounts {
            guard let count = integer(value), (0...100_000).contains(count) else { throw HermesProtocolFailure.invalidResponse }
            counts[key] = Int(count)
        }
        let confirmed = try strings(value["confirmed_interests"],allowed:interests)
        let sources = try rawSources.map { try source($0,nowMS:nowMS) }
        guard Set(sources.map(\.url)).count == sources.count else { throw HermesProtocolFailure.invalidResponse }
        let token: String?
        if enrollment {
            let credential = try text(value,"token",128)
            guard SearchPattern.full(credential,#"hp2_[A-Za-z0-9_-]{43}"#) else { throw HermesProtocolFailure.invalidResponse }
            token = credential
        } else { token = nil }
        return .init(enabled:enabled,installationID:installation,token:token,expiresAtMS:expires,
            context:.init(authEpoch:auth,consentRevision:consent,dataEpoch:epoch),featureCounts:counts,
            confirmedInterests:confirmed,preparedSources:sources)
    }

    public static func parseTool(_ data: Data, action: String, nowMS: Int64, expectedWorkID: String? = nil) throws -> HermesToolResult {
        guard ["read_profile","prepare_sources"].contains(action), expectedWorkID.map(validRequestID) ?? true else { throw HermesProtocolFailure.invalidArguments }
        let value = try object(data)
        var allowed: Set<String> = ["ok","status","executed","action","profile","runtime"]
        if action == "prepare_sources" { allowed.formUnion(["coverage","semantic_verification","live_search","available_interests","unavailable_interests"]) }
        guard Set(value.keys).isSubset(of:allowed), SearchJSON.boolean(value["ok"]) == true,
              value["action"] as? String == action, let status = value["status"] as? String,
              let executed = SearchJSON.boolean(value["executed"]), validReceipt(action:action,status:status,executed:executed),
              let rawProfile = value["profile"] as? [String: Any] else { throw HermesProtocolFailure.invalidResponse }
        let parsed = try profile(rawProfile,nowMS:nowMS,enrollment:false)
        if action == "prepare_sources" {
            guard value["coverage"] as? String == "limited", SearchJSON.boolean(value["semantic_verification"]) == false,
                  SearchJSON.boolean(value["live_search"]) == false else { throw HermesProtocolFailure.invalidResponse }
            let available = try strings(value["available_interests"],allowed:Set(ReviewedPublicSources.sources.values.map(\.sector)))
            _ = try strings(value["unavailable_interests"],allowed:interests.subtracting(available))
        }
        let receipt: HermesRuntimeReceipt?
        if let raw = value["runtime"] {
            guard let raw = raw as? [String: Any] else { throw HermesProtocolFailure.invalidResponse }
            receipt = try .parse(raw,expectedWorkID:expectedWorkID)
        } else { receipt = nil }
        guard expectedWorkID == nil || receipt != nil else { throw HermesProtocolFailure.invalidResponse }
        return .init(action:action,status:status,executed:executed,profile:parsed,runtime:receipt)
    }

    public static func modelSafeProfile(_ value: HermesServerProfile, action: String, status: String = "completed",
                                        executed: Bool = true, runtime: HermesRuntimeReceipt? = nil) throws -> String {
        guard validReceipt(action:action,status:status,executed:executed) else { throw HermesProtocolFailure.invalidArguments }
        var safe: [String: Any] = ["ok":true,"status":status,"executed":executed,"action":action,"coverage":"limited",
            "semantic_verification":false,"live_search":false,"feature_counts":value.featureCounts,
            "confirmed_interests":value.confirmedInterests,"interest_signal_counts":value.featureCounts.filter { searchDomains.contains($0.key) }]
        if let runtime { safe["runtime"] = runtime.json }
        if action == "prepare_sources" { safe["prepared_sources"] = value.preparedSources.map(\.json) }
        return try OmniProtocol.json(safe)
    }
    public static func localContext(_ value: HermesServerProfile?) -> String {
        guard let value, value.enabled else { return "" }
        let counts = value.featureCounts.keys.sorted().map { "\($0):\(value.featureCounts[$0]!)" }.joined(separator:",")
        return SearchJSON.prefix("동의한 구조화 기능·검색분야 빈도={\(counts)}; 명시 확인 관심={\(value.confirmedInterests.sorted().joined(separator:","))}. 검색 빈도는 관심 후보이며 확정된 취미·보유·성향·실시간 사실로 추론 금지.",500)
    }
    public static func validateSource(_ value: HermesPreparedSource, nowMS: Int64) -> Bool {
        validClock(nowMS) && (try? source(value.json,nowMS:nowMS)) == value
    }
    private static func source(_ value: [String: Any], nowMS: Int64) throws -> HermesPreparedSource {
        guard Set(value.keys).isSubset(of:["sector","title","url","text","checked_at","expires_at_ms","license","terms_url","attribution","license_notice"]) else { throw HermesProtocolFailure.invalidResponse }
        let sector = try text(value,"sector",20), url = try text(value,"url",1_024)
        guard let reviewed = ReviewedPublicSources.source(url), reviewed.sector == sector else { throw HermesProtocolFailure.invalidResponse }
        let checkedAt = try text(value,"checked_at",40)
        guard let checked = milliseconds(checkedAt), let expires = integer(value["expires_at_ms"]),
              checked >= 0, checked <= nowMS + 300_000, expires > nowMS, expires > checked,
              expires - checked <= reviewed.ttlMS else { throw HermesProtocolFailure.invalidResponse }
        let license = try text(value,"license",40), terms = try text(value,"terms_url",1_024)
        guard license == reviewed.license, terms == reviewed.termsURL else { throw HermesProtocolFailure.invalidResponse }
        let notice = try value["license_notice"].map { _ in try text(value,"license_notice",4_096) }
        guard license != "MIT" || notice.map(normalize) == normalize(CorpusSearchContract.nodeMITNotice) else { throw HermesProtocolFailure.invalidResponse }
        return .init(sector:sector,title:try text(value,"title",300),url:url,text:try text(value,"text",1_200),checkedAt:checkedAt,
            expiresAtMS:expires,license:license,termsURL:terms,attribution:try text(value,"attribution",500),licenseNotice:notice)
    }
    private static func validReceipt(action: String, status: String, executed: Bool) -> Bool {
        ["read_profile","prepare_sources"].contains(action) && ((status == "completed" && executed) || (action == "prepare_sources" && status == "requested" && !executed))
    }
    private static func object(_ data: Data) throws -> [String: Any] {
        guard data.count <= maximumResponseBytes, let value = try? JSONSerialization.jsonObject(with:data) as? [String: Any] else { throw HermesProtocolFailure.invalidResponse }
        return value
    }
    static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, ["s","i","l","q","S","I","L","Q"].contains(String(cString:number.objCType)) else { return nil }
        return SearchJSON.integer(value)
    }
    private static func text(_ value: [String: Any], _ key: String, _ max: Int) throws -> String {
        guard let text = value[key] as? String, !text.isEmpty, text.utf16.count <= max,
              text == text.trimmingCharacters(in:.whitespacesAndNewlines),
              !text.unicodeScalars.contains(where: { ($0.value < 32 || (127...159).contains($0.value)) && ![9,10].contains($0.value) }) else { throw HermesProtocolFailure.invalidResponse }
        return text
    }
    private static func strings(_ raw: Any?, allowed: Set<String>) throws -> [String] {
        guard let values = raw as? [String], values.count <= interests.count, Set(values).count == values.count,
              Set(values).isSubset(of:allowed) else { throw HermesProtocolFailure.invalidResponse }; return values
    }
    private static func normalize(_ value: String) -> String { SearchPattern.replace(value.trimmingCharacters(in:.whitespacesAndNewlines),#"\s+"#," ") }
    private static func validClock(_ value: Int64) -> Bool { value >= 0 && value <= Int64.max - 91 * 86_400_000 }
    private static func milliseconds(_ value: String) -> Int64? {
        let formatter = ISO8601DateFormatter(); var date = formatter.date(from:value)
        if date == nil { formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]; date = formatter.date(from:value) }
        guard let date else { return nil }; let raw = date.timeIntervalSince1970 * 1_000
        guard raw.isFinite, raw >= 0, raw < Double(Int64.max - 91 * 86_400_000) else { return nil }; return Int64(raw.rounded(.towardZero))
    }
}

public struct HermesConsentSnapshot: Equatable, Sendable {
    public let context: HermesRequestContext, generation: UUID
    public init(context: HermesRequestContext, generation: UUID) { self.context = context; self.generation = generation }
    /// A profile update may advance dataEpoch while the same voice consent lasts.
    public func sameConsentLease(as other: Self) -> Bool {
        context.authEpoch == other.context.authEpoch && context.consentRevision == other.context.consentRevision && generation == other.generation
    }
}

public struct HermesVerificationGate: Sendable {
    public private(set) var isVerified = false
    public init() {}
    public mutating func confirm() { isVerified = true }
    public mutating func invalidate() { isVerified = false }
    public func active(enabled: Bool, pending: String?, expiresAtMS: Int64, nowMS: Int64) -> Bool {
        isVerified && enabled && pending == nil && nowMS >= 0 && expiresAtMS > nowMS
    }
}
