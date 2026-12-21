import Foundation

public enum TranslationFailureOrigin: Equatable, Sendable {
    case connection, inputClock, audioRoute, glassesCapture, glassesCaptureControl, glassesCaptureStopQuiet, glassesCaptureStart, glassesCaptureInput, output
}

/// Recoverable audio interruptions keep the user's translation run alive with
/// capped backoff. Recovery always rebuilds the selected route and never falls
/// back to a different microphone or output device.
public struct TranslationRecoveryPolicy: Sendable {
    private var consecutive = 0
    private var authenticationFailures = 0
    private var localFailures = 0
    private var audioRouteFailures = 0
    private var glassesCaptureFailures = 0
    private var glassesStartFailures = 0
    private var outputFailures = 0
    public init() {}
    public mutating func nextDelayMilliseconds(_ failure: VoiceFailure,
        origin: TranslationFailureOrigin?, healthyMilliseconds: Int64) -> UInt64? {
        if healthyMilliseconds >= 60_000 {
            consecutive = 0; authenticationFailures = 0; localFailures = 0
            audioRouteFailures = 0; glassesCaptureFailures = 0; glassesStartFailures = 0; outputFailures = 0
        }
        if origin == .audioRoute {
            guard failure == .interrupted || failure == .audioUnavailable || failure == .timeout || failure == .overloaded else { return nil }
            audioRouteFailures += 1
            guard audioRouteFailures <= 3 else { return nil }
            return min(30_000, UInt64(1_000) << (audioRouteFailures - 1))
        } else if origin == .output {
            guard failure == .interrupted || failure == .audioUnavailable || failure == .timeout || failure == .overloaded else { return nil }
            outputFailures += 1
            guard outputFailures <= 3 else { return nil }
            return min(30_000, UInt64(1_000) << (outputFailures - 1))
        } else if let origin, [.glassesCapture, .glassesCaptureControl, .glassesCaptureStopQuiet, .glassesCaptureStart, .glassesCaptureInput].contains(origin) {
            guard failure == .interrupted || failure == .audioUnavailable || failure == .timeout || failure == .overloaded else { return nil }
            glassesCaptureFailures += 1
            if origin == .glassesCaptureStart {
                // The translation capture already resent its start inside the
                // session before reporting this, so rebuild the session only once.
                glassesStartFailures += 1
                guard glassesStartFailures <= 1 else { return nil }
            }
            guard glassesCaptureFailures <= 3 else { return nil }
            return min(30_000, UInt64(1_000) << (glassesCaptureFailures - 1))
        } else if origin == .inputClock {
            guard failure == .timeout || failure == .overloaded || failure == .audioUnavailable else { return nil }
            localFailures += 1; guard localFailures <= 3 else { return nil }
        } else if origin == .connection {
            switch failure {
            case .network, .timeout: break
            case .rateLimited: return 60_000
            case .accessDenied:
                authenticationFailures += 1; guard authenticationFailures <= 1 else { return nil }
            case .overloaded:
                localFailures = min(localFailures + 1, 6)
                return min(30_000, UInt64(1_000) << (localFailures - 1))
            default: return nil
            }
        } else { return nil }
        let delay = min(UInt64(30_000), UInt64(1_000) << min(consecutive, 5))
        consecutive = min(consecutive + 1, 6)
        return delay
    }
}
