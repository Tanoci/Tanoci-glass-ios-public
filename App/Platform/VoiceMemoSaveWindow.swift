import UIKit

/// A finite saving assertion, not permission to keep the microphone alive.
/// Recording itself uses the already active record session/background audio.
@MainActor final class VoiceMemoSaveWindow: VoiceMemoSaveOwning {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var finished = false
    var isValid: Bool { !finished && identifier != .invalid }
    init(expiration: @escaping @MainActor () -> Void) {
        let created = UIApplication.shared.beginBackgroundTask(withName: "TANOCI voice memo storage") { [weak self] in
            guard let self, !self.finished else { return }
            self.end(); expiration()
        }
        if finished {
            if created != .invalid { UIApplication.shared.endBackgroundTask(created) }
        } else {
            identifier = created
            if created == .invalid { finished = true }
        }
    }
    func end() {
        guard !finished else { return }
        finished = true; let previous = identifier; identifier = .invalid
        if previous != .invalid { UIApplication.shared.endBackgroundTask(previous) }
    }
}
