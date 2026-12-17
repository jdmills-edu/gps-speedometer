import CoreLocation
import Foundation

// Which vehicle are you on? Compares your GPS fixes with where every nearby vehicle should
// be right now (from the timetable and live delays). Pure logic, no networking: a port of
// the prototype that was tested against live Transitous data in Berlin, where it named
// trams, buses, U-Bahn, S-Bahn and regional trains within 1–3 minutes, and gave nothing
// for cars driving the same streets a couple of minutes behind a bus or tram.
//
// Each poll, every vehicle near you is scored 0…1 on:
//   • how far you are from its route (50 m tolerance; 250 m when the operator only
//     publishes straight lines between stops),
//   • how far you are ahead of or behind where it should be, in seconds along the route
//     (90 s tolerance with live data, 180 s without: real trains accelerate, brake
//     and run early or late, so the first ride, on a Stuttgart S1, sat at "Probably"
//     with 60 s),
//   • whether it's heading your way.
// Scores add up as evidence (decaying by 0.7 a poll). Standing still adds more: vehicles
// due to stand at a stop here gain, those due to pass straight through lose most of theirs.
// Two vehicles with the same line name are treated as one answer: you can't tell two M10s
// running in convoy apart, and it doesn't matter.

/// A flat approximation around one point, in metres (x east, y north).
struct LocalFrame {
    let origin: CLLocationCoordinate2D
    private let kx: Double
    private static let r = 6_371_000.0

    init(_ origin: CLLocationCoordinate2D) {
        self.origin = origin
        kx = .pi / 180 * Self.r * cos(origin.latitude * .pi / 180)
    }

    func xy(_ c: CLLocationCoordinate2D) -> SIMD2<Double> {
        SIMD2((c.longitude - origin.longitude) * kx, (c.latitude - origin.latitude) * .pi / 180 * Self.r)
    }

    func coordinate(_ p: SIMD2<Double>) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: origin.latitude + p.y / Self.r * 180 / .pi,
                               longitude: origin.longitude + (kx == 0 ? 0 : p.x / kx))
    }
}

/// A route in a local frame: projection onto it and distance along it.
struct LocalLine {
    let points: [SIMD2<Double>]
    let cumulative: [Double]
    var length: Double { cumulative.last ?? 0 }

    init(_ coords: [CLLocationCoordinate2D], frame: LocalFrame) {
        points = coords.map(frame.xy)
        var cum = [0.0]
        for i in points.indices.dropFirst() {
            cum.append(cum[i - 1] + Self.distance(points[i - 1], points[i]))
        }
        cumulative = cum
    }

    static func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let d = b - a
        return (d.x * d.x + d.y * d.y).squareRoot()
    }

    /// The point `along` metres down the line (clamped to its ends).
    func point(at along: Double) -> SIMD2<Double>? {
        guard let first = points.first else { return nil }
        guard points.count > 1, along > 0 else { return first }
        guard let i = cumulative.indices.dropFirst().first(where: { cumulative[$0] >= along }) else { return points.last }
        let seg = cumulative[i] - cumulative[i - 1]
        let u = seg > 0 ? (along - cumulative[i - 1]) / seg : 0
        return points[i - 1] + (points[i] - points[i - 1]) * u
    }

    /// Distance from the line, distance along it, and its bearing there.
    func project(_ q: SIMD2<Double>) -> (offset: Double, along: Double, bearing: Double?) {
        guard points.count > 1 else {
            return (points.first.map { Self.distance($0, q) } ?? .infinity, 0, nil)
        }
        var best = (offset: Double.infinity, along: 0.0, bearing: Double?.none)
        for i in 0..<(points.count - 1) {
            let a = points[i], d = points[i + 1] - a
            let l2 = d.x * d.x + d.y * d.y
            let u = l2 == 0 ? 0 : max(0, min(1, ((q - a).x * d.x + (q - a).y * d.y) / l2))
            let off = Self.distance(a + d * u, q)
            if off < best.offset {
                let brg: Double? = l2 > 0 ? (atan2(d.x, d.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) : nil
                best = (off, cumulative[i] + u * l2.squareRoot(), brg)
            }
        }
        return best
    }
}

struct TransitMatcher {
    struct Fix {
        let coordinate: CLLocationCoordinate2D
        let time: Date
        let course: Double?
        let speed: Double
        let accuracy: Double
    }

