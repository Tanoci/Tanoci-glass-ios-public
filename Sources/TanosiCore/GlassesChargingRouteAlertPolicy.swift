import Foundation

/// #434: Plugged-in glasses power themselves on and stay the iPhone's Bluetooth
/// output, so calls can go to the glasses on the charger. iOS does not let the app
/// move that output, so the app tells the user once per charge and offers the
/// system output list; after that charge ends it offers the list again.
public struct GlassesChargingRouteAlertPolicy: Sendable {
    public enum Alert: Equatable, Sendable { case chargingOnGlasses, unplugged }

    private var charging = false
    private var alerted = false

    public init() {}

    public mutating func observe(charging: Bool, onGlasses: Bool, enabled: Bool) -> Alert? {
        defer { self.charging = charging }
        if !charging {
            let wasAlerted = alerted && self.charging
            alerted = false
            return wasAlerted && enabled ? .unplugged : nil
        }
        guard enabled, onGlasses, !alerted else { return nil }
        alerted = true
        return .chargingOnGlasses
    }
}
