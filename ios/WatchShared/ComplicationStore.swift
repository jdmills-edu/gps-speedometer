import Foundation
import WidgetKit

/// What the watch-face complication shows, written by the watch app into the App Group
/// they share (group.<prefix>.lancetta) and read by the complication's timeline.
struct ComplicationState: Codable, Equatable {
    var state: SpeedActivityAttributes.ContentState
    var running: Bool
    var travelSymbol: String
    var travelLabel: String?
    var updated: Date

    /// Changes worth spending a complication reload on straight away (the budget is small:
    /// speed alone refreshes at most once a minute).
    func differsMuch(from o: ComplicationState) -> Bool {
        running != o.running || travelLabel != o.travelLabel || state.unit != o.state.unit
            || state.flightLabel != o.state.flightLabel || state.flightRemaining != o.state.flightRemaining
            || state.destinationProgress != o.state.destinationProgress
    }
}

enum ComplicationStore {
    /// Kept from the launcher-only complication, so faces that already have it keep it.
    static let kind = "LancettaLauncher"
    /// How long a speed stays on the face before it reads "--".
    static let freshFor: TimeInterval = 120

    static var group: String? {
        guard let g = Bundle.main.object(forInfoDictionaryKey: "LancettaAppGroup") as? String,
              !g.isEmpty, !g.contains("$(") else { return nil }
        return g
    }

    private static var defaults: UserDefaults? { group.flatMap(UserDefaults.init(suiteName:)) }
    private static let key = "complication"

    static func load() -> ComplicationState? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ComplicationState.self, from: data)
    }

    static func save(_ s: ComplicationState) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        defaults?.set(data, forKey: key)
    }

    static func reload() { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
}