    enum Verdict: Equatable {
        case nothing
        case probably(String)   // trip id
        case found(String)
    }

    /// Can't do 100 km/h.
    static let slowModes: Set<String> = ["BUS", "TRAM", "FERRY", "AERIAL_LIFT", "AREAL_LIFT", "CABLE_CAR", "FUNICULAR"]

    private var evidence: [String: Double] = [:]
    private var goodTimes: [String: [Date]] = [:]
    private var names: [String: String] = [:]
    private var stoppedRight: Set<String> = []

    var hasCandidates: Bool { (evidence.values.max() ?? 0) > 0.3 }

    /// Drops a trip and any other trip with the same line name (feeds can carry the same
    /// vehicle twice). Returns the ids dropped.
    @discardableResult
    mutating func forget(_ id: String) -> [String] {
        let name = names[id]
        let ids = evidence.keys.filter { $0 == id || (name != nil && !name!.isEmpty && name != "?" && names[$0] == name) }
        for k in ids + [id] {
            evidence[k] = nil
            goodTimes[k] = nil
            stoppedRight.remove(k)
        }
        return ids
    }

    /// One poll while moving. Returns the best score, for backing off when nothing's near.
    @discardableResult
    mutating func observe(_ segments: [Motis.Segment], fix: Fix, ignoring rejected: Set<String>) -> Double {
        for k in evidence.keys { evidence[k]! *= 0.7 }
        var scores: [String: Double] = [:]
        let frame = LocalFrame(fix.coordinate)
        for s in segments {
            if fix.speed > 28 && Self.slowModes.contains(s.mode) { continue }
            let sc = Self.score(s, fix: fix, frame: frame)
            guard sc > 0 else { continue }
            for id in s.tripIds where !rejected.contains(id) && sc > (scores[id] ?? 0) {
                scores[id] = sc
                names[id] = Self.normalize(s.name)
            }
        }
        for (id, sc) in scores {
            evidence[id, default: 0] += sc
            if sc > 0.35 { goodTimes[id, default: []].append(fix.time) }
        }
        evidence = evidence.filter { $0.value > 0.02 }
        return scores.values.max() ?? 0
    }

    /// Once per stop, while you stand still.
    mutating func stopped(_ segments: [Motis.Segment], fix: Fix) {
        let frame = LocalFrame(fix.coordinate)
        let t = fix.time
        var verdicts: [String: Bool] = [:]
        for s in segments {
            guard t > s.departure.addingTimeInterval(-120), t < s.arrival.addingTimeInterval(120) else { continue }
            let fromD = LocalLine.distance(frame.xy(s.from.coordinate), .zero)
            let toD = LocalLine.distance(frame.xy(s.to.coordinate), .zero)
            let here = (fromD < 300 && abs(t.timeIntervalSince(s.departure)) < 120)
                || (toD < 300 && abs(t.timeIntervalSince(s.arrival)) < 120)
            var v: Bool?
            if here {
                v = true
            } else if t > s.departure.addingTimeInterval(20), t < s.arrival.addingTimeInterval(-20) {
                let line = LocalLine(s.shape, frame: frame)
                let p = line.project(.zero)
                let dur = s.arrival.timeIntervalSince(s.departure)
                let speed = max(line.length / max(dur, 30), 3)
                let expected = t.timeIntervalSince(s.departure) / dur * line.length
                if p.offset < 80, abs(p.along - expected) / speed < 90, min(p.along, line.length - p.along) > 300 {
                    v = false // due to be moving past here, not stopping
                }
            }
            guard let v else { continue }
            for id in s.tripIds { verdicts[id] = (verdicts[id] ?? false) || v }
        }
        for (id, stops) in verdicts where evidence[id] != nil {
            if stops {
                evidence[id]! += 0.6
                stoppedRight.insert(id)
            } else {
                evidence[id]! *= 0.25
            }
        }
    }

    func verdict() -> Verdict {
        guard let top = evidence.max(by: { $0.value < $1.value }) else { return .nothing }
        let best = top.key, e = top.value
        let name = names[best] ?? ""
        let rival = evidence.filter { $0.key != best && (names[$0.key] ?? "") != name }.values.max() ?? 0
        let times = goodTimes[best] ?? []
        let span = times.last.map { $0.timeIntervalSince(times[0]) } ?? 0
        let enough = (times.count >= 3 && span >= 60 && stoppedRight.contains(best))
            || (times.count >= 5 && span >= 150)
        if enough && e >= 1.4 && e >= 1.6 * rival { return .found(best) }
        if e >= 1.2 && e >= 1.3 * rival { return .probably(best) }
        return .nothing
    }

