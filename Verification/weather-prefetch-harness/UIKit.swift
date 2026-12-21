@MainActor public final class UIApplication {
    public enum State { case active, inactive, background }
    public static let shared = UIApplication()
    public var applicationState = State.active
}

@_exported import Foundation
@MainActor public final class UIDevice {
    public enum BatteryState {case unknown,unplugged,charging,full}
    public static let current=UIDevice()
    public var isBatteryMonitoringEnabled=false, batteryLevel: Float=1
    public var batteryState=BatteryState.unplugged
}
@MainActor public enum MockPower {public static var low=false}
public extension ProcessInfo {
    @MainActor var isLowPowerModeEnabled: Bool {MockPower.low}
}
