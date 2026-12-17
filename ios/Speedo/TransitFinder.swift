import Combine
import CoreLocation
import Foundation

// "Looks like S3 → Spandau": works out which train, tram, bus or ferry you're on, wherever
// the operator publishes open timetable data (most of Europe, North America and more),
// through MOTIS (see Motis.swift).
//
//   1. While you move, every 30 s, the vehicles near you and where each should be right
//      now are fetched, and TransitMatcher scores them against your fix.
//   2. When you stand still at a stop, vehicles due to stop there gain and those due to
//      pass through lose: that's what separates an S-Bahn from the regional train on the
//      next track.
//   3. "Probably …" appears once one stands out; it's confirmed after a few consistent
//      polls and a matching stop, or 2½ minutes of consistent polls.
//   4. Then the whole trip is fetched (every stop, live times, platforms) and followed on
//      the phone, refreshed every 2 minutes. Leaving its route ends it.
//   5. Changing vehicles: while following, moving against the route for 45 s, or running
//      more than 5 minutes off its timetable for a minute, ends it. And after each stop,
//      one vehicle check: if your trip no longer fits but another vehicle does, twice in a
//      row, matching starts again from those two checks.
//
// In a car nothing will match, so polling backs off to every 2 and then 5 minutes.
// Positions are rounded to 0.01° (about 1 km) before they're sent.

struct TransitStop: Equatable {
    let id: String
    let name: String
    let latitude: Double?
    let longitude: Double?

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct Stopover: Equatable {
    let stop: TransitStop
    let arrival: Date?            // live where known
    let departure: Date?
    let delay: Int?               // seconds
    let platform: String?
    let cancelled: Bool
    /// Shifted by the delay measured from your GPS, beyond what the live feed says.
    var estimated = false

    var time: Date? { arrival ?? departure }

    func shifted(by lag: TimeInterval) -> Stopover {
        Stopover(stop: stop, arrival: arrival?.addingTimeInterval(lag), departure: departure?.addingTimeInterval(lag),
                 delay: (delay ?? 0) + Int(lag), platform: platform, cancelled: cancelled, estimated: true)
    }
}

extension Stopover {
    /// "14:32 (+3)"
    var timeText: String? {
        guard let t = time else { return nil }
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        var s = (estimated ? "~" : "") + f.string(from: t)
        if let d = delay, d >= 60 { s += " (+\(d / 60))" } else if let d = delay, d <= -60 { s += " (−\(-d / 60))" }
        return s
    }
}

struct TransitTrip: Equatable {
    let id: String
    let line: String              // "S3", "M10", "RE 7"; may be empty
    let mode: String              // MOTIS mode: SUBURBAN, TRAM, BUS, HIGHSPEED_RAIL, …
    let direction: String         // headsign: "S Spandau Bhf (Berlin)"
    let agency: String?
    let stopovers: [Stopover]
    let shape: [CLLocationCoordinate2D]
    /// The operator's train number ("019453"), for Deutsche Bahn's live data.
    var number: String? = nil

    static func == (a: TransitTrip, b: TransitTrip) -> Bool {
        a.id == b.id && a.line == b.line && a.stopovers == b.stopovers
    }

    var isUnnamed: Bool { line.isEmpty || line == "?" }

    /// The line, or what kind of vehicle it is when the feed doesn't name it.
    var title: String { isUnnamed ? kind : line }

    var kind: String {
        switch mode {
        case "BUS": return "Bus"
        case "COACH": return "Coach"
        case "TRAM": return "Tram"
        case "SUBWAY", "METRO": return "Metro"
        case "FERRY": return "Ferry"
        case "AERIAL_LIFT", "AREAL_LIFT", "CABLE_CAR": return "Cable car"
        case "FUNICULAR": return "Funicular"
        default: return "Train"
        }
    }

    var symbol: String { Self.symbol(for: mode) }

    static func symbol(for mode: String) -> String {
        switch mode {
        case "SUBURBAN": return "lightrail.fill"
        case "SUBWAY", "METRO": return "tram.fill.tunnel"
        case "TRAM", "FUNICULAR": return "tram.fill"
        case "BUS": return "bus.fill"
        case "COACH": return "bus.doubledecker.fill"
        case "FERRY": return "ferry.fill"
        case "AERIAL_LIFT", "AREAL_LIFT", "CABLE_CAR": return "cablecar.fill"
        default: return "train.side.front.car"
        }
    }
}

// MARK: - Finder

final class TransitFinder: ObservableObject {
    enum State: Equatable {
        case off        // nothing identified
        case checking   // one vehicle stands out ("Probably …")
        case found
    }

