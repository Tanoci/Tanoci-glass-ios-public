import Foundation
public enum CLAuthorizationStatus { case notDetermined, restricted, denied, authorizedAlways, authorizedWhenInUse }
public enum CLAccuracyAuthorization { case fullAccuracy, reducedAccuracy }
@MainActor public protocol CLLocationManagerDelegate: AnyObject {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager)
}
@MainActor public final class CLLocationManager {
    nonisolated(unsafe) public static var enabled = true
    nonisolated(unsafe) public static var serviceProbe: (@Sendable () -> Void)?
    public static var status = CLAuthorizationStatus.authorizedWhenInUse
    public static var accuracy = CLAccuracyAuthorization.fullAccuracy
    public static var instances: [CLLocationManager] = []
    nonisolated public static func locationServicesEnabled() -> Bool { serviceProbe?(); return enabled }
    public weak var delegate: (any CLLocationManagerDelegate)?
    public var authorizationStatus: CLAuthorizationStatus, accuracyAuthorization: CLAccuracyAuthorization
    public var prompts = 0, precisionPrompts: [String] = []
    public var completion: (@Sendable (Error?) -> Void)?
    public init() { authorizationStatus = Self.status; accuracyAuthorization = Self.accuracy; Self.instances.append(self) }
    public func requestWhenInUseAuthorization() { prompts += 1 }
    public func requestTemporaryFullAccuracyAuthorization(withPurposeKey key: String, completion: (@Sendable (Error?) -> Void)? = nil) {
        precisionPrompts.append(key); self.completion = completion
    }
    public func authorize(_ status: CLAuthorizationStatus, accuracy: CLAccuracyAuthorization = .fullAccuracy) {
        authorizationStatus = status; accuracyAuthorization = accuracy
        delegate?.locationManagerDidChangeAuthorization(self)
    }
    // No GPS, coordinates, Always request or geocoder API: production must not use any here.
}
