import Foundation
import TanosiCore

/// Matches M08EConnection.handleTimeMachineLiveUrl: retain the firmware mount
/// when supplied; only a missing/root mount receives the measured /ch0/ default.
enum M08LiveEndpoint {
    static func normalized(_ raw: String) throws -> GlassesRTSPEndpoint {
        let endpoint = try GlassesRTSPEndpoint(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard endpoint.url.path.isEmpty || endpoint.url.path == "/" else { return endpoint }
        guard var parts = URLComponents(url: endpoint.url, resolvingAgainstBaseURL: false) else { throw GlassesStreamFailure.invalidEndpoint }
        parts.path = "/ch0/"
        guard let url = parts.url else { throw GlassesStreamFailure.invalidEndpoint }
        return try GlassesRTSPEndpoint(url.absoluteString)
    }
}
