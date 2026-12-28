// IP Switcher – WLAN-Name lesen (macOS gibt ihn nur mit Ortungsdienst-Erlaubnis frei)

import Foundation
import CoreWLAN
import CoreLocation

final class WiFi: NSObject, CLLocationManagerDelegate {
    static let shared = WiFi()     // zuerst auf dem Hauptthread benutzen

    private let manager = CLLocationManager()
    private var asked = false

    override init() {
        super.init()
        manager.delegate = self
    }

    var denied: Bool {
        let s = manager.authorizationStatus
        return s == .denied || s == .restricted
    }

    func requestAuthorization() {
        guard manager.authorizationStatus == .notDetermined, !asked else { return }
        asked = true
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        manager.stopUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        manager.stopUpdatingLocation()
    }

    func currentSSID() -> String? {
        let s = CWWiFiClient.shared().interface()?.ssid()
        return (s ?? "").isEmpty ? nil : s
    }
}