    @Published private(set) var state = State.off
    /// The trip with times for the stops ahead corrected by `lag` (what the views show).
    @Published private(set) var trip: TransitTrip?
    /// The trip as the timetable service sent it (live times where the operator publishes
    /// them). Following and matching work on this.
    private var feed: TransitTrip? { didSet { publishTrip() } }
    /// How far behind (+) or ahead (−) the feed's times the train really is, in seconds,
    /// measured from where your GPS puts you along the route. Regional feeds often lag or
    /// have no live data at all; this is the delay as it happens.
    @Published private(set) var lag: TimeInterval?
    /// Deutsche Bahn's live times for stops of this trip, by stop id (German trains, when
    /// the app has DB API keys).
    private var dbTimes: [String: DBTimetables.Times] = [:]
    @Published private(set) var dbLive = false
    private var lastDB = Date.distantPast
    private var dbBusy = false
    /// The feed with DB's times laid over it: what following and the views work from.
    private var known: TransitTrip? { feed.map(Self.merge(dbTimes)) }
    private var publishedLag: TimeInterval = 0
    /// Index into trip.stopovers of the next stop; nil after the last.
    @Published private(set) var nextIndex: Int?
    /// While checking: the leading candidate's trip.
    @Published private(set) var guess: TransitTrip?
    /// On foot (motion chip): don't look for vehicles to match; a brisk walk or a GPS
    /// jump past 3 m/s near a bus route would otherwise guess you onto the bus.
    var onFoot = false
    /// Your track follows a railway, matched or not: you're on a train.
    @Published private(set) var onRails = false
    private var rail = RailTrack()
    /// How far along the trip you are, 0…1.
    @Published private(set) var progress: Double?
    /// The stop you're getting off at (index into trip.stopovers), picked in the stop list.
    @Published private(set) var destination: Int?
    /// Where that stop is along the trip, 0…1, for the marker on the progress bar.
    @Published private(set) var destinationProgress: Double?
    /// Called once as you approach your stop, with the text to show and say.
    var onApproach: ((String) -> Void)?
    /// Called when a stop is picked (to ask for permission to send notifications).
    var onDestinationPicked: (() -> Void)?

    var destinationStop: Stopover? {
        guard let trip, let i = destination, trip.stopovers.indices.contains(i) else { return nil }
        return trip.stopovers[i]
    }

    /// Stops from the next one to yours, counting yours.
    var stopsToGo: Int? {
        guard let d = destination, let n = nextIndex, d >= n else { return nil }
        return d - n + 1
    }

    var next: Stopover? {
        guard let trip, let i = nextIndex, trip.stopovers.indices.contains(i) else { return nil }
        return trip.stopovers[i]
    }

    private var matcher = TransitMatcher()
    private var rejected = Set<String>()
    private var busy = false
    private var nextPoll = Date.distantPast
    private var quietPolls = 0
    private var stoppedSince: Date?
    private var stopChecked = false
    private var guessId: String?
    private var guessCache: [String: TransitTrip] = [:]
    private var lastTrack = Date.distantPast
    private var offRouteSince: Date?
    private var lastRefresh = Date.distantPast
    // Changing vehicles (see `follow` and `recheck`).
    private var againstSince: Date?
    private var offTimetableSince: Date?
    /// You said which vehicle this is (picked it, or answered Yes): only clear evidence
    /// drops it. Being off the timetable doesn't (a late train is still your train), and
    /// it takes longer off the route or going the other way.
    private(set) var pinned = false
    /// Why the last train was let go ("Lost MEX13: off its route for 3 min"), shown by the
    /// pick button until you pick again.
    @Published private(set) var lastDrop: String?
    /// A pick whose trip couldn't be fetched (no signal): tried again on the next fixes.
    private var pendingPick: String?
    private var nextRetry = Date.distantPast

    private func drop(_ reason: String) {
        if let trip { lastDrop = "Lost \(trip.title): \(reason)" }
        reset()
    }
    private var recheckAt: Date?
    private var lastRecheck: (segments: [Motis.Segment], fix: TransitMatcher.Fix)?
    /// Other ids for the trip being followed (an unnamed live duplicate it was resolved from).
    private var aliases = Set<String>()
    private var destinationId: String?
    private var approachAlerted = false

    func reset() {
        state = .off
        feed = nil
        lag = nil
        dbTimes = [:]
        dbLive = false
        lastDB = .distantPast
        guess = nil
        guessId = nil
        nextIndex = nil
        progress = nil
        matcher = TransitMatcher()
        quietPolls = 0
        nextPoll = .distantPast
        offRouteSince = nil
        stopChecked = false
        againstSince = nil
        offTimetableSince = nil
        pinned = false
        pendingPick = nil
        recheckAt = nil
        lastRecheck = nil
        aliases = []
        destination = nil
        destinationId = nil
        destinationProgress = nil
        approachAlerted = false
        lastAnchor = nil
    }

    /// Tap a stop in the list: that's where you get off (tap again to clear). Only stops
    /// still ahead.
    func setDestination(_ i: Int?) {
        guard let trip else { return }
        if let i, destination != i, trip.stopovers.indices.contains(i), i >= (nextIndex ?? 0) {
            destination = i
            destinationId = trip.stopovers[i].stop.id
            approachAlerted = false
            onDestinationPicked?()
        } else {
            destination = nil
            destinationId = nil
            destinationProgress = nil
        }
        lastTrack = .distantPast // update the bar now
    }

