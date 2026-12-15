import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var t: SpeedTracker
    @EnvironmentObject private var store: Store
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var showPaywall = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        Group {
            if verticalSize == .compact {
                // Landscape phone: speed on the left, everything else on the right.
                VStack(spacing: 8) {
                    header
                    HStack(spacing: 12) {
                        speedPanel
                        VStack(spacing: 8) {
                            AccelPanel()
                            stats
                            Spacer(minLength: 0)
                            controls
                            proLine
                            message(lines: 1)
                        }
                        .frame(maxWidth: 420)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    header
                    speedPanel
                    AccelPanel()
                    stats
                    controls
                    proLine
                    message(lines: 3)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .sheet(isPresented: $showPaywall) {
            PaywallView().environmentObject(store)
        }
    }

    /// One quiet line under the buttons; nothing at all once Pro is bought.
    @ViewBuilder private var proLine: some View {
        switch store.access {
        case .trialAvailable:
            Button("Try Pro free for 7 days") { showPaywall = true }
                .font(.subheadline.weight(.semibold))
                .tint(.speedoRed)
        case .trial(let end):
            Button { showPaywall = true } label: {
                Text("Pro trial: \(Self.timeLeft(until: end)) left · \(Text("Unlock \(store.priceText)").bold())")
            }
            .font(.subheadline)
            .tint(.secondary)
        case .trialEnded:
            Button("Trial ended · Unlock Pro for \(store.priceText)") { showPaywall = true }
                .font(.subheadline.weight(.semibold))
                .tint(.speedoRed)
        case .pro, .loading:
            EmptyView()
        }
    }

    private static func timeLeft(until end: Date) -> String {
        let secs = max(0, end.timeIntervalSinceNow)
        if secs >= 86_400 {
            let days = Int((secs / 86_400).rounded(.up))
            return days == 1 ? "1 day" : "\(days) days"
        }
        let hours = Int((secs / 3_600).rounded(.up))
        return hours <= 1 ? "under an hour" : "\(hours) hours"
    }

    private var header: some View {
        HStack {
            Text("GPS speedometer").font(.headline)
            Spacer()
            Circle().fill(t.status.color).frame(width: 10, height: 10)
            Text(t.status.label).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var speedPanel: some View {
        VStack(spacing: 10) {
            Text(t.speedText)
                .font(.system(size: 220, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .contentTransition(.numericText())
                .animation(.snappy, value: t.speedText)
            Button(t.unit.rawValue) { t.unit = t.unit.next }
                .font(.title3.weight(.semibold))
                .buttonStyle(.bordered)
                .tint(.secondary)
                .accessibilityLabel("Units: \(t.unit.rawValue). Tap to switch.")
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Panel())
    }

    private var stats: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            Stat(label: "Max", value: t.maxText, locked: !store.hasPro) { showPaywall = true }
            Stat(label: "Average", value: t.averageText, locked: !store.hasPro) { showPaywall = true }
            Stat(label: "Distance", value: t.distanceText, locked: !store.hasPro) { showPaywall = true }
            Stat(label: "Accuracy", value: t.accuracyText)
            Stat(label: "Heading", value: t.headingText)
            Stat(label: "Source", value: t.source)
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button(action: t.toggle) {
                Text(t.isRunning ? "Stop" : "Start").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.speedoRed)

            Button(action: t.reset) {
                Text("Reset trip").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.primary)
        }
        .controlSize(.large)
        .font(.headline)
    }

    @ViewBuilder
    private func message(lines: Int) -> some View {
        if let m = t.message {
            Text(m)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(lines)
        }
    }
}

/// Live g-meter or 0–60 timer, switched with the segmented control.
private struct AccelPanel: View {
    @EnvironmentObject private var t: SpeedTracker

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Picker("Acceleration display", selection: $t.accelMode) {
                    Text("Live g").tag(AccelMode.liveG)
                    Text(t.launchTimer.target.short).tag(AccelMode.launch)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer(minLength: 8)
                value
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }

            Group {
                if t.accelMode == .liveG {
                    GBar(g: t.gMeter.current)
                } else {
                    Text(t.timerNote)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20, alignment: .leading)

            HStack {
                if t.accelMode == .liveG {
                    SmallStat(label: "Peak accel", value: t.gMeter.peakAccel > 0 ? AccelFormat.g(t.gMeter.peakAccel) : "--")
                    Spacer()
                    SmallStat(label: "Peak braking", value: t.gMeter.peakBrake < 0 ? AccelFormat.g(t.gMeter.peakBrake) : "--")
                } else {
                    SmallStat(label: "Last", value: AccelFormat.time(t.launchTimer.result.last))
                    Spacer()
                    SmallStat(label: "Best", value: AccelFormat.time(t.launchTimer.result.best))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Panel(radius: 18))
    }

    @ViewBuilder
    private var value: some View {
        if t.accelMode == .liveG {
            Text(AccelFormat.g(t.gMeter.current))
        } else if t.launchTimer.state == .running {
            TimelineView(.periodic(from: .now, by: 0.1)) { ctx in
                Text(t.timerText(at: ctx.date))
            }
        } else {
            Text(t.timerText(at: Date()))
        }
    }
}

/// Bar centred on zero: green to the right when accelerating, red to the left when braking.
/// Full scale is ±0.5 g, which covers ordinary driving; harder than that pins it.
private struct GBar: View {
    let g: Double?

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.width / 2
            let value = g ?? 0
            let width = min(abs(value) / 0.5, 1) * half
            ZStack(alignment: .leading) {
                Rectangle().fill(Color(.tertiarySystemFill))
                Rectangle()
                    .fill(value < 0 ? Color.speedoRed : Color.green)
                    .frame(width: width)
                    .offset(x: value < 0 ? half - width : half)
                Rectangle()
                    .fill(Color.secondary)
                    .frame(width: 2)
                    .offset(x: half - 1)
            }
            .clipShape(Capsule())
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }
}

private struct SmallStat: View {
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .font(.footnote)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

private struct Stat: View {
    let label: String
    let value: String
    var locked = false
    var onLockedTap: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            if locked {
                Label("Pro", systemImage: "lock.fill")
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(value)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Panel(radius: 14))
        .contentShape(Rectangle())
        .onTapGesture { if locked { onLockedTap() } }
        .accessibilityElement(children: .combine)
        .accessibilityHint(locked ? "Pro feature. Double-tap to learn more." : "")
    }
}

private struct Panel: View {
    var radius: CGFloat = 22
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color(.separator)))
    }
}

#Preview {
    ContentView()
        .environmentObject(SpeedTracker())
        .environmentObject(Store())
}
