import Foundation
import FoundationNetworking
import AVFoundation
import TanosiCore

// Test-only boundaries: synthetic credentials and in-memory socket only; no network/native audio.
@MainActor enum VoiceProbe {
    static var permissions = true, brokerCalls = 0, audioStops = 0
    static var socketEnabled = false, phoneStarts = 0, phonePermissions = 0
    static var phonePlayed: [(String?,Data)] = []
    static var phoneOutputUID: String?
    static var phoneTail: Double = 0
    static var phoneResponseBegins = 0
    static var phonePCM: ((Data)->Void)?
    static var offset: Double = 0
    static var permission: (@MainActor () async -> Bool)?
    static var broker: (@MainActor () async throws -> Void)?
    static func reset() { ConversationNoticeAssets.loads = []; ConversationNoticeAssets.fail = false; permissions = true; brokerCalls = 0; audioStops = 0; permission = nil; broker = nil; socketEnabled = false; phoneStarts = 0; phonePermissions = 0; phonePCM = nil; offset = 0; URLSession.sockets = []; AVAudioSession.sharedInstance().reset(); AVAudioSession.sharedInstance().currentRoute.outputs = [.init(uid:"speaker",portType:.builtInSpeaker)]; phoneOutputUID = nil; phoneTail = 0; phonePlayed = [] }
}
@MainActor final class PhoneConversationAudio {
    var onOutputAvailable: (@MainActor ()->Void)?
    var outputNeedsResolution = false
    var inputResumeAfter: Double { VoiceProbe.phoneTail }
    var isPlaying: Bool { false }
    var availablePlaybackBytes: Int { 1_000_000 }
    func requestPermission() async -> Bool { VoiceProbe.phonePermissions += 1; if let work = VoiceProbe.permission { return await work() }; return VoiceProbe.permissions }
    func start(outputUID: String? = nil,onPCM: @escaping @MainActor (Data) -> Void, onFailure: @escaping @MainActor (VoiceFailure) -> Void) async throws { VoiceProbe.phoneStarts += 1; VoiceProbe.phonePCM = onPCM; VoiceProbe.phoneOutputUID = outputUID }
    func play(_ data: Data) throws { VoiceProbe.phonePlayed.append((VoiceProbe.phoneOutputUID,data)) }
    func suppressMicrophone(_ value: Bool) {}
    func interruptOutput() {}
    func beginResponse() { VoiceProbe.phoneResponseBegins += 1 }
    func stop() -> Bool { VoiceProbe.audioStops += 1; VoiceProbe.phonePCM = nil; return true }
    func stopDevicesKeepingSession() {}
}
struct VoiceConfiguration {
    let approvedBrokerVersion: Int?
    static func read() -> Self { .init(approvedBrokerVersion:nil) }
}
@MainActor struct AIAccessBroker {
    let configuration: VoiceConfiguration
    func access(installationID: String) async throws -> AITemporaryAccess {
        VoiceProbe.brokerCalls += 1
        if let work = VoiceProbe.broker { try await work() }
        guard VoiceProbe.socketEnabled else { throw VoiceFailure.network }
        let now = Int64(Date().timeIntervalSince1970)
        let bytes = try JSONSerialization.data(withJSONObject:["token":"st-SYNTHETICONLY", "workspaceId":"ws-fixture", "expiresAt":now+60])
        return try AITemporaryAccess.parse(bytes,now:.init(now))
    }
}
final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {}
@MainActor enum WalkingClock {
    static var seconds: Double { ProcessInfo.processInfo.systemUptime + VoiceProbe.offset }
    static var milliseconds: Int64 { Int64(seconds * 1_000) }
}
@MainActor final class PhoneCurrentLocation {
    func cancel() {}
    func read() async throws -> CurrentLocationSnapshot { throw CancellationError() }
}
@MainActor enum PhoneLocationState {
    static func read(sessionReady: () -> Bool) async throws -> MainLocationState { throw CancellationError() }
}
@MainActor final class PhoneCommunicationUI {
    var busy = false
    var onMessageResult: ((DeviceActionResult) -> Void)?
    func open(_ request: ConfirmedCommunication, allowed: @MainActor () -> Bool, completion: @escaping (DeviceActionResult) -> Void) {}
}
@MainActor enum PhoneContactSearch {
    static func revalidate(_ contact: ContactPhone) async throws -> Bool { false }
}
@MainActor final class PhoneHermesCredentials: HermesCredentialStoring {
    func readRecord() throws -> Data? { nil }
    func writeRecord(_ value: Data) throws { throw HermesTransportFailure.invalidResponse }
    func removeRecord() throws {}
    func hasFootprint() throws -> Bool { false }
    func markFootprint() throws {}
}
struct PhoneHermesTransport: HermesTransport {
    func post(_ request: HermesHTTPRequest) async throws -> HermesHTTPResponse { throw HermesTransportFailure.transport }
}

