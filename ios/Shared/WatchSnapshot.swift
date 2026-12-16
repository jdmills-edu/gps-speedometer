import Foundation

/// What the iPhone sends the watch: the Live Activity's state (already formatted, so the
/// watch draws exactly what the Dynamic Island shows) plus whether a trip is running and
/// how you're travelling. Sent over WatchConnectivity as JSON under `WatchSnapshot.key`.
struct WatchSnapshot: Codable, Equatable {
    static let key = "snap"

    var state: SpeedActivityAttributes.ContentState
    var running: Bool
    var travelLabel: String?     // "On a train", nil when idle
    var travelSymbol: String     // SF Symbol for the travel mode
    var message: String?         // the app's status line ("Saved to Trips: …")
    var sent: Date = .now

    /// Same content, ignoring when it was sent.
    func sameContent(as other: WatchSnapshot?) -> Bool {
        guard let other else { return false }
        return state == other.state && running == other.running && travelLabel == other.travelLabel
            && travelSymbol == other.travelSymbol && message == other.message
    }

    func encoded() -> [String: Any]? {
        (try? JSONEncoder().encode(self)).map { [Self.key: $0] }
    }

    static func decode(_ dict: [String: Any]) -> WatchSnapshot? {
        guard let data = dict[key] as? Data else { return nil }
        return try? JSONDecoder().decode(WatchSnapshot.self, from: data)
    }
}

/// What the watch asks the iPhone to do. Sent as ["cmd": rawValue]; the iPhone replies
/// with a fresh snapshot.
enum WatchCommand: String {
    static let key = "cmd"
    case hello  // just send me the current state
    case start, stop, reset
    case unit   // next speed unit
}
