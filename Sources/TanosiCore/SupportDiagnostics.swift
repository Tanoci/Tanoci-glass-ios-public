import Foundation

public enum DiagnosticArea: String, Codable, Sendable { case app = "APP", conversation = "CONVERSATION", search = "SEARCH", tool = "TOOL", translation = "TRANSLATION", audio = "AUDIO" }
public struct SupportEvent: Codable, Equatable, Sendable {
    public let at: Int64, area: DiagnosticArea, values: [String:Int64]
    public init(at: Int64, area: DiagnosticArea, values: [String:Int64]) { self.at = at; self.area = area; self.values = BugReportPolicy.clean(values) }
}

/// Android's exact metadata allowlist. Raw logs, messages, URLs, names and
/// identifiers are discarded at entry, before any memory or disk retention.
public enum BugReportPolicy {
    public static let windowMS: Int64 = 600_000, retentionMS: Int64 = 604_800_000
    public static let maximumEvents = 1_024, maximumEventBytes = 262_144, maximumReportBytes = 524_288
    public static let numericKeys: Set<String> = ["turn","elapsedMs","firstAudioMs","generationMs","totalMs","afterSpeechMs","toolCalls","sources","count","providerStatus","sinceStartMs","waitMs","bytes","queue","code","event","first","second","third","fourth","recoveryAttempt","attempt","bufferedMs","routedType","preferredType"]
    public static let booleanKeys: Set<String> = ["ok","executed","cache","nativeRequested","sessionReady","microphoneVerified","firstPcm","inputMissing","playing","recovering","verified","retryExhausted","receiptRejected","unexpectedScript","foreignReplyRejected","enabled","partnerInputContinuous","resumed","terminal","cancelSent","retry","noticePlaybackFailed","sessionContinues","backgroundReady","recovered","released","audio","echo","foreground","locationSession","backgroundGranted","sessionConsentReady","verificationRequired","runtimeReceiptVerified","consentCurrent","featureRecorded","referenceFiller","audioBlocked","actionExecuted","responseLinked","sourceLinked","sourceSeen","final"]
    public static let markers = ["sessionStop","playbackRecovery","completed","searchGuard","languageGuard","ready","firstAudio","lane_failure","source","input","wearerTranslation","speech_start","source_final","admission_drop","audio_received","admission_release","admission_wait","output_begin","output_drained","output_failure","admission_recovered","admission_retired"]
    public static let reasons = ["restart","user","disposed","event_queue_full","input_timeout","response_timeout","playback_failed","missing_response","source_identity_unresolved","source_language_mismatch","self_echo","session_finished","live_credentials_missing","permission_denied","phone_input_stalled","unknown","source_identity_timeout","pending_limit","buffer_limit","final_source_uncertain","metadata_expired","provider_cancelled","empty_response","wrong_source_lane","late_source_rejected","source_policy_changed","unresolved_at_finish","source_identity_recovered","source_identity_retired","source_audio_capacity","source_language_uncertain"]
    public static let tools = ["public_search","current_weather","location_state","inspect_view","phone_action","navigation_state","start_navigation","stop_navigation","memory_lookup","device_action"]
    private static let providerRanges: [String:ClosedRange<Int64>] = ["pplDiagnosticCode":0...10,"pplStageCode":0...4,"brokerHttpStatus":0...599,"providerHttpStatus":0...599]
    private static let tokens = try! NSRegularExpression(pattern:#"(?:^|\s)([A-Za-z]+)=([^\s]+)(?=\s|$)"#)
    public static func prefix(_ value: String, utf16: Int) -> String { String(decoding:value.utf16.prefix(max(0,utf16)),as:UTF16.self) }
    public static func telemetry(_ original: String) -> [String:Int64] {
        let line = prefix(original,utf16:4_096), ns = line as NSString
        var result: [String:Int64] = [:]
        for match in tokens.matches(in:line,range:NSRange(location:0,length:ns.length)) {
            let key = ns.substring(with:match.range(at:1)), value = ns.substring(with:match.range(at:2))
            if providerRanges[key] != nil || numericKeys.contains(key) { if let number = Int64(value) { result[key] = number } }
            else if booleanKeys.contains(key), value == "true" || value == "false" { result[key] = value == "true" ? 1 : 0 }
            else if key == "lane", ["wearer","partner"].contains(value) { result["laneCode"] = value == "wearer" ? 1 : 2 }
            else if key == "tool", let index = tools.firstIndex(of:value) { result["toolCode"] = Int64(index+1) }
            else if ["route","input","outputSelected"].contains(key), ["phone","glasses"].contains(value.lowercased()) { result[key+"Code"] = value.lowercased() == "phone" ? 1 : 2 }
            else if ["reason","error"].contains(key), let index = reasons.firstIndex(of:value) { result["reasonCode"] = Int64(index+1) }
        }
        let words = Set(line.split(whereSeparator:{$0.isWhitespace}).map(String.init))
        if let index = markers.lastIndex(where:{words.contains($0)}) { result["markerCode"] = Int64(index+1) }
        return clean(result)
    }
    public static func clean(_ values: [String:Int64]) -> [String:Int64] {
        var result: [String:Int64] = [:]
        for (key,value) in values {
            if let range = providerRanges[key] {
                if range.contains(value), !key.hasSuffix("HttpStatus") || value == 0 || value >= 100 { result[key] = value }
            } else if numericKeys.contains(key) { result[key] = min(10_000_000,max(-1,value)) }
            else if booleanKeys.contains(key), value == 0 || value == 1 { result[key] = value }
            else {
                let maximum: Int
                switch key {
                case "laneCode","routeCode","inputCode","outputSelectedCode": maximum = 2
                case "toolCode": maximum = tools.count
                case "markerCode": maximum = markers.count
                case "reasonCode": maximum = reasons.count
                default: continue
                }
                if value >= 1, value <= maximum { result[key] = value }
            }
        }
        return result
    }
    public static func recent(_ at: Int64, now: Int64) -> Bool { now >= 0 && at >= max(0,now-windowMS) && at <= now }
    public static func encode(_ events: [SupportEvent]) throws -> Data {
        var values = Array(events.suffix(maximumEvents)).map { SupportEvent(at:$0.at,area:$0.area,values:$0.values) }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var bytes = try encoder.encode(values)
        while bytes.count > maximumEventBytes, !values.isEmpty {
            values.removeFirst(min(64,values.count)); bytes = try encoder.encode(values)
        }
        return bytes
    }
    public static func decode(_ bytes: Data, now: Int64) -> [SupportEvent] {
        guard bytes.count <= maximumEventBytes, let events = try? JSONDecoder().decode([SupportEvent].self,from:bytes) else { return [] }
        return events.suffix(maximumEvents).filter {recent($0.at,now:now)}.map {SupportEvent(at:$0.at,area:$0.area,values:$0.values)}.filter {!$0.values.isEmpty}
    }
}

/// Synchronous, bounded metadata only; never performs file I/O on audio paths.
public final class SupportRing: @unchecked Sendable {
    public static let shared = SupportRing()
    private let lock = NSLock(), now: @Sendable () -> Int64
    private var events: [SupportEvent] = [], revision: UInt64 = 0
    public init(now: @escaping @Sendable () -> Int64 = {Int64(Date().timeIntervalSince1970*1_000)}) { self.now = now }
    public func record(_ area: DiagnosticArea, _ line: String) {
        let values = BugReportPolicy.telemetry(line); guard !values.isEmpty else { return }
        lock.lock(); defer {lock.unlock()}; let at = now()
        events.append(.init(at:at,area:area,values:values)); trim(at); revision &+= 1
    }
    public func restore(_ bytes: Data) {
        lock.lock(); defer {lock.unlock()}; let at = now()
        events = (BugReportPolicy.decode(bytes,now:at)+events).sorted {$0.at < $1.at}; trim(at); revision &+= 1
    }
    public func snapshot() -> (events:[SupportEvent], revision:UInt64) {
        lock.lock(); defer {lock.unlock()}; trim(now()); return (events,revision)
    }
    private func trim(_ at: Int64) {
        let count = events.count
        events.removeAll {!BugReportPolicy.recent($0.at,now:at)}
        if events.count > BugReportPolicy.maximumEvents {events.removeFirst(events.count-BugReportPolicy.maximumEvents)}
        if events.count != count {revision &+= 1}
    }
}

public struct SupportEnvironment: Sendable {
    public enum Permission: String, Sendable { case granted, denied, restricted, notDetermined, unknown }
    public enum DeviceFamily: String, Sendable { case phone, tablet, other }
    public let appVersion: String, build: String, osVersion: String, deviceFamily: DeviceFamily
    public let glassesConnected: Bool?, microphone: Permission, camera: Permission, location: Permission, bluetooth: Permission
    public init(appVersion:String,build:String,osVersion:String,deviceFamily:DeviceFamily,glassesConnected:Bool?,microphone:Permission = .unknown,camera:Permission = .unknown,location:Permission = .unknown,bluetooth:Permission = .unknown) {
        self.appVersion=appVersion;self.build=build;self.osVersion=osVersion;self.deviceFamily=deviceFamily;self.glassesConnected=glassesConnected
        self.microphone=microphone;self.camera=camera;self.location=location;self.bluetooth=bluetooth
    }
    fileprivate var json: [String:Any] {
        func version(_ value:String)->String { value.range(of:#"^[0-9]+(?:\.[0-9]+){0,3}$"#,options:.regularExpression) != nil && value.utf8.count <= 40 ? value : "unknown" }
        return ["platform":"iOS","appVersion":version(appVersion),"build":version(build),"osVersion":version(osVersion),"deviceFamily":deviceFamily.rawValue,
                "glassesConnected":glassesConnected.map{$0 as Any} ?? NSNull(),"microphone":microphone.rawValue,"camera":camera.rawValue,"location":location.rawValue,"bluetooth":bluetooth.rawValue]
    }
}
public struct BugReportSnapshot: Sendable {
    public let id: UUID, capturedAt: Int64, events: [SupportEvent], environment: SupportEnvironment
    public init(id:UUID = UUID(),capturedAt:Int64,events:[SupportEvent],environment:SupportEnvironment) {
        self.id=id;self.capturedAt=capturedAt;self.events=Array(events.filter{BugReportPolicy.recent($0.at,now:capturedAt)}.suffix(BugReportPolicy.maximumEvents));self.environment=environment
    }
    public func render(description:String) throws -> Data {
        let values:[String:Any] = ["schema":1,"reportId":id.uuidString.lowercased(),"capturedAt":capturedAt,
            "description":BugReportPolicy.prefix(description,utf16:1_000),"environment":environment.json,
            "events":try JSONSerialization.jsonObject(with:BugReportPolicy.encode(events)),"previousCrash":NSNull(),
            "privacy":"No raw logs, speech, transcripts, photos, credentials, contacts, location coordinates or device IDs collected. Description is user supplied.",
            "coverage":"Recent bounded iOS app diagnostics only. Native crashes, OS termination and previous crash details are not captured. Last disk checkpoint may precede termination. No live network or hardware probe is performed.",
            "dictionary":["markerCodes":BugReportPolicy.markers,"toolCodes":BugReportPolicy.tools,"reasonCodes":BugReportPolicy.reasons,
                "codeIndex":"Lists are one-based. laneCode:1 wearer/2 partner; routeCode/inputCode/outputSelectedCode:1 phone/2 glasses. iOS phase events: event=1 app start,2 scene,3 conversation,4 translation,5 glasses; code values follow the named phase list.",
                "conversationPhases":["idle","preparing","active","reconnecting","failed"],"translationPhases":["idle","choosingOutput","preparing","active","reconnecting","stopping","failed"],
                "perplexityDiagnostics":"pplDiagnosticCode:0 success/1 query/2 consent/3 region/4 profile/5 date/6 unconfigured/7 auth/8 rate/9 unavailable/10 unknown; pplStageCode:0 none/1 access/2 search/3 validation/4 consent. HTTP 0 unknown; broker HTTP is not provider execution or billing proof."]]
        let data = try JSONSerialization.data(withJSONObject:values,options:[.sortedKeys,.prettyPrinted])
        guard data.count <= BugReportPolicy.maximumReportBytes else {throw SupportFileFailure.tooLarge};return data
    }
}
