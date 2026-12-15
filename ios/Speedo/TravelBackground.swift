import SwiftUI

/// The app's backdrop, themed by how you're travelling: drifting clouds in the air, passing
/// sleepers on a train, tunnel lights on the metro, the overhead wire on a tram, lane
/// markings on a bus, waves on a ferry, a footpath on foot. Driving keeps the plain
/// grouped background. Everything is faint (the cards sit on top on material) and stands
/// still with Reduce Motion.
struct TravelBackground: View {
    let travel: Travel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            LinearGradient(colors: palette, startPoint: .top, endPoint: .bottom)
            if hasScenery {
                TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { tl in
                    Canvas { ctx, size in
                        let t = reduceMotion ? 0 : tl.date.timeIntervalSinceReferenceDate
                        draw(&ctx, size: size, t: t)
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
        case (.train, false): return [rgb(0.86, 0.88, 0.92), rgb(0.93, 0.92, 0.90), rgb(0.88, 0.86, 0.82)]
        case (.train, true): return [rgb(0.07, 0.08, 0.12), rgb(0.12, 0.12, 0.16), rgb(0.16, 0.14, 0.13)]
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
            // Speed lines across the sky, rails and sleepers along the bottom.
            for i in 0..<9 {
                let y = h * (0.08 + 0.07 * Double(i))
                let len = 60 + Double((i * 37) % 90)
                let x = slide(90 + Double(i % 3) * 40, w + len, Double(i) * 97) + w
                var p = Path()
                p.move(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: x + len, y: y))
                ctx.stroke(p, with: .color(ink(0.06)), lineWidth: 1.5)
            }
            rails(&ctx, w: w, h: h, gap: 34, offset: slide(120, 34))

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
