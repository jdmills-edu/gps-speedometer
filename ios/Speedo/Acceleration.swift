import Foundation

// Acceleration from GPS speed: a live g-meter and a 0–60 timer.
// Same rules as accel.js in the web app: keep the two in step.
//
// Both work on Doppler speed (CLLocation.speed), which is far steadier than speed worked
// out from positions; times are the fixes' own timestamps, in seconds.

enum AccelRules {
    static let g = 9.80665
    static let window = 2.5   // s of speed history in the slope fit (about 3 fixes at 1 Hz)
    static let minSpan = 0.5  // s the history must cover before there is a slope
    static let maxGap = 3.0   // s between fixes before history is dropped / a run aborted
    static let maxG = 1.5     // beyond this it's a GPS glitch, not a car
    static let stopped = 0.3  // m/s, same as the speed squelch
    static let drop = 1.5     // m/s below a run's peak speed that aborts it
    static let maxRun = 30.0  // s
}

enum AccelMode: String {
    case liveG = "g"
    case launch = "t"
}

struct LaunchTarget: Equatable {
    let key: String
    let mps: Double
    let label: String
    let short: String

    static let mph60 = LaunchTarget(key: "60mph", mps: 26.8224, label: "0–60 mph", short: "0–60")
    static let kmh100 = LaunchTarget(key: "100kmh", mps: 100 / 3.6, label: "0–100 km/h", short: "0–100")
}

/// Longitudinal acceleration in g: least-squares slope of speed over the last `window` seconds.
struct GMeter {
    private(set) var current: Double?
    private(set) var peakAccel = 0.0
    private(set) var peakBrake = 0.0  // negative
    private var samples: [(t: Double, v: Double)] = []

    mutating func add(t: Double, v: Double) {
        if let last = samples.last {
            if t <= last.t { return }
            if t - last.t > AccelRules.maxGap { samples.removeAll() }
            else if abs(v - last.v) / (t - last.t) > AccelRules.maxG * AccelRules.g { return } // a jump no car makes
        }
        samples.append((t, v))
        samples.removeAll { t - $0.t > AccelRules.window }
        current = nil
        guard samples.count >= 2, let first = samples.first, t - first.t >= AccelRules.minSpan else { return }
        let n = Double(samples.count)
        var mt = 0.0, mv = 0.0
        for s in samples { mt += s.t / n; mv += s.v / n }
        var sxx = 0.0, sxy = 0.0
        for s in samples { sxx += (s.t - mt) * (s.t - mt); sxy += (s.t - mt) * (s.v - mv) }
        let g = sxy / sxx / AccelRules.g
        guard abs(g) <= AccelRules.maxG else { return }
        current = g
        if samples.count >= 3 {
            peakAccel = max(peakAccel, g)
            peakBrake = min(peakBrake, g)
        }
    }

    mutating func drop() { samples.removeAll(); current = nil }
    mutating func resetPeaks() { peakAccel = 0; peakBrake = 0 }
}

/// 0–60 mph (or 0–100 km/h) timer. Arms when stopped, times from the estimated moment of
/// launch to the interpolated moment the target speed is crossed.
struct LaunchTimer {
    enum State { case waiting, armed, running, done, aborted }
    struct Result { var last: Double?; var best: Double? }

    private(set) var state = State.waiting
    private(set) var note = ""          // why a run was aborted
    private(set) var newBest = false
    private(set) var launch = 0.0       // estimated launch time, seconds
    private(set) var target = LaunchTarget.mph60
    private(set) var results: [String: Result] = [:]
    private var t0 = 0.0
    private var prev: (t: Double, v: Double)?
    private var first: (t: Double, v: Double)?
    private var launchFixed = false
    private var peak = 0.0

    var result: Result { results[target.key] ?? Result() }

    mutating func setTarget(_ tg: LaunchTarget) {
        guard tg != target else { return }
        if state == .running { abort("Units changed") }
        target = tg
    }

    /// v: speed in m/s (nil if unknown); doppler: v is GPS speed; good: accuracy < 50 m.
    mutating func update(t: Double, v: Double?, doppler: Bool, good: Bool) {
        let prev = self.prev
        if let p = prev, t <= p.t { return }
        guard let v, good else { return lost("Weak GPS") }
        if let p = prev {
            if t - p.t > AccelRules.maxGap { if state == .running { abort("GPS gap") } }
            else if abs(v - p.v) / (t - p.t) > AccelRules.maxG * AccelRules.g { return } // a jump no car makes
        }

        if v < AccelRules.stopped { // stopped: any speed source will do, so a stop always arms
            state = .armed; note = ""; newBest = false
            t0 = t; self.prev = (t, v)
            return
        }
        guard doppler else { return lost("No GPS speed") }

        if state == .armed {
            state = .running; launch = t0
            first = (t, v); launchFixed = false; peak = v
        } else if state == .running, let first {
            if !launchFixed {
                // Project the first two moving fixes back to zero speed to place the launch.
                let a = (v - first.v) / (t - first.t)
                if a > 0 { launch = min(first.t, max(t0, first.t - first.v / a)) }
                launchFixed = true
            }
            if v < peak - AccelRules.drop { abort("Slowed down") }
            else if t - launch > AccelRules.maxRun { abort("Took over 30 s") }
            else { peak = max(peak, v) }
        }

        if state == .running, let p = prev, v >= target.mps {
            let finish = p.t + (target.mps - p.v) / (v - p.v) * (t - p.t)
            let time = finish - launch
            var r = results[target.key] ?? Result()
            r.last = time
            newBest = r.best.map { time < $0 } ?? true
            if newBest { r.best = time }
            results[target.key] = r
            state = .done
        }
        self.prev = (t, v)
    }

    private mutating func lost(_ why: String) {
        if state == .running { abort(why) } else if state == .armed { state = .waiting }
        prev = nil
    }

    private mutating func abort(_ why: String) { state = .aborted; note = why }

    mutating func stop() { state = .waiting; note = ""; prev = nil }

    mutating func clearResults() {
        results = [:]; newBest = false
        if state == .done || state == .aborted { state = .waiting; note = "" }
    }
}

enum AccelFormat {
    static func g(_ g: Double?) -> String {
        guard let g else { return "--" }
        let sign = g >= 0.005 ? "+" : g <= -0.005 ? "−" : ""
        return sign + String(format: "%.2f g", abs(g))
    }

    static func time(_ s: Double?) -> String {
        guard let s else { return "--" }
        return String(format: "%.1f s", s)
    }
}
