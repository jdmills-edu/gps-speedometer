import ActivityKit
import SwiftUI
import WidgetKit

struct SpeedLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpeedActivityAttributes.self) { context in
            LockScreenView(state: context.state, stale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            let speed = context.isStale ? "--" : s.speedText
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    MiniStat(label: "Max", value: s.maxText, unit: s.unit)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    MiniStat(label: "Distance", value: s.distanceText, unit: s.distanceUnit)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(speed)
                            .font(.system(size: 46, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text(s.unit)
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if !s.goodFix || context.isStale {
                        Label(context.isStale ? "No recent GPS updates" : "Weak GPS signal",
                              systemImage: "location.slash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: "speedometer")
                    .foregroundStyle(Color.speedoRed)
            } compactTrailing: {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(speed)
                        .font(.system(.body, design: .rounded).weight(.bold))
                        .monospacedDigit()
                    Text(s.unit)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } minimal: {
                Text(speed)
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
            }
            .keylineTint(Color.speedoRed)
        }
    }
}

private struct MiniStat: View {
    let label: String
    let value: String
    let unit: String

    var body: some View {
        VStack(alignment: .center, spacing: 0) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private struct LockScreenView: View {
    let state: SpeedActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(stale ? "--" : state.speedText)
                    .font(.system(size: 56, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(state.unit)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("Max \(state.maxText) \(state.unit)")
                Text("\(state.distanceText) \(state.distanceUnit)")
                if stale {
                    Text("No recent GPS").foregroundStyle(Color.speedoRed)
                }
            }
            .font(.subheadline.weight(.medium))
            .monospacedDigit()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

#Preview("Island", as: .dynamicIsland(.expanded), using: SpeedActivityAttributes()) {
    SpeedLiveActivity()
} contentStates: {
    SpeedActivityAttributes.ContentState(speedText: "54", maxText: "71", distanceText: "12.34",
                                         unit: "mph", distanceUnit: "mi", goodFix: true)
}

#Preview("Lock Screen", as: .content, using: SpeedActivityAttributes()) {
    SpeedLiveActivity()
} contentStates: {
    SpeedActivityAttributes.ContentState(speedText: "54", maxText: "71", distanceText: "12.34",
                                         unit: "mph", distanceUnit: "mi", goodFix: true)
}
