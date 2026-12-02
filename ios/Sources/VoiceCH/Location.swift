import Foundation
import CoreLocation

/// GPS ir kompasas. Vieta perduodama puslapio navigator.geolocation pakaitalui (Shim).
final class Location: NSObject, CLLocationManagerDelegate {
    private let lm = CLLocationManager()
    private var watching = false, onceWaiting = false

    override init() {
        super.init()
        lm.delegate = self
        lm.desiredAccuracy = kCLLocationAccuracyBest
        lm.distanceFilter = kCLDistanceFilterNone
        lm.pausesLocationUpdatesAutomatically = false
        lm.activityType = .otherNavigation
        lm.headingFilter = 1
    }

    private var auth: CLAuthorizationStatus { lm.authorizationStatus }
    var authorized: Bool { auth == .authorizedAlways || auth == .authorizedWhenInUse }

    func requestAuth() {
        if auth == .notDetermined { lm.requestWhenInUseAuthorization() }
    }

    func setWatch(_ on: Bool) { watching = on; apply() }

    func once() {
        if let l = lm.location, -l.timestamp.timeIntervalSinceNow < 5 { deliver(l) }
        onceWaiting = true
        apply()
    }

    private func apply() {
        if watching || onceWaiting {
            if auth == .denied || auth == .restricted {
                Core.shared.js("window.__n311geoErr&&__n311geoErr(1,'Vietos leidimas neduotas')")
                onceWaiting = false
                return
            }
            requestAuth()
            guard authorized else { return }
            lm.allowsBackgroundLocationUpdates = watching
            lm.showsBackgroundLocationIndicator = watching
            lm.startUpdatingLocation()
        } else {
            lm.allowsBackgroundLocationUpdates = false
            lm.stopUpdatingLocation()
        }
    }

    private func deliver(_ l: CLLocation) {
        let p: [String: Any] = [
            "lat": l.coordinate.latitude, "lon": l.coordinate.longitude,
            "acc": l.horizontalAccuracy, "alt": l.verticalAccuracy >= 0 ? l.altitude : NSNull(),
            "altAcc": l.verticalAccuracy >= 0 ? l.verticalAccuracy : NSNull(),
            "hdg": l.course, "spd": l.speed,
            "ts": Int64(l.timestamp.timeIntervalSince1970 * 1000),
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: p), let s = String(data: d, encoding: .utf8) else { return }
        Core.shared.js("window.__n311geo&&__n311geo(\(s))")
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let l = locs.last else { return }
        deliver(l)
        if onceWaiting { onceWaiting = false; if !watching { apply() } }
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .locationUnknown { return }
        Core.shared.js("window.__n311geoErr&&__n311geoErr(2,\(Core.q(error.localizedDescription)))")
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        Core.shared.log("Vietos leidimas: \(auth.rawValue)")
        apply()
    }

    // MARK: - kompasas
    func startHeading() {
        guard CLLocationManager.headingAvailable() else { return }
        lm.startUpdatingHeading()
    }

    func stopHeading() { lm.stopUpdatingHeading() }

    func locationManager(_ m: CLLocationManager, didUpdateHeading h: CLHeading) {
        let deg = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
        let a = h.headingAccuracy
        let acc = a < 0 ? 0 : a <= 10 ? 3 : a <= 25 ? 2 : 1
        Core.shared.js(String(format: "window.nativeHeading&&nativeHeading(%.1f,%d)", deg, acc))
    }

    func locationManagerShouldDisplayHeadingCalibration(_ m: CLLocationManager) -> Bool { false }
}