    /// "Yes, that's it": the rider confirms the guess, so follow it now.
    func confirmGuess() {
        guard state == .checking, let id = guessId else { return }
        pinned = true
        confirm(id)
    }

    /// "No": not this line. Drop it (and its duplicates) and keep looking.
    func rejectGuess() {
        guard let id = guessId else { return }
        rejected.insert(id)
        rejected.formUnion(matcher.forget(id))
        guess = nil
        guessId = nil
        state = .off
        apply(matcher.verdict())
    }

    // MARK: Picking by hand

    /// A vehicle near you, for the "Pick your train" list.
    struct Pick: Identifiable {
        let id: String          // trip id
        let name: String        // "RE 90"
        let mode: String
        let from: String
        let to: String
        let score: Double       // 0…1, how well it fits where you are now
        let distance: Double    // m from its route
        let realTime: Bool
        /// When its run past here is, in seconds from now: + later, − earlier, 0 now.
        let timeOff: Double
        /// Runs the way you're heading (nil without a course).
        let sameWay: Bool?
        /// False for a bus, tram or ferry when you're going faster than 50 km/h.
        let plausible: Bool
        /// Picked with no GPS (underground): times are from now, and fit to a fix means nothing.
        var noGPS = false
        var symbol: String { TransitTrip.symbol(for: mode) }

        /// Best first: fits your GPS, then running past here now, then closest. With no GPS:
        /// metro and S-Bahn first (that's where GPS goes), then nearest in time.
        fileprivate var rank: (Double, Int, Double, Double) {
            if noGPS {
                return (RailTrack.undergroundModes.contains(mode) ? 1 : 0, 0, -(abs(timeOff) / 60).rounded(), -distance)
            }
            return (score, (plausible ? 2 : 0) + (sameWay == false ? 0 : 1), -(abs(timeOff) / 60).rounded(), -distance)
        }
    }

    /// The last good fix, for picking by hand.
    private(set) var lastFix: TransitMatcher.Fix?

    /// Every vehicle whose route passes within about 1 km of you in the last and next 20
    /// minutes (wide enough for a late train), best fit first.
    ///
    /// With no GPS for over a minute (you went down into the subway after the last fix): the
    /// vehicles leaving near that fix from then until 10 minutes from now, timed from now.
    func nearby(now: Date = Date()) async -> [Pick]? {
        guard let fix = lastFix else { return nil }
        let noGPS = now.timeIntervalSince(fix.time) > 60
        guard let segments = try? await Motis.vehicles(near: fix.coordinate,
                                                       from: fix.time.addingTimeInterval(noGPS ? -120 : -1200),
                                                       to: (noGPS ? now.addingTimeInterval(600) : fix.time.addingTimeInterval(1200)))
        else { return nil }
        let frame = LocalFrame(fix.coordinate)
        var best: [String: Pick] = [:]
        let now = noGPS ? now : fix.time
        for seg in segments {
            guard let id = seg.tripIds.first else { continue }
            let line = LocalLine(seg.shape, frame: frame)
            guard line.length >= 1 else { continue }
            let proj = line.project(.zero)
            let off = proj.offset
            guard off < 1200 else { continue }
            var same: Bool?
            if let course = fix.course, let brg = proj.bearing, fix.speed > 3 {
                var d = abs(course - brg).truncatingRemainder(dividingBy: 360)
                if d > 180 { d = 360 - d }
                same = d < 90
            }
            let pick = Pick(id: id, name: seg.name.isEmpty ? "?" : seg.name, mode: seg.mode,
                            from: seg.from.name, to: seg.to.name,
                            score: TransitMatcher.score(seg, fix: fix, frame: frame),
                            distance: off, realTime: seg.realTime,
                            timeOff: now < seg.departure ? seg.departure.timeIntervalSince(now)
                                : now > seg.arrival ? -now.timeIntervalSince(seg.arrival) : 0,
                            sameWay: noGPS ? nil : same,
                            plausible: fix.speed < 14 || !["BUS", "COACH", "TRAM", "FERRY", "FUNICULAR", "AERIAL_LIFT", "AREAL_LIFT", "CABLE_CAR"].contains(seg.mode),
                            noGPS: noGPS)
            // One row per line and direction: the run that fits best (the RB61 every 30 min
            // past the same stops is one choice, not four).
            let key = "\(pick.name)|\(pick.sameWay.map { $0 ? "with" : "against" } ?? pick.to)"
            if let b = best[key], b.rank >= pick.rank { continue }
            best[key] = pick
        }
        return best.values.sorted { $0.rank > $1.rank }
    }

    /// "I'm not on a train": the railway beside the road doesn't count for 30 minutes.
    func notOnTrain() {
        rail.suppress(at: lastFix?.time ?? Date())
        onRails = false
    }

