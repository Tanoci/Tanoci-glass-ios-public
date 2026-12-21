import SwiftUI
import CoreLocation
import FirebaseFunctions
import FirebaseAuth
import FirebaseAppCheck
import GoogleMaps
import TanosiCore

struct OverseasGoogleMap: UIViewRepresentable {
    let origin: OverseasPlace?
    let destination: OverseasPlace?
    let currentPoint: NavigationPoint?
    let route: OverseasRoute?
    let selection: OverseasPlace?
    let guidanceActive: Bool
    let headingDegrees: Double?
    let completedMeters: Int
    let recenterRequest: Int
    let routeColorSeed: Int
    let following: Bool
    let onMapDrag: () -> Void
    let onPOI: (String, String, CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPOI: onPOI, onMapDrag: onMapDrag) }

    func makeUIView(context: Context) -> GMSMapView {
        let options = GMSMapViewOptions()
        let initialPoint = currentPoint
        options.camera = initialPoint.map {
            GMSCameraPosition(latitude: $0.latitude, longitude: $0.longitude, zoom: 16)
        } ?? GMSCameraPosition(latitude: 37.5665, longitude: 126.9780, zoom: 14)
        let map = GMSMapView(options: options)
        map.delegate = context.coordinator
        map.settings.myLocationButton = false
        map.padding = UIEdgeInsets(top: 90, left: 0, bottom: 220, right: 0)
        return map
    }

    func updateUIView(_ map: GMSMapView, context: Context) {
        context.coordinator.onPOI = onPOI
        context.coordinator.onMapDrag = onMapDrag
        map.isMyLocationEnabled = false
        let displayID = "\(origin?.id ?? "current")|\(destination?.id ?? "")|\(route?.id.uuidString ?? "")|\(selection?.id ?? "")"
        if displayID != context.coordinator.displayID {
            context.coordinator.displayID = displayID
            map.clear()
            context.coordinator.completedLine = nil
            context.coordinator.lastCompletedMeters = nil
            context.coordinator.currentMarker = nil
            context.coordinator.lastMarkerPoint = nil
            context.coordinator.currentMarkerStyle = nil
            context.coordinator.crosswalkMarkers = []
            context.coordinator.crosswalkScale = nil
            context.coordinator.walkingMarkers = []
            context.coordinator.walkingScale = nil
            context.coordinator.walkingPaths = []
            context.coordinator.walkingDotMarkers = []
            context.coordinator.walkingDotsZoom = nil
            if let origin {
                let marker = GMSMarker(position: CLLocationCoordinate2D(latitude: origin.latitude, longitude: origin.longitude))
                marker.title = origin.name
                marker.iconView = Self.routePin("출발", color: UIColor(red: 39 / 255, green: 184 / 255, blue: 119 / 255, alpha: 1))
                marker.map = map
            }
            if let destination {
                let marker = GMSMarker(position: CLLocationCoordinate2D(latitude: destination.latitude, longitude: destination.longitude))
                marker.title = destination.name
                marker.iconView = Self.routePin("도착", color: UIColor(red: 239 / 255, green: 102 / 255, blue: 91 / 255, alpha: 1))
                marker.map = map
            }
            if let selection {
                let marker = GMSMarker(position: CLLocationCoordinate2D(latitude: selection.latitude, longitude: selection.longitude))
                marker.title = selection.name
                marker.map = map
            }
            if let route, !route.paths.isEmpty {
                let transitPaths = route.transitSections.compactMap(\.path)
                // Section lines replace the whole-route line only when every section has one; otherwise the
                // whole route stays underneath so a section without a line does not vanish from the map.
                let sectionsComplete = !route.transitSections.isEmpty
                    && route.transitSections.allSatisfy { ($0.path?.count() ?? 0) > 1 }
                for path in route.paths where !sectionsComplete {
                    let outline = GMSPolyline(path: path)
                    outline.strokeColor = .white
                    outline.strokeWidth = 11
                    outline.zIndex = 1
                    outline.map = map
                    let line = GMSPolyline(path: path)
                    line.strokeColor = UIColor(red: 18 / 255, green: 103 / 255, blue: 237 / 255, alpha: 1)
                    line.strokeWidth = 8
                    line.zIndex = 2
                    line.map = map
                    Self.addRouteCaps(path, color: line.strokeColor, to: map)
                    Self.addDirectionChevrons(path, to: map)
                }
                if !transitPaths.isEmpty {
                    for (sectionIndex, section) in route.transitSections.enumerated() {
                        guard let path = section.path, path.count() > 1 else { continue }
                        if let lineName = section.lineName {
                            let outline = GMSPolyline(path: path)
                            outline.strokeColor = .white
                            outline.strokeWidth = 11
                            outline.map = map
                            let line = GMSPolyline(path: path)
                            let color = Self.transitUIColor(routeColorSeed + sectionIndex)
                            line.strokeColor = color
                            line.strokeWidth = 8
                            line.zIndex = 2
                            line.map = map
                            Self.addRouteCaps(path, color: color, to: map)
                            let marker = GMSMarker(position: path.coordinate(at: 0))
                            marker.iconView = Self.routePin(lineName, color: color)
                            marker.zIndex = 6
                            marker.tracksViewChanges = false
                            marker.map = map
                            Self.addDirectionChevrons(path, to: map)
                        } else {
                            context.coordinator.walkingPaths.append(path)
                            let marker = GMSMarker(position: path.coordinate(at: 0))
                            marker.iconView = Self.walkingBadge()
                            marker.zIndex = 6
                            marker.tracksViewChanges = false
                            marker.map = map
                        }
                    }
                }
                for cue in route.guidanceSteps where cue.isCrosswalk {
                    let marker = GMSMarker(position: cue.end)
                    marker.zIndex = 7
                    marker.map = map
                    context.coordinator.crosswalkMarkers.append(marker)
                }
                context.coordinator.updateCrosswalkIcons(zoom: map.camera.zoom)
                context.coordinator.updateWalkingIcons(zoom: map.camera.zoom)
                context.coordinator.updateWalkingDots(zoom: map.camera.zoom, mapView: map)
                if route.transitSections.isEmpty {
                    let completed = GMSPolyline(path: GMSMutablePath())
                    completed.strokeColor = UIColor(red: 0.54, green: 0.56, blue: 0.60, alpha: 1)
                    completed.strokeWidth = 8
                    completed.zIndex = 3
                    completed.map = map
                    context.coordinator.completedLine = completed
                }
                if let first = route.paths.first {
                    let bounds = route.paths.dropFirst().reduce(GMSCoordinateBounds(path: first)) {
                        $0.includingPath($1)
                    }
                    map.animate(with: GMSCameraUpdate.fit(bounds, withPadding: 72))
                }
            } else if let destination {
                map.animate(toLocation: CLLocationCoordinate2D(latitude: destination.latitude, longitude: destination.longitude))
                map.animate(toZoom: 16)
            }
        }
        if let route, let completed = context.coordinator.completedLine,
           context.coordinator.lastCompletedMeters != completedMeters {
            completed.path = Self.completedPath(route.paths,
                fraction: Double(max(0, min(completedMeters, route.distanceMeters))) /
                    Double(max(1, route.distanceMeters)))
            context.coordinator.lastCompletedMeters = completedMeters
        }
        if recenterRequest != context.coordinator.recenterRequest || !context.coordinator.centered {
            context.coordinator.recenterRequest = recenterRequest
            if let currentPoint {
                let camera = GMSCameraPosition(latitude: currentPoint.latitude, longitude: currentPoint.longitude, zoom: 16)
                if context.coordinator.centered {
                    map.animate(to: camera)
                } else {
                    map.camera = camera
                }
                context.coordinator.centered = true
                context.coordinator.lastFollowPoint = currentPoint
            }
        } else if following, let currentPoint, context.coordinator.lastFollowPoint != currentPoint {
            map.animate(toLocation: CLLocationCoordinate2D(latitude: currentPoint.latitude, longitude: currentPoint.longitude))
            context.coordinator.lastFollowPoint = currentPoint
        }
        if let currentPoint {
            let marker = context.coordinator.currentMarker ?? GMSMarker()
            if context.coordinator.lastMarkerPoint != currentPoint {
                marker.position = CLLocationCoordinate2D(latitude: currentPoint.latitude, longitude: currentPoint.longitude)
                context.coordinator.lastMarkerPoint = currentPoint
            }
            let routeHeading = guidanceActive ? route.flatMap { Self.nearestRouteHeading($0.paths, to: currentPoint) } : nil
            let displayHeading = headingDegrees ?? routeHeading
            let markerStyle = Coordinator.CurrentMarkerStyle(navigating: guidanceActive, heading: displayHeading != nil)
            if context.coordinator.currentMarkerStyle != markerStyle {
                marker.iconView = Self.currentLocationIcon(navigating: guidanceActive, heading: displayHeading != nil)
                marker.tracksViewChanges = false
                context.coordinator.currentMarkerStyle = markerStyle
            }
            let rotation = displayHeading ?? 0
            if abs(marker.rotation - rotation) > 2 { marker.rotation = rotation }
            marker.groundAnchor = CGPoint(x: 0.5, y: 0.5)
            marker.zIndex = 11
            if context.coordinator.currentMarker == nil { marker.map = map }
            context.coordinator.currentMarker = marker
        } else {
            context.coordinator.currentMarker?.map = nil
            context.coordinator.currentMarker = nil
            context.coordinator.lastMarkerPoint = nil
            context.coordinator.currentMarkerStyle = nil
        }
    }

    final class Coordinator: NSObject, GMSMapViewDelegate {
        struct CurrentMarkerStyle: Equatable {
            let navigating: Bool
            let heading: Bool
        }

        var onPOI: (String, String, CLLocationCoordinate2D) -> Void
        var onMapDrag: () -> Void
        var displayID = ""
        var recenterRequest = 0
        var centered = false
        var lastFollowPoint: NavigationPoint?
        var completedLine: GMSPolyline?
        var lastCompletedMeters: Int?
        var currentMarker: GMSMarker?
        var lastMarkerPoint: NavigationPoint?
        var currentMarkerStyle: CurrentMarkerStyle?
        var crosswalkMarkers: [GMSMarker] = []
        var crosswalkScale: CGFloat?
        var walkingMarkers: [GMSMarker] = []
        var walkingScale: CGFloat?
        var walkingPaths: [GMSPath] = []
        var walkingDotMarkers: [GMSMarker] = []
        var walkingDotsZoom: Float?

        init(onPOI: @escaping (String, String, CLLocationCoordinate2D) -> Void,
             onMapDrag: @escaping () -> Void) {
            self.onPOI = onPOI
            self.onMapDrag = onMapDrag
        }

        func mapView(_ mapView: GMSMapView, willMove gesture: Bool) {
            if gesture { onMapDrag() }
        }

        func mapView(_ mapView: GMSMapView, didTapPOIWithPlaceID placeID: String, name: String, location: CLLocationCoordinate2D) {
            onPOI(placeID, name, location)
        }

        func mapView(_ mapView: GMSMapView, didChange position: GMSCameraPosition) {
            updateCrosswalkIcons(zoom: position.zoom)
            updateWalkingIcons(zoom: position.zoom)
            updateWalkingDots(zoom: position.zoom, mapView: mapView)
        }

        func updateCrosswalkIcons(zoom: Float) {
            guard !crosswalkMarkers.isEmpty else { return }
            let scale = CGFloat(min(1.15, max(0.5, pow(2.0, Double(zoom) - 16))))
            let steppedScale = (scale * 4).rounded() / 4
            guard crosswalkScale != steppedScale else { return }
            crosswalkScale = steppedScale
            for marker in crosswalkMarkers {
                marker.iconView = OverseasGoogleMap.crosswalkIcon(scale: steppedScale)
            }
        }

        func updateWalkingIcons(zoom: Float) {
            guard !walkingMarkers.isEmpty else { return }
            let scale = CGFloat(min(1, max(0.6, pow(2.0, 16 - Double(zoom)))))
            let steppedScale = (scale * 4).rounded() / 4
            guard walkingScale != steppedScale else { return }
            walkingScale = steppedScale
            for marker in walkingMarkers {
                marker.iconView = OverseasGoogleMap.walkingBadge(scale: steppedScale)
            }
        }

        func updateWalkingDots(zoom: Float, mapView: GMSMapView) {
            guard !walkingPaths.isEmpty else { return }
            let steppedZoom = (zoom * 4).rounded() / 4
            guard walkingDotsZoom != steppedZoom else { return }
            walkingDotsZoom = steppedZoom
            walkingDotMarkers.forEach { $0.map = nil }
            walkingDotMarkers.removeAll(keepingCapacity: true)

            let spacingPoints = min(20.0, max(14.0, 14.0 + (Double(steppedZoom) - 13.0) * 2.0))
            let markerSpacing = spacingPoints * 156_543.03392 / pow(2.0, Double(steppedZoom))
            for path in walkingPaths {
                guard path.count() > 1 else { continue }
                let latitude = path.coordinate(at: 0).latitude * .pi / 180
                let spacing = max(8, markerSpacing * abs(cos(latitude)))
                var distanceTravelled = 0.0
                var nextMarkerDistance = spacing
                for index in 0..<(Int(path.count()) - 1) {
                    let start = path.coordinate(at: UInt(index))
                    let end = path.coordinate(at: UInt(index + 1))
                    let segmentDistance = CLLocation(latitude: start.latitude, longitude: start.longitude)
                        .distance(from: CLLocation(latitude: end.latitude, longitude: end.longitude))
                    guard segmentDistance > 0 else { continue }
                    while distanceTravelled + segmentDistance >= nextMarkerDistance,
                          walkingDotMarkers.count < 500 {
                        let fraction = (nextMarkerDistance - distanceTravelled) / segmentDistance
                        let marker = GMSMarker(position: CLLocationCoordinate2D(
                            latitude: start.latitude + (end.latitude - start.latitude) * fraction,
                            longitude: start.longitude + (end.longitude - start.longitude) * fraction))
                        marker.iconView = OverseasGoogleMap.walkingDotIcon()
                        marker.zIndex = 4
                        marker.tracksViewChanges = false
                        marker.map = mapView
                        walkingDotMarkers.append(marker)
                        nextMarkerDistance += spacing
                    }
                    distanceTravelled += segmentDistance
                    if walkingDotMarkers.count >= 500 { break }
                }
                if walkingDotMarkers.count >= 500 { break }
            }
        }
    }

    private static func routePin(_ title: String, color: UIColor) -> UIView {
        let label = UILabel()
        label.text = title
        label.textColor = .white
        label.font = .boldSystemFont(ofSize: 12)
        label.textAlignment = .center
        label.backgroundColor = color
        label.layer.cornerRadius = 8
        label.clipsToBounds = true
        label.frame = CGRect(x: 0, y: 0, width: 42, height: 32)
        return label
    }

    private static func transitUIColor(_ index: Int) -> UIColor {
        [.systemOrange, .systemGreen, .systemBlue, .systemPurple, .systemPink][index % 5]
    }

    private static func walkingBadge(scale: CGFloat = 1) -> UIView {
        let size = 30 * scale
        let inset = 7 * scale
        let badge = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        badge.backgroundColor = UIColor(red: 0.09, green: 0.45, blue: 0.98, alpha: 1)
        badge.layer.cornerRadius = size / 2
        let icon = UIImageView(image: UIImage(systemName: "figure.walk")?.withTintColor(.white, renderingMode: .alwaysOriginal))
        icon.contentMode = .scaleAspectFit
        icon.frame = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        badge.addSubview(icon)
        return badge
    }

    private static func addDirectionChevrons(_ path: GMSPath, to map: GMSMapView) {
        let count = Int(path.count())
        guard count > 3 else { return }
        for index in stride(from: 2, to: count - 1, by: max(4, count / 10)) {
            let previous = path.coordinate(at: UInt(index - 1))
            let next = path.coordinate(at: UInt(index + 1))
            let marker = GMSMarker(position: path.coordinate(at: UInt(index)))
            let chevron = UILabel(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
            chevron.text = "⌃"
            chevron.textColor = .white
            chevron.font = .boldSystemFont(ofSize: 20)
            chevron.textAlignment = .center
            marker.iconView = chevron
            marker.rotation = atan2((next.longitude - previous.longitude) * cos(previous.latitude * .pi / 180), next.latitude - previous.latitude) * 180 / .pi
            marker.zIndex = 6
            marker.tracksViewChanges = false
            marker.map = map
        }
    }

    private static func addRouteCaps(_ path: GMSPath, color: UIColor, to map: GMSMapView) {
        guard path.count() > 1 else { return }
        for index in [UInt(0), path.count() - 1] {
            let marker = GMSMarker(position: path.coordinate(at: index))
            let cap = UIView(frame: CGRect(x: 0, y: 0, width: 11, height: 11))
            cap.backgroundColor = color
            cap.layer.cornerRadius = 5.5
            cap.layer.borderColor = UIColor.white.cgColor
            cap.layer.borderWidth = 1.5
            marker.iconView = cap
            marker.zIndex = 3
            marker.tracksViewChanges = false
            marker.map = map
        }
    }

    private static func walkingDotIcon() -> UIView {
        let dot = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 8))
        dot.backgroundColor = UIColor(red: 0.09, green: 0.45, blue: 0.98, alpha: 1)
        dot.layer.cornerRadius = 4
        dot.layer.borderColor = UIColor.white.cgColor
        dot.layer.borderWidth = 1.5
        return dot
    }

    private static func crosswalkIcon(scale: CGFloat) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 24 * scale, height: 22 * scale))
        view.backgroundColor = .white
        view.layer.cornerRadius = 5.5 * scale
        view.layer.borderWidth = 1.3 * scale
        view.layer.borderColor = UIColor.darkGray.cgColor
        for x in [CGFloat(4.5), 9, 13.5, 18] {
            let bar = UIView(frame: CGRect(x: x * scale, y: 4.5 * scale, width: 2.3 * scale, height: 13 * scale))
            bar.backgroundColor = .darkGray
            view.addSubview(bar)
        }
        return view
    }

    private static func currentLocationIcon(navigating: Bool, heading: Bool) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 36, height: 36))
        view.backgroundColor = UIColor(red: 0.09, green: 0.45, blue: 0.98, alpha: 0.16)
        view.layer.cornerRadius = 18
        let disc = UIView(frame: navigating ? CGRect(x: 2, y: 2, width: 32, height: 32)
                           : CGRect(x: 9.5, y: 9.5, width: 17, height: 17))
        disc.backgroundColor = UIColor(red: 0.09, green: 0.45, blue: 0.98, alpha: 1)
        disc.layer.cornerRadius = navigating ? 16 : 8.5
        disc.layer.borderWidth = 2
        disc.layer.borderColor = UIColor.white.cgColor
        if !navigating && heading {
            let arrow = CAShapeLayer()
            arrow.frame = view.bounds
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 16, y: 1))
            path.addQuadCurve(to: CGPoint(x: 17.2, y: 2.2), controlPoint: CGPoint(x: 16.8, y: 1))
            path.addLine(to: CGPoint(x: 22, y: 15.5))
            path.addQuadCurve(to: CGPoint(x: 21, y: 16.5), controlPoint: CGPoint(x: 22.5, y: 16.9))
            path.addLine(to: CGPoint(x: 16.6, y: 14))
            path.addQuadCurve(to: CGPoint(x: 15.4, y: 14), controlPoint: CGPoint(x: 16, y: 13.7))
            path.addLine(to: CGPoint(x: 11, y: 16.5))
            path.addQuadCurve(to: CGPoint(x: 10, y: 15.5), controlPoint: CGPoint(x: 9.5, y: 16.9))
            path.addLine(to: CGPoint(x: 14.8, y: 2.2))
            path.addQuadCurve(to: CGPoint(x: 16, y: 1), controlPoint: CGPoint(x: 15.2, y: 1))
            path.close()
            path.apply(CGAffineTransform(scaleX: 1.125, y: 1.125))
            arrow.path = path.cgPath
            arrow.fillColor = disc.backgroundColor?.cgColor
            arrow.strokeColor = UIColor.white.cgColor
            arrow.lineWidth = 1.8
            arrow.lineJoin = .round
            arrow.lineCap = .round
            view.layer.addSublayer(arrow)
        }
        view.addSubview(disc)
        if navigating {
            let arrow = UIImageView(frame: CGRect(x: 7, y: 7, width: 22, height: 22))
            arrow.image = UIImage(systemName: "location.north.fill")?.withTintColor(.white, renderingMode: .alwaysOriginal)
            arrow.contentMode = .scaleAspectFit
            view.addSubview(arrow)
        }
        return view
    }

    private static func nearestRouteHeading(_ paths: [GMSPath], to point: NavigationPoint) -> Double? {
        let current = CLLocation(latitude: point.latitude, longitude: point.longitude)
        var nearest: (distance: CLLocationDistance, heading: Double)?
        for path in paths where path.count() > 1 {
            for index in 0..<(Int(path.count()) - 1) {
                let start = path.coordinate(at: UInt(index))
                let end = path.coordinate(at: UInt(index + 1))
                let distance = current.distance(from: CLLocation(latitude: start.latitude, longitude: start.longitude))
                if let nearest, distance >= nearest.distance { continue }
                let east = (end.longitude - start.longitude) * cos(start.latitude * .pi / 180)
                let north = end.latitude - start.latitude
                guard east != 0 || north != 0 else { continue }
                nearest = (distance, atan2(east, north) * 180 / .pi)
            }
        }
        return nearest?.heading
    }

    private static func completedPath(_ paths: [GMSPath], fraction: Double) -> GMSPath {
        let coordinates = paths.flatMap { path in
            (0..<Int(path.count())).map { path.coordinate(at: UInt($0)) }
        }
        let result = GMSMutablePath()
        guard fraction > 0, let first = coordinates.first else { return result }
        let lengths = zip(coordinates, coordinates.dropFirst()).map { pair in
            CLLocation(latitude: pair.0.latitude, longitude: pair.0.longitude)
                .distance(from: CLLocation(latitude: pair.1.latitude, longitude: pair.1.longitude))
        }
        let limit = lengths.reduce(0, +) * fraction
        var covered = 0.0
        result.add(first)
        for (index, length) in lengths.enumerated() {
            if covered + length > limit { break }
            result.add(coordinates[index + 1])
            covered += length
        }
        return result
    }
}
