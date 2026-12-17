import SwiftUI

// The Live Activity's look, shared by the widget extension (the real Dynamic Island and
// Lock Screen) and, in Debug builds, the app's preview gallery (DEBUG_GALLERY in the README).
//
// Two signals, two channels:
//   speed        → the gauge arc, the speed bar, the island's keyline and the Lock Screen
//                  tint, running cool to hot: cyan, green, yellow, orange, red, magenta;
//   acceleration → chevrons and the g readout: green pointing up when speeding up,
//                  red pointing down when braking, more chevrons when harder.
// The speed number itself stays white so it is always the easiest thing to read.
//
// A speed that isn't GPS (an estimate from the timetable or the motion sensors, see
// Speedo/Estimates.swift) looks different everywhere, in shape and not only colour: "≈"
// before the number, italic digits, a dashed gauge arc and speed bar, and a badge with a
// dashed outline naming where it came from.

typealias IslandState = SpeedActivityAttributes.ContentState

/// What a view needs: the state plus whether it can be trusted right now.
struct IslandModel {
    let s: IslandState
    let stale: Bool

    /// Fresh updates and a usable fix (or an estimate standing in for one); otherwise
    /// everything goes grey and "--".
    var live: Bool { !stale && (s.goodFix || s.estimate != nil) }
    /// Where the speed came from when it isn't GPS.
    var estimate: EstimateSource? { stale ? nil : s.estimate }
    var estimated: Bool { estimate != nil }
    var speedText: String { stale ? "--" : (estimated && s.speedText != "--" ? "≈" : "") + s.speedText }
    var level: Int { live ? s.speedLevel : 0 }
    var gLevel: Int { live && s.hasG ? s.gLevel : 0 }
    var hasG: Bool { live && s.hasG }
    var launchMode: Bool { s.launchPhase != .off }

    var gText: String {
        guard hasG else { return "-- g" }
        let g = Double(gLevel) * GLevel.step
        let sign = gLevel > 0 ? "+" : gLevel < 0 ? "−" : ""
        return sign + String(format: "%.2f g", abs(g))
    }

    var gWord: String {
        guard hasG else { return estimated ? "g needs GPS" : live ? "Waiting for g" : "No GPS" }
        switch gLevel {
        case 8...: return "Hard accel"
        case 2...: return "Speeding up"
        case ...(-8): return "Hard braking"
        case ...(-2): return "Braking"
        default: return "Steady"
        }
    }

    /// 0, 1 or 2 chevrons.
    var chevrons: Int {
        let a = abs(gLevel)
        return !hasG || a < 2 ? 0 : a < 8 ? 1 : 2
    }

    var speedColor: Color { live ? IslandColor.speed(level) : IslandColor.neutral }
    var gColor: Color { IslandColor.g(gLevel, live: hasG) }
}

enum IslandColor {
    static let neutral = Color(white: 0.55)
    static let gold = Color(red: 1, green: 0.8, blue: 0.2)
    static let ready = Color(red: 1, green: 0.84, blue: 0.04)
    /// Estimate badges and estimated parts of a route's legend: a pale lilac, apart from
    /// the speed colours and the gold used for trips.
    static let estimate = Color(red: 0.80, green: 0.74, blue: 1.0)

    /// Hue stops along the gauge (fraction of full scale → hue). Past red it wraps to magenta.
    private static let stops: [(f: Double, hue: Double)] = [
        (0.0, 0.53), (0.3, 0.36), (0.55, 0.15), (0.75, 0.08), (0.9, 0.0), (1.0, -0.09),
    ]

    private static func hue(_ level: Int) -> Double {
        let f = Double(level) / Double(SpeedUnit.gaugeLevels)
        for i in 1..<stops.count where f <= stops[i].f {
            let a = stops[i - 1], b = stops[i]
            let h = a.hue + (b.hue - a.hue) * (f - a.f) / (b.f - a.f)
            return h < 0 ? h + 1 : h
        }
        return 1 + stops[stops.count - 1].hue
    }

    /// Bright colour for a gauge level; stopped is a soft white.
    static func speed(_ level: Int) -> Color {
        level <= 0 ? Color(white: 0.85) : Color(hue: hue(level), saturation: 0.85, brightness: 1)
    }

    /// The Lock Screen banner's background: a deep version of the speed colour.
    static func background(_ level: Int, live: Bool) -> Color {
        guard live, level > 0 else { return Color.black.opacity(0.75) }
        return Color(hue: hue(level), saturation: 0.7, brightness: 0.22).opacity(0.92)
    }

