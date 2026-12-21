import Foundation
import ImageIO
import Security
import Combine
import Contacts
import CoreLocation
import EventKit
import UIKit
import UserNotifications
import FirebaseAuth
import TanosiCore

/// One result sent back to the TANOCI MCP server for a Claude tool call.
struct ClaudeToolResult {
    var ok: Bool
    var status: String
    var message: String
    var result: Any? = nil
    var image: (jpeg: Data, width: Int, height: Int)? = nil

    static func completed(_ message: String, result: Any? = nil) -> Self { .init(ok: true, status: "completed", message: message, result: result) }
    static func failed(_ status: String, _ message: String) -> Self { .init(ok: false, status: status, message: message) }
}

/// A tool written for Claude (not shared with the TANOCI AI realtime session).
@MainActor protocol ClaudeNativeTool: AnyObject {
    var name: String { get }
    var title: String { get }
    var description: String { get }
    var inputSchema: [String: Any] { get }
    var readOnly: Bool { get }
    var destructive: Bool { get }
    var timeoutSeconds: Int { get }
    func run(_ arguments: [String: Any], request: String) async -> ClaudeToolResult
}

/// One signed-in account's Claude tools. The main content builds it once per account and the bridge installs it,
/// so tools that hold one account's model and repositories never answer another account's requests.
@MainActor final class ClaudeToolRegistry: ObservableObject {
    fileprivate enum Entry { case executor(any ConversationToolExecuting), native(any ClaudeNativeTool) }
    fileprivate private(set) var entries: [Entry] = []
    /// The account these tools were built for. Some tools read "the signed-in account" when they run (music folder,
    /// records, settings), so a command only runs while this is still the signed-in account.
    let accountID = Auth.auth().currentUser?.uid
    var glassesConnected: @MainActor () -> Bool = { false }
    func add(_ executor: any ConversationToolExecuting) { entries.append(.executor(executor)) }
    func add(_ tool: any ClaudeNativeTool) { entries.append(.native(tool)) }
}

/// Runs Claude tool calls with the app's own tool executors, so Claude and TANOCI AI share one implementation.
@MainActor final class ClaudeToolHost {
    private var executors: [String: any ConversationToolExecuting] = [:]
    private var executorOrder: [(name: String, description: String, parameters: [String: Any], readOnly: Bool)] = []
    private var native: [String: any ClaudeNativeTool] = [:]
    private var nativeOrder: [String] = []

    /// Tools that only make sense inside the TANOCI AI realtime conversation.
    private static let conversationOnly: Set<String> = ["clarify_device_request", "open_feature", "public_search", "navigate_place",
        "current_weather", "inspect_view", "read_personalization", "remember_interest", "prepare_personalized_sources",
        // Claude and ChatGPT get `time_machine` and `conversation_mode` instead (#337).
        "voice_command"]
    private static let readOnlyTools: Set<String> = ["navigation_state", "device_location_state", "read_memory", "search_gmail",
        "read_gmail_message", "current_location", "read_today_schedule", "read_recent_notes", "find_contacts"]

    func register(_ executor: any ConversationToolExecuting) {
        for declaration in executor.configuration.functionDeclarations where !Self.conversationOnly.contains(declaration.name) {
            guard executors[declaration.name] == nil, native[declaration.name] == nil else { continue }
            executors[declaration.name] = executor
            executorOrder.append((declaration.name, declaration.description, declaration.parameters, Self.readOnlyTools.contains(declaration.name)))
        }
    }

    /// A tool written for Claude replaces a shared tool of the same name.
    func register(_ tool: any ClaudeNativeTool) {
        guard native[tool.name] == nil else { return }
        if executors.removeValue(forKey: tool.name) != nil { executorOrder.removeAll { $0.name == tool.name } }
        native[tool.name] = tool
        nativeOrder.append(tool.name)
    }

    var catalog: [[String: Any]] {
        func annotations(readOnly: Bool, destructive: Bool) -> [String: Any] {
            ["readOnlyHint": readOnly, "destructiveHint": destructive, "openWorldHint": false]
        }
        let nativeTools = nativeOrder.compactMap { native[$0] }.map { tool -> [String: Any] in
            ["name": tool.name, "title": tool.title, "description": tool.description, "inputSchema": tool.inputSchema,
             "timeoutSeconds": tool.timeoutSeconds, "annotations": annotations(readOnly: tool.readOnly, destructive: tool.destructive)]
        }
        let shared = executorOrder.map { entry -> [String: Any] in
            ["name": entry.name, "description": entry.description + " (Runs on the user's phone.)",
             "inputSchema": entry.parameters, "timeoutSeconds": 60, "annotations": annotations(readOnly: entry.readOnly, destructive: false)]
        }
        return nativeTools + shared
    }

