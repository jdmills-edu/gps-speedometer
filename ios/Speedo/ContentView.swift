import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var t: SpeedTracker
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var flights: FlightFinder
    @EnvironmentObject private var transit: TransitFinder
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var showPaywall = false
    /// Speed display size: automatic, or pinned large or compact by tapping the number.
    @AppStorage("speedSize") private var speedSizeRaw = SpeedSize.auto.rawValue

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
                            accelOrFlight
                            AheadPanel(rows: 1, hasPro: store.hasPro) { showPaywall = true }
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
                    if compactSpeed {
                        compactSpeedPanel
                        accelOrFlight
                        // As many landmark rows as fit in the space the big number gave up.
                        ViewThatFits(in: .vertical) {
                            AheadPanel(rows: 5, hasPro: store.hasPro) { showPaywall = true }
                            AheadPanel(rows: 4, hasPro: store.hasPro) { showPaywall = true }
                            AheadPanel(rows: 3, hasPro: store.hasPro) { showPaywall = true }
                            AheadPanel(rows: 2, hasPro: store.hasPro) { showPaywall = true }
                        }
                        .frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        speedPanel
                        accelOrFlight
                        AheadPanel(rows: 2, hasPro: store.hasPro) { showPaywall = true }
                    }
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

    private var speedSize: SpeedSize { SpeedSize(rawValue: speedSizeRaw) ?? .auto }

    /// You're a passenger: a flight, train, tram or bus has been found (or is being checked).
    private var riding: Bool {
        store.hasPro && (flights.state != .off || transit.trip != nil || transit.guess != nil)
    }

    /// Portrait only: in landscape the speed has its own column anyway.
    private var compactSpeed: Bool {
        switch speedSize {
        case .auto: return riding
        case .large: return false
        case .compact: return true
        }
    }

    /// Tap the number: switch to the other size and keep it. Long-press for Automatic.
    private func toggleSpeedSize() {
        guard verticalSize != .compact else { return }
        withAnimation(.snappy) {
            speedSizeRaw = (compactSpeed ? SpeedSize.large : SpeedSize.compact).rawValue
        }
    }

    private var speedSizeMenu: some View {
        Picker("Speed size", selection: Binding(
            get: { speedSize },
            set: { v in withAnimation(.snappy) { speedSizeRaw = v.rawValue } })) {
            ForEach(SpeedSize.allCases) { Text($0.label).tag($0) }
        }
    }

    /// In the air the flight card replaces the g-meter; on a train, tram or bus, the transit card.
    @ViewBuilder private var accelOrFlight: some View {
        if store.hasPro && flights.state != .off {
            FlightCard()
        } else if store.hasPro && (transit.trip != nil || transit.guess != nil) {
            TransitCard()
        } else {
            AccelPanel()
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
            Text("Lancetta").font(.headline)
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
                .onTapGesture(perform: toggleSpeedSize)
                .contextMenu { speedSizeMenu }
                .accessibilityHint(verticalSize == .compact ? "" : "Tap to make the speed smaller")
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

    /// A strip instead of the big number, for when you're a passenger.
    private var compactSpeedPanel: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(t.speedText)
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
                .animation(.snappy, value: t.speedText)
                .onTapGesture(perform: toggleSpeedSize)
                .contextMenu { speedSizeMenu }
                .accessibilityHint("Tap to make the speed larger")
            Button(t.unit.rawValue) { t.unit = t.unit.next }
                .font(.headline)
                .buttonStyle(.bordered)
                .tint(.secondary)
                .accessibilityLabel("Units: \(t.unit.rawValue). Tap to switch.")
            Spacer(minLength: 0)
            if speedSize == .auto && riding {
                Text("Auto")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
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

/// Landmarks coming up (Pro): name, which side, how far, and when you'll pass it.
/// Tap one to open its Wikipedia article.
private struct AheadPanel: View {
    @EnvironmentObject private var t: SpeedTracker
    @EnvironmentObject private var ahead: LandmarkTracker
    let rows: Int
    let hasPro: Bool
    let onLocked: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if hasPro {
                    // The title doubles as the mode menu: Automatic, Ground or Flight.
                    Menu {
                        Section("Landmarks") {
                            Picker("Mode", selection: $ahead.modeSetting) {
                                ForEach(ModeSetting.allCases) { Text($0.label).tag($0) }
                            }
                        }
                        Section("Arrows point from") {
                            Picker("Arrows", selection: $ahead.arrowMode) {
                                ForEach(ArrowMode.allCases) { Text($0.label).tag($0) }
                            }
                        }
                    } label: {
                        title
                    }
                    .tint(.primary)
                    .accessibilityHint("Choose the landmark source and which way the arrows point from")
                } else {
                    title
                }
                Spacer()
                if hasPro {
                    Button {
                        ahead.speak.toggle()
                    } label: {
                        Image(systemName: ahead.speak ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .frame(width: 30, height: 24)
                    }
                    .tint(ahead.speak ? .speedoRed : .secondary)
                    .accessibilityLabel(ahead.speak ? "Spoken alerts on" : "Spoken alerts off")
                    .disabled(!ahead.enabled)

                    Toggle("Landmarks", isOn: $ahead.enabled)
                        .labelsHidden()
                        .controlSize(.mini)
                        .tint(.speedoRed)
                        .accessibilityLabel("Show landmarks ahead")
                } else {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary)
                }
            }

            if !hasPro {
                Text("Landmarks to your left and right, read out as you pass. Pro.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if !ahead.enabled {
                placeholder("Off. Turn on to see landmarks along your way.")
            } else if ahead.items.isEmpty {
                placeholder(emptyText)
            } else {
                ForEach(ahead.items.prefix(rows)) { item in
                    AheadRow(item: item, unit: t.unit, phoneHeading: t.heading, arrowMode: ahead.arrowMode)
                }
                Text(ahead.mode == .flight ? "Natural Earth · GeoNames (CC BY 4.0)" : "From Wikipedia")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(.separator)))
        )
        .contentShape(Rectangle())
        .onTapGesture { if !hasPro { onLocked() } }
    }

    private var title: some View {
        HStack(spacing: 4) {
            Label(ahead.mode == .flight ? "Ahead · Flight" : "Ahead",
                  systemImage: ahead.mode == .flight ? "airplane" : "binoculars.fill")
            if hasPro {
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            if facingBackwards {
                Text("· facing backwards")
                    .font(.caption.weight(.regular))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline.weight(.semibold))
    }

    /// The phone faces against the direction of travel (sitting backwards on a train).
    private var facingBackwards: Bool {
        guard t.isRunning else { return false }
        switch ahead.arrowMode {
        case .compass: return t.heading != nil && ahead.compassBackwards
        case .forward: return false
        case .backward: return true
        }
    }

    private var emptyText: String {
        guard t.isRunning else { return "Landmarks along your way appear here while you're moving." }
        switch ahead.status {
        case .searching: return "Looking for landmarks…"
        case .failed: return "Couldn't reach Wikipedia. Trying again shortly."
        case .ready: return ahead.mode == .flight ? "No major landmarks in view right now." : "Nothing notable ahead right now."
        case .idle, .waitingForMovement: return "Waiting until you're moving."
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
    }
}

private struct AheadRow: View {
    let item: AheadItem
    let unit: SpeedUnit
    /// Compass heading of the phone; nil falls back to "the phone faces the way you travel".
    let phoneHeading: Double?
    let arrowMode: ArrowMode

    var body: some View {
        let row = HStack(spacing: 10) {
            DualPointer(target: angle(item.trueBearing), travel: angle(item.course))
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.landmark.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text([item.landmark.summary, item.detail(unit: unit)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)

        if let url = item.landmark.url {
            Link(destination: url) { row }
        } else {
            row
        }
    }
}

extension AheadRow {
    /// Degrees clockwise from the top of the phone.
    private func angle(_ trueBearing: Double) -> Double {
        let facing: Double
        switch arrowMode {
        case .compass: facing = phoneHeading ?? item.course
        case .forward: facing = item.course
        case .backward: facing = item.course + 180
        }
        var d = (trueBearing - facing).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }
}

/// A small dial: the red arrow points at the landmark from where the phone is facing; the
/// grey notch on the rim is your direction of travel. Facing forward, the notch is at the
/// top; sitting backwards on a train, it's at the bottom and the arrow still points true.
private struct DualPointer: View {
    let target: Double
    let travel: Double

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1.5)
            // Direction of travel: a notch on the rim.
            Image(systemName: "arrowtriangle.up.fill")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(.secondary)
                .offset(y: -10)
                .rotationEffect(.degrees(travel))
            Image(systemName: "location.north.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color.speedoRed)
                .rotationEffect(.degrees(target))
        }
        .animation(.easeInOut(duration: 0.25), value: Int(target))
        .animation(.easeInOut(duration: 0.25), value: Int(travel))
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

/// How big the speed is drawn (portrait).
enum SpeedSize: String, CaseIterable, Identifiable {
    case auto, large, compact
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Automatic (smaller on trains and planes)"
        case .large: return "Always large"
        case .compact: return "Always compact"
        }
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
        .environmentObject(SpeedTracker().landmarks)
        .environmentObject(SpeedTracker().flights)
        .environmentObject(SpeedTracker().transit)
        .environmentObject(Store())
}