    /// Green when speeding up, red when braking, stronger the harder; grey when steady.
    static func g(_ level: Int, live: Bool) -> Color {
        guard live, abs(level) >= 2 else { return neutral }
        let strength = min(1, Double(abs(level)) / 10)
        return Color(hue: level > 0 ? 0.37 : 0.0, saturation: 0.45 + 0.5 * strength, brightness: 1)
    }

    /// The whole gauge as a gradient, for the speed bar.
    static var scale: LinearGradient {
        LinearGradient(colors: stride(from: 1, through: SpeedUnit.gaugeLevels, by: 2).map(speed),
                       startPoint: .leading, endPoint: .trailing)
    }
}

// MARK: Building blocks

/// A 270° gauge arc filled to the speed level, with something in the middle.
struct SpeedArc<Center: View>: View {
    let model: IslandModel
    var lineWidth: CGFloat = 3
    @ViewBuilder var center: Center

    var body: some View {
        let fill = 0.75 * Double(model.level) / Double(SpeedUnit.gaugeLevels)
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            Circle().trim(from: 0, to: max(0.001, fill))
                .stroke(model.speedColor, style: model.estimated
                        // An estimate: dashed, so it never looks like a measured speed.
                        ? StrokeStyle(lineWidth: lineWidth, lineCap: .butt, dash: [lineWidth * 1.2, lineWidth * 0.9])
                        : StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .opacity(model.level > 0 ? 1 : 0)
        }
        .rotationEffect(.degrees(135)) // the gap at the bottom, like a dashboard gauge
        .overlay(center)               // outside the rotation, so it stays upright
    }
}

/// Up or down chevrons (one or two), or a dot when steady.
struct GGlyph: View {
    let model: IslandModel
    var size: CGFloat = 10

    var body: some View {
        let up = model.gLevel > 0
        Group {
            if model.chevrons == 0 {
                Image(systemName: "circle.fill").scaleEffect(0.45)
            } else {
                VStack(spacing: -size * 0.45) {
                    ForEach(0..<model.chevrons, id: \.self) { _ in
                        Image(systemName: up ? "chevron.up" : "chevron.down")
                    }
                }
            }
        }
        .font(.system(size: size, weight: .heavy))
        .foregroundStyle(model.gColor)
    }
}

/// The glyph in the compact arc: chevrons, or the 0–60 timer's phase.
struct ArcGlyph: View {
    let model: IslandModel

    var body: some View {
        switch model.s.launchPhase {
        case .ready:
            Image(systemName: "flag.checkered").font(.system(size: 9, weight: .bold))
                .foregroundStyle(IslandColor.ready)
        case .running:
            Image(systemName: "stopwatch.fill").font(.system(size: 10, weight: .bold))
                .foregroundStyle(IslandColor.ready)
        case .done:
            Image(systemName: model.s.newBest ? "trophy.fill" : "checkmark")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(model.s.newBest ? IslandColor.gold : .green)
        default:
            GGlyph(model: model, size: 9)
        }
    }
}

/// Live g, right-aligned: chevrons + value, and a word under it.
struct GReadout: View {
    let model: IslandModel
    var big = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            HStack(spacing: 5) {
                if model.hasG { GGlyph(model: model, size: big ? 15 : 12) }
                Text(model.gText)
                    .font(.system(size: big ? 24 : 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(model.hasG ? model.gColor : IslandColor.neutral)
                    .contentTransition(.numericText())
            }
            Text(model.gWord.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
        }
    }
}

/// The 0–60 timer, right-aligned.
struct LaunchReadout: View {
    let model: IslandModel
    var big = false

