import ActivityKit
import SwiftUI
import WidgetKit

/// The Dynamic Island and Lock Screen Live Activity. The views live in Shared/IslandViews.swift
/// so the app's Debug gallery can draw exactly the same thing.
struct SpeedLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpeedActivityAttributes.self) { context in
            let m = IslandModel(s: context.state, stale: context.isStale)
            LockScreenBanner(model: m)
                .activityBackgroundTint(IslandColor.background(m.level, live: m.live))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let m = IslandModel(s: context.state, stale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { IslandExpandedLeading(model: m) }
                DynamicIslandExpandedRegion(.trailing) { IslandExpandedTrailing(model: m) }
                DynamicIslandExpandedRegion(.bottom) { IslandExpandedBottom(model: m) }
            } compactLeading: {
                IslandCompactLeading(model: m)
            } compactTrailing: {
                IslandCompactTrailing(model: m)
            } minimal: {
                IslandMinimal(model: m)
            }
            .keylineTint(m.live ? m.speedColor : IslandColor.neutral)
        }
    }
}

private extension IslandState {
    static func preview(speed: Int, level: Int, g: Int, phase: LaunchPhase = .off,
                        landmark: Bool = false, flight: Bool = false) -> IslandState {
        var s = IslandState(speedText: "\(speed)", maxText: "71", distanceText: "12.34", unit: "mph",
                    distanceUnit: "mi", goodFix: true, speedLevel: level, maxLevel: 14,
                    gLevel: g, hasG: true, tripStart: .now.addingTimeInterval(-1395),
                    launchPhase: phase, launchStart: .now.addingTimeInterval(-4),
                    launchText: "7.8 s", launchBest: "7.8 s", launchLabel: "0–60", newBest: true)
        if landmark {
            s.poiName = "Ely Cathedral"
            s.poiDetail = "1.2 mi right · 40 s"
            s.poiTurn = 3
        }
        if flight {
            s.flightLabel = "AA 1234 · DFW → LAX"
            s.flightRemaining = "1 h 12 min"
            s.flightProgress = 58
        }
        return s
    }
}

#Preview("Island", as: .dynamicIsland(.expanded), using: SpeedActivityAttributes()) {
    SpeedLiveActivity()
} contentStates: {
    IslandState.preview(speed: 28, level: 6, g: 3)
    IslandState.preview(speed: 64, level: 13, g: 0, landmark: true)
    IslandState.preview(speed: 52, level: 10, g: -11)
    IslandState.preview(speed: 60, level: 12, g: 4, phase: .done)
    IslandState.preview(speed: 512, level: 20, g: 0, landmark: true, flight: true)
}

#Preview("Compact", as: .dynamicIsland(.compact), using: SpeedActivityAttributes()) {
    SpeedLiveActivity()
} contentStates: {
    IslandState.preview(speed: 64, level: 13, g: 0)
    IslandState.preview(speed: 52, level: 10, g: -11)
}

#Preview("Lock Screen", as: .content, using: SpeedActivityAttributes()) {
    SpeedLiveActivity()
} contentStates: {
    IslandState.preview(speed: 64, level: 13, g: 0, landmark: true)
    IslandState.preview(speed: 92, level: 18, g: 9)
}
