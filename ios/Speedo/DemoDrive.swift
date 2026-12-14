#if DEBUG
import CoreLocation
import UIKit

/// Simulator test drive, for checking the screen without driving. Debug builds only.
///
///     xcrun simctl privacy <sim> grant location-always <bundle id>   # once, skips the prompt
///     xcrun simctl location <sim> clear                              # no simulated route mixed in
///     SIMCTL_CHILD_SPEEDO_DEMO=1 SIMCTL_CHILD_SPEEDO_ACCEL=t xcrun simctl launch <sim> <bundle id>
///
/// Presses Start a second after launch (once the app is frontmost, as a real tap would be),
/// then feeds one made-up fix a second: 3 s stopped, a 0.35 g launch to about 70 mph, cruise,
/// a 0.55 g stop. SPEEDO_ACCEL picks the panel: g (live g) or t (0–60 timer).
/// SPEEDO_LANDSCAPE=1 turns the screen sideways.
enum DemoDrive {
    static func startIfRequested(_ tracker: SpeedTracker) {
        let env = ProcessInfo.processInfo.environment
        guard env["SPEEDO_DEMO"] != nil else { return }
        if let mode = env["SPEEDO_ACCEL"].flatMap(AccelMode.init(rawValue:)) { tracker.accelMode = mode }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if env["SPEEDO_LANDSCAPE"] != nil,
               let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
            }
            if !tracker.isRunning { tracker.start() }
            drive(tracker)
        }
    }

    private static func drive(_ tracker: SpeedTracker) {
        let start = Date()
        var coordinate = CLLocationCoordinate2D(latitude: 40.7606, longitude: -113.8930) // Bonneville Salt Flats
        let manager = CLLocationManager()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            let elapsed = Date().timeIntervalSince(start)
            guard elapsed < 40 else { timer.invalidate(); return }
            let v = speed(at: elapsed)
            coordinate.longitude += v / (111_320 * cos(coordinate.latitude * .pi / 180)) // 1 s due east
            let fix = CLLocation(coordinate: coordinate, altitude: 200, horizontalAccuracy: 6, verticalAccuracy: 8,
                                 course: v > 0.5 ? 90 : -1, speed: v, timestamp: Date())
            tracker.locationManager(manager, didUpdateLocations: [fix])
        }
    }

    private static func speed(at s: Double) -> Double {
        let g = AccelRules.g, launch = 3.4, brake = 16.0
        if s <= launch { return 0 }
        if s < brake { return min(31, 0.35 * g * (s - launch)) }
        return max(0, 31 - 0.55 * g * (s - brake))
    }
}
#endif
