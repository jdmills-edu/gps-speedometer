import SwiftUI

/// The app's backdrop, themed by how you're travelling: drifting clouds in the air, the
/// view from the window on a train (see TrainWindow), tunnel lights on the metro, the
/// overhead wire on a tram, lane markings on a bus, waves on a ferry, a footpath on foot.
/// Driving keeps the plain grouped background. The cards sit on top on material, and
/// everything stands still with Reduce Motion.
struct TravelBackground: View {
    let travel: Travel
    /// Your speed in m/s (nil without a fix). The train's scenery passes at this speed.
    var speed: Double? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = SceneryClock()

    var body: some View {
        ZStack {
            LinearGradient(colors: palette, startPoint: .top, endPoint: .bottom)
            if hasScenery {
                TimelineView(.animation(minimumInterval: travel == .train ? 1 / 30 : 1 / 20, paused: reduceMotion)) { tl in
                    Canvas { ctx, size in
                        let t = reduceMotion ? 0 : tl.date.timeIntervalSinceReferenceDate
                        if travel == .train {
                            if !reduceMotion { clock.advance(to: t, target: speed) }
                            TrainWindow(dark: dark, t: t, d: clock.distance, v: clock.speed)
                                .draw(&ctx, w: size.width, h: size.height)
                        } else {
                            draw(&ctx, size: size, t: t)
                        }
                    }
                }
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 1.2), value: travel)
        .accessibilityHidden(true)
    }

    private var dark: Bool { scheme == .dark }

    private var hasScenery: Bool {
        ![.idle, .driving].contains(travel)
    }

