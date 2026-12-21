import Foundation
import TanosiCore
#if canImport(FirebaseAuth) && canImport(FirebaseFunctions)
import FirebaseAuth
import FirebaseFunctions
#endif

/// Shared for HTTPS and WSS. Authorization must never follow a redirect.
final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct VoiceConfiguration {
    let approvedBrokerVersion: Int?
    static func read(bundle: Bundle = .main) -> VoiceConfiguration {
        let confirmed = (bundle.object(forInfoDictionaryKey: "TanosiIOSBrokerApproved") as? String) == "YES"
        let raw = bundle.object(forInfoDictionaryKey: "TanosiIOSBrokerVersion") as? String ?? ""
        return VoiceConfiguration(approvedBrokerVersion: confirmed ? Int(raw) : nil)
    }
}

struct AIAccessBroker {
    let configuration: VoiceConfiguration
    func access(installationID: String) async throws -> AITemporaryAccess {
        let body: Data
        do { body = try ServiceContract.brokerRequest(installationID: installationID, approvedVersion: configuration.approvedBrokerVersion) }
        catch { throw VoiceFailure.configuration }
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false; settings.urlCredentialStorage = nil; settings.urlCache = nil
        settings.timeoutIntervalForRequest = 10; settings.timeoutIntervalForResource = 12
        let session = URLSession(configuration: settings, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: ServiceContract.brokerURL)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == ServiceContract.brokerURL else { throw VoiceFailure.network }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 || http.statusCode == 403 { throw VoiceFailure.accessDenied }
            if http.statusCode == 429 { throw VoiceFailure.rateLimited }
            throw VoiceFailure.network
        }
        guard response.expectedContentLength <= 8_192 else { throw VoiceFailure.invalidProtocol }
        var data = Data()
        for try await byte in stream {
            try Task.checkCancellation()
            guard data.count < 8_192 else { throw VoiceFailure.invalidProtocol }
            data.append(byte)
        }
        do { return try AITemporaryAccess.parse(data, now: .init(Int64(Date().timeIntervalSince1970))) }
        catch { throw VoiceFailure.invalidProtocol }
    }
}


/// The Claude brain relay (#377): Firebase `claudeBrain`, the iOS twin of Android's `tanociBrain`.
/// The Anthropic key and the model choice stay on the server; the owner turns the brain on or off in
/// Firestore `config/claudeBrain`, and the app keeps the Qwen answers while it is off.
@MainActor enum ClaudeBrainTransport {
    private static let enabledKey = "claudeBrain.enabled"
    private static let region = "asia-northeast3"

    static var lastKnownEnabled: Bool? { UserDefaults.standard.object(forKey: enabledKey) as? Bool }

    /// The server's answer about whether the brain is on; nil when it could not be asked.
    @discardableResult static func refreshStatus() async -> Bool? {
#if canImport(FirebaseAuth) && canImport(FirebaseFunctions)
        guard Auth.auth().currentUser != nil else { return nil }
        let callable = Functions.functions(region: region).httpsCallable("claudeBrain")
        callable.timeoutInterval = 8
        guard let result = try? await callable.call(["op": "status"]),
              let enabled = (result.data as? [String: Any])?["enabled"] as? Bool else { return nil }
        UserDefaults.standard.set(enabled, forKey: enabledKey)
        return enabled
#else
        return nil
#endif
    }

    /// Whether a new conversation uses Claude: the last known answer, refreshed for the next one.
    /// Only the very first conversation waits for the server.
    static func enabledForNewConversation() async -> Bool {
        if let known = lastKnownEnabled {
            Task { await refreshStatus() }
            return known
        }
        return await refreshStatus() ?? false
    }

    static func send(_ request: ClaudeBrainRequest) async throws -> ClaudeBrainReply {
#if canImport(FirebaseAuth) && canImport(FirebaseFunctions)
        guard Auth.auth().currentUser != nil else { throw ClaudeBrainFailure.unavailable }
        let tools = try JSONSerialization.jsonObject(with: request.tools)
        let messages = try JSONSerialization.jsonObject(with: request.messages)
        let callable = Functions.functions(region: region).httpsCallable("claudeBrain")
        callable.timeoutInterval = 32
        let result: HTTPSCallableResult
        do {
            result = try await callable.call(["system": request.system, "tools": tools, "messages": messages])
        } catch {
            let value = error as NSError
            guard value.domain == FunctionsErrorDomain else { throw ClaudeBrainFailure.unavailable }
            switch FunctionsErrorCode(rawValue: value.code) {
            case .invalidArgument: throw ClaudeBrainFailure.badRequest
            case .failedPrecondition:
                UserDefaults.standard.set(false, forKey: enabledKey)
                throw ClaudeBrainFailure.disabled
            default: throw ClaudeBrainFailure.unavailable
            }
        }
        guard let body = result.data as? [String: Any], let stop = body["stop_reason"] as? String,
              let content = body["content"] as? [Any], JSONSerialization.isValidJSONObject(content) else {
            throw ClaudeBrainFailure.unavailable
        }
        return ClaudeBrainReply(stopReason: stop, content: try JSONSerialization.data(withJSONObject: content))
#else
        throw ClaudeBrainFailure.unavailable
#endif
    }
}