    func run(tool name: String, arguments: [String: Any], request: String) async -> ClaudeToolResult {
        if let tool = native[name] { return await tool.run(arguments, request: request) }
        guard let executor = executors[name] else { return .failed("unknown_tool", "이 앱 버전에서 지원하지 않는 기능이에요.") }
        guard let data = try? JSONSerialization.data(withJSONObject: arguments), let text = String(data: data, encoding: .utf8) else {
            return .failed("invalid_request", "요청 값을 확인해 주세요.")
        }
        let id = UUID().uuidString
        let call = OmniToolCall(responseID: "claude-" + id, callID: "claude-call-" + id, name: name, arguments: text)
        do {
            let outputs = try await executor.execute(calls: [call], input: OmniToolInput(itemID: "claude-" + id, transcript: request))
            guard let output = outputs.first(where: { $0.callID == call.callID }),
                  let object = try JSONSerialization.jsonObject(with: Data(output.json.utf8)) as? [String: Any] else {
                return .failed("failed", "휴대폰에서 결과를 받지 못했어요.")
            }
            let status = object["status"] as? String ?? "completed"
            return .init(ok: object["ok"] as? Bool ?? (status == "completed"), status: status,
                         message: object["message"] as? String ?? "", result: object["result"])
        } catch is CancellationError {
            return .failed("cancelled", "요청이 취소됐어요.")
        } catch {
            return .failed("failed", "휴대폰에서 실행하지 못했어요.")
        }
    }

    /// Size of a JPEG, needed for the MCP image result.
    nonisolated static func jpegSize(_ data: Data) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        return (width, height)
    }
}

/// The AI apps that can use TANOCI through the TANOCI MCP connector (#334, Gemini #438). One phone registration and one
/// poll loop serve them all; each service has its own link and its own requests switch, and every command says which one sent it.
enum AIConnectorService: String, CaseIterable {
    case claude, chatgpt, gemini

    var name: String {
        switch self {
        case .claude: return "Claude"
        case .chatgpt: return "ChatGPT"
        case .gemini: return "Gemini"
        }
    }
    /// The model does not see a tool's image (checked for ChatGPT), so a glasses photo also goes back as a description.
    /// Gemini gets it too until it is confirmed that Gemini looks at tool images (#438).
    var needsPhotoText: Bool { self != .claude }
    fileprivate var acceptingKey: String {
        // Claude keeps the key it had before ChatGPT was added, so its switch keeps the user's choice.
        "tanoci.\(rawValue).accepting-requests.v1"
    }
    fileprivate var linkedBeforeKey: String { "tanoci.\(rawValue).linked-before.v1" }
}

/// Connects this phone to the TANOCI MCP server so the user's Claude, ChatGPT or Gemini can run TANOCI features.
/// Commands are received by long-polling while the app is running (same model as Tanoci/tanoci-mcp BridgeClient).
@MainActor final class ClaudeBridgeClient: ObservableObject {
    static let shared = ClaudeBridgeClient()

    enum Phase: Equatable { case idle, registering, ready, failed(String) }
    @Published private(set) var phase: Phase = .idle
    /// Each service's link, as the server last reported it. A server that does not know a service sends nothing for it.
    @Published private var linkedState: [AIConnectorService: Bool] = [:]
    /// The services the server knows: it sends `<service>Linked` for each. A server older than Gemini (#438) refuses a
    /// poll that lists `gemini`, which would stop Claude's and ChatGPT's requests too, so a service goes into `services`
    /// only once the server has named it.
    private var serverServices: Set<AIConnectorService> = [.claude, .chatgpt]
    private func learnServices(_ reply: [String: Any]) {
        for service in AIConnectorService.allCases where reply["\(service.rawValue)Linked"] is Bool { serverServices.insert(service) }
    }
    /// The service whose request is running (or ran last). Notifications for requests that wait for TANOCI name it.
    private(set) var requestService: AIConnectorService = .claude
    /// When the last connector request started running (#442).
    private var requestStartedAt: Date?
    /// The AI app most likely holding the glasses' microphone for its voice chat: the service that asked TANOCI for
    /// something in the last 10 minutes (Claude, ChatGPT or Gemini), else "다른 앱". The time machine names it (#442).
    var voiceAppName: String {
        guard let at = requestStartedAt, Date().timeIntervalSince(at) < 600 else { return "다른 앱" }
        return requestService.name
    }
    /// `voiceAppName` with its subject particle: "ChatGPT가", "다른 앱이".
    var voiceAppSubject: String { voiceAppName == "다른 앱" ? "다른 앱이" : "\(voiceAppName)가" }
    @Published private(set) var pairingCode: String?
    @Published private(set) var pairingExpiresAt: Date?
    @Published private(set) var serverOnline = false
    @Published private(set) var lastActivity: String?
    /// A new pairing code is being requested.
    @Published private(set) var refreshingCode = false
    /// The last pairing-code request failed; the screen offers a retry.
    @Published private(set) var pairingFailed = false
    /// Each service's "요청 받기" switch, saved per account.
    @Published private var accepting: [AIConnectorService: Bool] = [:]
    /// True while any service's switch is on. The phone tools are available to the connector while it is.
    var acceptingRequests: Bool { AIConnectorService.allCases.contains { accepts($0) } }

