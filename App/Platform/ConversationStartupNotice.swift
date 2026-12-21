import Foundation
import TanosiCore

enum ConversationNotice: String { case preparing = "conversation_preparing", greeting = "conversation_greeting" }

/// Fixed PCM only, on the already attributed glasses output, before capture.
/// Retirement includes native deactivation and the Android 250ms physical tail.
@MainActor final class ConversationStartupNotice {
    private let output = ConversationGlassesOutput()
    private var active: (id: UUID, task: Task<Bool,Never>)?
    var retired: Bool { active == nil }

    func cancel() { active?.task.cancel(); output.stopDevicesKeepingSession() }

    func play(_ pcm: Data, outputUID: String) async -> Bool {
        guard active == nil, !Task.isCancelled, !pcm.isEmpty,
              pcm.count.isMultiple(of:2), pcm.count <= 336_000 else { return false }
        let id = UUID()
        let task = Task { @MainActor [self] in
            var failed = false, completed = false, began = false
            do {
                try Task.checkCancellation()
                try await output.start(outputUID:outputUID,onFailure:{ _ in failed = true })
                began = true
                let deadline = ProcessInfo.processInfo.systemUptime + 7
                var offset = 0
                while offset < pcm.count || output.isPlaying {
                    try Task.checkCancellation()
                    guard !failed, ProcessInfo.processInfo.systemUptime < deadline else { throw VoiceFailure.timeout }
                    if offset < pcm.count {
                        let end = min(offset+9_600,pcm.count)
                        if output.availablePlaybackBytes >= end-offset {
                            try output.play(pcm.subdata(in:offset..<end)); offset = end
                            continue
                        }
                    }
                    try await Task.sleep(nanoseconds:5_000_000)
                }
                completed = !failed && !Task.isCancelled
            } catch {
                completed = false
                #if DEBUG
                NSLog("[TanosiVoice] notice playback failed began=%d failed=%d cancelled=%d error=%@",
                      began ? 1 : 0, failed ? 1 : 0, Task.isCancelled ? 1 : 0, String(describing: error))
                #endif
            }
            // Neither a cancelled caller nor a failed native deactivation may
            // hand the speaker/microphone lease to the following capture/cue.
            await Task { @MainActor [self] in
                while !output.stop() { try? await Task.sleep(nanoseconds:100_000_000) }
                if began { try? await Task.sleep(nanoseconds:250_000_000) }
            }.value
            let result = completed && !Task.isCancelled
            if active?.id == id { active = nil }
            return result
        }
        active = (id,task)
        return await withTaskCancellationHandler(operation:{ await task.value },onCancel:{
            Task { @MainActor [weak self] in
                guard let self, self.active?.id == id else { return }; self.cancel()
            }
        })
    }
}