    static func normalize(_ name: String) -> String {
        name.replacingOccurrences(of: " ", with: "").uppercased()
    }

    /// 0…1: how well one vehicle's run between two stops fits your fix.
    static func score(_ s: Motis.Segment, fix: Fix, frame: LocalFrame) -> Double {
        let t = fix.time
        guard t >= s.departure.addingTimeInterval(-60), t <= s.arrival.addingTimeInterval(60) else { return 0 }
        let line = LocalLine(s.shape, frame: frame)
        guard line.length >= 1 else { return 0 }
        let p = line.project(.zero)
        let straight = s.shape.count <= 3
        let tx = (straight ? 250 : 50) + min(fix.accuracy, 100)
        guard p.offset <= 3 * tx else { return 0 }

        let dur = max(s.arrival.timeIntervalSince(s.departure), 30)
        let vseg = max(line.length / dur, 3)
        let f = t.timeIntervalSince(s.departure) / dur
        var lag = (p.along - max(0, min(1, f)) * line.length) / vseg // + = you're ahead of it
        // Outside its running time it's standing at a stop: time from you to that stop.
        if f < 0 { lag = p.along / vseg + (p.along > 50 ? -f * dur : 0) }
        if f > 1 { lag = -(line.length - p.along) / vseg - (line.length - p.along > 50 ? (f - 1) * dur : 0) }
        let tt: Double = s.realTime ? 90 : 180

        var heading = 1.0
        if let course = fix.course, let brg = p.bearing, fix.speed > 3 {
            var d = abs(course - brg).truncatingRemainder(dividingBy: 360)
            if d > 180 { d = 360 - d }
            let (lo, hi): (Double, Double) = straight ? (60, 110) : (35, 100)
            heading = d > hi ? 0 : d < lo ? 1 : exp(-pow((d - lo) / 30, 2))
        }
        // It's standing at a stop, but you're moving: probably not this one.
        if (f < 0 || f > 1) && fix.speed > 6 { heading *= 0.3 }

        return exp(-pow(p.offset / tx, 2)) * exp(-pow(lag / tt, 2)) * heading
    }
}


/// "You're on rails": your track hugs railway lines, even before (or without) knowing
/// which train. The rail geometry comes free with the vehicle lookups (each run's route
/// between two stops), so no map data is needed. A road beside the railway (the B29 along
/// the Rems) can come within a few tens of metres, so it takes most of the last ~2
/// minutes of moving fixes on the rails, not a few. How you stop tells them apart too:
/// trains stop at stations, cars at lights and junctions. A stop at a station makes it
/// easier to say "train"; two stops away from any station in ten minutes make it much
/// harder. And you can say "not on a train" (`suppress`), which holds for 30 minutes.
struct RailTrack {
    private struct Shape {
        let coords: [CLLocationCoordinate2D]
        let minLat, maxLat, minLon, maxLon: Double
    }
    private var shapes: [String: Shape] = [:]
    private var order: [String] = []
    /// Rail stations (the ends of every rail run seen), keyed to ~10 m.
    private var stations: [String: CLLocationCoordinate2D] = [:]
    private var hits: [(t: Date, d: Double, acc: Double)] = []
    private var stillSince: (t: Date, c: CLLocationCoordinate2D)?
    private var stops: [(t: Date, atStation: Bool)] = []
    private var suppressedUntil: Date?
    private(set) var onRails = false

    /// Where GPS usually goes: metros and city S-Bahn lines run in tunnels.
    static let undergroundModes: Set<String> = ["SUBWAY", "METRO", "SUBURBAN"]
    static let roadModes: Set<String> = ["BUS", "COACH", "TRAM", "FERRY", "FUNICULAR", "AERIAL_LIFT",
                                         "AREAL_LIFT", "CABLE_CAR", "OTHER", "CAR", "WALK", "BIKE",
                                         "AIRPLANE"]