    func linked(_ service: AIConnectorService) -> Bool { linkedState[service] == true }
    /// The service was connected at least once (on any phone): its connector (a ChatGPT plugin, a Claude custom connector)
    /// is already in the user's AI app, so reconnecting only needs a new code, not a new connector.
    /// Saved per account, and refreshed from the server with every pairing code.
    @Published private var linkedBefore: [AIConnectorService: Bool] = [:]
    func wasLinkedBefore(_ service: AIConnectorService) -> Bool { linked(service) || linkedBefore[service] == true }

    private static func savedLinkedBefore() -> [AIConnectorService: Bool] {
        Dictionary(uniqueKeysWithValues: AIConnectorService.allCases.map { service in
            (service, UserDefaults.standard.bool(forKey: PhoneUserProfileStore.shared.accountScopedKey(service.linkedBeforeKey)))
        })
    }
    /// Remembers that a service was connected. Only ever turns on: the connector stays in the AI app after an unlink.
    private func markLinkedBefore(_ service: AIConnectorService) {
        guard linkedBefore[service] != true else { return }
        linkedBefore[service] = true
        UserDefaults.standard.set(true, forKey: PhoneUserProfileStore.shared.accountScopedKey(service.linkedBeforeKey))
    }
    /// Reads `<service>LinkedBefore` (and the linked state) from a server reply.
    private func applyHistory(_ reply: [String: Any]) {
        for service in AIConnectorService.allCases
        where reply["\(service.rawValue)LinkedBefore"] as? Bool == true || reply["\(service.rawValue)Linked"] as? Bool == true {
            markLinkedBefore(service)
        }
    }
    func accepts(_ service: AIConnectorService) -> Bool { accepting[service] ?? true }
    func setAccepts(_ service: AIConnectorService, _ on: Bool) {
        guard accepts(service) != on else { return }
        accepting[service] = on
        UserDefaults.standard.set(on, forKey: PhoneUserProfileStore.shared.accountScopedKey(service.acceptingKey))
        restartLoop()
    }
    /// A linked service whose switch is on: its requests can arrive at any time.
    private var serving: Bool { AIConnectorService.allCases.contains { linked($0) && accepts($0) } }

    private(set) var host = ClaudeToolHost()
    private var installedTools: ClaudeToolRegistry?
    /// Confirmation controller for Claude's requests. Approved automatically (see `confirmationChanged`).
    let confirmationModel = DeviceConfirmationModel(available: { true })
    var confirmation: DeviceActionConfirmation { confirmationModel.controller }
    private var confirmationWatch: AnyCancellable?
    private let keepAlive = ClaudeKeepAlive()
    var glassesConnected: @MainActor () -> Bool = { false }
    /// While Claude or ChatGPT can send requests, the glasses stay connected when the app goes to the background.
    var holdsGlassesInBackground: Bool { serving && deviceToken != nil }

    private static let keychainService = "tanoci.claude.device-token"
    private var loop: Task<Void, Never>?
    private var sessionID = UUID().uuidString
    private var seenCommands: [String] = []
    /// Results the server has not confirmed yet, by command id. Only the send is retried; the tool never runs twice.
    private var unsentResults: [String: [String: Any]] = [:]
    /// The command being run. Owned outside the poll loop, so restarting the loop never starts a second command alongside it.
    private var runningCommand: Task<Void, Never>?
    private var pairingRequest = 0
    private var catalogUploaded = false
    /// #436: this phone's APNs token. The server pushes to it to wake a closed TANOCI when Claude or ChatGPT sends a request.
    private var pushToken: String?
    /// The device token and push token pair the server already has.
    private var uploadedPush: String?
    /// Requests run so far. A push wake ends early once a request it brought has run.
    private var handledCount = 0
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    private init() {
        accepting = Self.savedAccepting()
        linkedBefore = Self.savedLinkedBefore()
        keepAlive.onAuthorized = { [weak self] in self?.updateKeepAlive() }
        confirmationWatch = confirmationModel.$state.sink { [weak self] state in
            Task { @MainActor in self?.confirmationChanged(state) }
        }
    }

    // MARK: Confirmation

    /// Claude requests run right away: the user already approved the tool call in the Claude app,
    /// so the phone does not ask a second time.
    private func confirmationChanged(_ state: DeviceConfirmationState?) {
        guard let state, state.phase == .awaiting else { return }
        confirmation.confirm(id: state.id)
    }