    private func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }

    private var palette: [Color] {
        switch (travel, dark) {
        case (.flight, false): return [rgb(0.55, 0.74, 0.93), rgb(0.80, 0.89, 0.97), rgb(0.95, 0.97, 0.99)]
        case (.flight, true): return [rgb(0.03, 0.06, 0.16), rgb(0.08, 0.13, 0.28), rgb(0.16, 0.20, 0.36)]
        case (.train, false): return [rgb(0.56, 0.72, 0.89), rgb(0.80, 0.87, 0.94), rgb(0.97, 0.93, 0.86)]
        case (.train, true): return [rgb(0.02, 0.03, 0.08), rgb(0.06, 0.07, 0.16), rgb(0.27, 0.19, 0.33)]
        case (.metro, false): return [rgb(0.80, 0.81, 0.85), rgb(0.88, 0.88, 0.91), rgb(0.82, 0.82, 0.86)]
        case (.metro, true): return [rgb(0.04, 0.04, 0.06), rgb(0.09, 0.09, 0.12), rgb(0.05, 0.05, 0.07)]
        case (.tram, false): return [rgb(0.93, 0.89, 0.84), rgb(0.96, 0.94, 0.91), rgb(0.90, 0.88, 0.85)]
        case (.tram, true): return [rgb(0.11, 0.08, 0.07), rgb(0.15, 0.12, 0.10), rgb(0.10, 0.09, 0.09)]
        case (.bus, false): return [rgb(0.95, 0.91, 0.82), rgb(0.97, 0.95, 0.90), rgb(0.88, 0.88, 0.88)]
        case (.bus, true): return [rgb(0.12, 0.10, 0.06), rgb(0.14, 0.13, 0.11), rgb(0.10, 0.10, 0.11)]
        case (.ferry, false): return [rgb(0.78, 0.90, 0.95), rgb(0.86, 0.94, 0.96), rgb(0.62, 0.82, 0.88)]
        case (.ferry, true): return [rgb(0.03, 0.09, 0.14), rgb(0.05, 0.13, 0.18), rgb(0.03, 0.17, 0.22)]
        case (.walking, false): return [rgb(0.88, 0.94, 0.86), rgb(0.95, 0.97, 0.92), rgb(0.93, 0.91, 0.84)]
        case (.walking, true): return [rgb(0.05, 0.10, 0.07), rgb(0.08, 0.12, 0.09), rgb(0.11, 0.10, 0.08)]
        case (.cycling, false): return [rgb(0.86, 0.92, 0.96), rgb(0.94, 0.96, 0.97), rgb(0.90, 0.93, 0.90)]
        case (.cycling, true): return [rgb(0.05, 0.08, 0.12), rgb(0.08, 0.11, 0.14), rgb(0.07, 0.10, 0.09)]
        default:
            let c = Color(.systemGroupedBackground)
            return [c, c]
        }
    }

    /// Faint ink for lines and shapes: dark on light, light on dark.
    private func ink(_ opacity: Double) -> Color {
        (dark ? Color.white : Color.black).opacity(opacity)
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, t: Double) {
        let w = size.width, h = size.height
        /// Position of something moving left at `speed` points/s, wrapping every `period`.
        func slide(_ speed: Double, _ period: Double, _ phase: Double = 0) -> Double {
            let x = (t * speed + phase).truncatingRemainder(dividingBy: period)
            return -x
        }

        switch travel {
        case .flight:
            // Soft clouds drifting past at different heights and speeds; nearer is bigger and faster.
            var c = ctx
            c.addFilter(.blur(radius: dark ? 22 : 18))
            let clouds: [(y: Double, scale: Double, speed: Double, phase: Double)] = [
                (0.10, 1.0, 6, 0), (0.24, 0.7, 4, 260), (0.42, 1.3, 9, 120), (0.58, 0.8, 5, 420),
                (0.74, 1.5, 12, 60), (0.90, 1.1, 8, 330),
            ]
            let span = w + 400
            for cl in clouds {
                let x = slide(cl.speed, span, cl.phase) + span - 200
                let base = CGPoint(x: x, y: cl.y * h)
                let s = 70 * cl.scale
                let color = Color.white.opacity(dark ? 0.10 : 0.75)
                for (dx, dy, r) in [(-1.2, 0.15, 0.55), (-0.4, -0.2, 0.75), (0.5, -0.1, 0.65), (1.2, 0.2, 0.5), (0.0, 0.3, 0.6)] {
                    let rect = CGRect(x: base.x + dx * s - r * s, y: base.y + dy * s - r * s * 0.7,
                                      width: 2 * r * s, height: 1.4 * r * s)
                    c.fill(Path(ellipseIn: rect), with: .color(color))
                }
            }

        case .train:
            break // TrainWindow

        case .metro:
            // Tunnel lights streaking past near the top, faint rails below.
            var glow = ctx
            glow.addFilter(.blur(radius: 6))
            let lamp = dark ? Color(red: 1, green: 0.85, blue: 0.55).opacity(0.35) : Color.white.opacity(0.9)
            let spacing = 180.0
            let off = slide(260, spacing)
            for k in -1...Int(w / spacing) + 1 {
                let x = Double(k) * spacing + off
                glow.fill(Path(roundedRect: CGRect(x: x, y: h * 0.12, width: 70, height: 5), cornerRadius: 2.5),
                          with: .color(lamp))
            }
            rails(&ctx, w: w, h: h, gap: 30, offset: slide(160, 30))

        case .tram:
            // The overhead wire sagging between poles, poles passing.
            let spacing = 240.0
            let off = slide(45, spacing)
            for k in -1...Int(w / spacing) + 1 {
                let x0 = Double(k) * spacing + off
                var wire = Path()
                wire.move(to: CGPoint(x: x0, y: h * 0.08))
                wire.addQuadCurve(to: CGPoint(x: x0 + spacing, y: h * 0.08),
                                  control: CGPoint(x: x0 + spacing / 2, y: h * 0.08 + 18))
                ctx.stroke(wire, with: .color(ink(0.12)), lineWidth: 1)
                var pole = Path()
                pole.move(to: CGPoint(x: x0, y: h * 0.06))
                pole.addLine(to: CGPoint(x: x0, y: h * 0.30))
                ctx.stroke(pole, with: .color(ink(0.07)), lineWidth: 3)
            }
            rails(&ctx, w: w, h: h, gap: 40, offset: slide(45, 40))

        case .bus:
            // Lane markings flowing toward you along the bottom.
            let y = h * 0.93
            let dash = 46.0, period = 90.0
            let off = slide(70, period)
            for k in -1...Int(w / period) + 1 {
                let x = Double(k) * period + off
                ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: dash, height: 5), cornerRadius: 2.5),
                         with: .color(ink(0.10)))
            }
            var kerb = Path()
            kerb.move(to: CGPoint(x: 0, y: h * 0.975))
            kerb.addLine(to: CGPoint(x: w, y: h * 0.975))
            ctx.stroke(kerb, with: .color(ink(0.08)), lineWidth: 2)

        case .ferry:
            // Three layers of slow waves along the bottom.
            for layer in 0..<3 {
                let base = h * (0.80 + 0.06 * Double(layer))
                let amp = 6.0 + 3 * Double(layer)
                let wl = 160.0 + 60 * Double(layer)
                let phase = t * (0.6 + 0.25 * Double(layer))
                var p = Path()
                p.move(to: CGPoint(x: 0, y: h))
                for x in stride(from: 0.0, through: w, by: 6) {
                    p.addLine(to: CGPoint(x: x, y: base + amp * sin(x / wl * 2 * .pi + phase)))
                }
                p.addLine(to: CGPoint(x: w, y: h))
                p.closeSubpath()
                let water = dark ? Color(red: 0.2, green: 0.6, blue: 0.7) : Color(red: 0.1, green: 0.45, blue: 0.6)
                ctx.fill(p, with: .color(water.opacity(dark ? 0.10 : 0.08)))
            }

        case .walking, .cycling:
            // A dotted path winding up the screen, slowly walking forward.
            var p = Path()
            p.move(to: CGPoint(x: w * 0.15, y: h * 1.02))
            p.addCurve(to: CGPoint(x: w * 0.85, y: h * 0.45),
                       control1: CGPoint(x: w * 0.75, y: h * 0.95),
                       control2: CGPoint(x: w * 0.10, y: h * 0.60))
            p.addCurve(to: CGPoint(x: w * 0.35, y: -h * 0.02),
                       control1: CGPoint(x: w * 1.05, y: h * 0.35),
                       control2: CGPoint(x: w * 0.30, y: h * 0.20))
            let march = (t * (travel == .cycling ? 30 : 10)).truncatingRemainder(dividingBy: 22)
            ctx.stroke(p, with: .color(ink(0.10)),
                       style: StrokeStyle(lineWidth: 5, lineCap: .round, dash: [0.1, 22], dashPhase: -march))
            // A couple of soft, slowly breathing patches of colour.
            var c = ctx
            c.addFilter(.blur(radius: 40))
            let leaf = travel == .walking ? Color(red: 0.3, green: 0.6, blue: 0.3) : Color(red: 0.2, green: 0.45, blue: 0.7)
            let spots: [(x: Double, y: Double)] = [(0.2, 0.25), (0.8, 0.7)]
            for (i, spot) in spots.enumerated() {
                let x = spot.x, y = spot.y
                let r = 90 + 12 * sin(t / 4 + Double(i) * 2)
                c.fill(Path(ellipseIn: CGRect(x: w * x - r, y: h * y - r, width: 2 * r, height: 2 * r)),
                       with: .color(leaf.opacity(dark ? 0.10 : 0.12)))
            }

        case .idle, .driving:
            break
        }
    }

    /// Two rails along the bottom with sleepers sliding past.
    private func rails(_ ctx: inout GraphicsContext, w: Double, h: Double, gap: Double, offset: Double) {
        let top = h * 0.935, bottom = h * 0.965
        for y in [top, bottom] {
            var r = Path()
            r.move(to: CGPoint(x: 0, y: y))
            r.addLine(to: CGPoint(x: w, y: y))
            ctx.stroke(r, with: .color(ink(0.10)), lineWidth: 1.5)
        }
        for k in -1...Int(w / gap) + 1 {
            let x = Double(k) * gap + offset
            ctx.fill(Path(CGRect(x: x, y: top - 3, width: 7, height: bottom - top + 6)), with: .color(ink(0.06)))
        }
    }
}

