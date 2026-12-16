import CoreLocation
import SwiftUI
import WatchConnectivity
import WatchKit

/// Where the watch's speed comes from.
enum WatchSource: String {
    case phone  // mirrored from Lancetta on the iPhone
    case watch  // the watch's own GPS (no phone, or the phone isn't tracking)
}

/// The watch app's state: the iPhone's trip, mirrored over WatchConnectivity, or a trip
/// timed with the watch's own GPS.
final class WatchModel: NSObject, ObservableObject {
    // iPhone
    @Published private(set) var phone: WatchSnapshot?
    @Published private(set) var phoneReachable = false
    /// Set while a Start sent to the iPhone hasn't taken effect yet.
    @Published private(set) var waitingForPhone = false
    @Published var note: String?

    // This watch
    @Published var source: WatchSource {
        didSet { UserDefaults.standard.set(source.rawValue, forKey: "source") }
    }
    @Published private(set) var localRunning = false
    @Published private(set) var localSpeed: Double?   // m/s
    @Published private(set) var localMax: Double = 0
    @Published private(set) var localDistance: Double = 0
    @Published private(set) var localAccuracy: Double?
    @Published private(set) var localStart = Date()
    @Published var unit: SpeedUnit {
        didSet {
            UserDefaults.standard.set(unit.rawValue, forKey: "unit")
            updateComplication()
        }
    }

    private let manager = CLLocationManager()
    private var last: CLLocation?
    private var wantsLocal = false
    private var startTimeout: DispatchWorkItem?
    private var staleCheck: Timer?
    private var complicationSaved: ComplicationState?
    private var complicationReloaded = Date.distantPast

    override init() {
        let d = UserDefaults.standard
        source = WatchSource(rawValue: d.string(forKey: "source") ?? "") ?? .phone
        unit = SpeedUnit(rawValue: d.string(forKey: "unit") ?? "") ?? .mph
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .otherNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    // MARK: What to show

    /// Mirrored from the phone when it's tracking (or when the watch isn't), else local.
    var showingPhone: Bool {
        if localRunning { return false }
        return source == .phone || phone?.running == true
    }

    var running: Bool { showingPhone ? phone?.running == true : localRunning }

    /// The same model the Dynamic Island draws.
    var model: IslandModel {
        if showingPhone {
            guard let p = phone else { return IslandModel(s: Self.empty(unit), stale: true) }
            // Updates come about once a second while this app is open; older than 30 s
            // and the speed is no longer trustworthy.
            let stale = !p.running || Date().timeIntervalSince(p.sent) > 30
            return IslandModel(s: p.state, stale: stale)
        }
        return IslandModel(s: localState, stale: !localRunning)
    }

    var travelSymbol: String {
        showingPhone ? (phone?.travelSymbol ?? "car.fill") : localTravel.symbol
    }

    var travelLabel: String? {
        showingPhone ? phone?.travelLabel : (localRunning ? localTravel.label : nil)
    }

    var sourceLabel: String { showingPhone ? "iPhone" : "Watch GPS" }

    // MARK: Controls

    func toggle() { running ? stop() : start() }

    func start() {
        note = nil
        if source == .phone {
            guard phoneReachable || WCSession.default.isReachable else {
                note = "iPhone not reachable. Switch to Watch GPS below, or open Lancetta on your iPhone."
                return
            }
            send(.start)
            waitingForPhone = true
            startTimeout?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.waitingForPhone else { return }
                self.waitingForPhone = false
                self.note = "Open Lancetta on your iPhone to start, or use Watch GPS."
            }
            startTimeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
        } else {
            startLocal()
        }
    }

    func stop() {
        if showingPhone { send(.stop) } else { stopLocal() }
    }

    func reset() {
        if showingPhone {
            send(.reset)
        } else {
            localMax = 0
            localDistance = 0
            localStart = Date()
        }
    }