    /// "I'm on this one": follow it now, whatever the matcher thought.
    func choose(_ id: String) {
        rejected.remove(id)
        reset()
        lastDrop = nil
        pinned = true
        confirm(id)
    }

    /// "Not this one": forget it and don't pick it again.
    func reject() {
        if let id = trip?.id ?? guessId { rejected.insert(id) }
        reset()
    }

    /// Called with every good fix on the ground while Pro is on.
    func update(location: CLLocation, speed: Double, course: Double?) {
        let t = location.timestamp
        lastFix = TransitMatcher.Fix(coordinate: location.coordinate, time: t, course: course,
                                     speed: speed, accuracy: max(location.horizontalAccuracy, 5))
        if speed < 1 {
            if stoppedSince == nil { stoppedSince = t }
        } else if speed > 2 {
            // Leaving a stop: 25 s on, check you're still on the same vehicle.
            if state == .found, recheckAt == nil, let s = stoppedSince, t.timeIntervalSince(s) >= 20 {
                recheckAt = t.addingTimeInterval(25)
            }
            stoppedSince = nil
            stopChecked = false
        }
        let stopped = stoppedSince.map { t.timeIntervalSince($0) } ?? 0
        let fix = TransitMatcher.Fix(coordinate: location.coordinate, time: t, course: course,
                                     speed: speed, accuracy: max(location.horizontalAccuracy, 5))
        if onFoot { rail.clear() } else { rail.observe(fix) }
        if let id = pendingPick, state != .found, !busy, t >= nextRetry {
            nextRetry = t.addingTimeInterval(10)
            confirm(id)
        }
        if rail.onRails != onRails { onRails = rail.onRails }

        if state == .found {
            if stopped > 600 { drop("still for 10 min"); return } // you've got off
            follow(fix, stopped: stopped)
            if state == .found, !pinned, let r = recheckAt, t >= r, speed > 3, !busy {
                recheckAt = nil
                recheck(fix)
            }
            return
        }
        if stopped > 600, state != .off || matcher.hasCandidates { reset() }
        if speed > 3, !onFoot, t >= nextPoll, !busy {
            poll(fix)
        } else if stopped >= 10, !stopChecked, !busy, matcher.hasCandidates {
            stopChecked = true
            checkStop(fix)
        }
    }

    // MARK: Matching

    private func poll(_ fix: TransitMatcher.Fix) {
        busy = true
        nextPoll = fix.time.addingTimeInterval(30)
        Task {
            let segments = try? await Motis.vehicles(near: fix.coordinate,
                                                     from: fix.time.addingTimeInterval(-90),
                                                     to: fix.time.addingTimeInterval(90))
            await MainActor.run {
                self.busy = false
                guard self.state != .found else { return }
                guard let segments else {
                    self.nextPoll = fix.time.addingTimeInterval(60) // offline: try again in a minute
                    return
                }
                let best = self.matcher.observe(segments, fix: fix, ignoring: self.rejected)
                self.rail.add(segments)
                // Nothing near (in a car, say): back off to every 2, then 5 minutes.
                self.quietPolls = best < 0.3 ? self.quietPolls + 1 : 0
                var interval: TimeInterval = self.quietPolls < 4 ? 30 : self.quietPolls < 10 ? 120 : 300
                // Beside a railway, keep the rail geometry coming as you move along it (the
                // lookup box is ~2.5 km across), and keep trying to name the train.
                if self.rail.distance(fix.coordinate) < 150 { interval = min(interval, 60) }
                self.nextPoll = fix.time.addingTimeInterval(interval)
                self.apply(self.matcher.verdict())
            }
        }
    }

    private func checkStop(_ fix: TransitMatcher.Fix) {
        busy = true
        Task {
            let segments = try? await Motis.vehicles(near: fix.coordinate,
                                                     from: fix.time.addingTimeInterval(-120),
                                                     to: fix.time.addingTimeInterval(120))
            await MainActor.run {
                self.busy = false
                guard self.state != .found, let segments else { return }
                self.matcher.stopped(segments, fix: fix)
                self.apply(self.matcher.verdict())
            }
        }
    }

    private func apply(_ verdict: TransitMatcher.Verdict) {
        switch verdict {
        case .nothing:
            if state == .checking {
                state = .off
                guess = nil
                guessId = nil
            }
        case .probably(let id):
            state = .checking
            guard guessId != id else { return }
            guessId = id
            if let cached = guessCache[id] {
                guess = cached
                return
            }
            Task {
                let trip = try? await Motis.trip(id: id)
                await MainActor.run {
                    if let trip { self.guessCache[id] = trip }
                    if self.guessId == id, self.state == .checking { self.guess = trip }
                }
            }
        case .found(let id):
            confirm(id)
        }
    }

