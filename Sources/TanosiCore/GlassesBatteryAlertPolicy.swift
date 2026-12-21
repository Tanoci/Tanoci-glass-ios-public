import Foundation

/// Tracks battery warnings for one glasses connection. A warning is rearmed
/// only after charging or recovering above its threshold.
public struct GlassesBatteryAlertPolicy: Sendable {
    public enum Alert: Equatable, Sendable { case lowBattery, liveMayStop }

    private var sentLowBattery = false
    private var sentLiveWarning = false

    public init() {}

    public mutating func observe(percent: Int, charging: Bool, live: Bool) -> Alert? {
        guard (0...100).contains(percent) else { return nil }
        if charging {
            sentLowBattery = false
            sentLiveWarning = false
            return nil
        }
        if percent > 20 { sentLowBattery = false }
        if percent > 30 { sentLiveWarning = false }

        if live && percent <= 30 && !sentLiveWarning {
            sentLiveWarning = true
            return .liveMayStop
        }
        if !live && percent <= 20 && !sentLowBattery {
            sentLowBattery = true
            return .lowBattery
        }
        return nil
    }
}
