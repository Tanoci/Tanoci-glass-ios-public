public enum CLAuthorizationStatus {case authorizedAlways,authorizedWhenInUse,denied,restricted,notDetermined}
@MainActor public final class CLLocationManager {
    public static var status=CLAuthorizationStatus.authorizedWhenInUse
    public var authorizationStatus:CLAuthorizationStatus {Self.status}
    public init(){}
}
