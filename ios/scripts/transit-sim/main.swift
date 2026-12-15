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
        if let t = s.arrival { knots.append((t.timeIntervalSince1970, a)) }
        if let t = s.departure { knots.append((t.timeIntervalSince1970, a)) }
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

@MainActor func ride(_ id: String, lag: Double, minutes: Double) async -> String {
    guard let trip = try? await Motis.trip(id: id) else { return "\(id): trip fetch failed" }
    let label = lag > 60 ? "car \(Int(lag))s behind \(trip.title)" : "riding \(trip.title) (\(trip.mode)) → \(trip.direction)"
    print("== \(label): \(trip.stopovers.count) stops, \(trip.shape.count) shape points")
    let finder = TransitFinder()
    let t0 = ProcessInfo.processInfo.environment["T0"].flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
    var last = ""
    var result = "nothing"
    for f in path(trip, t0: t0, seconds: minutes * 60, step: 5, lag: lag) {
        finder.update(location: CLLocation(coordinate: f.c, timestamp: f.t), speed: f.speed, course: f.course)
        try? await Task.sleep(nanoseconds: 400_000_000)
        var s = "\(finder.state)"
        if let g = finder.guess { s += " guess=\(g.title)→\(g.direction)" }
        if let tr = finder.trip {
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

@MainActor func main() async {
    let args = CommandLine.arguments.dropFirst()
    var results: [String] = []
    var i = args.startIndex
    while i < args.endIndex {
        let id = args[i]
        let lag = Double(args[args.index(after: i)]) ?? 20
        results.append(await ride(id, lag: lag, minutes: lag > 60 ? 6 : 7))
        i = args.index(i, offsetBy: 2)
    }
    print("\nRESULTS")
    results.forEach { print($0) }
}

await main()
