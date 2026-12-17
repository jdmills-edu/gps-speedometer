import SwiftUI

/// Three vertical pages (turn the Digital Crown): the gauge, the trip you're on, and the
/// controls. The gauge and colours are the Dynamic Island's (Shared/IslandViews.swift).
struct WatchRootView: View {
    @EnvironmentObject var m: WatchModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let model = m.model
        TabView {
            SpeedPage()
                .containerBackground(IslandColor.background(model.level, live: model.live).gradient, for: .tabView)
            if m.showingPhone, model.s.flightLabel != nil || (model.live && model.s.poiName != nil) {
                TripPage()
                    .containerBackground(Color(red: 0.1, green: 0.08, blue: 0.02).gradient, for: .tabView)
            }
            ControlsPage()
        }
        .tabViewStyle(.verticalPage)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { m.refresh() }
        }
    }
}

// MARK: Gauge

struct SpeedPage: View {
    @EnvironmentObject var m: WatchModel

    var body: some View {
        let model = m.model
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: m.travelSymbol)
                Text(m.travelLabel ?? m.sourceLabel).lineLimit(1)
            }
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(model.speedColor)

            SpeedArc(model: model, lineWidth: 7) {
                VStack(spacing: -4) {
                    Text(model.speedText)
                        .italic(model.estimated)
                        .font(.system(size: 50, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(.white)
                    Button(model.s.unit) { m.nextUnit() }
                        .buttonStyle(.plain)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(model.speedColor)
                        .accessibilityLabel("Unit \(model.s.unit). Double-tap to change.")
                    if model.hasG {
                        GGlyph(model: model, size: 9).padding(.top, 4)
                    }
                }
                .padding(.horizontal, 10)
            }
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)

            if m.running {
                if let e = model.estimate {
                    EstimateBadge(source: e, compact: true)
                } else if model.live {
                    HStack {
                        stat("arrow.up.to.line", "\(model.s.maxText) \(model.s.unit)")
                        Spacer(minLength: 4)
                        stat("point.topleft.down.to.point.bottomright.curvepath",
                             "\(model.s.distanceText) \(model.s.distanceUnit)")
                    }
                } else {
                    FixWarning(model: model)
                }
            } else {
                Button { m.start() } label: {
                    Label(m.waitingForPhone ? "Starting…" : "Start", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(.green)
                .disabled(m.waitingForPhone)
            }
        }
        .padding(.horizontal, 4)
    }

    private func stat(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            Text(text).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .font(.system(size: 13, weight: .semibold, design: .rounded))
    }
}

// MARK: Trip

/// The train, tram, bus or flight you're on, with your stop, and the next landmark ahead.
struct TripPage: View {
    @EnvironmentObject var m: WatchModel

    var body: some View {
        let model = m.model
        let s = model.s
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let label = s.flightLabel {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: s.tripIcon ?? "airplane").foregroundStyle(IslandColor.gold)
                        Text(label).font(.system(.headline, design: .rounded)).lineLimit(3)
                    }
                    if !s.flightRemaining.isEmpty {
                        Text(s.flightRemaining)
                            .font(.system(.footnote, design: .rounded))
                            .foregroundStyle(s.destinationProgress >= 0 ? Color(red: 1, green: 0.5, blue: 0.45) : .secondary)
                            .monospacedDigit()
                    }
                    if s.flightProgress >= 0 {
                        TripProgress(progress: s.flightProgress, destination: s.destinationProgress)
                            .padding(.top, 4)
                    }
                }
                if model.live, let name = s.poiName {
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "location.north.fill")
                            .font(.system(size: 18, weight: .bold))
                            .rotationEffect(.degrees(Double(s.poiTurn) * 15))
                            .foregroundStyle(IslandColor.gold)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(name).font(.system(.body, design: .rounded).weight(.semibold)).lineLimit(2)
                            Text(s.poiDetail).font(.system(.footnote, design: .rounded))
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Route progress with a red flag at your stop, like the island's.
struct TripProgress: View {
    let progress: Int
    let destination: Int

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(IslandColor.gold).frame(width: geo.size.width * CGFloat(progress) / 100)
                if destination >= 0 {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color(red: 1, green: 0.36, blue: 0.3))
                        .offset(x: geo.size.width * CGFloat(destination) / 100 - 3, y: -9)
                }
            }
        }
        .frame(height: 5)
        .padding(.top, 8)
        .accessibilityLabel(destination >= 0 ? "\(progress) percent, your stop at \(destination) percent"
                                              : "\(progress) percent of the route")
    }
}

// MARK: Controls

struct ControlsPage: View {
    @EnvironmentObject var m: WatchModel

    var body: some View {
        let running = m.running
        ScrollView {
            VStack(spacing: 8) {
                Button { m.toggle() } label: {
                    Label(running ? "Stop" : m.waitingForPhone ? "Starting…" : "Start",
                          systemImage: running ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(running ? .red : .green)
                .disabled(m.waitingForPhone)

                Button { m.reset() } label: {
                    Label("Reset trip", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity)
                }

                if running {
                    HStack(spacing: 4) {
                        Image(systemName: "clock").foregroundStyle(.secondary)
                        Text(m.model.s.tripStart, style: .timer).monospacedDigit()
                    }
                    .font(.system(.footnote, design: .rounded).weight(.semibold))
                }

                // Where the speed comes from. Locked while a trip runs.
                Button {
                    m.source = m.source == .phone ? .watch : .phone
                } label: {
                    VStack(spacing: 1) {
                        Text("Speed from").font(.caption2).foregroundStyle(.secondary)
                        Label(m.source == .phone ? "iPhone" : "Watch GPS",
                              systemImage: m.source == .phone ? "iphone" : "applewatch")
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(running)

                if m.source == .phone, !m.phoneReachable, !running {
                    Text("iPhone not reachable").font(.caption2).foregroundStyle(.orange)
                }
                if let note = m.note {
                    Text(note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
        }
    }
}
