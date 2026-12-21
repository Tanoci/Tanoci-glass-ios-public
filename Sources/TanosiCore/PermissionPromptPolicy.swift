import Foundation

/// The iOS permissions the entry permission screen covers, in the order they are listed and asked.
/// The most needed come first, so a user who tires of the prompts has already decided the core ones.
public enum AppPermissionKind: String, CaseIterable, Sendable {
    case notifications, liveActivities, location, backgroundRefresh, bluetooth, microphone, camera, photos,
         calendar, contacts, speechRecognition, alarms

    /// Live Activities and Background App Refresh are on by default and iOS has no prompt for them: they are
    /// only listed, and when turned off they point to the Settings app.
    public var isRequestable: Bool { self != .liveActivities && self != .backgroundRefresh }
}

/// The OS answer, reduced to what the screen needs. Limited or partial grants (selected photos, selected
/// contacts, approximate location, write-only calendar) count as decided and are never asked again.
public enum AppPermissionState: Sendable, Equatable {
    case notDetermined
    case granted
    /// Only the Settings app can change it.
    case denied
    /// Not offered on this device (restricted by the device, or the feature needs a newer iOS): not listed.
    case unavailable
}

/// What this device remembers about the screen. Permissions belong to the device, not the account.
public struct PermissionPromptRecord: Codable, Equatable, Sendable {
    /// Set when the screen was closed with X while permissions were still undecided.
    public var dismissedAt: Date?
    /// App version (short version and build) at that close.
    public var dismissedVersion: String?
    /// The screen was shown once; a device with only denied permissions left is not shown it again.
    public var shown: Bool

    public init(dismissedAt: Date? = nil, dismissedVersion: String? = nil, shown: Bool = false) {
        self.dismissedAt = dismissedAt
        self.dismissedVersion = dismissedVersion
        self.shown = shown
    }
}

public enum PermissionPromptPolicy {
    public enum Presentation: Equatable, Sendable {
        /// Do not show the screen.
        case skip
        /// Some permissions were never asked: show the screen with "다음".
        case request
        /// Only denied permissions are left: show the screen once, pointing to Settings.
        case deniedNotice
    }

    /// A closed screen comes back after this long, or with the next app version, whichever is first.
    public static let dismissInterval: TimeInterval = 7 * 86_400

    /// - Parameter firstEntry: the account is going through sign-up (a new member, or one who withdrew and
    ///   joined again). Sign-up always shows the screen, like the first launch, even when this device already
    ///   decided every permission; already decided ones are only listed, never asked again.
    public static func presentation(states: [AppPermissionKind: AppPermissionState],
                                    record: PermissionPromptRecord,
                                    appVersion: String,
                                    now: Date,
                                    firstEntry: Bool = false) -> Presentation {
        if firstEntry, !listed(states: states).isEmpty {
            return pendingRequests(states: states).isEmpty && states.values.contains(.denied) ? .deniedNotice : .request
        }
        if !pendingRequests(states: states).isEmpty {
            if let dismissedAt = record.dismissedAt, record.dismissedVersion == appVersion,
               now.timeIntervalSince(dismissedAt) < dismissInterval, now >= dismissedAt {
                return .skip
            }
            return .request
        }
        if !record.shown, states.values.contains(.denied) { return .deniedNotice }
        return .skip
    }

    /// The permissions still to ask, in asking order.
    public static func pendingRequests(states: [AppPermissionKind: AppPermissionState]) -> [AppPermissionKind] {
        AppPermissionKind.allCases.filter { $0.isRequestable && states[$0] == .notDetermined }
    }

    /// The permissions to list on the screen, in asking order.
    public static func listed(states: [AppPermissionKind: AppPermissionState]) -> [AppPermissionKind] {
        AppPermissionKind.allCases.filter { (states[$0] ?? .unavailable) != .unavailable }
    }
}
