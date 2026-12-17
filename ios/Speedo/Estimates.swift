import Foundation

// Speed without GPS: in a tunnel, a deep cutting, an underground station, or a train whose
// metal body blocks the sky. Two sources, never shown as if they were GPS:
//
//   timetable  When the train, tram or bus you're on has been identified (TransitFinder),
//              its stop times and route say where it should be now. Between two stops the
//              speed follows a trapezoid: speeding up at the mode's usual rate, cruising,
//              slowing for the next stop, timed to leave and arrive on schedule (with the
//              delay measured while GPS was good). Standing at a stop it's 0.
//
//   motion     The accelerometer, read along the direction of travel. While GPS is good it
//              learns which way in the phone that is by comparing its readings with how GPS
//              speed changes (a least-squares fit, which also takes out the sensor's bias).
//              When GPS goes, it adds up acceleration from the last GPS speed. That drifts,
//              so it's only trusted for 3 minutes, its uncertainty grows every second, and it
//              stops if the phone is picked up or turned (the fit no longer applies). When
//              the phone goes quiet at low speed, the vehicle has stopped: speed 0.
//
// The motion estimate covers the first 30 s of an outage when it's calibrated (it starts
// from the speed GPS last measured, so there's no jump), then the timetable takes over
// if there is one. A held train the timetable thinks is moving is caught by the quiet
// phone. With neither, there's no speed ("--"), as before.
//
// Foundation only, so it runs in the Linux harness (scripts/recording-test).

/// A speed not measured by GPS.
struct SpeedEstimate: Equatable {
    var speed: Double          // m/s
    var source: EstimateSource
    var uncertainty: Double    // ± m/s
}

// MARK: - Timetable

/// Where a vehicle should be, from its stop times and route.
struct TimetableProfile {
    struct Stop {
        var along: Double      // m along the route
        var arrival: Double?   // seconds since 1970
        var departure: Double?
    }

    struct Position: Equatable {
        var along: Double
        var speed: Double
        var dwelling: Bool     // standing at a stop
    }

    let stops: [Stop]
    /// Usual acceleration and braking, m/s².
    let accel: Double

    init(stops: [Stop], accel: Double) {
        self.stops = stops
        self.accel = accel
    }

    /// Typical acceleration for a MOTIS mode: trains are gentle, buses and trams brisk.
    static func accel(forMode mode: String) -> Double {
        switch mode {
        case "BUS", "COACH", "TRAM": return 1.0
        case "SUBWAY", "METRO": return 0.9
        case "SUBURBAN": return 0.7
        case "FERRY", "AERIAL_LIFT", "AREAL_LIFT", "CABLE_CAR", "FUNICULAR": return 0.3
        default: return 0.5
        }
    }

    /// Nil before the first departure, after the last arrival, or without times.
    func position(at t: Double) -> Position? {
        var prev: (along: Double, departure: Double)?
        for s in stops {
            guard let arr = s.arrival ?? s.departure, let dep = s.departure ?? s.arrival else { continue }
            if let p = prev, t > p.departure, t < arr {
                return Self.run(from: p.along, to: s.along, depart: p.departure, arrive: arr, at: t, accel: accel)
            }
            if t >= arr && t <= dep {
                return Position(along: s.along, speed: 0, dwelling: true)
            }
            prev = (s.along, dep)
        }
        return nil
    }

    /// Between two stops: accelerate, cruise, brake, arriving on time.
    static func run(from a: Double, to b: Double, depart: Double, arrive: Double, at t: Double, accel: Double) -> Position {
        let d = max(0, b - a), total = arrive - depart, tau = min(max(0, t - depart), total)
        guard d > 0, total > 0 else { return Position(along: a, speed: 0, dwelling: true) }
        var acc = accel
        // Cruise speed v with d = v·T − v²/a; if even a triangle needs more than `accel`,
        // use the gentlest triangle that makes it.
        let disc = acc * acc * total * total - 4 * acc * d
        var v: Double
        if disc >= 0 {
            v = (acc * total - disc.squareRoot()) / 2
        } else {
            acc = 4 * d / (total * total)
            v = 2 * d / total
        }
        let t1 = v / acc
        let speed: Double, x: Double
        if tau < t1 {
            speed = acc * tau; x = 0.5 * acc * tau * tau
        } else if tau > total - t1 {
            let r = total - tau
            speed = acc * r; x = d - 0.5 * acc * r * r
        } else {
            speed = v; x = 0.5 * acc * t1 * t1 + v * (tau - t1)
        }
        return Position(along: a + min(d, max(0, x)), speed: max(0, speed), dwelling: false)
    }
}