    private func confirm(_ id: String) {
        busy = true
        let cached = guessCache[id]
        Task {
            var fetched = cached
            if fetched == nil { fetched = try? await Motis.trip(id: id) }
            if let t = fetched, t.isUnnamed { fetched = await Self.named(t) ?? t }
            let result = fetched
            let alias: String? = result != nil && result!.id != id ? id : nil
            await MainActor.run {
                self.busy = false
                guard let found = result else {
                    self.nextPoll = .distantPast // try again on the next fix
                    if self.pinned { self.pendingPick = id }
                    return
                }
                self.feed = found
                self.pendingPick = nil
                self.guess = nil
                self.guessId = nil
                self.guessCache = [:]
                self.state = .found
                self.offRouteSince = nil
                self.lastRefresh = Date()
                self.lastTrack = .distantPast
                self.aliases = alias.map { [$0] } ?? []
            }
        }
    }

    /// Some live feeds add a vehicle as a separate, unnamed trip ("?") that duplicates the
    /// scheduled one. Find the named trip calling at the same next stop at the same time,
    /// with the same destination.
    private static func named(_ trip: TransitTrip) async -> TransitTrip? {
        let now = Date()
        guard let stop = trip.stopovers.first(where: { ($0.time ?? .distantPast) > now.addingTimeInterval(30) }),
              let time = stop.time,
              let times = try? await Motis.stopTimes(stopId: stop.stop.id, around: time) else { return nil }
        let match = times
            .filter { !$0.name.isEmpty && $0.name != "?" && $0.tripId != trip.id }
            .filter { abs($0.time.timeIntervalSince(time)) <= 90 && $0.headsign == trip.direction }
            .min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
        guard let match else { return nil }
        return try? await Motis.trip(id: match.tripId)
    }

    // MARK: Following

    /// Where you are along the trip, on the phone; every 5 s.
    private func follow(_ fix: TransitMatcher.Fix, stopped: TimeInterval) {
        guard let trip = known, fix.time.timeIntervalSince(lastTrack) >= 5 else { return }
        lastTrack = fix.time
        let frame = LocalFrame(fix.coordinate)
        // Without a shape from the feed, stop to stop.
        let shape = trip.shape.count >= 2 ? trip.shape : trip.stopovers.compactMap { $0.stop.coordinate }
        let line = LocalLine(shape, frame: frame)
        let me = line.project(.zero)

        // Off its route for a minute and a half while moving: you've changed. (Picked by
        // hand: over a kilometre off, for three minutes, with a sharp fix.)
        let straight = shape.count <= trip.stopovers.count + 1
        let offLimit: Double = pinned ? (straight ? 1500 : 1000) : (straight ? 800 : 300)
        if me.offset > offLimit && fix.speed > 3 && (!pinned || fix.accuracy <= 50) {
            offRouteSince = offRouteSince ?? fix.time
            if fix.time.timeIntervalSince(offRouteSince!) > (pinned ? 180 : 90) {
                drop("off its route")
                return
            }
        } else {
            offRouteSince = nil
        }

        // Moving against the route for 45 s: the same line, the other way.
        if let course = fix.course, let brg = me.bearing, fix.speed > 3, offRouteSince == nil {
            var d = abs(course - brg).truncatingRemainder(dividingBy: 360)
            if d > 180 { d = 360 - d }
            if d > (straight ? 135 : 120) {
                againstSince = againstSince ?? fix.time
                if fix.time.timeIntervalSince(againstSince!) > (pinned ? 120 : 45) {
                    drop("going the other way")
                    return
                }
            } else if d < 90 {
                againstSince = nil
            }
        }

        let alongs = trip.stopovers.map { s in s.stop.coordinate.map { line.project(frame.xy($0)).along } ?? 0 }

        // Between two stops, more than 5 minutes (8 without live data) from when this trip
        // should be here, for a minute: a different vehicle on the same tracks.
        if !pinned, fix.speed > 3, offRouteSince == nil,
           let due = Self.due(at: me.along, now: fix.time, stopovers: trip.stopovers, alongs: alongs) {
            let live = trip.stopovers.contains { $0.delay != nil }
            if abs(fix.time.timeIntervalSince(due)) > (live ? 300 : 480) {
                offTimetableSince = offTimetableSince ?? fix.time
                if fix.time.timeIntervalSince(offTimetableSince!) > 60 {
                    drop("too far off its timetable")
                    return
                }
            } else {
                offTimetableSince = nil
            }
        }

        nextIndex = alongs.indices.first { alongs[$0] > me.along + 40 }
        measureLag(trip, fix: fix, me: me.along, alongs: alongs, stopped: stopped)
        progress = line.length > 0 ? min(1, me.along / line.length) : nil
        // Past your stop (you stayed on): clear it.
        if let d = destination, alongs.indices.contains(d), nextIndex.map({ $0 > d }) ?? true,
           me.along > alongs[d] + 100 {
            destination = nil
            destinationId = nil
            destinationProgress = nil
        }
        if let d = destination, alongs.indices.contains(d), line.length > 0 {
            destinationProgress = min(1, alongs[d] / line.length)
            checkApproach(self.trip ?? trip, now: fix.time, metresToGo: alongs[d] - me.along)
        }

        // At the end of the line.
        if nextIndex == nil && stopped > 120 {
            drop("end of the line")
            return
        }
        if Date().timeIntervalSince(lastRefresh) > 60 { refresh() }
        if Date().timeIntervalSince(lastDB) > 60 { refreshDB() }
    }

