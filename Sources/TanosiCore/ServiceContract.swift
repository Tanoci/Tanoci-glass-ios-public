import Foundation

public enum ContractFailure: Error, Equatable {
    case invalidCredential, invalidInstallation, brokerVersionUnconfirmed
    case invalidResponse, responseTooLarge, destinationNotAllowed
}

public enum ServiceContract {
    public static let brokerURL = URL(string: "https://kei-one-ai-glasses-test.minhyeonwoo.chatgpt.site/api/ai/access")!
    public static let kakaoURL = URL(string: "https://kei-one-ai-glasses-test.minhyeonwoo.chatgpt.site/api/search/kakao")!
    public static let corpusBaseURL = URL(string: "https://z4hyloa05u6axs-8000.proxy.runpod.net")!
    public static let conversationModel = "qwen3.8-omni-flash-realtime"
    public static let translationModel = "qwen3.8-livetranslate-flash-realtime"
    public static let fixedSourceTranslationModel = "qwen3.5-livetranslate-flash-realtime"
    public static let inputSampleRate = 16_000
    public static let outputSampleRate = 24_000
    public static let inputBytesPer100ms = 3_200

    /// Do not substitute CFBundleVersion or claim an Android version as iOS approval.
    public static func brokerRequest(installationID: String, approvedVersion: Int?) throws -> Data {
        guard let uuid = UUID(uuidString: installationID),
              uuid.uuidString.lowercased() == installationID else {
            throw ContractFailure.invalidInstallation
        }
        guard let version = approvedVersion, version >= 2_026_100_212 else {
            throw ContractFailure.brokerVersionUnconfirmed
        }
        return try JSONEncoder().encode(BrokerRequest(installationId: installationID, versionCode: version))
    }

    private struct BrokerRequest: Encodable {
        let installationId: String
        let versionCode: Int
    }
}

public struct EpochSeconds: Equatable, Sendable {
    public let value: Int64
    public init(_ value: Int64) { self.value = value }
}

public struct EpochMilliseconds: Equatable, Sendable {
    public let value: Int64
    public init(_ value: Int64) { self.value = value }
}

func matches(_ value: String, _ pattern: String) -> Bool {
    value.range(of: pattern, options: .regularExpression) != nil
}

/// Int64 decoding rejects JSON strings and nonintegral values. Expiry subtraction
/// occurs only after ordering, preventing overflow on attacker-controlled epochs.
public struct AITemporaryAccess: CustomStringConvertible, CustomDebugStringConvertible {
    private let token: String
    public let workspaceID: String
    public let expiresAt: EpochSeconds
    public var description: String { "AITemporaryAccess([redacted])" }
    public var debugDescription: String { description }

    public static func parse(_ data: Data, now: EpochSeconds) throws -> Self {
        guard data.count <= 8_192 else { throw ContractFailure.responseTooLarge }
        struct Wire: Decodable { let token: String; let workspaceId: String; let expiresAt: Int64 }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data), now.value >= 0,
              matches(wire.token, "\\Ast-[A-Za-z0-9._~+/=-]{8,2048}\\z"),
              matches(wire.workspaceId, "\\A(?:ws|llm)-[a-z0-9]{4,64}\\z"),
              wire.expiresAt > now.value else { throw ContractFailure.invalidCredential }
        let remaining = wire.expiresAt - now.value
        guard remaining > 15, remaining <= 90 else { throw ContractFailure.invalidCredential }
        return Self(token: wire.token, workspaceID: wire.workspaceId, expiresAt: .init(wire.expiresAt))
    }

    public func isReusable(now: EpochSeconds) -> Bool {
        now.value >= 0 && expiresAt.value > now.value && expiresAt.value - now.value > 15
    }

    /// Token is exposed only after exact destination validation by the transport.
    public func authorization(for url: URL, now: EpochSeconds) throws -> String {
        guard isReusable(now: now), url == webSocketURL || url == translationWebSocketURL || url == fixedSourceTranslationWebSocketURL
                || url == chatCompletionsURL else { throw ContractFailure.destinationNotAllowed }
        return "Bearer " + token
    }

    public var webSocketURL: URL {
        URL(string: "wss://\(workspaceID).ap-southeast-1.maas.aliyuncs.com/api-ws/v1/realtime?model=\(ServiceContract.conversationModel)")!
    }
    public var translationWebSocketURL: URL {
        URL(string: "wss://\(workspaceID).ap-southeast-1.maas.aliyuncs.com/api-ws/v1/realtime?model=\(ServiceContract.translationModel)")!
    }
    /// 사진 번역(#373)의 문단 번역·글자 인식 HTTP 주소. 같은 워크스페이스로만 보낸다.
    public var chatCompletionsURL: URL {
        URL(string: "https://\(workspaceID).ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1/chat/completions")!
    }
    public var fixedSourceTranslationWebSocketURL: URL {
        URL(string: "wss://\(workspaceID).ap-southeast-1.maas.aliyuncs.com/api-ws/v1/realtime?model=\(ServiceContract.fixedSourceTranslationModel)")!
    }
}

public struct CorpusLease: CustomStringConvertible, CustomDebugStringConvertible {
    private let token: String
    public let expiresAt: EpochMilliseconds
    public var description: String { "CorpusLease([redacted])" }
    public var debugDescription: String { description }

    public static func parse(_ data: Data, now: EpochMilliseconds) throws -> Self {
        guard data.count <= 8_192 else { throw ContractFailure.responseTooLarge }
        struct Wire: Decodable { let token: String; let expiresAt: Int64 }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data), now.value >= 0,
              matches(wire.token, "\\As1\\.[A-Za-z0-9_-]{16,256}\\z"),
              wire.expiresAt > now.value else { throw ContractFailure.invalidCredential }
        let remaining = wire.expiresAt - now.value
        guard remaining > 5_000, remaining <= 900_000 else { throw ContractFailure.invalidCredential }
        return Self(token: wire.token, expiresAt: .init(wire.expiresAt))
    }
    // HTTP search adapter and credential attachment are deliberately a later milestone.
}
