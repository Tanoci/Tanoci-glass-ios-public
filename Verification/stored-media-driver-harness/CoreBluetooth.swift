import Foundation
public enum CBManagerState { case unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn }
public enum CBPeripheralState { case disconnected, connecting, connected, disconnecting }
public final class CBPeripheral {
    public let identifier: UUID
    public var state: CBPeripheralState = .connected
    public init(_ id: UUID = UUID()) { identifier = id }
}
public protocol CBCentralManagerDelegate: AnyObject { func centralManagerDidUpdateState(_ central: CBCentralManager) }
public let CBCentralManagerOptionShowPowerAlertKey = "showPowerAlert"
public final class CBCentralManager {
    public var state: CBManagerState = .poweredOn
    public init(delegate: (any CBCentralManagerDelegate)?, queue: DispatchQueue?, options: [String: Any]?) {}
}