// MARK: - Train: the view from the window

/// How far the train's scenery has travelled. Built up frame by frame from your speed,
/// eased, so a new GPS speed changes the pace without making the landscape jump.
final class SceneryClock {
    private(set) var distance = 0.0  // metres
    private(set) var speed = 0.0     // m/s, as drawn
    private var last: Double?

    func advance(to t: Double, target: Double?) {
        defer { last = t }
        // No fix (a tunnel, say): keep a steady cruise. Capped so the masts never strobe.
        let goal = min(max(target ?? 22, 0), 75)
        guard let last else { speed = goal; return }
        let dt = min(max(t - last, 0), 0.25) // back from the background: no leap
        speed += (goal - speed) * min(1, dt * 0.7)
        distance += speed * dt
    }
}

/// A landscape passing the window, in layers that move at their own pace: a far range of
/// hills, nearer hills with woods and villages (windows lit after dark), the odd train
/// passing the other way, overhead-line masts and their wires whipping by, and the
/// ballast and sleepers of your own track blurring at speed. Stars come out in dark mode.
/// Everything comes from the distance travelled and a hash of each tile, so it's the
/// same landscape every time and stands still when the train does.
struct TrainWindow {
    let dark: Bool
    let t: Double   // seconds; 0 with Reduce Motion
    let d: Double   // metres travelled
    let v: Double   // m/s

