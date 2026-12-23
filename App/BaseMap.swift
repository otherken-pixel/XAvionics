import MapKit
import SwiftUI

/// Apple's map (land, water, roads, towns) under the moving map, lined up with
/// what the app draws on top of it. It needs internet the first time an area is shown.
struct BaseMap: UIViewRepresentable {
    let center: GeoPoint        // drawn in the middle of the view
    let pointsPerMile: Double
    let heading: Double         // degrees true at the top
    let height: CGFloat

    final class Coordinator {
        /// Camera distance for each metre of map height; corrected as measured.
        var factor = 1.87
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        let style = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        style.pointOfInterestFilter = .excludingAll
        style.showsTraffic = false
        map.preferredConfiguration = style
        map.overrideUserInterfaceStyle = .dark
        map.isUserInteractionEnabled = false   // the drawing on top takes the touches
        map.showsCompass = false
        map.insetsLayoutMarginsFromSafeArea = false
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        guard height > 0, pointsPerMile > 0 else { return }
        let middle = CLLocationCoordinate2D(latitude: center.lat, longitude: center.lon)
        let mileNorth = CLLocationCoordinate2D(latitude: center.lat + 1.0 / 60, longitude: center.lon)
        let metres = Double(height) / pointsPerMile * 1852

        func aim() {
            map.setCamera(MKMapCamera(lookingAtCenter: middle, fromDistance: metres * context.coordinator.factor,
                                      pitch: 0, heading: heading), animated: false)
        }
        aim()
        guard map.bounds.height > 0 else { return }
        // Measure a mile on the screen and correct the camera until it matches.
        let a = map.convert(middle, toPointTo: map), b = map.convert(mileNorth, toPointTo: map)
        let shown = Double(hypot(a.x - b.x, a.y - b.y))
        let error = shown / pointsPerMile
        if error > 0.2 && error < 5 && abs(error - 1) > 0.01 {
            context.coordinator.factor = min(max(context.coordinator.factor * error, 0.3), 8)
            aim()
        }
    }
}
