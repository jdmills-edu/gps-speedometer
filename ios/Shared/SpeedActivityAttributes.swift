#if os(iOS)
import ActivityKit
#endif
import Foundation

/// Data shared between the app and the Live Activity (Dynamic Island + Lock Screen).
/// Values are pre-formatted strings or small whole-number levels, so the widget only
/// displays them and the app pushes an update only when something visible changes
/// (GPS noise in the last decimal place would otherwise mean a push every second).
struct SpeedActivityAttributes {
    struct ContentState: Codable, Hashable {
        var speedText: String     // "54", "--"
        var maxText: String       // "71"
        var distanceText: String  // "12.34"
        var unit: String          // "mph"
        var distanceUnit: String  // "mi"
        var goodFix: Bool

        /// Speed on the gauge: 0 = stopped, 1...SpeedUnit.gaugeLevels across the full scale.
        var speedLevel: Int = 0
        var maxLevel: Int = 0
        /// Acceleration in steps of 0.05 g (+ speeding up, − braking), ±0.05 g reads as 0.
        var gLevel: Int = 0
        var hasG: Bool = false
        /// When the trip clock started (Start or Reset trip); the widget counts from it.
        var tripStart: Date = .now

        /// 0–60 timer, shown only when the app's acceleration panel is on 0–60.
        var launchPhase: LaunchPhase = .off
        var launchStart: Date?        // estimated launch while running, for a live count
        var launchText: String = ""   // "7.8 s" when done, the reason when aborted
        var launchBest: String = ""   // "7.5 s"
        var launchLabel: String = ""  // "0–60" or "0–100"
        var newBest: Bool = false

        /// Next landmark ahead (Pro), nil when there isn't one.
        var poiName: String?
        var poiDetail: String = ""   // "1.2 km right · 40 s"
        var poiTurn: Int = 0         // direction from your heading, in 15° steps, + = right

        /// The flight, train, tram or bus you're on (Pro), nil when not identified.
        var flightLabel: String?         // "AA 1234 · DFW → LAX"
        var flightRemaining: String = ""  // "1 h 12 min"
        var flightProgress: Int = -1      // 0...100, -1 when the route is unknown
        /// SF Symbol for flightLabel: nil for a plane, or a train, tram or bus symbol
        /// when the trip is on public transport ("RE 1 → Magdeburg Hbf").
        var tripIcon: String?
        /// Where your stop is on the progress bar, 0...100; -1 when none is picked.
        var destinationProgress: Int = -1
        /// The speed is an estimate (GPS can't give one): "timetable" or "motion"; nil for GPS.
        var estimate: EstimateSource?
    }
}

#if os(iOS)
// ActivityKit is iPhone-only; the watch app uses ContentState as its message payload.
extension SpeedActivityAttributes: ActivityAttributes {}
#endif

/// Where a speed came from when it isn't GPS (see Speedo/Estimates.swift). Shown
/// differently everywhere: "≈", italic, dashed gauge and route, and a badge naming it.
enum EstimateSource: String, Codable, Hashable {
    case timetable, motion

    var label: String { self == .timetable ? "Timetable" : "Motion sensors" }
    var badge: String { self == .timetable ? "Estimate · timetable" : "Estimate · motion" }
    var symbol: String { self == .timetable ? "calendar.badge.clock" : "gyroscope" }
}

enum LaunchPhase: String, Codable, Hashable {
    case off, waiting, ready, running, done, aborted
}

enum SpeedUnit: String, CaseIterable {
    case mph = "mph"
    case kmh = "km/h"
    case ms = "m/s"

    /// Multiply metres per second by this to get the unit.
    var factor: Double {
        switch self {
        case .mph: return 2.236936
        case .kmh: return 3.6
        case .ms: return 1
        }
    }

    var metersPerDistanceUnit: Double { self == .mph ? 1609.344 : 1000 }
    var distanceLabel: String { self == .mph ? "mi" : "km" }

    var next: SpeedUnit {
        let all = SpeedUnit.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    func format(_ metersPerSecond: Double?) -> String {
        guard let mps = metersPerSecond else { return "--" }
        let v = mps * factor
        if self == .ms && v < 10 { return String(format: "%.1f", v) }
        return String(Int(v.rounded()))
    }

    func formatDistance(_ meters: Double) -> String {
        String(format: "%.2f", meters / metersPerDistanceUnit)
    }

    // MARK: Live Activity gauge

    static let gaugeLevels = 20

    /// The gauge's full scale in m/s: 100 mph, 160 km/h or 45 m/s (all about 45 m/s).
    var gaugeFullScale: Double {
        switch self {
        case .mph: return 100 / 2.236936
        case .kmh: return 160 / 3.6
        case .ms: return 45
        }
    }

    /// 0 when stopped (or unknown), else 1...gaugeLevels. `scale` stretches the full scale
    /// for the way you're travelling (0.1 on foot, 6 in the air).
    func gaugeLevel(_ metersPerSecond: Double?, scale: Double = 1) -> Int {
        guard let v = metersPerSecond, v >= (scale < 0.5 ? 0.3 : 0.5) else { return 0 }
        let l = Int((v / (gaugeFullScale * scale) * Double(Self.gaugeLevels)).rounded())
        return min(Self.gaugeLevels, max(1, l))
    }
}

enum GLevel {
    static let step = 0.05
    static let limit = 20 // ±1 g

    /// Quantises a g reading; inside ±0.05 g it reads as level 0 so a parked car's GPS
    /// jitter doesn't flicker between "speeding up" and "braking".
    static func of(_ g: Double?) -> Int {
        guard let g, abs(g) >= step else { return 0 }
        return max(-limit, min(limit, Int((g / step).rounded())))
    }
}