    func nextUnit() {
        if showingPhone, phone != nil { send(.unit) } else { unit = unit.next }
    }

    /// Asks the phone for its current state (on opening the app).
    func refresh() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        phoneReachable = WCSession.default.isReachable
        if let ctx = WatchSnapshot.decode(WCSession.default.receivedApplicationContext) { take(ctx) }
        if WCSession.default.isReachable { send(.hello) }
    }

    private func send(_ cmd: WatchCommand) {
        guard WCSession.isSupported(), WCSession.default.isReachable else {
            note = "iPhone not reachable."
            return
        }
        WCSession.default.sendMessage([WatchCommand.key: cmd.rawValue], replyHandler: { [weak self] reply in
            guard let snap = WatchSnapshot.decode(reply) else { return }
            DispatchQueue.main.async { self?.take(snap) }
        }, errorHandler: { [weak self] error in
            DispatchQueue.main.async {
                self?.waitingForPhone = false
                self?.note = "Couldn't reach your iPhone."
            }
        })
    }

    /// The phone's speed counts as stale 30 s after its last update (see `model`), but
    /// nothing redraws the watch then: wake up once just after, so a phone that went away
    /// leaves "--" and "No recent GPS updates" rather than its last speed. A newer update
    /// moves the wake-up along, so it never fires while updates keep coming.
    private func scheduleStaleCheck() {
        staleCheck?.invalidate()
        guard let p = phone, p.running else { return }
        let wait = max(1, p.sent.addingTimeInterval(31).timeIntervalSinceNow)
        staleCheck = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    private func take(_ snap: WatchSnapshot) {
        // A context can arrive after a newer live message: keep the newest.
        if let p = phone, p.sent > snap.sent { return }
        let wasRunning = phone?.running == true
        phone = snap
        scheduleStaleCheck()
        if snap.running {
            waitingForPhone = false
            startTimeout?.cancel()
            if note != nil, !wasRunning { note = nil }
        } else if wasRunning, let m = snap.message {
            note = m // "Saved to Trips: …"
        }
        if snap.running && !wasRunning { WKInterfaceDevice.current().play(.start) }
        if !snap.running && wasRunning { WKInterfaceDevice.current().play(.stop) }
        updateComplication()
    }

    // MARK: Complication

    /// Hands the face what this app shows: saved at most every 10 s, and the complication
    /// reloaded at once for a start, stop, new vehicle or stop, else at most once a minute
    /// (watchOS rations reloads).
    func updateComplication() {
        let m = model
        let now = ComplicationState(state: m.s, running: running && !m.stale,
                                    travelSymbol: travelSymbol, travelLabel: travelLabel, updated: Date())
        let much = complicationSaved.map { now.differsMuch(from: $0) } ?? true
        let saveDue = complicationSaved.map { now.updated.timeIntervalSince($0.updated) >= 10 } ?? true
        guard much || saveDue else { return }
        ComplicationStore.save(now)
        complicationSaved = now
        if much || now.updated.timeIntervalSince(complicationReloaded) >= 60 {
            complicationReloaded = now.updated
            ComplicationStore.reload()
        }
    }

    // MARK: Watch GPS

    /// A rough guess at how you're moving, for the gauge's full scale (the phone uses
    /// motion data and transit matching; the watch goes by your top speed).
    private var localTravel: WatchTravel {
        switch localMax {
        case ..<2.5: return .walking
        case ..<7: return .running
        case ..<15: return .cycling
        default: return .driving
        }
    }

    private var localState: SpeedActivityAttributes.ContentState {
        let scale = localTravel.gaugeScale
        let good = (localAccuracy ?? .infinity) <= 30
        return SpeedActivityAttributes.ContentState(
            speedText: unit.format(localSpeed),
            maxText: localMax > 0 ? unit.format(localMax) : "--",
            distanceText: unit.formatDistance(localDistance),
            unit: unit.rawValue,
            distanceUnit: unit.distanceLabel,
            goodFix: good,
            speedLevel: unit.gaugeLevel(localSpeed, scale: scale),
            maxLevel: unit.gaugeLevel(localMax, scale: scale),
            tripStart: localStart)
    }

    private func startLocal() {
        switch manager.authorizationStatus {
        case .notDetermined:
            wantsLocal = true
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            note = "Location is off for Lancetta. Turn it on in the Watch app on your iPhone › Privacy › Location Services."
        default:
            beginLocal()
        }
    }

    private func beginLocal() {
        // Keeps running with the screen down only if the app declares location as a
        // background mode; setting this without it would crash.
        manager.allowsBackgroundLocationUpdates = Self.hasLocationBackgroundMode
        manager.startUpdatingLocation()
        localRunning = true
        localSpeed = nil
        localMax = 0
        localDistance = 0
        localStart = Date()
        last = nil
        WKInterfaceDevice.current().play(.start)
        updateComplication()
    }

    private func stopLocal() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        localRunning = false
        localSpeed = nil
        WKInterfaceDevice.current().play(.stop)
        updateComplication()
    }

    private static let hasLocationBackgroundMode: Bool = {
        let modes = (Bundle.main.object(forInfoDictionaryKey: "WKBackgroundModes") as? [String] ?? [])
            + (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? [])
        return modes.contains("location")
    }()

    fileprivate func process(_ loc: CLLocation) {
        guard localRunning, loc.horizontalAccuracy >= 0 else { return }
        localAccuracy = loc.horizontalAccuracy
        guard loc.horizontalAccuracy <= 50 else { localSpeed = nil; return }
        let v = loc.speed >= 0 ? loc.speed : nil
        localSpeed = v
        if let v, loc.horizontalAccuracy <= 30 { localMax = max(localMax, v) }
        if let prev = last {
            let d = loc.distance(from: prev)
            // Skip GPS wander while standing still.
            if d >= max(2, loc.horizontalAccuracy / 2), (v ?? 1) >= 0.3 { localDistance += d; last = loc }
        } else {
            last = loc
        }
        updateComplication()
    }
}

