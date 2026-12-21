import AVFoundation
import Foundation
import TanosiCore

// The actual audio owner is tested; this separate player's native release is a controlled boundary.
@MainActor final class TranslationPCMPlayer: TranslationPhysicalSpeaker {
    static var releaseGate: (@MainActor () async -> Void)?
    var onPlayback: (@MainActor (Bool)->Void)?
    var playedPCMBytes: Int { 0 }
    private(set) var stops = 0, releases = 0
    init(prepareRoute: @escaping @MainActor () async throws -> AVAudioEngine,
         routeIsValid: @escaping @MainActor () -> Bool,
         speechEnhancementEnabled: @escaping @MainActor () -> Bool = {false},onFailure: @escaping @MainActor () -> Void) {}
    func begin(responseID: String) async throws {}
    func append(responseID: String,pcm: Data) -> Bool {true}
    func finish(responseID: String) async throws {}
    func mute(_ value: Bool) {}
    func stop() {stops += 1}
    func release() async {releases += 1;await Self.releaseGate?()}
}
