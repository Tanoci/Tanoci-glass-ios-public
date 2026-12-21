import Foundation
public enum CLAuthorizationStatus { case notDetermined, restricted, denied, authorizedAlways, authorizedWhenInUse }
public enum CLAccuracyAuthorization { case fullAccuracy, reducedAccuracy }
public let kCLLocationAccuracyBest = 1.0
public let kCLLocationAccuracyHundredMeters = 100.0
public let kCLDistanceFilterNone = -1.0
public struct CLLocationCoordinate2D { public let latitude: Double, longitude: Double }
public final class CLLocation {
    public let coordinate: CLLocationCoordinate2D, horizontalAccuracy: Double, timestamp: Date
    public init(latitude: Double = 37, longitude: Double = 127, accuracy: Double = 20, age: Double = 0) {
        coordinate = .init(latitude: latitude, longitude: longitude); horizontalAccuracy = accuracy; timestamp = Date().addingTimeInterval(-age)
    }
}
public struct CLError: Error {
    public enum Code { case locationUnknown, denied, network }
    public let code: Code
    public init(_ code: Code) { self.code = code }
}
@MainActor public protocol CLLocationManagerDelegate: AnyObject {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager)
    func locationManager(_ manager: CLLocationManager, didUpdateLocations: [CLLocation])
    func locationManager(_ manager: CLLocationManager, didFailWithError: Error)
}
@MainActor public final class CLLocationManager {
    nonisolated(unsafe) public static var enabled = true
    public static var status = CLAuthorizationStatus.authorizedWhenInUse, accuracy = CLAccuracyAuthorization.fullAccuracy
    public static var instances: [CLLocationManager] = []
    public static var lastFix: CLLocation?
    public var location: CLLocation? { Self.lastFix }
    nonisolated(unsafe) public static var serviceProbe: (() -> Void)?
    nonisolated public static func locationServicesEnabled() -> Bool { serviceProbe?(); return enabled }
    public weak var delegate: (any CLLocationManagerDelegate)?
    public var authorizationStatus: CLAuthorizationStatus, accuracyAuthorization: CLAccuracyAuthorization
    public var desiredAccuracy = 0.0, distanceFilter = 0.0
    public enum ActivityType {case fitness}
    public var activityType=ActivityType.fitness
    public var pausesLocationUpdatesAutomatically=true, allowsBackgroundLocationUpdates=false, showsBackgroundLocationIndicator=false
    public var starts = 0, stops = 0, prompts = 0
    public init() { authorizationStatus = Self.status; accuracyAuthorization = Self.accuracy; Self.instances.append(self) }
    public func requestWhenInUseAuthorization() { prompts += 1 }
    public func startUpdatingLocation() { starts += 1 }
    public func stopUpdatingLocation() { stops += 1 }
    public func authorize(_ status: CLAuthorizationStatus) { authorizationStatus = status; delegate?.locationManagerDidChangeAuthorization(self) }
    public func send(_ values: [CLLocation]) { delegate?.locationManager(self, didUpdateLocations: values) }
}
public final class CLPlacemark {
    public var location: CLLocation? = CLLocation()
    public var isoCountryCode: String? = "KR", country: String? = "대한민국", administrativeArea: String? = "서울특별시"
    public var subAdministrativeArea: String? = "강남구", locality: String? = "서울특별시", subLocality: String? = "역삼동", thoroughfare: String? = "테헤란로"
    // These fields deliberately cannot be accessed by the production adapter.
    public init() {}
}
@MainActor public final class CLGeocoder {
    public static var instances: [CLGeocoder] = []
    public var callback: (([CLPlacemark]?, Error?) -> Void)?, location: CLLocation?, locale: Locale?, cancels = 0
    public var address: String?
    public init() { Self.instances.append(self) }
    public func reverseGeocodeLocation(_ location: CLLocation, preferredLocale: Locale?, completionHandler: @escaping ([CLPlacemark]?, Error?) -> Void) {
        self.location = location; locale = preferredLocale; callback = completionHandler
    }
    public func cancelGeocode() { cancels += 1 }
    public func geocodeAddressString(_ address: String, in region: CLRegion?, preferredLocale: Locale?, completionHandler: @escaping ([CLPlacemark]?, Error?) -> Void) {
        self.address = address; locale = preferredLocale; callback = completionHandler
    }
}
public final class CLRegion {}