    var body: some View {
        let s = model.s
        VStack(alignment: .trailing, spacing: 1) {
            Group {
                switch s.launchPhase {
                case .running:
                    if let start = s.launchStart {
                        // Ticks on its own between updates (whole seconds only).
                        Text(timerInterval: start...start.addingTimeInterval(60), countsDown: false)
                            .foregroundStyle(IslandColor.ready)
                    }
                case .done:
                    Text(s.launchText).foregroundStyle(s.newBest ? IslandColor.gold : .white)
                case .ready:
                    Text("GO").foregroundStyle(IslandColor.ready)
                default:
                    Text(s.launchBest.isEmpty ? "--" : s.launchBest).foregroundStyle(.white.opacity(0.7))
                }
            }
            .font(.system(size: big ? 24 : 20, weight: .bold, design: .rounded))
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 110, alignment: .trailing)

            Text(caption.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(captionColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private var caption: String {
        let s = model.s
        switch s.launchPhase {
        case .ready: return "\(s.launchLabel) armed"
        case .running: return "\(s.launchLabel) running"
        case .done: return s.newBest ? "New best!" : (s.launchBest.isEmpty ? s.launchLabel : "Best \(s.launchBest)")
        case .aborted: return s.launchText
        default: return model.live ? "Stop to arm \(s.launchLabel)" : "No GPS"
        }
    }

    private var captionColor: Color {
        switch model.s.launchPhase {
        case .done where model.s.newBest: return IslandColor.gold
        case .aborted: return Color(red: 1, green: 0.45, blue: 0.4)
        default: return .secondary
        }
    }
}

/// Whichever the app's acceleration panel is showing.
struct AccelReadout: View {
    let model: IslandModel
    var big = false

    var body: some View {
        if model.launchMode { LaunchReadout(model: model, big: big) } else { GReadout(model: model, big: big) }
    }
}

/// The full gauge as a gradient bar: dim track, bright fill to the speed, a tick at the trip's max.
struct SpeedBar: View {
    let model: IslandModel
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let n = Double(SpeedUnit.gaugeLevels)
            let fill = w * Double(model.level) / n
            let maxX = w * Double(model.live ? model.s.maxLevel : 0) / n
            ZStack(alignment: .leading) {
                Capsule().fill(IslandColor.scale).opacity(model.live ? 0.22 : 0.1)
                Capsule().fill(IslandColor.scale)
                    .mask(alignment: .leading) { Rectangle().frame(width: fill) }
                    .mask { DashMask(on: model.estimated, dash: height * 1.6, gap: height * 0.9) }
                    .opacity(model.level > 0 ? 1 : 0)
                if maxX > 0 {
                    Capsule().fill(Color.white)
                        .frame(width: 2.5, height: height + 6)
                        .offset(x: min(w - 2.5, max(0, maxX - 1.25)))
                }
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
        }
        .frame(height: height + 6)
    }
}

/// Solid, or (for an estimate) dashes along its length: a mask for a bar's fill.
struct DashMask: View {
    let on: Bool
    var dash: CGFloat = 8
    var gap: CGFloat = 5

    var body: some View {
        if on {
            GeometryReader { g in
                Path { p in
                    p.move(to: CGPoint(x: 0, y: g.size.height / 2))
                    p.addLine(to: CGPoint(x: g.size.width, y: g.size.height / 2))
                }
                .stroke(style: StrokeStyle(lineWidth: g.size.height, dash: [dash, gap]))
            }
        } else {
            Rectangle()
        }
    }
}

/// "Estimate · timetable": says where a speed that isn't GPS came from. A dashed outline,
/// like the gauge, so it reads without colour too.
struct EstimateBadge: View {
    let source: EstimateSource
    /// Just the source ("Timetable"), where space is short.
    var compact = false

    var body: some View {
        Label(compact ? "≈ " + source.label : source.badge, systemImage: source.symbol)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(IslandColor.estimate)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(IslandColor.estimate, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Speed estimated from the \(source == .timetable ? "timetable" : "motion sensors"), not GPS")
    }
}

/// Max · distance · trip clock.
struct TripStats: View {
    let model: IslandModel

    var body: some View {
        let s = model.s
        HStack(spacing: 0) {
            stat("arrow.up.to.line", "\(s.maxText) \(s.unit)")
            Spacer(minLength: 6)
            stat("point.topleft.down.to.point.bottomright.curvepath", "\(s.distanceText) \(s.distanceUnit)")
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                Image(systemName: "clock").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Text(s.tripStart, style: .timer).monospacedDigit()
            }
        }
        .font(.system(size: 13, weight: .semibold, design: .rounded))
        .foregroundStyle(.white.opacity(0.9))
        .lineLimit(1)
    }

    private func stat(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            Text(text).monospacedDigit()
        }
    }
}

/// The speed with its unit, white and large.
struct SpeedNumber: View {
    let model: IslandModel
    var size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(model.speedText)
                .italic(model.estimated)
                .font(.system(size: size, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(model.s.unit)
                .font(.system(size: size * 0.32, weight: .semibold))
                .foregroundStyle(model.speedColor)
        }
    }
}

/// One-line warning when the numbers can't be trusted.
struct FixWarning: View {
    let model: IslandModel

    var body: some View {
        if !model.live {
            Label(model.stale ? "No recent GPS updates" : "Weak GPS signal", systemImage: "location.slash")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }
}

/// Next landmark ahead (Pro): an arrow pointing at it relative to your direction of
/// travel, its name, and "1.2 km right · 40 s".
struct LandmarkLine: View {
    let model: IslandModel

