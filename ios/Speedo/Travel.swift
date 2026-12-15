import Combine
import CoreMotion
import SwiftUI

/// How you're travelling right now. Drives the theme (background, header), the gauge's full
/// scale, and which panels make sense (no g-meter on foot).
enum Travel: String, Equatable {
    case idle, driving, cycling, walking, train, metro, tram, bus, ferry, flight

    /// From the identified vehicle's MOTIS mode.
    init(transitMode mode: String) {
        switch mode {
        case "SUBWAY", "METRO": self = .metro
        case "TRAM", "FUNICULAR", "AERIAL_LIFT", "AREAL_LIFT", "CABLE_CAR": self = .tram
        case "BUS", "COACH": self = .bus
        case "FERRY": self = .ferry
        default: self = .train
        }
    }

    var label: String? {
        switch self {
        case .idle: return nil
        case .driving: return "Driving"
        case .cycling: return "Cycling"
        case .walking: return "Walking"
        case .train: return "On a train"
        case .metro: return "On the metro"
        case .tram: return "On a tram"
        case .bus: return "On a bus"
        case .ferry: return "On a ferry"
        case .flight: return "Flying"
        }
    }

    var symbol: String {
        switch self {
        case .idle, .driving: return "car.fill"
        case .cycling: return "bicycle"
        case .walking: return "figure.walk"
        case .train: return "train.side.front.car"
        case .metro: return "tram.fill.tunnel"
        case .tram: return "tram.fill"
        case .bus: return "bus.fill"
        case .ferry: return "ferry.fill"
        case .flight: return "airplane"
        }
    }

    /// The gauge's full scale as a multiple of the driving one (about 160 km/h), so the arc
    /// means something at walking pace and doesn't sit pinned at 900 km/h.
    var gaugeScale: Double {
        switch self {
        case .walking: return 0.1      // ~16 km/h
        case .cycling: return 0.3      // ~50 km/h
        case .ferry: return 0.4        // ~65 km/h
        case .train: return 2          // ~320 km/h
        case .flight: return 6         // ~960 km/h
        case .idle, .driving, .metro, .tram, .bus: return 1
        }
    }

    /// A passenger: the speed can shrink and the trip and landmarks get the room.
    var riding: Bool { [.train, .metro, .tram, .bus, .ferry, .flight].contains(self) }
}

/// Walking (and cycling, and driving) from the phone's motion coprocessor, plus steps on
/// foot. Asks for Motion & Fitness permission the first time it starts. Without it, a
/// speed rule stands in: 0.5–2.5 m/s, never faster, for 90 s.
final class WalkTracker: ObservableObject {
    enum Activity: Equatable { case unknown, foot, cycling, automotive }

    @Published private(set) var activity = Activity.unknown
    /// Steps and when this walk started (reset after 5 minutes not on foot).
    @Published private(set) var steps: Int?
    @Published private(set) var walkStart: Date?

    private let motion = CMMotionActivityManager()
    private let pedometer = CMPedometer()
    private var running = false
    private var slowSince: Date?      // speed rule: slow enough to be walking since
    private var stillSince: Date?     // stopped (motion says stationary, or speed ~0) since
    private var fastSince: Date?      // too fast to be on foot since

    private var motionUsable: Bool {
        CMMotionActivityManager.isActivityAvailable()
            && CMMotionActivityManager.authorizationStatus() != .denied
            && CMMotionActivityManager.authorizationStatus() != .restricted
    }

    func start() {
        guard !running else { return }
        running = true
        guard motionUsable else { return }
        motion.startActivityUpdates(to: .main) { [weak self] a in
            guard let self, let a, a.confidence != .low else { return }
            if a.walking || a.running {
                self.stillSince = nil
                self.setFoot(true, at: a.startDate)
            } else if a.stationary {
                self.stillSince = self.stillSince ?? a.startDate
            } else if a.cycling {
                self.setFoot(false, at: a.startDate)
                self.activity = .cycling
            } else if a.automotive {
                self.setFoot(false, at: a.startDate)
                self.activity = .automotive
            }
            // Stationary (waiting at a crossing) keeps a walk going for 5 minutes.
        }
    }

    func stop() {
        guard running else { return }
        running = false
        motion.stopActivityUpdates()
        pedometer.stopUpdates()
        activity = .unknown
        steps = nil
        walkStart = nil
        slowSince = nil
        stillSince = nil
        fastSince = nil
    }

    /// Every fix. Ends a walk that has stopped for 5 minutes or got too fast for feet for
    /// 30 s (on a bus before the motion chip says so). Without motion data, also starts one.
    func feed(speed: Double, at t: Date) {
        if speed < 0.3 { stillSince = stillSince ?? t } else if speed > 0.6 { stillSince = nil }
        if speed > 5.5 { fastSince = fastSince ?? t } else { fastSince = nil }
        if activity == .foot {
            if let s = stillSince, t.timeIntervalSince(s) > 300 { setFoot(false, at: t) }
            if let f = fastSince, t.timeIntervalSince(f) > 30 { setFoot(false, at: t) }
        }
        guard !motionUsable else { return }
        if speed >= 0.5 && speed <= 2.5 {
            slowSince = slowSince ?? t
            if t.timeIntervalSince(slowSince!) >= 90 { setFoot(true, at: slowSince!) }
        } else if speed > 2.5 {
            slowSince = nil
            if activity == .foot, speed > 3.5 { setFoot(false, at: t) }
        }
    }

    private func setFoot(_ on: Bool, at t: Date) {
        if on {
            fastSince = nil
            guard activity != .foot else { return }
            activity = .foot
            stillSince = nil
            walkStart = walkStart ?? t
            if CMPedometer.isStepCountingAvailable(), let start = walkStart {
                pedometer.startUpdates(from: start) { [weak self] data, _ in
                    guard let n = data?.numberOfSteps.intValue else { return }
                    DispatchQueue.main.async { self?.steps = n }
                }
            }
        } else if activity == .foot {
            activity = .unknown
            pedometer.stopUpdates()
            steps = nil
            walkStart = nil
        }
    }
}
