import CoreLocation
import MapKit
import SwiftUI
import UIKit

// The range-test map. It wraps MapKit's MKMapView rather than SwiftUI's Map,
// because SwiftUI's Map lives in a cross-import module (_MapKit_SwiftUI) that
// xtool's builds don't load. Plain MapKit + UIKit always works.

/// One ping on the map: a coloured dot.
final class PingAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?
    let color: UIColor

    init(_ r: PingRecord, at c: CLLocationCoordinate2D) {
        coordinate = c
        title = "Ping \(r.seq)"
        if r.answered {
            subtitle = "answered" + (r.vaultSNR.map { String(format: ", vault heard SNR %.1f dB", $0) } ?? "")
            color = UIColor.systemGreen
        } else if r.sent {
            subtitle = "no answer"
            color = UIColor.systemRed
        } else {
            subtitle = "not sent"
            color = UIColor.systemGray
        }
        super.init()
    }
}

/// The Seed Vault's spot.
final class VaultAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?

    init(_ c: CLLocationCoordinate2D) {
        coordinate = c
        title = "Seed Vault"
        super.init()
    }
}

struct RangeMap: UIViewRepresentable {
    let run: RangeRun?
    let vault: CLLocationCoordinate2D?

    func makeCoordinator() -> MapCoordinator {
        return MapCoordinator()
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.showsCompass = true
        map.showsScale = true
        map.pointOfInterestFilter = .excludingAll
        map.userTrackingMode = .follow

        let button = MKUserTrackingButton(mapView: map)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.85)
        button.layer.cornerRadius = 6
        map.addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: map.trailingAnchor, constant: -10),
            button.bottomAnchor.constraint(equalTo: map.bottomAnchor, constant: -10),
        ])
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let old = map.annotations.filter { !($0 is MKUserLocation) }
        map.removeAnnotations(old)

        var added: [MKAnnotation] = []
        if let v = vault {
            added.append(VaultAnnotation(v))
        }
        for r in run?.records ?? [] {
            if let c = r.coordinate {
                added.append(PingAnnotation(r, at: c))
            }
        }
        map.addAnnotations(added)

        // Frame the test once, when it first has something to show; after
        // that, leave the view where the person put it.
        let key = run?.id.uuidString ?? "none"
        if context.coordinator.framedRun != key && !added.isEmpty {
            context.coordinator.framedRun = key
            map.showAnnotations(added, animated: false)
        }
    }
}

@MainActor
final class MapCoordinator: NSObject, MKMapViewDelegate {
    var framedRun: String?

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if annotation is MKUserLocation {
            return nil
        }
        if let ping = annotation as? PingAnnotation {
            let id = "ping"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                ?? MKAnnotationView(annotation: ping, reuseIdentifier: id)
            view.annotation = ping
            view.image = MapCoordinator.dot(ping.color)
            view.canShowCallout = true
            return view
        }
        let id = "vault"
        let marker = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
            ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
        marker.annotation = annotation
        marker.markerTintColor = UIColor(red: 0.31, green: 0.60, blue: 0.36, alpha: 1)
        marker.glyphImage = UIImage(systemName: "leaf.fill")
        marker.canShowCallout = true
        return marker
    }

    /// A small coloured dot with a white ring.
    static func dot(_ color: UIColor) -> UIImage {
        let size = CGSize(width: 14, height: 14)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 14, height: 14))
            color.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 2, y: 2, width: 10, height: 10))
        }
    }
}
