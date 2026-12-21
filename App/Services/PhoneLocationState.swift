@preconcurrency import CoreLocation
import UIKit
import TanosiCore

/// Permission/service facts only: no permission prompt, coordinate lookup,
/// location update subscription, stored coordinate or background session start.
@MainActor enum PhoneLocationState {
    static func read(sessionReady: @escaping @MainActor () -> Bool) async throws -> MainLocationState {
        try Task.checkCancellation()
        let enabled = await Task.detached(priority: .utility) { CLLocationManager.locationServicesEnabled() }.value
        try Task.checkCancellation()
        let manager = CLLocationManager(), status = manager.authorizationStatus
        let permission: MainLocationState.Permission
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            switch manager.accuracyAuthorization {
            case .fullAccuracy: permission = .precise
            case .reducedAccuracy: permission = .approximate
            @unknown default: permission = .unknown
            }
        case .denied: permission = enabled ? .notGranted : .unknown
        case .restricted, .notDetermined: permission = .notGranted
        @unknown default: permission = .unknown
        }
        return MainLocationState(permission: permission, servicesEnabled: enabled,
            foreground: UIApplication.shared.applicationState == .active,
            // #377: the conversation's background location session counts too ("앱을 열고 다시" was wrong then).
            // #436: so does the one that keeps TANOCI running for Claude and ChatGPT requests.
            backgroundGranted: status == .authorizedAlways, sessionReady: sessionReady() || ConversationBackgroundLocation.shared.isActive
                || ClaudeBridgeClient.shared.keepsLocation,
            canRequestPermission: enabled && status == .notDetermined)
    }
}