// MARK: - Motion

/// One accelerometer reading, in the phone's own axes.
struct MotionSample {
    var t: Double              // seconds
    var accel: SIMD3<Double>   // m/s², gravity removed
    var gravity: SIMD3<Double> // unit vector, pointing down
    var rotation: Double       // rad/s, how fast the phone is turning
}

/// Speed from the accelerometer, calibrated against GPS while GPS is good.
struct InertialSpeed {
    static let maxSpan = 180.0      // s without GPS before it's no longer trusted
    static let quietLevel = 0.06    // m/s², shaking below this is a stopped vehicle
    static let quietTime = 4.0      // s
    static let maxStopSpeed = 3.0   // m/s, only call it stopped below this

    // Calibration: GPS acceleration ≈ w · horizontal acceleration + c, with forgetting.
    private var ata = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 4)
    private var atb = [Double](repeating: 0, count: 4)
    private var n = 0.0, sy = 0.0, syy = 0.0
    private(set) var weights: SIMD3<Double>?
    private(set) var bias = 0.0
    private(set) var fit = 0.0      // R² of the calibration
    private var refGravity: SIMD3<Double>?
    private var bin = SIMD3<Double>(repeating: 0), binCount = 0.0
    private var lastGPS: (t: Double, v: Double)?

    // Dead reckoning.
    private(set) var speed: Double?
    private var since = 0.0         // when dead reckoning (or the last stop) started
    private var started = 0.0       // when GPS went
    private var lastT: Double?
    private var quietSince: Double?
    private var shake = 0.0         // smoothed |accel| deviation, m/s²
    private var meanMag = 0.0

    var calibrated: Bool { weights != nil }
    /// Quiet long enough to call it stopped (works without calibration).
    func isStill(at t: Double, for secs: Double = InertialSpeed.quietTime) -> Bool { quietSince.map { t - $0 >= secs } ?? false }

    /// Every reading. Integrates while dead reckoning; collects for calibration otherwise.
    mutating func add(_ s: MotionSample) {
        let g = s.gravity
        let h = s.accel - (s.accel * g).sum() * g
        // Shaking: how far |a| strays from its running mean.
        let mag = (s.accel * s.accel).sum().squareRoot()
        meanMag = meanMag * 0.9 + mag * 0.1
        shake = shake * 0.9 + abs(mag - meanMag) * 0.1
        if shake < Self.quietLevel {
            quietSince = quietSince ?? s.t
        } else {
            quietSince = nil
        }

        // Picked up or turned in the hand: the learned direction no longer applies.
        if s.rotation > 1.5 || (refGravity.map { ($0 * g).sum() < cos(15 * Double.pi / 180) } ?? false) {
            forgetCalibration()
        }
        if refGravity == nil { refGravity = g } else if weights == nil { refGravity = normalize(refGravity! * 0.95 + g * 0.05) }

        defer { lastT = s.t }
        if var v = speed, let w = weights, let last = lastT {
            let dt = min(0.2, max(0, s.t - last))
            v = max(0, v + ((w * h).sum() + bias) * dt)
            if v < Self.maxStopSpeed, isStill(at: s.t) {
                v = 0
                since = s.t // drift starts over from a known stop
            }
            speed = v
        } else {
            bin += h
            binCount += 1
        }
    }

    /// A good GPS speed: one calibration sample from the change since the last one.
    mutating func gps(t: Double, v: Double) {
        speed = nil
        defer { lastGPS = (t, v); bin = .zero; binCount = 0 }
        guard let p = lastGPS, t > p.t, t - p.t <= 3, binCount >= 5 else { return }
        let y = (v - p.v) / (t - p.t)
        let x = bin / binCount
        let row = [x.x, x.y, x.z, 1.0]
        // Forget over about 3 minutes: long enough to have seen some speeding up and slowing
        // down (with less, sensor noise shrinks the fit), short enough to follow a slow change.
        // A phone that is moved starts over anyway (see add).
        let keep = 0.995
        for i in 0..<4 {
            atb[i] = atb[i] * keep + row[i] * y
            for j in 0..<4 { ata[i][j] = ata[i][j] * keep + row[i] * row[j] }
        }
        n = n * keep + 1; sy = sy * keep + y; syy = syy * keep + y * y
        solve()
    }

    /// GPS lost: count on from the last GPS speed.
    mutating func begin(at t: Double) {
        guard calibrated, let w = weights, let g = lastGPS, t - g.t < 10 else { speed = nil; return }
        // The readings since that fix were collected, not yet added: add them now.
        let mean = binCount > 0 ? bin / binCount : .zero
        speed = max(0, g.v + ((w * mean).sum() + bias) * max(0, t - g.t))
        since = g.t
        started = g.t
    }

    /// The estimate now; nil when uncalibrated, not dead reckoning, or past its time.
    func estimate(at t: Double) -> SpeedEstimate? {
        guard let v = speed, calibrated, t - started <= Self.maxSpan * 3, t - since <= Self.maxSpan else { return nil }
        let u = 0.3 + 0.04 * max(0, t - since)
        return SpeedEstimate(speed: v, source: .motion, uncertainty: u)
    }

    mutating func forgetCalibration() {
        ata = ata.map { $0.map { _ in 0 } }
        atb = atb.map { _ in 0 }
        n = 0; sy = 0; syy = 0
        weights = nil; bias = 0; fit = 0
        refGravity = nil
        speed = nil
    }

    private mutating func solve() {
        // Needs a few minutes with some speeding up or slowing down in it to learn anything.
        let mean = sy / max(n, 1), variance = syy / max(n, 1) - mean * mean
        guard n >= 20, variance >= 0.08 * 0.08 else { weights = nil; return }
        var m = ata, b = atb
        // A touch of ridge: the vertical direction carries nothing (gravity is taken out), so
        // without it the fit is singular there. Small, so it doesn't shrink the gain.
        for i in 0..<3 { m[i][i] += 1e-4 * n }
        guard let th = Self.gauss(m, b) else { weights = nil; return }
        let w = SIMD3(th[0], th[1], th[2])
        // R²: how much of GPS's acceleration the fit explains.
        var sse = syy
        for i in 0..<4 {
            sse -= 2 * th[i] * atb[i]
            for j in 0..<4 { sse += th[i] * ata[i][j] * th[j] }
        }
        let r2 = 1 - sse / max(1e-9, syy - sy * sy / n)
        fit = r2
        let gain = (w * w).sum().squareRoot()
        if r2 >= 0.4, gain > 0.5, gain < 2 { weights = w; bias = th[3] } else { weights = nil }
    }

    static func gauss(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        var m = a, v = b
        let n = v.count
        for c in 0..<n {
            guard let p = (c..<n).max(by: { abs(m[$0][c]) < abs(m[$1][c]) }), abs(m[p][c]) > 1e-12 else { return nil }
            m.swapAt(c, p); v.swapAt(c, p)
            for r in 0..<n where r != c {
                let f = m[r][c] / m[c][c]
                for k in c..<n { m[r][k] -= f * m[c][k] }
                v[r] -= f * v[c]
            }
        }
        return (0..<n).map { v[$0] / m[$0][$0] }
    }

    private func normalize(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let l = (v * v).sum().squareRoot()
        return l > 0 ? v / l : v
    }
}