    /// Between stops: compare when the feed says the train passes here with now. Standing
    /// at a station past its departure: the train is at least that late. Smoothed.
    private func measureLag(_ trip: TransitTrip, fix: TransitMatcher.Fix, me: Double, alongs: [Double], stopped: TimeInterval) {
        if fix.speed > 3, fix.accuracy <= 50,
           let due = Self.due(at: me, now: fix.time, stopovers: trip.stopovers, alongs: alongs) {
            let sample = fix.time.timeIntervalSince(due)
            if abs(sample) < 3600 { lag = lag.map { $0 * 0.8 + sample * 0.2 } ?? sample }
        }
        if stopped > 20,
           let i = alongs.indices.min(by: { abs(alongs[$0] - me) < abs(alongs[$1] - me) }),
           abs(alongs[i] - me) < 250, let dep = trip.stopovers[i].departure {
            let held = fix.time.timeIntervalSince(dep)
            if held > (lag ?? 0) { lag = held }
        }
        if let l = lag, abs(l - publishedLag) >= 30 || (abs(l) < 60) != (abs(publishedLag) < 60) { publishTrip() }
    }

    /// The feed's trip with the stops still ahead moved by the measured lag (a minute or more).
    private func publishTrip() {
        guard let f = known else {
            if trip != nil { trip = nil }
            publishedLag = 0
            return
        }
        let l = ((lag ?? 0) / 30).rounded() * 30
        publishedLag = lag ?? 0
        guard abs(l) >= 60 else {
            if trip != f { trip = f }
            return
        }
        let ahead = nextIndex ?? f.stopovers.count
        let stops = f.stopovers.enumerated().map { i, s in i >= ahead && !s.cancelled ? s.shifted(by: l) : s }
        trip = TransitTrip(id: f.id, line: f.line, mode: f.mode, direction: f.direction, agency: f.agency,
                           stopovers: stops, shape: f.shape, number: f.number)
    }

    /// Remind once, when your stop is the next one or under 3 minutes (or 1.5 km) away.
    private func checkApproach(_ trip: TransitTrip, now: Date, metresToGo: Double) {
        guard !approachAlerted, let d = destination, let n = nextIndex, n <= d,
              trip.stopovers.indices.contains(d) else { return }
        let stop = trip.stopovers[d]
        let eta = stop.arrival.map { $0.timeIntervalSince(now) }
        guard n == d || (eta.map { $0 <= 180 } ?? false) || metresToGo <= 1_500 else { return }
        approachAlerted = true
        var text = n == d ? "Your stop is next: \(stop.stop.name)." : "Your stop, \(stop.stop.name), is coming up."
        if let eta, eta > 30 { text += " About \(max(1, Int((eta / 60).rounded()))) min." }
        if let p = stop.platform { text += " Platform \(p)." }
        onApproach?(text)
    }

    /// When the trip should pass `along` metres down its route: between the departure from
    /// the stop before and the arrival at the stop after. A loop (the Ring) passes the same
    /// spot every lap, so of every such pair, the one closest to `now`. Nil at a stop or
    /// without times.
    static func due(at along: Double, now: Date, stopovers: [Stopover], alongs: [Double]) -> Date? {
        var prev: (a: Double, t: Date)?
        var best: Date?
        for (i, s) in stopovers.enumerated() where s.stop.coordinate != nil && !s.cancelled {
            let a = alongs[i]
            if let p = prev, let arr = s.arrival ?? s.departure,
               a - p.a > 100, along - p.a > 50, a - along > 50 {
                let t = p.t.addingTimeInterval(arr.timeIntervalSince(p.t) * (along - p.a) / (a - p.a))
                if best == nil || abs(t.timeIntervalSince(now)) < abs(best!.timeIntervalSince(now)) { best = t }
            }
            prev = (s.departure ?? s.arrival).map { (a, $0) }
        }
        return best
    }

