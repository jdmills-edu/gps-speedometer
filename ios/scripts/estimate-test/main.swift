import Foundation

var fails = 0
func check(_ c: Bool, _ msg: String) { print((c ? "PASS " : "FAIL ") + msg); if !c { fails += 1 } }

// MARK: Timetable profile

let tt = TimetableProfile(stops: [
    .init(along: 0, arrival: nil, departure: 0),
    .init(along: 2000, arrival: 180, departure: 210),
    .init(along: 5000, arrival: 420, departure: nil),
], accel: 0.5)
check(tt.position(at: -10) == nil, "nothing before the first departure")
check(tt.position(at: 500) == nil, "nothing after the last arrival")
let dwell = tt.position(at: 195)!
check(dwell.dwelling && dwell.speed == 0 && dwell.along == 2000, "standing at the middle stop")
let mid = tt.position(at: 90)!
check(!mid.dwelling && abs(mid.speed - 12.98) < 0.05, "cruise speed fits the schedule (\(mid.speed))")
check(tt.position(at: 1)!.speed < 1, "pulls away gently")
check(tt.position(at: 179.5)!.speed < 1, "slows for the stop")
// Speed is the slope of position, and the run ends at the next stop.
var maxErr = 0.0
for i in 1..<419 where !(180...210).contains(Double(i)) {
    let t = Double(i)
    if let a = tt.position(at: t - 0.05), let b = tt.position(at: t + 0.05), let p = tt.position(at: t), !a.dwelling, !b.dwelling {
        maxErr = max(maxErr, abs((b.along - a.along) / 0.1 - p.speed))
    }
}
check(maxErr < 0.1, "speed matches the change in position (worst \(maxErr))")
check(abs(TimetableProfile.run(from: 0, to: 2000, depart: 0, arrive: 180, at: 180, accel: 0.5).along - 2000) < 0.01, "arrives at the stop")
let tri = TimetableProfile.run(from: 0, to: 3000, depart: 0, arrive: 100, at: 50, accel: 0.5)
check(abs(tri.speed - 60) < 0.01 && abs(tri.along - 1500) < 0.01, "too fast for the usual rate: a triangle that still makes it")

// MARK: Simulated train with a phone on the table

// The phone lies flat, turned 37° from the direction of travel, tilted a little.
func rot(_ v: SIMD3<Double>, yaw: Double, pitch: Double) -> SIMD3<Double> {
    let (cy, sy, cp, sp) = (cos(yaw), sin(yaw), cos(pitch), sin(pitch))
    let a = SIMD3(cy * v.x - sy * v.y, sy * v.x + cy * v.y, v.z)
    return SIMD3(a.x, cp * a.y - sp * a.z, sp * a.y + cp * a.z)
}
let yaw = 37 * Double.pi / 180, pitch = 8 * Double.pi / 180
var rng = SystemRandomNumberGenerator()
func noise(_ s: Double) -> Double { Double.random(in: -s...s, using: &rng) }

/// Longitudinal acceleration of the train, m/s²: stop-go service, a stop at 600–640 s.
func trainAccel(_ t: Double) -> Double {
    switch t {
    case ..<40: return 0
    case ..<80: return 0.5
    case ..<160: return 0
    case ..<190: return -0.4
    case ..<220: return 0.3
    case ..<300: return 0
    case ..<340: return -0.25
    case ..<370: return 0.45
    case ..<480: return 0
    case ..<520: return 0.2
    case ..<560: return 0
    case ..<600: return -0.7125  // brakes to a stop in the tunnel (from 28.5 m/s)
    case ..<640: return 0
    case ..<680: return 0.4
    default: return 0
    }
}

var est = SpeedEstimator()
var v = 0.0, t = 0.0
let dt = 0.04
let tunnel = 500.0...700.0
var worst = 0.0, worstLate = 0.0, sawZero = false, coveredBy: [EstimateSource] = []
var nextSecond = 1.0
while t < 760 {
    let a = trainAccel(t)
    v = max(0, v + a * dt)
    let moving = v > 0.1
    // Vibration only while moving, a little lateral sway, a 0.03 m/s² sensor bias.
    let world = SIMD3(a + (moving ? noise(0.25) : noise(0.01)), moving ? noise(0.2) : noise(0.01), moving ? noise(0.3) : noise(0.01))
    let body = rot(world, yaw: yaw, pitch: pitch) + SIMD3(0.03, -0.02, 0.01)
    let gravity = rot(SIMD3(0, 0, -1), yaw: yaw, pitch: pitch)
    est.motion(MotionSample(t: t, accel: body, gravity: gravity, rotation: noise(0.05)))
    t += dt
    if t >= nextSecond {
        nextSecond += 1
        if tunnel.contains(t) {
            if let e = est.estimate(at: t, timetable: nil) {
                let err = abs(e.speed - v)
                worst = max(worst, err)
                if t > 640 { worstLate = max(worstLate, err) }
                if e.speed == 0 && v == 0 { sawZero = true }
                if !coveredBy.contains(e.source) { coveredBy.append(e.source) }
                if err > e.uncertainty + 0.5 { print("  over its uncertainty at \(Int(t)) s: est \(e.speed) true \(v) ±\(e.uncertainty)") }
            } else {
                coveredBy.append(.timetable) // marker: a second without an estimate
            }
        } else {
            est.gps(t: t, v: max(0, v + noise(0.05)))
        }
    }
}
print("  gain", (est.inertial.weights.map { ($0 * $0).sum().squareRoot() } ?? 0), "bias", est.inertial.bias)
check(est.inertial.calibrated, "learned the direction of travel from GPS (R² \(String(format: "%.2f", est.inertial.fit)))")
check(coveredBy == [.motion], "motion covers the whole 200 s tunnel")
check(worst < 2.0, "within 2 m/s through the tunnel (worst \(String(format: "%.2f", worst)))")
check(sawZero, "stopped in the tunnel reads 0")
check(worstLate < 1.5, "after the stop it counts on from 0 (worst \(String(format: "%.2f", worstLate)))")

// Picked up: the estimate stops rather than guess.
var e2 = est
e2.motion(MotionSample(t: t, accel: .zero, gravity: SIMD3(0, -1, 0), rotation: 2.5))
check(e2.estimate(at: t + 5, timetable: nil) == nil && !e2.inertial.calibrated, "phone picked up: no motion estimate")

// Without calibration, no motion estimate; the timetable is used.
var fresh = SpeedEstimator()
fresh.gps(t: 0, v: 20)
let p = TimetableProfile.Position(along: 100, speed: 18, dwelling: false)
check(fresh.estimate(at: 5, timetable: nil) == nil, "nothing to go on: no estimate")
check(fresh.estimate(at: 6, timetable: p)?.source == .timetable, "timetable when motion isn't calibrated")

// Calibrated: motion first (no jump from the GPS speed), the timetable after 30 s.
var both = est
both.gps(t: 1000, v: 15)
check(both.estimate(at: 1004, timetable: p)?.source == .motion, "first 30 s: motion")
check(both.estimate(at: 1040, timetable: p)?.source == .timetable, "then the timetable")

// Held at a signal: the timetable says moving, the phone has been still for 10 s.
var held = SpeedEstimator()
held.gps(t: 0, v: 0)
for i in 0..<400 { held.motion(MotionSample(t: Double(i) * 0.04, accel: SIMD3(noise(0.005), noise(0.005), noise(0.005)), gravity: SIMD3(0, 0, -1), rotation: 0)) }
let h = held.estimate(at: 16, timetable: p)
check(h?.speed == 0 && h?.source == .motion, "held between stations: 0, from motion")

print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)
