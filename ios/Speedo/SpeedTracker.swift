import ActivityKit
import Combine
import CoreLocation
import SwiftUI
import UIKit
import UserNotifications

enum FixStatus {
    case notStarted, searching, good, fair, weak, stopped, error

    var label: String {
        switch self {
        case .notStarted: return "Not started"
        case .searching: return "Searching"
        case .good: return "Good fix"
        case .fair: return "Fair fix"
        case .weak: return "Weak fix"
        case .stopped: return "Stopped"
        case .error: return "Error"
        }
    }

    var color: Color {
        switch self {
        case .good, .fair: return .green
        case .weak, .error: return .red
        default: return .secondary
        }
    }
}

/// Tracks speed and trip stats from Core Location and mirrors them into a Live Activity.
/// Same rules as the web version: GPS speed when available, otherwise calculated from
/// consecutive fixes; distance only counts when clearly moving with a decent fix.
final class SpeedTracker: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var isRunning = false
    @Published private(set) var speed: Double?          // m/s
    @Published private(set) var maxSpeed: Double = 0    // m/s
    @Published private(set) var distance: Double = 0    // m
    @Published private(set) var movingTime: Double = 0  // s
    @Published private(set) var accuracy: Double?       // m
    @Published private(set) var course: Double?         // degrees
    /// Which way the phone faces, degrees true (its top edge, or its back when held
    /// upright). nil without a compass or when it's unreliable, as it often is in a train.
    @Published private(set) var heading: Double?
    @Published private(set) var source = "--"
    @Published private(set) var status = FixStatus.notStarted
    @Published private(set) var message: String? = "Speed comes from your iPhone's GPS. Keep it where it can see the sky."
    @Published var unit: SpeedUnit {
        didSet {
            UserDefaults.standard.set(unit.rawValue, forKey: "unit")
            launchTimer.setTarget(unit.launchTarget)
            updateLiveActivity(force: true)
        }
    }
    @Published private(set) var gMeter = GMeter()
    @Published private(set) var launchTimer = LaunchTimer()
    @Published var accelMode: AccelMode {
        didSet {
            UserDefaults.standard.set(accelMode.rawValue, forKey: "accelMode")
            updateLiveActivity(force: true)
        }
    }
    /// When the trip clock in the Live Activity started: Start, or Reset trip.
    private(set) var tripStart = Date()

    /// The speed shown is an estimate, not GPS (Estimates.swift): from the timetable of the
    /// vehicle you're on, or the accelerometer. Nil while GPS gives a speed.
    @Published private(set) var estimate: SpeedEstimate?
    /// How much of `distance` came from estimates.
    @Published private(set) var estimatedDistance: Double = 0
    /// No usable GPS for over 10 s (or none since Start): underground, or deep in a tunnel.
    @Published private(set) var gpsLost = false
    private var estimator = SpeedEstimator()
    private let motionFeed = MotionFeed()
    private var estimateTimer: Timer?
    /// The last fix with a speed worth showing, and the last fix of any kind.
    private var lastUsableGPS: Date?
    private var lastFixTime: Date?
    /// The last fix within 100 m, speed or not: GPS is there, even if it has no speed.
    private var lastPosition: Date?
    private var lastEstimateTick: Date?

    /// Pro (purchased or in trial) enables background tracking and the Live Activity.
    /// Set by the app from Store.hasPro; takes effect immediately, even mid-trip.
    var proEnabled = false {
        didSet {
            if !proEnabled { landmarks.clear(); flights.reset(); transit.reset() }
            guard proEnabled != oldValue, isRunning else { return }
            manager.allowsBackgroundLocationUpdates = proEnabled
            if proEnabled { startLiveActivity() } else { endAllActivities() }
        }
    }

    /// Landmarks ahead (Pro). Its own ObservableObject so the list can redraw on its own.
    let landmarks = LandmarkTracker()
    /// Which flight you're on, from ADS-B (Pro).
    let flights = FlightFinder()
    /// Which train, tram, bus or ferry you're on, from open timetables via MOTIS (Pro).
    let transit = TransitFinder()
    /// Walking (and cycling, driving) from the motion chip, and steps on foot.
    let walk = WalkTracker()
    /// The Apple Watch app: mirrors the gauge and runs Start, Stop and Reset from the wrist.
    let watch = WatchLink()
    /// Recorded legs and trips, and the recorder for the leg in progress.
    let trips: TripStore
    let recorder: TripRecorder
    /// The Trips screen's "Record trips" switch.
    private var recordTrips: Bool { UserDefaults.standard.object(forKey: "recordTrips") as? Bool ?? true }

    /// The vehicle or flight right now, for the recording.
    private var tripLabel: String? {
        if proEnabled, let f = flights.flight {
            return [f.flightNumber, f.route].compactMap { $0 }.joined(separator: " · ")
        }
        if proEnabled, transit.state == .found, let trip = transit.trip { return "\(trip.title) → \(trip.direction)" }
        return nil
    }
    /// Trip distance when the current walk started.
    private(set) var walkStartDistance: Double?
    private var cancellables = Set<AnyCancellable>()
    /// Speed agreed by two fixes in a row (the lower), so one GPS spike doesn't make a
    /// walk a drive or set a 280 km/h top speed.
    private(set) var steadySpeed: Double = 0
    private var lastRaw: (t: Date, v: Double)?
    /// Recent steady speeds, for "faster than feet lately".
    private var recentSpeeds: [(t: Date, v: Double)] = []

    private func fastWithin(_ secs: TimeInterval, over v: Double) -> Bool {
        guard let now = recentSpeeds.last?.t else { return false }
        return recentSpeeds.contains { now.timeIntervalSince($0.t) <= secs && $0.v >= v }
    }

    /// How you're travelling: a flight or vehicle once identified, else what the motion
    /// chip says, else driving when faster than 20 km/h.
    var travel: Travel {
        #if DEBUG
        // Screenshots of each theme: launch with -travelPreview flight (or walking, train…).
        if let f = UserDefaults.standard.string(forKey: "travelPreview"), let forced = Travel(rawValue: f) {
            return forced
        }
        #endif
        guard isRunning else { return .idle }
        if proEnabled, flights.state != .off { return .flight }
        if proEnabled, let trip = transit.trip { return Travel(transitMode: trip.mode) }
        // An unconfirmed guess only counts once you've gone faster than feet: walking past
        // a bus stop as a bus pulls in isn't riding it.
        if proEnabled, let guess = transit.guess, walk.activity != .foot, fastWithin(120, over: 6) {
            return Travel(transitMode: guess.mode)
        }
        // Not named yet, but your track follows a railway: a train, not the road beside it.
        if proEnabled, transit.onRails, walk.activity != .foot { return .train }
        switch walk.activity {
        case .foot where steadySpeed < 5.5: return .walking
        case .cycling:
            // The motion chip says cycling for a bag swinging on a walk: a bike needs bike speeds.
            if fastWithin(90, over: 4) || steadySpeed >= 2.5 { return .cycling }
            return (speed ?? 0) > 0.3 ? .walking : .idle
        case .automotive: return .driving
        default: return steadySpeed >= 5.5 ? .driving : .idle // standing about: no theme
        }
    }

    /// What the Dynamic Island shows, for the app's own gauge (the same views draw both).
    var islandModel: IslandModel { IslandModel(s: currentState(), stale: !isRunning) }

    /// Distance on this walk.
    var walkDistanceText: String {
        guard let d0 = walkStartDistance else { return "--" }
        return unit.formatDistance(max(0, distance - d0)) + " " + unit.distanceLabel
    }

    /// Pace on foot: "12:30 /km" (or /mi); "--" when standing.
    var paceText: String {
        guard let v = speed, v >= 0.4 else { return "--" }
        let per = unit == .mph ? 1_609.344 : 1_000
        let secs = Int((per / v).rounded())
        guard secs < 60 * 60 else { return "--" }
        return String(format: "%d:%02d /%@", secs / 60, secs % 60, unit == .mph ? "mi" : "km")
    }

    private let manager = CLLocationManager()
    private var last: CLLocation?
    private var wantsStart = false
    private var activity: Activity<SpeedActivityAttributes>?
    private var lastPushed: SpeedActivityAttributes.ContentState?
    private var lastPushTime = Date.distantPast

    override init() {
        unit = SpeedUnit(rawValue: UserDefaults.standard.string(forKey: "unit") ?? "") ?? .mph
        accelMode = AccelMode(rawValue: UserDefaults.standard.string(forKey: "accelMode") ?? "") ?? .liveG
        let store = TripStore()
        trips = store
        recorder = TripRecorder(store: store) // also recovers a leg cut short by a crash
        super.init()
        launchTimer.setTarget(unit.launchTarget)
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.headingFilter = 3
        // Keep the compass in step with how the phone is held (the app rotates).
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            let o = UIDevice.current.orientation
            guard [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight].contains(o),
                  let co = CLDeviceOrientation(rawValue: Int32(o.rawValue)) else { return }
            self?.manager.headingOrientation = co
        }
        // Clean up a Live Activity left behind if the app was killed mid-trip.
        endAllActivities()
        // Walking changes the theme and panels: redraw when it does.
        walk.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // "Your stop is next": a notification (shown in the app too), and spoken if the
        // landmark voice is on.
        UNUserNotificationCenter.current().delegate = self
        transit.onDestinationPicked = {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        transit.onApproach = { [weak self] text in
            let content = UNMutableNotificationContent()
            content.title = "Your stop"
            content.body = text
            content.sound = .default
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "stop-approach", content: content, trigger: nil))
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            if let self, self.landmarks.speak { self.landmarks.announce(text) }
            self?.updateLiveActivity(force: true)
        }
        watch.snapshot = { [unowned self] in self.watchSnapshot() }
        watch.onCommand = { [weak self] in self?.handleWatch($0) }
        watch.activate()
    }

    // MARK: Display helpers

    var speedText: String { unit.format(speed) }
    var maxText: String { maxSpeed > 0 ? unit.format(maxSpeed) : "--" }
    var averageText: String { movingTime > 0 ? (hasEstimatedDistance ? "≈" : "") + unit.format(distance / movingTime) : "--" }
    var distanceText: String { (hasEstimatedDistance ? "≈" : "") + unit.formatDistance(distance) + " " + unit.distanceLabel }
    /// Part of the distance is estimated (over 10 m of it): marked "≈" wherever it shows.
    var hasEstimatedDistance: Bool { estimatedDistance >= 10 }
    /// "Distance · 1.2 est.": the distance cell's label, saying how much of it is estimated.
    var distanceLabel: String {
        hasEstimatedDistance ? "Distance · " + String(format: "%.1f", estimatedDistance / unit.metersPerDistanceUnit) + " est." : "Distance"
    }
    var accuracyText: String { accuracy.map { "±\(Int($0.rounded())) m" } ?? "--" }
    var headingText: String {
        guard let c = course else { return "--" }
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return "\(Int(c.rounded()))° \(names[Int((c / 45).rounded()) % 8])"
    }

    var timerNote: String {
        guard isRunning else { return "Press Start, then stop to arm" }
        switch launchTimer.state {
        case .armed: return "Armed: go when ready"
        case .running: return "Timing \(launchTimer.target.label)…"
        case .done: return (launchTimer.newBest ? "New best! " : "") + "Stop to go again"
        case .aborted: return "\(launchTimer.note). Stop to try again"
        case .waiting: return "Come to a stop to arm"
        }
    }

    func timerText(at now: Date) -> String {
        switch launchTimer.state {
        case .running: return AccelFormat.time(max(0, now.timeIntervalSinceReferenceDate - launchTimer.launch))
        case .done: return AccelFormat.time(launchTimer.result.last)
        case .armed: return AccelFormat.time(0)
        case .waiting, .aborted: return "--"
        }
    }

    // MARK: Controls

    func toggle() { isRunning ? stop() : start() }

    func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            wantsStart = true
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            status = .error
            message = "Location access is off. Turn it on in Settings › Privacy & Security › Location Services › Lancetta."
        default:
            begin()
        }
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        heading = nil
        landmarks.compassBackwards = false
        manager.allowsBackgroundLocationUpdates = false
        isRunning = false
        last = nil
        speed = nil
        steadySpeed = 0
        lastRaw = nil
        recentSpeeds = []
        course = nil
        status = .stopped
        UIApplication.shared.isIdleTimerDisabled = false
        gMeter.drop()
        launchTimer.stop()
        stopEstimates()
        landmarks.clear()
        flights.reset()
        transit.reset()
        walk.stop()
        walkStartDistance = nil
        if let leg = recorder.end() { message = Self.savedText(leg, unit: unit) }
        endAllActivities()
        watch.publish(force: true)
    }

    func reset() {
        maxSpeed = 0
        distance = 0
        movingTime = 0
        estimatedDistance = 0
        gMeter.resetPeaks()
        launchTimer.clearResults()
        tripStart = Date()
        // A new leg starts with the new counters.
        if recorder.isRecording {
            if let leg = recorder.end() { message = Self.savedText(leg, unit: unit) }
            recorder.begin()
        }
        updateLiveActivity(force: true)
    }

    /// "Saved to Trips: 12.3 km, 25 min."
    static func savedText(_ leg: LegSummary, unit: SpeedUnit) -> String {
        let d = String(format: "%.1f", leg.distance / unit.metersPerDistanceUnit) + " " + unit.distanceLabel
        return "Saved to Trips: \(d), \(max(1, Int((leg.duration / 60).rounded()))) min."
    }

    private func begin() {
        // Pro: keep receiving fixes (and updating the Dynamic Island) after leaving the app.
        // Requires UIBackgroundModes = location in Info.plist.
        manager.allowsBackgroundLocationUpdates = proEnabled
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
        walk.start()
        if recordTrips { recorder.begin() }
        isRunning = true
        status = .searching
        message = nil
        checkPrecise()
        tripStart = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        startEstimates()
        if proEnabled { startLiveActivity() }
        watch.publish(force: true)
    }

    // MARK: Apple Watch

    func watchSnapshot() -> WatchSnapshot {
        WatchSnapshot(state: currentState(), running: isRunning,
                      travelLabel: travel.label, travelSymbol: travel.symbol, message: message)
    }

    private func handleWatch(_ cmd: WatchCommand) {
        switch cmd {
        case .start: if !isRunning { start() }
        case .stop: if isRunning { stop() }
        case .reset: reset()
        case .unit: unit = unit.next
        case .hello: break
        }
    }

    private static let impreciseMessage = "Precise Location is off for Lancetta, so iOS only gives your position to within a few kilometres: always a weak fix. Turn it on in Settings › Lancetta › Location › Precise Location."

    /// With Precise Location off, every fix is kilometres wide ("Weak fix" forever) and iOS
    /// says nothing. Say so, and ask for precise location for this trip.
    private func checkPrecise() {
        if manager.accuracyAuthorization == .reducedAccuracy {
            message = Self.impreciseMessage
            manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Speed")
        } else if message == Self.impreciseMessage {
            message = nil
        }
    }

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if isRunning { checkPrecise() } // Precise Location switched in Settings mid-trip
        guard wantsStart else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            wantsStart = false
            begin()
        case .denied, .restricted:
            wantsStart = false
            start() // shows the explanation
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        locations.forEach(process)
        updateLiveActivity()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading h: CLHeading) {
        // Steel and motors in a train upset the compass; past ±30° it's no help.
        let ok = h.headingAccuracy >= 0 && h.headingAccuracy <= 30
        let value = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
        heading = ok ? value : nil
        if heading == nil { landmarks.compassBackwards = false } // unknown: assume forward
        if let hd = heading, let c = course, (speed ?? 0) > 3 {
            var d = abs(hd - c).truncatingRemainder(dividingBy: 360)
            if d > 180 { d = 360 - d }
            // Hysteresis, so it doesn't flip while the phone is held sideways.
            if d > 125 { landmarks.compassBackwards = true } else if d < 55 { landmarks.compassBackwards = false }
        }
    }

    func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool { false }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard let e = error as? CLError else { return }
        switch e.code {
        case .locationUnknown:
            status = .searching
        case .denied:
            stop()
            status = .error
            message = "Location access is off. Turn it on in Settings › Privacy & Security › Location Services › Lancetta."
        default:
            message = e.localizedDescription
        }
    }

    private func process(_ c: CLLocation) {
        guard c.horizontalAccuracy >= 0 else { return }
        accuracy = c.horizontalAccuracy

        var s: Double? = c.speed >= 0 ? c.speed : nil
        var src = s != nil ? "GPS" : "--"

        if let prev = last {
            let dt = c.timestamp.timeIntervalSince(prev.timestamp)
            let d = c.distance(from: prev)
            if dt > 0 {
                // (Only from fixes close together: across a gap, say from one station's
                // Wi-Fi to the next, it's an average over minutes, not a speed.)
                if s == nil && dt <= 5 && c.horizontalAccuracy < 30 && prev.horizontalAccuracy < 30 {
                    s = d / dt
                    src = "Calculated"
                }
                // (While an estimate is showing, the estimate counts the distance.)
                if let v = s, v > 0.5, c.horizontalAccuracy < 50, estimate == nil {
                    distance += d
                    movingTime += dt
                }
            }
        }
        last = c

        // Acceleration works on the raw speed (before the parked squelch) and the fix's own time.
        let t = c.timestamp.timeIntervalSinceReferenceDate
        let good = c.horizontalAccuracy < 50
        let doppler = src == "GPS"
        if doppler, good, let v = s { gMeter.add(t: t, v: v) } else { gMeter.drop() }
        launchTimer.update(t: t, v: s, doppler: doppler, good: good)

        // A speed worth showing: a fix within 100 m whose speed GPS itself rates within
        // 4 m/s. Otherwise (a tunnel, a train's metal roof) an estimate can take over after
        // 3 s (tickEstimate), and a weak fix doesn't overwrite it.
        // When fixes arrive, not their own timestamps: in the background iOS can hand them
        // over a few seconds late, which mustn't look like GPS going away.
        let arrived = Date()
        lastFixTime = arrived
        // A Doppler speed is judged by its own accuracy: in a train the position is often
        // ±100 m or worse while the speed is still good to ±1 m/s.
        let usable = s != nil && (doppler && c.speedAccuracy >= 0
                                  ? c.speedAccuracy <= 4 && c.horizontalAccuracy < 1000
                                  : c.horizontalAccuracy < 100)
        if c.horizontalAccuracy < 100 { lastPosition = arrived }
        if usable, let v = s {
            lastUsableGPS = arrived
            estimator.gps(t: c.timestamp.timeIntervalSince1970, v: v, calibrate: doppler && good && c.speedAccuracy >= 0)
            if estimate != nil { endEstimate() }
        }

        if let v = s, v < 0.3 { s = 0 } // squelch jitter when parked
        if usable || estimate == nil { speed = s }
        // With no fix in the last 5 s to compare (sparse fixes), the speed stands on its own
        // for the theme, but never sets the top speed.
        var paired = false
        if let v = s, let p = lastRaw, c.timestamp.timeIntervalSince(p.t) <= 5 {
            steadySpeed = min(v, p.v)
            paired = true
        } else {
            steadySpeed = s ?? 0
        }
        lastRaw = s.map { (c.timestamp, $0) }
        recentSpeeds.append((c.timestamp, steadySpeed))
        recentSpeeds.removeAll { c.timestamp.timeIntervalSince($0.t) > 150 }
        walk.feed(speed: steadySpeed, at: c.timestamp)
        if recorder.isRecording { recorder.add(c, speed: s ?? 0, travel: travel.rawValue, label: tripLabel) }
        if walk.activity == .foot {
            if walkStartDistance == nil { walkStartDistance = distance }
        } else {
            walkStartDistance = nil
        }
        if paired, c.horizontalAccuracy < 50, steadySpeed > maxSpeed { maxSpeed = steadySpeed }
        if estimate == nil { source = src }
        course = (c.course >= 0 && (s ?? 0) > 0.5) ? c.course : nil
        status = c.horizontalAccuracy < 20 ? .good : c.horizontalAccuracy < 50 ? .fair : .weak
        // Following a trip with no GPS speed (station Wi-Fi underground, a cell fix in a
        // tunnel): the position only re-times the trip at a station; it mustn't move or stop it.
        if proEnabled, s == nil || !good, transit.state == .found, flights.state == .off {
            transit.anchor(c)
        }
        if proEnabled, good, s != nil || transit.state != .found {
            landmarks.update(location: c, course: course, speed: s ?? 0, unit: unit)
            flights.update(location: c, speed: s ?? 0, course: course,
                           forceFlight: landmarks.enabled && landmarks.modeSetting == .flight)
            if flights.state == .off {
                transit.onFoot = walk.activity == .foot
                transit.update(location: c, speed: s ?? 0, course: course)
            } else if transit.state != .off {
                transit.reset()
            }
        }
    }

    // MARK: Estimates without GPS

    private func startEstimates() {
        estimator = SpeedEstimator()
        lastUsableGPS = nil
        lastFixTime = nil
        lastPosition = nil
        motionFeed.onSample = { [weak self] in self?.estimator.motion($0) }
        motionFeed.start()
        estimateTimer?.invalidate()
        // Fixes stop coming in a tunnel, so the estimate runs on its own clock. (Timers keep
        // firing in the background while location updates keep the app running.)
        estimateTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.tickEstimate()
        }
    }

    private func stopEstimates() {
        estimateTimer?.invalidate()
        estimateTimer = nil
        motionFeed.stop()
        motionFeed.onSample = nil
        estimate = nil
        lastEstimateTick = nil
        gpsLost = false
    }

    private func endEstimate() {
        estimate = nil
        lastEstimateTick = nil
    }

    /// Every second: if GPS hasn't given a usable speed for 3 s, show an estimate (or "--").
    private func tickEstimate() {
        guard isRunning else { return }
        let now = Date()
        // No fixes at all for 5 s: don't keep saying "Good fix".
        if let f = lastFixTime, now.timeIntervalSince(f) > 5, status == .good || status == .fair { status = .searching }
        // Lost means no speed and no position worth the name: a fix without a speed (stopped,
        // under trees) isn't the subway.
        let lastGPS = [lastUsableGPS, lastPosition].compactMap { $0 }.max() ?? tripStart
        let lost = now.timeIntervalSince(lastGPS) > 10
        if lost != gpsLost { gpsLost = lost }
        if proEnabled { transit.tick(now: now, gpsLost: lost) }
        // Started underground with no fix yet: the timetable of a train picked by hand still counts.
        guard lastUsableGPS.map({ now.timeIntervalSince($0) > 3 }) ?? true else { return }
        let tt = proEnabled ? transit.timetablePosition(at: now) : nil
        let had = estimate != nil
        // On foot there's nothing to estimate from: steps aren't a vehicle's acceleration, and
        // walking indoors with no GPS is normal.
        let e = travel == .walking ? nil : estimator.estimate(at: now.timeIntervalSince1970, timetable: tt?.position)
        guard let e else {
            if had {
                endEstimate()
                speed = nil
                source = "--"
                updateLiveActivity(force: true)
            }
            return
        }
        if let prev = lastEstimateTick {
            let dt = min(5, now.timeIntervalSince(prev))
            let d = e.speed * dt
            distance += d
            estimatedDistance += d
            if e.speed > 0.5 { movingTime += dt }
        }
        lastEstimateTick = now
        estimate = e
        speed = e.speed < 0.3 ? 0 : e.speed
        source = "≈ " + (e.source == .timetable ? "Timetable" : "Motion")
        gMeter.drop()
        if recorder.isRecording {
            recorder.addEstimate(at: now, coordinate: e.source == .timetable ? tt?.coordinate : nil,
                                 speed: e.speed, source: e.source, travel: travel.rawValue, label: tripLabel)
        }
        updateLiveActivity(force: !had)
    }

    // MARK: Live Activity

    func currentState() -> SpeedActivityAttributes.ContentState {
        var state = SpeedActivityAttributes.ContentState(
            speedText: speedText,
            maxText: maxText,
            distanceText: unit.formatDistance(distance),
            unit: unit.rawValue,
            distanceUnit: unit.distanceLabel,
            goodFix: status == .good || status == .fair,
            speedLevel: unit.gaugeLevel(speed, scale: travel.gaugeScale),
            maxLevel: unit.gaugeLevel(maxSpeed, scale: travel.gaugeScale),
            gLevel: GLevel.of(gMeter.current),
            hasG: gMeter.current != nil,
            tripStart: tripStart)
        state.estimate = estimate?.source
        if proEnabled, let next = landmarks.next {
            state.poiName = next.landmark.title
            state.poiDetail = next.detail(unit: unit)
            state.poiTurn = Int((next.bearing / 15).rounded())
        }
        if proEnabled, let f = flights.flight {
            state.flightLabel = [f.flightNumber, f.route].compactMap { $0 }.joined(separator: " · ")
            if let p = flights.progress {
                state.flightRemaining = p.remainingTimeText ?? ""
                state.flightProgress = Int((p.fraction * 100).rounded())
            }
        } else if proEnabled, transit.state == .found, let trip = transit.trip {
            state.flightLabel = "\(trip.title) → \(trip.direction)"
            state.tripIcon = trip.symbol
            if let dest = transit.destinationStop {
                state.flightRemaining = "⚑ " + [dest.stop.name, dest.timeText].compactMap { $0 }.joined(separator: " ")
            } else if let next = transit.next {
                state.flightRemaining = [next.stop.name, next.timeText].compactMap { $0 }.joined(separator: " ")
            }
            if let p = transit.progress {
                state.flightProgress = Int((p * 100).rounded())
            }
            if let d = transit.destinationProgress {
                state.destinationProgress = Int((d * 100).rounded())
            }
        }
        // The island shows the 0–60 timer only when the app's panel is on 0–60.
        guard accelMode == .launch else { return state }
        let lt = launchTimer
        state.launchLabel = lt.target.short
        state.launchBest = lt.result.best.map { AccelFormat.time($0) } ?? ""
        switch lt.state {
        case .waiting:
            state.launchPhase = .waiting
        case .armed:
            state.launchPhase = .ready
        case .running:
            state.launchPhase = .running
            state.launchStart = Date(timeIntervalSinceReferenceDate: lt.launch)
        case .done:
            state.launchPhase = .done
            state.launchText = AccelFormat.time(lt.result.last)
            state.newBest = lt.newBest
        case .aborted:
            state.launchPhase = .aborted
            state.launchText = lt.note
        }
        return state
    }

    private func startLiveActivity() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        endAllActivities()
        let state = currentState()
        do {
            activity = try Activity.request(
                attributes: SpeedActivityAttributes(),
                content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(60)),
                pushType: nil)
            lastPushed = state
            lastPushTime = Date()
        } catch {
            print("Live Activity failed to start: \(error)")
        }
    }

    /// Pushes at most about once a second, and only when a displayed value changed,
    /// plus a refresh every 10 s while fixes keep arriving so the 30 s stale date
    /// doesn't lapse when nothing changes (e.g. stopped at a light). A 0–60 phase change
    /// goes out at once, and a finished run expands the island with the time.
    private func updateLiveActivity(force: Bool = false) {
        watch.publish(force: force) // the watch gets the same state, Pro or not
        guard let activity else { return }
        let state = currentState()
        let sinceLast = Date().timeIntervalSince(lastPushTime)
        let phaseChanged = state.launchPhase != lastPushed?.launchPhase
        guard state != lastPushed || sinceLast >= 10 else { return }
        guard force || phaseChanged || sinceLast >= 1 else { return }
        let finished = phaseChanged && state.launchPhase == .done && lastPushed?.launchPhase == .running
        lastPushed = state
        lastPushTime = Date()
        // Marked stale if updates stop (e.g. the app was killed), so an old speed isn't trusted.
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(30))
        #if DEBUG
        if phaseChanged { NSLog("Live Activity: 0–60 %@%@", state.launchPhase.rawValue, finished ? " + alert" : "") }
        #endif
        if finished {
            let alert = AlertConfiguration(
                title: "\(state.launchLabel) in \(state.launchText)",
                body: state.newBest ? "New best!" : "Best \(state.launchBest)",
                sound: .default)
            Task { await activity.update(content, alertConfiguration: alert) }
        } else {
            Task { await activity.update(content) }
        }
    }

    private func endAllActivities() {
        activity = nil
        lastPushed = nil
        for a in Activity<SpeedActivityAttributes>.activities {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }
}

extension SpeedUnit {
    /// 0–60 mph in mph, 0–100 km/h otherwise.
    var launchTarget: LaunchTarget { self == .mph ? .mph60 : .kmh100 }
}

extension SpeedTracker: UNUserNotificationCenterDelegate {
    /// Show the stop reminder even while the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}