    /// After leaving a stop: does the trip still fit where you are? If it doesn't and another
    /// vehicle does, twice running, you've changed: start matching from those two checks.
    private func recheck(_ fix: TransitMatcher.Fix) {
        guard let trip else { return }
        busy = true
        Task {
            let segments = try? await Motis.vehicles(near: fix.coordinate,
                                                     from: fix.time.addingTimeInterval(-90),
                                                     to: fix.time.addingTimeInterval(90))
            await MainActor.run {
                self.busy = false
                guard self.state == .found, self.trip?.id == trip.id, let segments else { return }
                let ids = self.aliases.union([trip.id])
                let name = TransitMatcher.normalize(trip.line)
                let frame = LocalFrame(fix.coordinate)
                var mine = 0.0, other = 0.0
                for s in segments {
                    let sc = TransitMatcher.score(s, fix: fix, frame: frame)
                    let ours = s.tripIds.contains { ids.contains($0) }
                        || (!trip.isUnnamed && TransitMatcher.normalize(s.name) == name)
                    if ours { mine = max(mine, sc) } else { other = max(other, sc) }
                }
                guard mine < 0.15, other >= 0.5 else {
                    self.lastRecheck = nil // still on it, or nothing to tell
                    return
                }
                if let first = self.lastRecheck {
                    // Twice: you've changed. Start over, with both checks as evidence.
                    self.reset()
                    self.matcher.observe(first.segments, fix: first.fix, ignoring: self.rejected)
                    self.matcher.observe(segments, fix: fix, ignoring: self.rejected)
                    self.nextPoll = fix.time.addingTimeInterval(30)
                    self.apply(self.matcher.verdict())
                } else {
                    self.lastRecheck = (segments, fix)
                    self.recheckAt = fix.time.addingTimeInterval(40)
                }
            }
        }
    }

    // MARK: Timetable estimate (no GPS: tunnels, the subway)

    /// The route and every stop's place along it (nil without coordinates), for this version
    /// of the trip (rebuilt when its times change).
    private var profileCache: (trip: TransitTrip, lag: Double, frame: LocalFrame, line: LocalLine,
                               alongs: [Double?], profile: TimetableProfile)?
    /// The last stop where a position without GPS speed (station Wi-Fi, say) put you, and when.
    @Published private(set) var lastAnchor: (stop: String, at: Date)?

    private func profile() -> (trip: TransitTrip, lag: Double, frame: LocalFrame, line: LocalLine,
                               alongs: [Double?], profile: TimetableProfile)? {
        // The feed's times with the delay on every stop (the shown trip only shifts the stops
        // ahead, which would stretch the leg you're on just after a station re-times it).
        guard state == .found, let trip = known else { return nil }
        let delay = ((lag ?? 0) / 30).rounded() * 30
        if profileCache?.trip != trip || profileCache?.lag != delay {
            let shape = trip.shape.count >= 2 ? trip.shape : trip.stopovers.compactMap { $0.stop.coordinate }
            guard let origin = shape.first, shape.count >= 2 else { return nil }
            let frame = LocalFrame(origin)
            let line = LocalLine(shape, frame: frame)
            var last = 0.0
            let alongs: [Double?] = trip.stopovers.map { s in
                guard let c = s.stop.coordinate else { return nil }
                // Never backwards along the route (a loop can project a stop onto an earlier lap).
                last = max(last, line.project(frame.xy(c)).along)
                return last
            }
            let stops: [TimetableProfile.Stop] = trip.stopovers.indices.compactMap { i in
                let s = trip.stopovers[i]
                guard !s.cancelled, let a = alongs[i] else { return nil }
                return TimetableProfile.Stop(along: a, arrival: s.arrival.map { $0.timeIntervalSince1970 + delay },
                                             departure: s.departure.map { $0.timeIntervalSince1970 + delay })
            }
            profileCache = (trip, delay, frame, line, alongs,
                            TimetableProfile(stops: stops, accel: TimetableProfile.accel(forMode: trip.mode)))
        }
        return profileCache
    }

    /// Where the vehicle you're on should be now by its timetable (with the delay measured
    /// while GPS was good, or at the last station a position came from), and how fast it
    /// should be going: for a speed when GPS has none. Nil unless a trip is being followed
    /// and now falls within it.
    func timetablePosition(at now: Date) -> (position: TimetableProfile.Position, coordinate: CLLocationCoordinate2D?)? {
        guard let cache = profile(), let p = cache.profile.position(at: now.timeIntervalSince1970) else { return nil }
        return (p, cache.line.point(at: p.along).map(cache.frame.coordinate))
    }

    /// Every second from the tracker. Retries a pick made without signal; and with no GPS,
    /// moves the next stop, the progress bar and your stop reminder along by the timetable,
    /// as `follow` does with GPS (underground nothing else would).
    func tick(now: Date, gpsLost: Bool) {
        if let id = pendingPick, state != .found, !busy, now >= nextRetry {
            nextRetry = now.addingTimeInterval(10)
            confirm(id)
        }
        guard gpsLost, let cache = profile(), let trip,
              let p = cache.profile.position(at: now.timeIntervalSince1970) else { return }
        let next = cache.alongs.indices.first { (cache.alongs[$0] ?? -1) > p.along + 40 }
        if next != nextIndex {
            nextIndex = next
            publishTrip()
        }
        progress = cache.line.length > 0 ? min(1, p.along / cache.line.length) : nil
        if let d = destination, cache.alongs.indices.contains(d), let a = cache.alongs[d], cache.line.length > 0 {
            destinationProgress = min(1, a / cache.line.length)
            checkApproach(trip, now: now, metresToGo: a - p.along)
        }
    }

