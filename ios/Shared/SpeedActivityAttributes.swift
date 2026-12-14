import ActivityKit
import Foundation

/// Data shared between the app and the Live Activity (Dynamic Island + Lock Screen).
/// Values are pre-formatted strings, so the widget only displays them and the app
/// pushes an update only when something visible actually changes.
struct SpeedActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var speedText: String     // "54", "--"
        var maxText: String       // "71"
        var distanceText: String  // "12.34"
        var unit: String          // "mph"
        var distanceUnit: String  // "mi"
        var goodFix: Bool
    }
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
}
