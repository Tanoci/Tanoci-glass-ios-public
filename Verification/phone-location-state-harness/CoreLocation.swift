import Foundation
public enum CLAuthorizationStatus { case notDetermined, restricted, denied, authorizedAlways, authorizedWhenInUse }
public enum CLAccuracyAuthorization { case fullAccuracy, reducedAccuracy }
public final class CLLocationManager {
    private static let lock = NSLock()
    private static var enabled = true
    private static var status = CLAuthorizationStatus.notDetermined
    private static var accuracy = CLAccuracyAuthorization.fullAccuracy
    private static var calls = 0
    private static var instances = 0
    public static func configure(_ enabled: Bool, _ status: CLAuthorizationStatus, _ accuracy: CLAccuracyAuthorization = .fullAccuracy) {
        lock.lock(); defer { lock.unlock() }
        self.enabled = enabled; self.status = status; self.accuracy = accuracy; calls = 0; instances = 0
    }
    public static var reads: (Int, Int) { lock.lock(); defer { lock.unlock() }; return (calls, instances) }
    public static func locationServicesEnabled() -> Bool { lock.lock(); defer { lock.unlock() }; calls += 1; return enabled }
    public init() { Self.lock.lock(); defer { Self.lock.unlock() }; Self.instances += 1 }
    public var authorizationStatus: CLAuthorizationStatus { Self.lock.lock(); defer { Self.lock.unlock() }; return Self.status }
    public var accuracyAuthorization: CLAccuracyAuthorization { Self.lock.lock(); defer { Self.lock.unlock() }; return Self.accuracy }
    // Deliberately no permission prompt, delegate, coordinate or GPS subscription API.
}