    var body: some View {
        if model.live, let name = model.s.poiName {
            HStack(spacing: 6) {
                Image(systemName: "location.north.fill")
                    .font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(Double(model.s.poiTurn) * 15))
                    .foregroundStyle(IslandColor.gold)
                Text(name)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(model.s.poiDetail)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .font(.system(size: 13, design: .rounded))
            .foregroundStyle(.white.opacity(0.9))
            .accessibilityElement(children: .combine)
        }
    }
}

/// The flight (or train, tram, bus) you're on (Pro): replaces the trip stats.
struct FlightLine: View {
    let model: IslandModel

    var body: some View {
        if let label = model.s.flightLabel {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: model.s.tripIcon ?? "airplane")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(IslandColor.gold)
                    Text(label).fontWeight(.semibold).lineLimit(1)
                    Spacer(minLength: 4)
                    if !model.s.flightRemaining.isEmpty {
                        Text(model.s.flightRemaining).foregroundStyle(.secondary).monospacedDigit()
                            .lineLimit(1)
                    }
                }
                if model.s.flightProgress >= 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.18))
                            Capsule().fill(IslandColor.gold)
                                .frame(width: geo.size.width * CGFloat(model.s.flightProgress) / 100)
                            if model.s.destinationProgress >= 0 {
                                // Your stop: a small red flag, unlike the white max tick on the speed bar.
                                Image(systemName: "flag.fill")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(Color(red: 1, green: 0.36, blue: 0.3))
                                    .offset(x: geo.size.width * CGFloat(model.s.destinationProgress) / 100 - 2, y: -6)
                            }
                        }
                    }
                    .frame(height: 3)
                }
            }
            .font(.system(size: 13, design: .rounded))
            .foregroundStyle(.white.opacity(0.9))
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: Island regions

struct IslandCompactLeading: View {
    let model: IslandModel
    var body: some View {
        SpeedArc(model: model, lineWidth: 2.8) { ArcGlyph(model: model) }
            .frame(width: 22, height: 22)
            .padding(.leading, 2)
    }
}

struct IslandCompactTrailing: View {
    let model: IslandModel
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(model.speedText)
                .italic(model.estimated)
                .font(.system(size: 17, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(model.s.unit)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(model.speedColor)
        }
        .padding(.trailing, 2)
    }
}

struct IslandMinimal: View {
    let model: IslandModel
    var body: some View {
        SpeedArc(model: model, lineWidth: 2.4) {
            Text(model.speedText)
                .italic(model.estimated)
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .minimumScaleFactor(0.5)
                .padding(3)
        }
    }
}

/// Must fit beside the camera (about 110 pt), so the unit goes under the number.
struct IslandExpandedLeading: View {
    let model: IslandModel
    var body: some View {
        HStack(spacing: 8) {
            SpeedArc(model: model, lineWidth: 4) { GGlyph(model: model, size: 12) }
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: -3) {
                Text(model.speedText)
                    .italic(model.estimated)
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(model.s.unit)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(model.speedColor)
            }
        }
        .padding(.leading, 2)
    }
}

struct IslandExpandedTrailing: View {
    let model: IslandModel
    var body: some View {
        AccelReadout(model: model)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.trailing, 2)
            .padding(.top, 4)
    }
}

struct IslandExpandedBottom: View {
    let model: IslandModel
    var body: some View {
        VStack(spacing: 8) {
            SpeedBar(model: model)
            if !model.live {
                FixWarning(model: model)
            } else {
                if let e = model.estimate { EstimateBadge(source: e) }
                if model.s.flightLabel != nil {
                    FlightLine(model: model)
                } else {
                    TripStats(model: model)
                }
            }
            // Where landmarks are depends on where you are: not while that's a guess.
            if !model.estimated { LandmarkLine(model: model) }
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
    }
}

/// The Lock Screen / StandBy banner.
struct LockScreenBanner: View {
    let model: IslandModel
    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                SpeedArc(model: model, lineWidth: 5) { GGlyph(model: model, size: 16) }
                    .frame(width: 52, height: 52)
                SpeedNumber(model: model, size: 54)
                Spacer(minLength: 4)
                AccelReadout(model: model, big: true)
            }
            SpeedBar(model: model, height: 7)
            if !model.live {
                FixWarning(model: model)
            } else {
                if let e = model.estimate { EstimateBadge(source: e) }
                if model.s.flightLabel != nil {
                    FlightLine(model: model)
                } else {
                    TripStats(model: model)
                }
            }
            if !model.estimated { LandmarkLine(model: model) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}