    /// The phone's position for a Claude request. Works in the background while Claude requests are on.
    func currentPoint() async -> NavigationPoint? {
        guard let fix = await keepAlive.currentLocation() else { return nil }
        return try? NavigationPoint(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)
    }

    private func updateKeepAlive() {
        if serving && deviceToken != nil { keepAlive.start() } else { keepAlive.stop() }
    }

    /// TANOCI came to the foreground: (re)start the keep-alive while a connected service can send requests, now that
    /// iOS allows starting location and its background session.
    func appBecameActive() {
        updateKeepAlive()
        keepAlive.appBecameActive()
    }

    /// Location updates are running for Claude or ChatGPT requests, so a new location can be read in the background (#436).
    var keepsLocation: Bool { keepAlive.isRunning }

    /// True when location permission is off, so requests cannot reach TANOCI in the background.
    var backgroundBlocked: Bool { keepAlive.permissionDenied }

    /// Asks, in the foreground, for what background requests need: location (keeps TANOCI running) and alarms
    /// (timers and alarms from Claude or ChatGPT; iOS asks for it only while the app is on screen).
    /// iOS shows a permission request only while the app is on screen, so a request from Claude or ChatGPT that needs
    /// one fails in the background ("permission_denied"). The connection screen asks for these up front, once each:
    /// location (keeps TANOCI running), alarms (timers), calendar (schedule) and contacts (calls and messages).
    func preparePermissions() async {
        keepAlive.requestPermissionIfNeeded()
        let alarms = PhoneAlarmKitPort(foregroundOnly: false)
        if alarms.supported, alarms.authorization == .notDetermined { try? await alarms.requestAuthorization() }
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            _ = try? await EKEventStore().requestFullAccessToEvents()
        }
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        }
        // #436: when TANOCI is closed, a request arrives as a notification the user taps to go on.
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        objectWillChange.send()
    }

    /// Permissions the user turned off, which TANOCI cannot ask for again: the connection screen points to Settings.
    var deniedPermissions: [String] {
        var names: [String] = []
        if keepAlive.permissionDenied { names.append("위치") }
        let alarms = PhoneAlarmKitPort(foregroundOnly: false)
        if alarms.supported, alarms.authorization == .denied { names.append("알람") }
        let calendar = EKEventStore.authorizationStatus(for: .event)
        if calendar == .denied || calendar == .restricted || calendar == .writeOnly { names.append("캘린더") }
        let contacts = CNContactStore.authorizationStatus(for: .contacts)
        if contacts == .denied || contacts == .restricted { names.append("연락처") }
        return names
    }

    private static func savedAccepting() -> [AIConnectorService: Bool] {
        Dictionary(uniqueKeysWithValues: AIConnectorService.allCases.map { service in
            (service, UserDefaults.standard.object(forKey: PhoneUserProfileStore.shared.accountScopedKey(service.acceptingKey)) as? Bool ?? true)
        })
    }

    /// Reads `<service>Linked` from a server reply. A server without a service (Gemini before #438) sends nothing for it.
    /// When each service was last unlinked here. A reply to a request sent before that still says "linked" (a long
    /// poll in flight during the unlink): it must not bring the connection back on screen.
    private var unlinkedAt: [AIConnectorService: Date] = [:]

    /// `sentAt`: when the request this reply answers was sent.
    private func applyLinks(_ reply: [String: Any], sentAt: Date = .distantFuture) {
        learnServices(reply)
        for service in AIConnectorService.allCases {
            guard let linked = reply["\(service.rawValue)Linked"] as? Bool, linked != self.linked(service) else { continue }
            if linked, let unlinked = unlinkedAt[service], sentAt <= unlinked { continue }
            linkedState[service] = linked
            if linked { pairingCode = nil; lastActivity = "\(service.name)와 연결됐어요."; markLinkedBefore(service) }
        }
        updateKeepAlive()
    }

    /// The server origin from Info.plist `TanosiMCPBaseURL`. Empty until the server is deployed.
    static var baseURL: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "TanosiMCPBaseURL") as? String,
              let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https", url.host != nil else { return nil }
        return url
    }
    var connectorURL: String? { Self.baseURL.map { $0.appendingPathComponent("mcp").absoluteString } }
    var isConfigured: Bool { Self.baseURL != nil }

    // MARK: Lifecycle

    /// Uses this account's tools. Called when the signed-in content appears; a new account replaces the previous
    /// account's tools and per-account state before the bridge starts again.
    func install(_ registry: ClaudeToolRegistry) {
        guard registry !== installedTools else { resume(); return }
        loop?.cancel(); loop = nil
        installedTools = registry
        let next = ClaudeToolHost()
        for entry in registry.entries {
            switch entry {
            case .executor(let executor): next.register(executor)
            case .native(let tool): next.register(tool)
            }
        }
        host = next
        glassesConnected = registry.glassesConnected
        unsentResults = [:]; seenCommands = []; catalogUploaded = false; sessionID = UUID().uuidString; uploadedPush = nil
        pairingRequest += 1; refreshingCode = false; pairingFailed = false
        phase = .idle; linkedState = [:]; pairingCode = nil; pairingExpiresAt = nil; serverOnline = false; lastActivity = nil
        accepting = Self.savedAccepting()
        linkedBefore = Self.savedLinkedBefore()
        updateKeepAlive()
        resume()
    }

    /// Starts the bridge if this account has registered before. Safe to call repeatedly.
    /// Waits for this account's tools: a request taken before them would find no tool to run.
    func resume() {
        guard isConfigured, deviceToken != nil, installedTools != nil else { return }
        if phase == .idle { phase = .ready }
        restartLoop()
        Task { await uploadPushToken() }
    }

    // MARK: Push wake (#436)

    /// The APNs environment this build was signed for, named in its provisioning profile ("development" for builds from
    /// Xcode). App Store builds carry no profile and use production.
    private static let pushEnvironment: String = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .isoLatin1),
              let key = text.range(of: "<key>aps-environment</key>") else { return "production" }
        return text[key.upperBound...].prefix(80).contains("development") ? "sandbox" : "production"
    }()

    /// iOS gave this phone a push token (every launch). The server gets it with this account's device token.
    func setPushToken(_ data: Data) {
        let token = data.map { String(format: "%02x", $0) }.joined()
        guard token != pushToken else { return }
        pushToken = token
        Task { await uploadPushToken() }
    }

    private func uploadPushToken() async {
        guard let base = Self.baseURL, let token = deviceToken, let pushToken else { return }
        let key = token + pushToken
        guard uploadedPush != key else { return }
        uploadedPush = key
        do {
            _ = try await post(base, "/device/push-token", token: token, body: ["token": pushToken, "environment": Self.pushEnvironment])
        } catch {
            if uploadedPush == key { uploadedPush = nil }
        }
    }

    /// Signing out: this phone stops getting the account's request pushes. The connection itself is kept for signing back in.
    func forgetPushToken() {
        guard let base = Self.baseURL, let token = deviceToken, uploadedPush != nil else { return }
        uploadedPush = nil
        Task { _ = try? await post(base, "/device/push-token", token: token, body: ["token": NSNull()]) }
    }

    /// A push from the server woke TANOCI (in the background, or launched it) because Claude or ChatGPT sent a request
    /// while it was closed. Polls right away and gives the request up to about 25 s, the time iOS allows.
    func wakeForPush() async {
        resume()
        let start = handledCount
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(500))
            if handledCount > start && runningCommand == nil { break }
        }
    }

    /// Registers this phone with the signed-in Firebase account and shows a new 6-digit code.
    func connect() async {
        guard let base = Self.baseURL else { phase = .failed("연결 서버가 아직 준비되지 않았어요."); return }
        guard let user = Auth.auth().currentUser else { phase = .failed("TANOCI에 로그인한 뒤 다시 시도해 주세요."); return }
        let account = keychainAccount
        phase = .registering
        // Finish the command in progress and deliver its result with the current token first: re-registering
        // ends the old session, and the server would refuse a result sent after that.
        loop?.cancel(); loop = nil
        await runningCommand?.value
        if let previous = deviceToken { try? await sendUnsentResults(base: base, token: previous) }
        guard keychainAccount == account else { phase = .idle; return }
        do {
            let idToken = try await user.getIDToken()
            let reply = try await post(base, "/device/register", token: idToken, body: [:])
            guard let deviceToken = reply["deviceToken"] as? String, deviceToken.count >= 32 else { throw URLError(.badServerResponse) }
            // The account may have changed while waiting. Never store one account's token under another account.
            guard Auth.auth().currentUser?.uid == user.uid, keychainAccount == account else { phase = .idle; return }
            self.deviceToken = deviceToken
            uploadedPush = nil
            applyPairing(reply)
            learnServices(reply)
            linkedState = Dictionary(uniqueKeysWithValues: AIConnectorService.allCases.map { ($0, reply["\($0.rawValue)Linked"] as? Bool ?? false) })
            catalogUploaded = false
            sessionID = UUID().uuidString
            phase = .ready
            restartLoop()
            await uploadPushToken()
        } catch {
            phase = .failed("연결을 준비하지 못했어요. 인터넷 연결을 확인해 주세요.")
            restartLoop() // keep serving with the previous registration, if there is one
        }
    }

    /// Asks for a new pairing code. Overlapping requests collapse into one, and only the newest reply is shown,
    /// because the server keeps only the latest code for the account.
    func refreshPairingCode() async {
        guard let base = Self.baseURL, let token = deviceToken else { await connect(); return }
        guard !refreshingCode else { return }
        pairingRequest += 1
        let request = pairingRequest
        refreshingCode = true; pairingFailed = false
        defer { if request == pairingRequest { refreshingCode = false } }
        do {
            let reply = try await post(base, "/device/pairing-code", token: token, body: [:])
            guard request == pairingRequest else { return }
            applyPairing(reply)
        } catch {
            guard request == pairingRequest else { return }
            pairingFailed = true
        }
    }

    /// Revokes one service's access to this account; the other services stay connected.
    /// That service's connector stops working until the user enters a new code.
    func unlink(_ service: AIConnectorService) async {
        guard let base = Self.baseURL, let token = deviceToken else { return }
        let account = keychainAccount
        // From now on, replies to earlier requests cannot show this service as linked again.
        let wasLinked = linked(service)
        unlinkedAt[service] = Date()
        linkedState[service] = false
        updateKeepAlive()
        let sentAt = Date()
        do {
            let reply = try await post(base, "/device/unlink", token: token, body: ["service": service.rawValue])
            // The account changed while waiting: this reply is the previous account's, not this one's.
            guard keychainAccount == account else { return }
            // A request this service left waiting for TANOCI (interpretation, recording) must not run after the unlink.
            ClaudeForegroundLauncher.shared.cancel(service: service)
            linkedState[service] = false
            // Sent after both unlink marks above: a "linked" another service's earlier unlink left in this reply is ignored.
            applyLinks(reply, sentAt: sentAt)
            applyHistory(reply)
            markLinkedBefore(service)
            lastActivity = "\(service.name) 연결을 해제했어요."
        } catch {
            // The unlink most likely did not reach the server: show the connection as it was. While polling, the next
            // poll (sent after this) corrects it either way; with polling off this is the only correction.
            guard keychainAccount == account else { return }
            unlinkedAt[service] = nil
            if wasLinked { linkedState[service] = true }
            updateKeepAlive()
            lastActivity = "연결을 해제하지 못했어요. 인터넷 연결을 확인해 주세요."
        }
    }

    /// Clears this account's bridge state (on sign-out).
    func signOut() {
        loop?.cancel(); loop = nil
        forgetPushToken()
        deviceToken = nil
        keepAlive.stop()
        unsentResults = [:]
        pairingRequest += 1; refreshingCode = false; pairingFailed = false
        phase = .idle; linkedState = [:]; pairingCode = nil; pairingExpiresAt = nil; serverOnline = false
    }

    private func applyPairing(_ reply: [String: Any]) {
        applyHistory(reply)
        pairingCode = reply["pairingCode"] as? String
        // The server sends JavaScript ISO dates, which include milliseconds ("…:05.123Z").
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        pairingExpiresAt = (reply["pairingExpiresAt"] as? String).flatMap { precise.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
    }

    private func restartLoop() {
        loop?.cancel(); loop = nil
        guard acceptingRequests, isConfigured, deviceToken != nil else { serverOnline = false; updateKeepAlive(); return }
        loop = Task { [weak self] in await self?.run() }
        updateKeepAlive()
    }

    // MARK: Long-poll loop

    @MainActor private func run() async {
        var online = false
        while !Task.isCancelled {
            // A command started by an earlier loop must finish before this loop asks for another one.
            await runningCommand?.value
            guard !Task.isCancelled, let base = Self.baseURL, let token = deviceToken else { return }
            // install() can switch accounts while the poll waits. Keep the values that belong to this token.
            let account = installedTools?.accountID
            let host = self.host
            let session = sessionID
            do {
                try await sendUnsentResults(base: base, token: token)
                if !catalogUploaded {
                    _ = try await post(base, "/device/catalog", token: token, body: ["tools": host.catalog])
                    catalogUploaded = true
                }
                // `allowed`: any service is on (older servers read only this). `services`: the ones that are.
                let services = AIConnectorService.allCases.filter { accepts($0) && serverServices.contains($0) }.map(\.rawValue)
                let state: [String: Any] = ["sessionId": session, "allowed": acceptingRequests, "services": services, "glassesConnected": glassesConnected(),
                    "appActive": UIApplication.shared.applicationState == .active, "waitForCommand": online]
                let sentAt = Date()
                let reply = try await post(base, "/device/poll", token: token, body: state, timeout: 20)
                online = true; serverOnline = true
                applyLinks(reply, sentAt: sentAt)
                // A loop cancelled while polling (account switch, toggle) does not run what it received; the server hands it out again.
                if !Task.isCancelled, let command = reply["command"] as? [String: Any] {
                    await handle(command, base: base, token: token, account: account, host: host, session: session)
                }
                if reply["longPoll"] as? Bool == true { continue }
            } catch is CancellationError {
                return
            } catch let error as BridgeError where error == .unauthorized {
                deviceToken = nil; serverOnline = false; unsentResults = [:]
                updateKeepAlive()
                phase = .failed("연결 정보가 만료됐어요. 다시 시도를 눌러 주세요.")
                return
            } catch {
                online = false; serverOnline = false
            }
            try? await Task.sleep(for: .seconds(online ? 2 : 5))
        }
    }

    @MainActor private func handle(_ command: [String: Any], base: URL, token: String, account: String?, host: ClaudeToolHost, session: String) async {
        guard let id = command["id"] as? String, id.count == 36, let tool = command["tool"] as? String else { return }
        // The server hands out the same id again when it did not get the result. Resend it; never run the tool twice.
        if seenCommands.contains(id) {
            if unsentResults[id] != nil { try? await sendUnsentResults(base: base, token: token) }
            return
        }
        seenCommands.append(id)
        if seenCommands.count > 128 { seenCommands.removeFirst() }
        let request = (command["request"] as? String).map { String($0.prefix(500)) } ?? ""
        // Commands from a server without ChatGPT carry no service: they are Claude's. A service this app does not know
        // is never sent: the poll lists only the services this app has (`services`).
        let service = (command["service"] as? String).flatMap(AIConnectorService.init(rawValue:)) ?? .claude
        let arguments = command["args"] as? [String: Any] ?? [:]
        let expiresAt = (command["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .distantPast
        // Runs in its own task: cancelling the poll loop (toggle, reconnect) does not cancel a command half way.
        let work = Task { @MainActor [weak self] in
            guard let self else { return }
            var body: [String: Any] = ["sessionId": session, "id": id]
            if expiresAt.timeIntervalSinceNow < 3 {
                body["error"] = "expired_request"
            } else if account == nil || Auth.auth().currentUser?.uid != account {
                // The account changed after this command arrived: never touch the new account's data for it.
                body["error"] = "account_changed"
            } else if !accepts(service) {
                // That service's switch is off. The server checks this too, but an older server (no `services`) or a
                // command handed out just before the switch turned off still reaches the phone.
                body["error"] = "requests_disabled"
            } else {
                requestService = service
                requestStartedAt = Date()
                lastActivity = "\(service.name) 요청 실행 중 · \(tool)"
                let result = await host.run(tool: tool, arguments: arguments, request: request.isEmpty ? "\(service.name) 요청" : request)
                body["ok"] = result.ok; body["status"] = result.status; body["message"] = result.message
                if let value = result.result, JSONSerialization.isValidJSONObject(["v": value]) { body["result"] = value }
                if let image = result.image {
                    body["image"] = ["mimeType": "image/jpeg", "data": image.jpeg.base64EncodedString(), "width": image.width, "height": image.height]
                }
                lastActivity = result.ok ? "\(service.name) 요청 완료 · \(tool)" : "\(service.name) 요청 실패 · \(tool)"
            }
            unsentResults[id] = body
            try? await sendUnsentResults(base: base, token: token)
        }
        runningCommand = work
        await work.value
        if runningCommand == work { runningCommand = nil }
        handledCount += 1
    }

    /// Sends results the server has not confirmed. A network failure keeps them for the next try;
    /// a refusal (the request already timed out or the session changed) drops them.
    @MainActor private func sendUnsentResults(base: URL, token: String) async throws {
        for (id, body) in unsentResults {
            do {
                _ = try await post(base, "/device/result", token: token, body: body, timeout: 40)
                unsentResults[id] = nil
            } catch BridgeError.server(let status) where (400..<500).contains(status) {
                unsentResults[id] = nil
            }
        }
    }

    // MARK: HTTP

    enum BridgeError: Error, Equatable { case unauthorized, server(Int) }

    private func post(_ base: URL, _ path: String, token: String, body: [String: Any], timeout: TimeInterval = 15) async throws -> [String: Any] {
        var request = URLRequest(url: base.appendingPathComponent(String(path.dropFirst())))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Lets a free ngrok test tunnel pass requests through without its browser warning page.
        request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw BridgeError.unauthorized }
        guard (200..<300).contains(status), data.count <= 64_000 else { throw BridgeError.server(status) }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    // MARK: Keychain (device token, per account)

    private var keychainAccount: String { PhoneUserProfileStore.shared.accountScopedKey("device") }

    private var deviceToken: String? {
        get {
            let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.keychainService,
                kSecAttrAccount: keychainAccount, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.keychainService, kSecAttrAccount: keychainAccount]
            SecItemDelete(query as CFDictionary)
            guard let newValue else { return }
            var attributes = query
            attributes[kSecValueData] = Data(newValue.utf8)
            attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(attributes as CFDictionary, nil)
        }
    }
}

/// Keeps TANOCI running while the user talks to Claude in another app, so Claude's requests reach the phone.
/// Uses the app's background location mode at the lowest accuracy; iOS shows the location indicator while it runs.
@MainActor final class ClaudeKeepAlive: NSObject, CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    /// Keeps the location session alive while TANOCI is in the background (iOS 17+). Without it iOS suspended the app
    /// between rare low-accuracy fixes: the server saw the phone wake about once a minute, and requests from the AI app
    /// in between were answered "phone offline". It must be created while the app is in the foreground.
    private var backgroundSession: CLBackgroundActivitySession?
    /// Asks for location permission once (the keep-alive cannot run without it).
    private var asker: CLLocationManager?
    /// Called when the user grants location permission, so the keep-alive can start.
    var onAuthorized: (@MainActor () -> Void)?
    private var waiters: [CheckedContinuation<CLLocation?, Never>] = []
    private var latest: CLLocation?
    var isRunning: Bool { manager != nil }
    /// Location permission is off: the AI apps' requests cannot reach TANOCI while it is in the background.
    var permissionDenied: Bool { [.denied, .restricted].contains(CLLocationManager().authorizationStatus) }

    /// Asks for "while using" location permission if it was never asked. Only in the foreground.
    func requestPermissionIfNeeded() {
        guard asker == nil, UIApplication.shared.applicationState == .active else { return }
        let next = CLLocationManager()
        guard next.authorizationStatus == .notDetermined else { return }
        next.delegate = self
        asker = next
        next.requestWhenInUseAuthorization()
    }

    /// The resting setting while TANOCI waits for requests. At 3 km (cell-tower positioning) iOS let the app sleep
    /// between rare fixes: the server saw it wake about once a minute, and a request from Claude or ChatGPT (for
    /// example in ChatGPT voice mode) in between was answered "phone offline". 100 m keeps location updates, and with
    /// them the app, running; the distance filter keeps the updates themselves few.
    static let restingAccuracy = kCLLocationAccuracyHundredMeters
    static let restingDistance: CLLocationDistance = 100

    func start() {
        guard manager == nil else { return }
        let next = CLLocationManager()
        guard [.authorizedWhenInUse, .authorizedAlways].contains(next.authorizationStatus) else { return }
        // Created in the foreground only; a keep-alive started in the background runs without it until the app is opened.
        if UIApplication.shared.applicationState != .background { backgroundSession = CLBackgroundActivitySession() }
        next.delegate = self
        next.desiredAccuracy = Self.restingAccuracy
        next.distanceFilter = Self.restingDistance
        next.activityType = .other
        next.pausesLocationUpdatesAutomatically = false
        next.allowsBackgroundLocationUpdates = true
        next.showsBackgroundLocationIndicator = true
        next.startUpdatingLocation()
        manager = next
    }

    /// The app came to the foreground: add the background session if the keep-alive started without one.
    func appBecameActive() {
        guard manager != nil, backgroundSession == nil else { return }
        backgroundSession = CLBackgroundActivitySession()
    }

    func stop() {
        backgroundSession?.invalidate()
        backgroundSession = nil
        manager?.stopUpdatingLocation()
        manager?.allowsBackgroundLocationUpdates = false
        manager?.delegate = nil
        manager = nil
        latest = nil
        finish(nil)
    }

    /// One accurate fix for a Claude or ChatGPT request. Raises accuracy briefly, then returns to the resting setting.
    func currentLocation(timeout: Duration = .seconds(10)) async -> CLLocation? {
        guard let manager else { return nil }
        if let latest, Self.usable(latest) { return latest }
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = kCLDistanceFilterNone
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            // Only a fresh, accurate fix counts; an old one from before a restart could be somewhere else.
            finish(latest.flatMap { Self.usable($0) ? $0 : nil })
        }
        let fix = await withCheckedContinuation { waiters.append($0) }
        timer.cancel()
        manager.desiredAccuracy = Self.restingAccuracy
        manager.distanceFilter = Self.restingDistance
        return fix
    }

    private static func usable(_ location: CLLocation) -> Bool {
        location.horizontalAccuracy > 0 && location.horizontalAccuracy <= 150 && -location.timestamp.timeIntervalSinceNow < 30
    }

    private func received(_ location: CLLocation) {
        latest = location
        if Self.usable(location) { finish(location) }
    }

    private func finish(_ location: CLLocation?) {
        let pending = waiters; waiters = []
        pending.forEach { $0.resume(returning: location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.received(last) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard manager === self.asker, status != .notDetermined else { return }
            self.asker = nil
            if [.authorizedWhenInUse, .authorizedAlways].contains(status) { self.onAuthorized?() }
        }
    }
}