// Module-local doubles shadow FoundationNetworking only in this test target.
// Neither URL nor authorization is forwarded to a real network client.
@MainActor final class URLSession {
    static var sockets: [URLSessionWebSocketTask] = []
    init(configuration: URLSessionConfiguration,delegate: NoRedirectSessionDelegate?,delegateQueue: OperationQueue?) {}
    func webSocketTask(with request: URLRequest) -> URLSessionWebSocketTask {
        let socket = URLSessionWebSocketTask(); Self.sockets.append(socket); return socket
    }
    func invalidateAndCancel() {}
}
@MainActor final class URLSessionWebSocketTask {
    enum Message { case string(String), data(Data) }
    enum CloseCode { case goingAway }
    var maximumMessageSize = 0, pings = 0
    var sent: [String] = [], received: [Message] = []
    var waiter: CheckedContinuation<Message,Error>?
    var closed = false
    var holdAudioSend = false, holdControlSend = false, permitLateSendAfterClose = false
    var sendWaiter: CheckedContinuation<Void,Error>?
    var sendStarts: [String] = []
    func resume() {}
    func receive() async throws -> Message {
        if closed { throw CancellationError() }
        if !received.isEmpty { return received.removeFirst() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }
    func send(_ value: Message) async throws {
        guard !closed else { throw CancellationError() }
        if case .string(let text) = value {
            sendStarts.append(text)
            let pcm = text.contains("input_audio_buffer.append")
            if (pcm && holdAudioSend) || (!pcm && holdControlSend) { try await withCheckedThrowingContinuation { sendWaiter = $0 } }
            guard !closed || permitLateSendAfterClose else { throw CancellationError() }
            sent.append(text)
        }
    }
    func sendPing(pongReceiveHandler: (Error?)->Void) { pings += 1; pongReceiveHandler(nil) }
    func cancel(with code: CloseCode,reason: Data?) {
        closed = true; received = []; let reply = waiter; waiter = nil; reply?.resume(throwing:CancellationError())
        if !permitLateSendAfterClose { completeSend(error:CancellationError()) }
    }
    func completeSend(error: Error? = nil) {
        let reply = sendWaiter; sendWaiter = nil
        if let error { reply?.resume(throwing:error) } else { reply?.resume() }
    }
    func emit(_ type: String,_ fields: [String:Any] = [:]) throws {
        guard !closed else { return }; var object = fields; object["type"] = type
        let message = Message.data(try JSONSerialization.data(withJSONObject:object))
        if let reply = waiter { waiter = nil; reply.resume(returning:message) } else { received.append(message) }
    }
    var audioPackets: Int { sent.filter { $0.contains("input_audio_buffer.append") }.count }
}

// Data-asset/cryptographic boundary only. Native player and notice lifecycle are
// the exact App sources; sizes match the separately hash-verified Android PCM.
@MainActor enum ConversationNoticeAssets {
    static var loads: [ConversationNotice] = []
    static var fail = false
    static func load(_ kind: ConversationNotice) throws -> Data {
        loads.append(kind)
        if fail { throw VoiceFailure.audioUnavailable }
        return Data(repeating:0,count:kind == .preparing ? 88_320 : 218_880)
    }
}
@MainActor enum ConversationSearchNoticeAssets {
    static var loads:[MainSearchProgressPolicy.Notice]=[]
    static var onLoad:((MainSearchProgressPolicy.Notice)->Void)?
    static func load(_ notice:MainSearchProgressPolicy.Notice) throws->Data {
        loads.append(notice);onLoad?(notice);return Data(repeating:0,count:9_600)
    }
}