// MARK: - CLLocationManagerDelegate

extension WatchModel: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async {
            guard self.wantsLocal else { return }
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                self.wantsLocal = false
                self.beginLocal()
            case .denied, .restricted:
                self.wantsLocal = false
                self.startLocal() // shows the explanation
            default:
                break
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        DispatchQueue.main.async { locations.forEach(self.process) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

// MARK: - WCSessionDelegate

extension WatchModel: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async { self.refresh() }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async {
            self.phoneReachable = session.isReachable
            if session.isReachable { self.send(.hello) }
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let snap = WatchSnapshot.decode(message) else { return }
        DispatchQueue.main.async { self.take(snap) }
    }

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let snap = WatchSnapshot.decode(context) else { return }
        DispatchQueue.main.async { self.take(snap) }
    }
}

extension WatchModel {
    static func empty(_ unit: SpeedUnit) -> SpeedActivityAttributes.ContentState {
        .init(speedText: "--", maxText: "--", distanceText: unit.formatDistance(0), unit: unit.rawValue,
              distanceUnit: unit.distanceLabel, goodFix: false)
    }
}

/// The watch's own guess at how you're moving (see `WatchModel.localTravel`).
enum WatchTravel {
    case walking, running, cycling, driving

    var gaugeScale: Double {
        switch self {
        case .walking: return 0.1
        case .running: return 0.2
        case .cycling: return 0.4
        case .driving: return 1
        }
    }

    var symbol: String {
        switch self {
        case .walking: return "figure.walk"
        case .running: return "figure.run"
        case .cycling: return "bicycle"
        case .driving: return "car.fill"
        }
    }

    var label: String {
        switch self {
        case .walking: return "Walking"
        case .running: return "Running"
        case .cycling: return "Cycling"
        case .driving: return "Driving"
        }
    }
}