    // Points per metre for each layer: the nearer, the faster.
    let kFar = 0.06, kHills = 0.22, kMid = 0.8, kOther = 2.4, kNear = 4.0, kTrack = 7.0

    private func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Color {
        Color(red: r, green: g, blue: b).opacity(a)
    }

    /// 0..<1, the same for the same n.
    private func hash(_ n: Int) -> Double {
        var x = UInt64(bitPattern: Int64(n)) &* 0x9E37_79B9_7F4A_7C15
        x ^= x >> 31; x = x &* 0xBF58_476D_1CE4_E5B9; x ^= x >> 27
        return Double(x % 100_000) / 100_000
    }

    func draw(_ ctx: inout GraphicsContext, w: Double, h: Double) {
        sky(&ctx, w: w, h: h)
        ridge(&ctx, w: w, h: h, k: kFar, base: 0.555, height: 0.10, color: dark ? c(0.16, 0.14, 0.26) : c(0.73, 0.78, 0.86))
        ridge(&ctx, w: w, h: h, k: kHills, base: 0.615, height: 0.06, color: dark ? c(0.10, 0.10, 0.19) : c(0.62, 0.70, 0.74))
        hills(&ctx, w: w, h: h)
        otherTrain(&ctx, w: w, h: h)
        verge(&ctx, w: w, h: h)
        masts(&ctx, w: w, h: h)
        track(&ctx, w: w, h: h)
    }

    // MARK: Sky

