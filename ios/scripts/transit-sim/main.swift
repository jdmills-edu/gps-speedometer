import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Rides (or drives behind) a real trip, feeding simulated GPS fixes to the real TransitFinder.

struct SimFix { let t: Date; let c: CLLocationCoordinate2D; let course: Double?; let speed: Double }

func path(_ trip: TransitTrip, t0: Date, seconds: Double, step: Double, lag: Double) -> [SimFix] {
    let frame = LocalFrame(trip.shape[0])
    let line = LocalLine(trip.shape, frame: frame)
    var knots: [(Double, Double)] = []
    for s in trip.stopovers {
        guard let c = s.stop.coordinate else { continue }
        let a = line.project(frame.xy(c)).along
        // Timetables round to the minute: a "0 min" stop is really ~30 s standing.
        let dwell = s.arrival != nil && s.arrival == s.departure ? 15.0 : 0
        if let t = s.arrival { knots.append((t.timeIntervalSince1970 - dwell, a)) }
        if let t = s.departure { knots.append((t.timeIntervalSince1970 + dwell, a)) }
    }
    knots.sort { $0.0 < $1.0 }
    func along(_ t: Double) -> Double {
        if t <= knots[0].0 { return knots[0].1 }
        for i in 0..<(knots.count - 1) where knots[i].0 <= t && t <= knots[i + 1].0 {
            let (ta, a) = knots[i], (tb, b) = knots[i + 1]
            return tb == ta ? a : a + (b - a) * (t - ta) / (tb - ta)
        }
        return knots.last!.1
    }
    func point(_ s: Double) -> SIMD2<Double> {
        let s = max(0, min(line.length, s))
        for i in 0..<(line.points.count - 1) where line.cumulative[i + 1] >= s {
            let seg = line.cumulative[i + 1] - line.cumulative[i]
            let u = seg == 0 ? 0 : (s - line.cumulative[i]) / seg
            return line.points[i] + (line.points[i + 1] - line.points[i]) * u
        }
        return line.points.last!
    }
    let r = 6_371_000.0, o = trip.shape[0]
    var out: [SimFix] = []
    var rng = SystemRandomNumberGenerator()
    for k in stride(from: 0.0, to: seconds, by: step) {
        let t = t0.timeIntervalSince1970 + k
        let p = point(along(t - lag)), p2 = point(along(t - lag + 5))
        let d = p2 - p
        let speed = (d.x * d.x + d.y * d.y).squareRoot() / 5
        let course: Double? = speed > 0.5 ? (atan2(d.x, d.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) : nil
        let nx = Double.random(in: -12...12, using: &rng), ny = Double.random(in: -12...12, using: &rng)
        let lat = o.latitude + (p.y + ny) / r * 180 / .pi
        let lon = o.longitude + (p.x + nx) / (r * cos(o.latitude * .pi / 180)) * 180 / .pi
        out.append(SimFix(t: Date(timeIntervalSince1970: t), c: .init(latitude: lat, longitude: lon), course: course, speed: speed))
    }
    return out
}

let t0Global = ProcessInfo.processInfo.environment["T0"].flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()

@MainActor func ride(_ id: String, lag: Double, minutes: Double) async -> String {
    guard let trip = try? await Motis.trip(id: id) else { return "\(id): trip fetch failed" }
    let label = lag > 60 ? "car \(Int(lag))s behind \(trip.title)" : "riding \(trip.title) (\(trip.mode)) → \(trip.direction)"
    print("== \(label): \(trip.stopovers.count) stops, \(trip.shape.count) shape points")
    let finder = TransitFinder()
    // DEST="Stop name": pick that stop once the trip is found, and print the reminder.
    let dest = ProcessInfo.processInfo.environment["DEST"]
    var simNow = Date()
    finder.onApproach = { text in print(String(format: "  REMINDER t+%.0fs: ", simNow.timeIntervalSince(t0Global)) + text) }
    let t0 = t0Global
    var last = ""
    var result = "nothing"
    for f in path(trip, t0: t0, seconds: minutes * 60, step: 5, lag: lag) {
        simNow = f.t
        finder.update(location: CLLocation(coordinate: f.c, timestamp: f.t), speed: f.speed, course: f.course)
        try? await Task.sleep(nanoseconds: 400_000_000)
        if let dest, finder.destination == nil, let tr = finder.trip, finder.nextIndex != nil,
           let i = tr.stopovers.firstIndex(where: { $0.stop.name.contains(dest) }) {
            finder.setDestination(i)
            print("  picked \(tr.stopovers[i].stop.name) (index \(i), next \(finder.nextIndex!)) due \(tr.stopovers[i].timeText ?? "?")")
        }
        var s = "\(finder.state)"
        if let g = finder.guess { s += " guess=\(g.title)→\(g.direction)" }
        if let tr = finder.trip {
            s += " dest=\(finder.destinationProgress.map { String(format: "%.2f", $0) } ?? "-") togo=\(finder.stopsToGo.map(String.init) ?? "-")"
            s += " trip=\(tr.title)→\(tr.direction) next=\(finder.next?.stop.name ?? "-") \(finder.next?.timeText ?? "")"
            s += " progress=\(finder.progress.map { String(format: "%.2f", $0) } ?? "-")"
        }
        if s != last {
            print(String(format: "  t+%3.0fs v=%4.1f ", f.t.timeIntervalSince(t0), f.speed) + s)
            last = s
        }
        if finder.state == .found, result == "nothing" {
            result = (TransitMatcher.normalize(finder.trip!.title) == TransitMatcher.normalize(trip.title)
                      || finder.trip!.id == trip.id) ? "CORRECT \(finder.trip!.title)" : "WRONG \(finder.trip!.title)"
            result += String(format: " after %.0fs", f.t.timeIntervalSince(t0))
        }
    }
    return "\(label) -> \(result)"
}

/// Ride trip A to the stop named `at`, wait on the platform, then ride trip B from there.
@MainActor func transfer(_ a: String, _ b: String, at name: String, minutes: Double) async -> String {
    guard let ta = try? await Motis.trip(id: a), let tb = try? await Motis.trip(id: b) else { return "xfer: trip fetch failed" }
    guard let sa = ta.stopovers.first(where: { $0.stop.name.contains(name) }), let arr = sa.arrival,
          let sb = tb.stopovers.first(where: { $0.stop.name.contains(name) }), let dep = sb.departure,
          let c = sb.stop.coordinate else { return "xfer: no stop \(name)" }
    let label = "\(ta.title)→\(ta.direction) then \(tb.title)→\(tb.direction) at \(name)"
    print("== \(label): arrive \(arr), depart \(dep)")
    let lag = 20.0
    let t0 = arr.addingTimeInterval(-8 * 60)
    var fixes = path(ta, t0: t0, seconds: arr.timeIntervalSince(t0) + lag + 15, step: 5, lag: lag)
    var t = arr.addingTimeInterval(lag + 15)
    while t < dep.addingTimeInterval(lag) {
        let j = { Double.random(in: -0.00005...0.00005) }
        fixes.append(SimFix(t: t, c: .init(latitude: c.latitude + j(), longitude: c.longitude + j()), course: nil, speed: 0))
        t = t.addingTimeInterval(5)
    }
    fixes += path(tb, t0: t, seconds: minutes * 60, step: 5, lag: lag)
    let finder = TransitFinder()
    var last = "", firstOnB: Double?, wasOnA = false
    for f in fixes {
        finder.update(location: CLLocation(coordinate: f.c, timestamp: f.t), speed: f.speed, course: f.course)
        try? await Task.sleep(nanoseconds: 400_000_000)
        var s = "\(finder.state)"
        if let g = finder.guess { s += " guess=\(g.title)→\(g.direction)" }
        if let tr = finder.trip { s += " trip=\(tr.title)→\(tr.direction) next=\(finder.next?.stop.name ?? "-")" }
        if s != last {
            print(String(format: "  t%+5.0fs (vs B dep) v=%4.1f ", f.t.timeIntervalSince(dep), f.speed) + s)
            last = s
        }
        if finder.state == .found, let tr = finder.trip {
            if tr.id == ta.id { wasOnA = true }
            if tr.id == tb.id || (tr.direction == tb.direction && TransitMatcher.normalize(tr.title) == TransitMatcher.normalize(tb.title)),
               firstOnB == nil, f.t > dep { firstOnB = f.t.timeIntervalSince(dep) }
        }
    }
    let end = finder.trip.map { "\($0.title)→\($0.direction)" } ?? "\(finder.state)"
    return "\(label) -> A found: \(wasOnA), B found after: \(firstOnB.map { "\(Int($0))s" } ?? "never"), end: \(end)"
}

@MainActor func main() async {
    let args = CommandLine.arguments.dropFirst()
    var results: [String] = []
    var i = args.startIndex
    while i < args.endIndex {
        let id = args[i]
        if id == "xfer" {
            let v = Array(args[i...].prefix(5))
            results.append(await transfer(v[1], v[2], at: v[3], minutes: Double(v[4]) ?? 8))
            i = args.index(i, offsetBy: 5)
            continue
        }
        let lag = Double(args[args.index(after: i)]) ?? 20
        results.append(await ride(id, lag: lag, minutes: lag > 60 ? 6 : Double(ProcessInfo.processInfo.environment["MIN"] ?? "7")!))
        i = args.index(i, offsetBy: 2)
    }
    print("\nRESULTS")
    results.forEach { print($0) }
}

await main()