    /// Keeps the rail runs' shapes (the latest 400) and their stations.
    mutating func add(_ segments: [Motis.Segment]) {
        for s in segments where !Self.roadModes.contains(s.mode) && s.shape.count >= 2 {
            for c in [s.from.coordinate, s.to.coordinate] {
                stations[String(format: "%.4f,%.4f", c.latitude, c.longitude)] = c
            }
            let key = "\(s.from.name)|\(s.to.name)|\(s.shape.count)"
            guard shapes[key] == nil else { continue }
            let lats = s.shape.map(\.latitude), lons = s.shape.map(\.longitude)
            shapes[key] = Shape(coords: s.shape, minLat: lats.min()!, maxLat: lats.max()!,
                                minLon: lons.min()!, maxLon: lons.max()!)
            order.append(key)
        }
        while order.count > 400 { shapes[order.removeFirst()] = nil }
        if stations.count > 2000 { stations = [:] }
    }

    /// Metres to the nearest known railway (infinity if none within about 2 km).
    func distance(_ c: CLLocationCoordinate2D) -> Double {
        let m = 0.02
        let frame = LocalFrame(c)
        var best = Double.infinity
        for s in shapes.values where c.latitude >= s.minLat - m && c.latitude <= s.maxLat + m
            && c.longitude >= s.minLon - m * 1.5 && c.longitude <= s.maxLon + m * 1.5 {
            best = min(best, LocalLine(s.coords, frame: frame).project(.zero).offset)
        }
        return best
    }

    /// Metres to the nearest known station.
    func stationDistance(_ c: CLLocationCoordinate2D) -> Double {
        let frame = LocalFrame(c)
        return stations.values.map { LocalLine.distance(.zero, frame.xy($0)) }.min() ?? .infinity
    }

    /// "Not on a train": rails don't count for 30 minutes.
    mutating func suppress(at t: Date) {
        suppressedUntil = t.addingTimeInterval(1800)
        onRails = false
    }

    var suppressed: Bool { suppressedUntil != nil }

    /// Every fix. Only moving ones count towards the share (standing in a station keeps
    /// the answer); stops of 15 s or more are judged where they happened.
    @discardableResult
    mutating func observe(_ fix: TransitMatcher.Fix) -> Bool {
        hits.removeAll { fix.time.timeIntervalSince($0.t) > 600 }
        stops.removeAll { fix.time.timeIntervalSince($0.t) > 900 }
        if let u = suppressedUntil, fix.time >= u { suppressedUntil = nil }

        if fix.speed < 1 {
            if stillSince == nil { stillSince = (fix.time, fix.coordinate) }
        } else if fix.speed > 3, let still = stillSince {
            stillSince = nil
            if fix.time.timeIntervalSince(still.t) >= 15, fix.accuracy <= 40 {
                stops.append((fix.time, stationDistance(still.c) <= 300))
            }
        }

        // A blurry fix (over 40 m) can't tell the railway from the road beside it: it
        // counts neither way, and the answer stands until sharper fixes come.
        if fix.speed > 4, fix.accuracy <= 40 {
            hits.append((fix.time, distance(fix.coordinate), fix.accuracy))
            if hits.count > 150 { hits.removeFirst(hits.count - 150) }
        } else if hits.isEmpty {
            onRails = false
        }
        guard suppressedUntil == nil else { onRails = false; return false }
        guard fix.speed > 4, fix.accuracy <= 40 else { return onRails }

        let stray = stops.filter { !$0.atStation && fix.time.timeIntervalSince($0.t) <= 600 }.count
        let atStation = stops.contains { $0.atStation }
        // Stopping where cars stop: only very close, nearly all the time, will do.
        let base: Double = stray >= 2 ? 15 : 30
        let need: Double = stray >= 2 ? 0.97 : atStation ? 0.75 : 0.85

        let recent = hits.suffix(120)
        let span = (recent.last?.t).flatMap { l in recent.first.map { l.timeIntervalSince($0.t) } } ?? 0
        let on = recent.filter { $0.d <= base + $0.acc / 4 }.count
        let share = Double(on) / Double(max(1, recent.count))
        // On: 60+ moving fixes over 75 s+ and the share above. Off again below 60%, or
        // straight away once stops say car.
        if onRails {
            onRails = share >= (stray >= 2 ? need : 0.6)
        } else {
            onRails = recent.count >= 60 && span >= 75 && share >= need
        }
        return onRails
    }

    mutating func clear() {
        hits = []
        stops = []
        stillSince = nil
        onRails = false
    }
}