// MARK: - Choosing

/// Picks the estimate to show while GPS can't give a speed.
struct SpeedEstimator {
    var inertial = InertialSpeed()
    /// When GPS last gave a usable speed.
    private(set) var lastGPS: Double?
    private var outage = false

    /// A usable GPS speed. `calibrate`: it's a good Doppler speed with a decent fix, fit to
    /// teach the accelerometer (a speed worked out from positions isn't).
    mutating func gps(t: Double, v: Double, calibrate: Bool = true) {
        lastGPS = t
        outage = false
        if calibrate { inertial.gps(t: t, v: v) }
    }

    mutating func motion(_ s: MotionSample) { inertial.add(s) }

    /// Called every second without usable GPS speed. `timetable` is where the identified
    /// vehicle should be now, if one is being followed.
    mutating func estimate(at t: Double, timetable: TimetableProfile.Position?) -> SpeedEstimate? {
        if !outage {
            outage = true
            inertial.begin(at: t)
        }
        let gap = lastGPS.map { t - $0 } ?? .infinity
        let motion = inertial.estimate(at: t)
        if let m = motion, gap <= 30 || timetable == nil { return m }
        if let p = timetable {
            // Held between stations: the timetable can't know, but a still phone does.
            // (Longer than at a stop, and not while motion says it's still moving: a smooth
            // train at speed can be quiet too.)
            if !p.dwelling, inertial.isStill(at: t, for: 10), (inertial.speed ?? 0) < InertialSpeed.maxStopSpeed {
                return SpeedEstimate(speed: 0, source: .motion, uncertainty: 0.5)
            }
            return SpeedEstimate(speed: p.speed, source: .timetable, uncertainty: 2 + 0.15 * p.speed)
        }
        return nil
    }
}