    /// A position without a usable speed while following (station Wi-Fi underground, a
    /// cell fix in a tunnel). It doesn't move or stop the trip the way a GPS fix would;
    /// but if it puts you at one of the trip's stations, the train is there now, which
    /// corrects the delay the timetable estimate runs on.
    func anchor(_ location: CLLocation) {
        guard state == .found, let cache = profile(), let feed = known,
              location.horizontalAccuracy >= 0, location.horizontalAccuracy < 300 else { return }
        let me = cache.line.project(cache.frame.xy(location.coordinate))
        let reach = max(150, location.horizontalAccuracy)
        guard me.offset <= reach else { return }
        // The station nearest along the route, within reach of the fix.
        guard let k = cache.alongs.indices
                .filter({ cache.alongs[$0].map { abs($0 - me.along) <= reach } ?? false })
                .min(by: { abs(cache.alongs[$0]! - me.along) < abs(cache.alongs[$1]! - me.along) }),
              feed.stopovers.indices.contains(k), !feed.stopovers[k].cancelled,
              let arr = feed.stopovers[k].arrival ?? feed.stopovers[k].departure,
              let dep = feed.stopovers[k].departure ?? feed.stopovers[k].arrival else { return }
        // At the station now: it arrived by now and leaves from now on, so the delay lies
        // between (now − departure) and (now − arrival). Keep what we had if it fits.
        let t = location.timestamp
        let lo = t.timeIntervalSince(dep), hi = t.timeIntervalSince(arr)
        let fitted = min(max(lag ?? 0, lo), hi)
        guard abs(fitted) < 1800 else { return } // half an hour out: another run, not this one
        lag = fitted
        lastAnchor = (feed.stopovers[k].stop.name, t)
        publishTrip()
    }

    // MARK: Deutsche Bahn

    /// A German train with a number: DB's times for the last stop, the next four and yours.
    private func refreshDB() {
        lastDB = Date()
        guard DBTimetables.enabled, !dbBusy, let f = feed, let number = f.number, !number.isEmpty,
              !RailTrack.roadModes.contains(f.mode), f.id.contains("de-DELFI") || f.stopovers.contains(where: { $0.stop.id.contains("de:") })
        else { return }
        let n = nextIndex ?? 0
        var idx = Array(max(0, n - 1)..<min(f.stopovers.count, n + 4))
        if let d = destination, !idx.contains(d) { idx.append(d) }
        let stops = idx.map { f.stopovers[$0] }.filter { !$0.stop.id.isEmpty }
        let tripId = f.id
        dbBusy = true
        Task {
            var got: [String: DBTimetables.Times] = [:]
            for s in stops {
                guard let t = s.time else { continue }
                if let times = await DBTimetables.times(train: number, at: s.stop.name, around: t) { got[s.stop.id] = times }
            }
            let result = got
            await MainActor.run {
                self.dbBusy = false
                guard self.feed?.id == tripId else { return }
                self.dbTimes.merge(result) { _, new in new }
                self.dbLive = !self.dbTimes.isEmpty
                if !result.isEmpty { self.publishTrip() }
            }
        }
    }

    /// DB's times and platforms over the feed's, stop by stop.
    static func merge(_ db: [String: DBTimetables.Times]) -> (TransitTrip) -> TransitTrip {
        { f in
            guard !db.isEmpty else { return f }
            return TransitTrip(id: f.id, line: f.line, mode: f.mode, direction: f.direction, agency: f.agency,
                            stopovers: f.stopovers.map { s in
                                guard let d = db[s.stop.id] else { return s }
                                let arr = d.arrival ?? s.arrival, dep = d.departure ?? s.departure
                                let delay: Int? = {
                                    if let a = d.arrival, let p = d.plannedArrival { return Int(a.timeIntervalSince(p)) }
                                    if let a = d.departure, let p = d.plannedDeparture { return Int(a.timeIntervalSince(p)) }
                                    return s.delay
                                }()
                                return Stopover(stop: s.stop, arrival: arr, departure: dep, delay: delay,
                                                platform: d.platform ?? s.platform, cancelled: d.cancelled || s.cancelled)
                            },
                            shape: f.shape, number: f.number)
        }
    }

    /// Fresh delays and platforms.
    private func refresh() {
        guard let id = trip?.id, !busy else { return }
        lastRefresh = Date()
        busy = true
        Task {
            let fresh = try? await Motis.trip(id: id)
            await MainActor.run {
                self.busy = false
                if let fresh, self.feed?.id == id {
                    self.feed = fresh
                    // Keep your stop if the refreshed list shifted.
                    if let d = self.destination, let sid = self.destinationId,
                       !(fresh.stopovers.indices.contains(d) && fresh.stopovers[d].stop.id == sid) {
                        self.destination = fresh.stopovers.firstIndex { $0.stop.id == sid }
                    }
                }
            }
        }
    }
}
