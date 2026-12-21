import SwiftUI
import CoreLocation
import FirebaseFunctions
import FirebaseAuth
import FirebaseAppCheck
import GoogleMaps
import TanosiCore

@MainActor final class OverseasVisualRouteTracker: NSObject, CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var onFix: ((NavigationPoint, Double?) -> Void)?
    private var onFailure: (() -> Void)?

    func start(mode: OverseasTravelMode, onFix: @escaping (NavigationPoint, Double?) -> Void,
               onFailure: @escaping () -> Void) throws {
        stop()
        let next = CLLocationManager()
        guard CLLocationManager.locationServicesEnabled(),
              next.authorizationStatus == .authorizedWhenInUse || next.authorizationStatus == .authorizedAlways else {
            throw NavigationFailure.locationDenied
        }
        manager = next
        self.onFix = onFix
        self.onFailure = onFailure
        next.delegate = self
        next.desiredAccuracy = kCLLocationAccuracyBest
        next.distanceFilter = kCLDistanceFilterNone
        next.activityType = .otherNavigation
        next.pausesLocationUpdatesAutomatically = false
        next.startUpdatingLocation()
    }

    func stop() {
        manager?.delegate = nil
        manager?.stopUpdatingLocation()
        manager = nil
        onFix = nil
        onFailure = nil
    }

    func locationManager(_ source: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard source === manager, let fix = locations.last,
              fix.horizontalAccuracy > 0, fix.horizontalAccuracy <= 100,
              abs(fix.timestamp.timeIntervalSinceNow) <= 10,
              let point = try? NavigationPoint(latitude: fix.coordinate.latitude,
                                               longitude: fix.coordinate.longitude) else { return }
        onFix?(point, fix.course >= 0 ? fix.course : nil)
    }

    func locationManager(_ source: CLLocationManager, didFailWithError error: Error) {
        guard source === manager, (error as? CLError)?.code != .locationUnknown else { return }
        let failed = onFailure
        stop()
        failed?()
    }

    func locationManagerDidChangeAuthorization(_ source: CLLocationManager) {
        guard source === manager,
              source.authorizationStatus != .authorizedWhenInUse,
              source.authorizationStatus != .authorizedAlways else { return }
        let failed = onFailure
        stop()
        failed?()
    }
}

struct OverseasDestinationPin: View {
    var body: some View {
        ZStack(alignment: .top) {
            Path { path in
                path.move(to: CGPoint(x: 9, y: 23))
                path.addCurve(to: CGPoint(x: 1, y: 9), control1: CGPoint(x: 5, y: 17), control2: CGPoint(x: 1, y: 13))
                path.addArc(center: CGPoint(x: 9, y: 9), radius: 8,
                            startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                path.addCurve(to: CGPoint(x: 9, y: 23), control1: CGPoint(x: 17, y: 13), control2: CGPoint(x: 13, y: 17))
            }
            .fill(Color(red: 239 / 255, green: 102 / 255, blue: 91 / 255))
            Circle().fill(.white).frame(width: 5, height: 5).offset(y: 6.5)
        }
        .frame(width: 18, height: 23)
        .accessibilityHidden(true)
    }
}

enum OverseasTravelMode: String, CaseIterable, Identifiable {
    case walk = "WALK", transit = "TRANSIT"
    var id: String { rawValue }
    var title: String {
        switch self { case .walk: "도보"; case .transit: "대중교통" }
    }
    var icon: String {
        switch self { case .walk: "figure.walk"; case .transit: "tram.fill" }
    }
    var mapsValue: String {
        switch self { case .walk: "walking"; case .transit: "transit" }
    }
}
