import Foundation
import TanosiCore

struct VoiceMemoLocationSnapshot {
    let region: CurrentRegion?
}

@MainActor final class PhoneCurrentLocation {
    func read() async throws -> VoiceMemoLocationSnapshot { .init(region: nil) }
}

@MainActor final class PhoneVoiceMemoAudio: VoiceMemoCapturing {
    static let container = Data([0,0,0,8,109,111,111,118,0,0,0,9,109,100,97,116,1])
    var permission = true
    var starts = 0, finishes = 0, closes = 0
    var holdStart = false, holdFinish = false, failDuringStart = false
    var startup: CheckedContinuation<Void, Never>?
    var retirement: CheckedContinuation<Void, Never>?
    var transcripts: [@MainActor (String) -> Void] = []
    var warnings: [@MainActor (String) -> Void] = []
    var failures: [@MainActor () -> Void] = []
    func requestMicrophonePermission() async -> Bool { permission }
    func start(to file: URL, onTranscript: @escaping @MainActor (String) -> Void,
               onWarning: @escaping @MainActor (String) -> Void, onFailure: @escaping @MainActor () -> Void) async throws {
        starts += 1; transcripts.append(onTranscript); warnings.append(onWarning); failures.append(onFailure)
        if holdStart { await withCheckedContinuation { startup = $0 } }
        try Self.container.write(to: file)
        if failDuringStart { onFailure() }
    }
    func finish() async throws -> Int64 {
        finishes += 1
        if holdFinish { await withCheckedContinuation { retirement = $0 } }
        await close(waitForRecognition: true); return 1_000
    }
    func close(waitForRecognition: Bool) async { closes += 1 }
    func releaseStart() { startup?.resume(); startup = nil }
    func releaseFinish() { retirement?.resume(); retirement = nil }
}
