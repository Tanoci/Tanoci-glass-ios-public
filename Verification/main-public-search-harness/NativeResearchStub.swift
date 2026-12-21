import Foundation
import TanosiCore
struct VoiceConfiguration { static func read() -> Self { .init() } }
struct PhonePublicResearch {
    let configuration: VoiceConfiguration
    func search(_ query: String, installationID: String) async throws -> PublicResearchResult { throw VoiceFailure.configuration }
}
struct PhonePublicSourcePageTransport:Sendable {
    static var live:Self {.init()}
    func read(_ request:PublicSourcePageRequest) async throws->String? {throw PublicSearchFailure.connection}
}