    private func sky(_ ctx: inout GraphicsContext, w: Double, h: Double) {
        if dark {
            // Stars, twinkling slowly, and a crescent moon low over the hills.
            for i in 0..<80 {
                let x = hash(i) * w, y = hash(i + 5000) * h * 0.5
                let r = 0.6 + hash(i + 9000) * 1.1
                let a = 0.35 + 0.35 * (0.5 + 0.5 * sin(t * (0.4 + hash(i + 700)) + Double(i)))
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)),
                         with: .color(.white.opacity(a * (1 - y / (h * 0.55)))))
            }
            let m = CGPoint(x: w * 0.78, y: h * 0.43)
            ctx.fill(Path(ellipseIn: CGRect(x: m.x - 60, y: m.y - 60, width: 120, height: 120)),
                     with: .radialGradient(Gradient(colors: [c(0.9, 0.9, 1, 0.16), c(0.9, 0.9, 1, 0)]),
                                           center: m, startRadius: 0, endRadius: 60))
            var moon = Path(ellipseIn: CGRect(x: m.x - 11, y: m.y - 11, width: 22, height: 22))
            moon.addEllipse(in: CGRect(x: m.x - 6, y: m.y - 14, width: 22, height: 22))
            ctx.fill(moon, with: .color(c(0.96, 0.94, 0.86, 0.9)), style: FillStyle(eoFill: true))
        } else {
            // A warm glow where the sun sits low, and a few slow clouds.
            let s = CGPoint(x: w * 0.74, y: h * 0.47)
            ctx.fill(Path(ellipseIn: CGRect(x: s.x - 170, y: s.y - 170, width: 340, height: 340)),
                     with: .radialGradient(Gradient(colors: [c(1, 0.93, 0.76, 0.75), c(1, 0.93, 0.76, 0)]),
                                           center: s, startRadius: 0, endRadius: 170))
            let span = w + 300
            for i in 0..<4 {
                let x = span - (d * kFar * 0.6 + t * 1.5 + hash(i) * span).truncatingRemainder(dividingBy: span) - 150
                let y = h * (0.06 + 0.09 * Double(i)) + hash(i + 40) * 20
                let s = 34 + hash(i + 80) * 30
                for (dx, dy, r) in [(-1.0, 0.1, 0.5), (-0.3, -0.15, 0.7), (0.5, 0.0, 0.6), (1.1, 0.15, 0.45)] {
                    ctx.fill(Path(ellipseIn: CGRect(x: x + dx * s - r * s, y: y + dy * s - r * s * 0.55,
                                                    width: 2 * r * s, height: 1.1 * r * s)),
                             with: .color(.white.opacity(0.55)))
                }
            }
        }
    }

    // MARK: Hills

    /// A range of hills along `base` (a fraction of the height), peaks up to `height` higher.
    private func ridge(_ ctx: inout GraphicsContext, w: Double, h: Double, k: Double, base: Double,
                       height: Double, color: Color) {
        let off = d * k + 400 * k
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h))
        for x in stride(from: 0.0, through: w + 6, by: 6) {
            let wx = x + off
            let lift = 0.45 * (0.5 + 0.5 * sin(wx / 230 + 1.0)) + 0.35 * abs(sin(wx / 97 + 0.3))
                + 0.20 * abs(sin(wx / 41 + 2.0))
            p.addLine(to: CGPoint(x: x, y: h * (base - height * lift)))
        }
        p.addLine(to: CGPoint(x: w + 6, y: h))
        p.closeSubpath()
        ctx.fill(p, with: .color(color))
    }

    private func hillY(_ wx: Double, _ h: Double) -> Double {
        h * 0.665 - (9 * sin(wx / 150 + 0.6) + 5 * sin(wx / 63 + 2.1) + 14 * sin(wx / 420 + 1.1))
    }

    /// Nearer hills with woods, and now and then a village with a church.
    private func hills(_ ctx: inout GraphicsContext, w: Double, h: Double) {
        let off = d * kMid + 400 * kMid
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h))
        for x in stride(from: 0.0, through: w + 6, by: 6) { p.addLine(to: CGPoint(x: x, y: hillY(x + off, h))) }
        p.addLine(to: CGPoint(x: w + 6, y: h))
        p.closeSubpath()
        ctx.fill(p, with: .color(dark ? c(0.06, 0.08, 0.12) : c(0.56, 0.67, 0.50)))

        let cell = 22.0
        let first = Int(floor(off / cell)) - 2, last = Int(ceil((off + w) / cell)) + 2
        for n in first...last {
            let r = hash(n)
            let wx = Double(n) * cell + hash(n + 31) * 10
            let x = wx - off
            let y = hillY(wx, h)
            let village = sin(Double(n) * 0.045 + 1.7) * sin(Double(n) * 0.017 + 0.4) > 0.22
            if village {
                if r < 0.72 { house(&ctx, x: x, y: y, n: n) }
                else if r > 0.95 { church(&ctx, x: x, y: y) }
            } else if r < 0.55 {
                tree(&ctx, x: x, y: y + 2, size: 11 + hash(n + 57) * 14, conifer: hash(n + 91) < 0.5)
            }
        }
    }

    private func tree(_ ctx: inout GraphicsContext, x: Double, y: Double, size s: Double, conifer: Bool) {
        let leaf = dark ? c(0.03, 0.05, 0.07) : c(0.33, 0.48, 0.33)
        if conifer {
            var p = Path()
            p.move(to: CGPoint(x: x, y: y - s * 1.6))
            p.addLine(to: CGPoint(x: x + s * 0.42, y: y))
            p.addLine(to: CGPoint(x: x - s * 0.42, y: y))
            p.closeSubpath()
            ctx.fill(p, with: .color(leaf))
        } else {
            ctx.fill(Path(CGRect(x: x - 1, y: y - s * 0.6, width: 2, height: s * 0.6)), with: .color(leaf))
            ctx.fill(Path(ellipseIn: CGRect(x: x - s * 0.5, y: y - s * 1.35, width: s, height: s * 0.9)), with: .color(leaf))
        }
    }

    private func house(_ ctx: inout GraphicsContext, x: Double, y: Double, n: Int) {
        let bw = 13 + hash(n + 3) * 9, bh = 8 + hash(n + 5) * 5
        let wall = dark ? c(0.07, 0.08, 0.11) : c(0.95, 0.93, 0.88)
        let roof = dark ? c(0.04, 0.05, 0.07) : c(0.74, 0.40, 0.31)
        ctx.fill(Path(CGRect(x: x - bw / 2, y: y - bh, width: bw, height: bh + 3)), with: .color(wall))
        var r = Path()
        r.move(to: CGPoint(x: x - bw / 2 - 2, y: y - bh))
        r.addLine(to: CGPoint(x: x, y: y - bh - 7))
        r.addLine(to: CGPoint(x: x + bw / 2 + 2, y: y - bh))
        r.closeSubpath()
        ctx.fill(r, with: .color(roof))
        // Windows: lit after dark, some of them.
        for i in 0..<2 where !dark || hash(n * 7 + i) < 0.75 {
            let wx = x - bw / 4 + Double(i) * bw / 2 - 1.5
            let wy = y - bh + 3
            if dark {
                let g = CGPoint(x: wx + 1.5, y: wy + 1.5)
                ctx.fill(Path(ellipseIn: CGRect(x: g.x - 9, y: g.y - 9, width: 18, height: 18)),
                         with: .radialGradient(Gradient(colors: [c(1, 0.78, 0.42, 0.45), c(1, 0.78, 0.42, 0)]),
                                               center: g, startRadius: 0, endRadius: 9))
            }
            ctx.fill(Path(CGRect(x: wx, y: wy, width: 3, height: 3)),
                     with: .color(dark ? c(1, 0.82, 0.48) : c(0.45, 0.52, 0.60)))
        }
    }

    private func church(_ ctx: inout GraphicsContext, x: Double, y: Double) {
        let wall = dark ? c(0.07, 0.08, 0.11) : c(0.93, 0.91, 0.86)
        let roof = dark ? c(0.04, 0.05, 0.07) : c(0.42, 0.46, 0.50)
        ctx.fill(Path(CGRect(x: x - 4, y: y - 26, width: 8, height: 29)), with: .color(wall))
        var s = Path()
        s.move(to: CGPoint(x: x - 5, y: y - 26))
        s.addLine(to: CGPoint(x: x, y: y - 42))
        s.addLine(to: CGPoint(x: x + 5, y: y - 26))
        s.closeSubpath()
        ctx.fill(s, with: .color(roof))
        ctx.fill(Path(CGRect(x: x + 4, y: y - 11, width: 16, height: 14)), with: .color(wall))
    }

    // MARK: A train the other way

    /// Every minute or so a train passes the other way on the next track: a blur while
    /// you're moving, at its own pace when you're stopped.
    private func otherTrain(_ ctx: inout GraphicsContext, w: Double, h: Double) {
        let base = h * 0.725
        var rail = Path()
        rail.move(to: CGPoint(x: 0, y: base + 1))
        rail.addLine(to: CGPoint(x: w, y: base + 1))
        ctx.stroke(rail, with: .color(dark ? c(0.25, 0.25, 0.3, 0.5) : c(0.35, 0.37, 0.4, 0.35)), lineWidth: 1)
        guard t > 0 else { return }
        let cycle = 58.0
        let n = Int(floor(t / cycle))
        let start = Double(n) * cycle + hash(n + 123) * 22
        guard t >= start else { return }
        let cars = 5 + Int(hash(n + 77) * 5), carW = 92.0, gap = 4.0
        let lead = w + 20 - (t - start) * (v + 33) * kOther
        let length = Double(cars) * (carW + gap)
        guard lead + length > -20, lead < w + 20 else { return }

        let bodyH = 20.0, top = base - bodyH - 2
        let body = dark ? c(0.10, 0.11, 0.14) : c(0.94, 0.94, 0.95)
        let band = dark ? c(1, 0.82, 0.50, 0.9) : c(0.22, 0.26, 0.32)
        let stripe = dark ? c(0.55, 0.10, 0.10) : c(0.82, 0.14, 0.14)
        for i in 0..<cars {
            let x = lead + Double(i) * (carW + gap)
            guard x < w + 10, x + carW > -10 else { continue }
            let rect = CGRect(x: x, y: top, width: carW, height: bodyH)
            if i == 0 {
                // The cab, nose first.
                var cab = Path()
                cab.move(to: CGPoint(x: x + 16, y: top))
                cab.addLine(to: CGPoint(x: x + carW, y: top))
                cab.addLine(to: CGPoint(x: x + carW, y: top + bodyH))
                cab.addLine(to: CGPoint(x: x, y: top + bodyH))
                cab.addQuadCurve(to: CGPoint(x: x + 16, y: top), control: CGPoint(x: x + 1, y: top + 2))
                ctx.fill(cab, with: .color(body))
                ctx.fill(Path(roundedRect: CGRect(x: x + 7, y: top + 4, width: 12, height: 6), cornerRadius: 2),
                         with: .color(dark ? c(0.6, 0.7, 0.8, 0.5) : c(0.22, 0.26, 0.32)))
                // Headlight.
                let hl = CGPoint(x: x + 3, y: top + bodyH - 5)
                ctx.fill(Path(ellipseIn: CGRect(x: hl.x - 10, y: hl.y - 10, width: 20, height: 20)),
                         with: .radialGradient(Gradient(colors: [c(1, 0.97, 0.85, dark ? 0.6 : 0.3), c(1, 0.97, 0.85, 0)]),
                                               center: hl, startRadius: 0, endRadius: 10))
                // Pantograph.
                var pan = Path()
                pan.move(to: CGPoint(x: x + 40, y: top))
                pan.addLine(to: CGPoint(x: x + 50, y: top - 8))
                pan.addLine(to: CGPoint(x: x + 44, y: top - 13))
                ctx.stroke(pan, with: .color(dark ? c(0.35, 0.35, 0.4) : c(0.3, 0.32, 0.35)), lineWidth: 1.2)
            } else {
                ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(body))
            }
            let wStart = i == 0 ? x + 26 : x + 6
            for wx in stride(from: wStart, to: x + carW - 8, by: 12) {
                ctx.fill(Path(roundedRect: CGRect(x: wx, y: top + 4, width: 8, height: 6), cornerRadius: 1.5),
                         with: .color(band))
            }
            ctx.fill(Path(CGRect(x: i == 0 ? x + 4 : x, y: top + bodyH - 6, width: i == 0 ? carW - 4 : carW, height: 2)),
                     with: .color(stripe))
        }
    }

    // MARK: Near: the verge, masts and wires

    private func vergeY(_ wx: Double, _ h: Double) -> Double {
        h * 0.75 - 3 * sin(wx / 37) - 2 * sin(wx / 13 + 1)
    }

    private func verge(_ ctx: inout GraphicsContext, w: Double, h: Double) {
        let off = d * kNear + 160
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h))
        for x in stride(from: 0.0, through: w + 4, by: 4) { p.addLine(to: CGPoint(x: x, y: vergeY(x + off, h))) }
        p.addLine(to: CGPoint(x: w + 4, y: h))
        p.closeSubpath()
        ctx.fill(p, with: .color(dark ? c(0.03, 0.04, 0.05) : c(0.44, 0.55, 0.39)))
        // Bushes flicking past.
        let cell = 46.0
        for n in Int(floor(off / cell)) - 1...Int(ceil((off + w) / cell)) + 1 where hash(n + 400) < 0.35 {
            let wx = Double(n) * cell + hash(n + 401) * 20
            let x = wx - off, y = vergeY(wx, h)
            let s = 10 + hash(n + 402) * 14
            ctx.fill(Path(ellipseIn: CGRect(x: x - s, y: y - s * 0.8, width: 2 * s, height: s * 1.3)),
                     with: .color(dark ? c(0.02, 0.03, 0.04) : c(0.34, 0.45, 0.30)))
        }
    }

    /// Overhead-line masts every 75 m with their cantilevers, the catenary sagging between
    /// them on droppers, and now and then a signal.
    private func masts(_ ctx: inout GraphicsContext, w: Double, h: Double) {
        let spacing = 300.0
        let off = d * kNear + 160
        let steel = dark ? c(0.0, 0.0, 0.01, 0.85) : c(0.27, 0.29, 0.32, 0.6)
        let wire = dark ? c(0.58, 0.58, 0.68, 0.5) : c(0.22, 0.24, 0.27, 0.45)
        let top = h * 0.495, arm = h * 0.515, contact = h * 0.545
        let first = Int(floor(off / spacing)) - 1, last = Int(ceil((off + w) / spacing)) + 1
        for n in first...last {
            let x = Double(n) * spacing - off
            let foot = vergeY(Double(n) * spacing, h) + 4
            var m = Path()
            m.move(to: CGPoint(x: x, y: foot))
            m.addLine(to: CGPoint(x: x, y: top))
            ctx.stroke(m, with: .color(steel), lineWidth: 4)
            var cant = Path()
            cant.move(to: CGPoint(x: x, y: arm))
            cant.addLine(to: CGPoint(x: x + 34, y: arm))
            cant.move(to: CGPoint(x: x, y: arm + 18))
            cant.addLine(to: CGPoint(x: x + 34, y: arm))
            cant.move(to: CGPoint(x: x + 30, y: arm))
            cant.addLine(to: CGPoint(x: x + 30, y: contact))
            ctx.stroke(cant, with: .color(steel), lineWidth: 1.6)

            // Messenger wire sagging to the next mast, the contact wire under it on droppers.
            let x0 = x + 30, x1 = x + spacing + 30, sag = 13.0
            var msg = Path()
            msg.move(to: CGPoint(x: x0, y: arm))
            msg.addQuadCurve(to: CGPoint(x: x1, y: arm), control: CGPoint(x: (x0 + x1) / 2, y: arm + 2 * sag))
            ctx.stroke(msg, with: .color(wire), lineWidth: 1)
            var cw = Path()
            cw.move(to: CGPoint(x: x0, y: contact))
            cw.addLine(to: CGPoint(x: x1, y: contact))
            ctx.stroke(cw, with: .color(wire), lineWidth: 1.2)
            var drop = Path()
            for k in 1..<8 {
                let f = Double(k) / 8
                let dx = x0 + (x1 - x0) * f
                let my = arm + 2 * sag * 2 * (1 - f) * f
                drop.move(to: CGPoint(x: dx, y: my))
                drop.addLine(to: CGPoint(x: dx, y: contact))
            }
            ctx.stroke(drop, with: .color(wire.opacity(0.6)), lineWidth: 0.6)

            // A signal on the odd mast: green, glowing after dark.
            if hash(n + 900) < 0.18 {
                let head = CGRect(x: x - 14, y: h * 0.60, width: 9, height: 20)
                ctx.fill(Path(roundedRect: head, cornerRadius: 3), with: .color(steel))
                let lamp = CGPoint(x: head.midX, y: head.minY + 6)
                let green = c(0.30, 1.0, 0.55)
                ctx.fill(Path(ellipseIn: CGRect(x: lamp.x - 12, y: lamp.y - 12, width: 24, height: 24)),
                         with: .radialGradient(Gradient(colors: [green.opacity(dark ? 0.55 : 0.3), green.opacity(0)]),
                                               center: lamp, startRadius: 0, endRadius: 12))
                ctx.fill(Path(ellipseIn: CGRect(x: lamp.x - 2.5, y: lamp.y - 2.5, width: 5, height: 5)),
                         with: .color(green))
            }
        }
    }

    // MARK: Your own track

    /// Ballast and rails along the bottom. Sleepers show at low speed and give way to a
    /// blur of streaks as you speed up, where they'd only flicker.
    private func track(_ ctx: inout GraphicsContext, w: Double, h: Double) {
        let top = h * 0.915
        ctx.fill(Path(CGRect(x: 0, y: top, width: w, height: h - top)),
                 with: .linearGradient(Gradient(colors: dark ? [c(0.05, 0.05, 0.06), c(0.09, 0.09, 0.10)]
                                                      : [c(0.62, 0.60, 0.56), c(0.74, 0.72, 0.68)]),
                                       startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: h)))
        let off = d * kTrack + 90
        let blur = min(max((v - 8) / 20, 0), 1)
        if blur < 1 {
            let gap = 30.0
            for k in Int(floor(off / gap)) - 1...Int(ceil((off + w) / gap)) + 1 {
                let x = Double(k) * gap - off
                ctx.fill(Path(CGRect(x: x, y: h * 0.93, width: 9, height: h * 0.05)),
                         with: .color((dark ? c(0.16, 0.14, 0.12) : c(0.45, 0.38, 0.32)).opacity(0.8 * (1 - blur))))
            }
        }
        if blur > 0 {
            for i in 0..<26 {
                let len = 30 + hash(i + 300) * 70
                let span = w + len
                let x = span - (off * (0.9 + 0.2 * hash(i + 301)) + hash(i) * span).truncatingRemainder(dividingBy: span) - len
                let y = top + 4 + hash(i + 302) * (h - top - 8)
                var p = Path()
                p.move(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: x + len, y: y))
                ctx.stroke(p, with: .color((dark ? Color.white : Color.black).opacity(0.10 * blur)), lineWidth: 1)
            }
        }
        for y in [h * 0.935, h * 0.97] {
            var r = Path()
            r.move(to: CGPoint(x: 0, y: y))
            r.addLine(to: CGPoint(x: w, y: y))
            ctx.stroke(r, with: .color(dark ? c(0.55, 0.57, 0.62, 0.6) : c(0.38, 0.38, 0.40)), lineWidth: 2.5)
            var shine = Path()
            shine.move(to: CGPoint(x: 0, y: y - 1))
            shine.addLine(to: CGPoint(x: w, y: y - 1))
            ctx.stroke(shine, with: .color(.white.opacity(dark ? 0.25 : 0.5)), lineWidth: 0.7)
        }
    }
}
