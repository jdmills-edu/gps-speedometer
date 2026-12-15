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

    var time: Date? { arrival ?? departure }
}

extension Stopover {
    /// "14:32 (+3)"
    var timeText: String? {
        guard let t = time else { return nil }
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        var s = f.string(from: t)
        if let d = delay, d >= 60 { s += " (+\(d / 60))" }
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

    var symbol: String {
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
    @Published private(set) var trip: TransitTrip?
    /// Index into trip.stopovers of the next stop; nil after the last.
    @Published private(set) var nextIndex: Int?
    /// While checking: the leading candidate's trip.
    @Published private(set) var guess: TransitTrip?
    /// How far along the trip you are, 0…1.
    @Published private(set) var progress: Double?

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

    func reset() {
        state = .off
        trip = nil
        guess = nil
        guessId = nil
        nextIndex = nil
        progress = nil
        matcher = TransitMatcher()
        quietPolls = 0
        nextPoll = .distantPast
        offRouteSince = nil
        stopChecked = false
    }

    /// "Yes, that's it": the rider confirms the guess, so follow it now.
    func confirmGuess() {
        guard state == .checking, let id = guessId else { return }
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

    /// "Not this one": forget it and don't pick it again.
    func reject() {
        if let id = trip?.id ?? guessId { rejected.insert(id) }
        reset()
    }

    /// Called with every good fix on the ground while Pro is on.
    func update(location: CLLocation, speed: Double, course: Double?) {
        let t = location.timestamp
        if speed < 1 {
            if stoppedSince == nil { stoppedSince = t }
        } else if speed > 2 {
            stoppedSince = nil
            stopChecked = false
        }
        let stopped = stoppedSince.map { t.timeIntervalSince($0) } ?? 0
        let fix = TransitMatcher.Fix(coordinate: location.coordinate, time: t, course: course,
                                     speed: speed, accuracy: max(location.horizontalAccuracy, 5))

        if state == .found {
            if stopped > 600 { reset(); return } // ten minutes still: you've got off
            follow(fix, stopped: stopped)
            return
        }
        if stopped > 600, state != .off || matcher.hasCandidates { reset() }
        if speed > 3, t >= nextPoll, !busy {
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
                // Nothing near (in a car, say): back off to every 2, then 5 minutes.
                self.quietPolls = best < 0.3 ? self.quietPolls + 1 : 0
                let interval: TimeInterval = self.quietPolls < 4 ? 30 : self.quietPolls < 10 ? 120 : 300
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
            await MainActor.run {
                self.busy = false
                guard let found = result else {
                    self.nextPoll = .distantPast // try again on the next fix
                    return
                }
                self.trip = found
                self.guess = nil
                self.guessId = nil
                self.guessCache = [:]
                self.state = .found
                self.offRouteSince = nil
                self.lastRefresh = Date()
                self.lastTrack = .distantPast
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
        guard let trip, fix.time.timeIntervalSince(lastTrack) >= 5 else { return }
        lastTrack = fix.time
        let frame = LocalFrame(fix.coordinate)
        // Without a shape from the feed, stop to stop.
        let shape = trip.shape.count >= 2 ? trip.shape : trip.stopovers.compactMap { $0.stop.coordinate }
        let line = LocalLine(shape, frame: frame)
        let me = line.project(.zero)

        // Off its route for a minute and a half while moving: you've changed.
        let straight = shape.count <= trip.stopovers.count + 1
        if me.offset > (straight ? 800 : 300) && fix.speed > 3 {
            offRouteSince = offRouteSince ?? fix.time
            if fix.time.timeIntervalSince(offRouteSince!) > 90 {
                reset()
                return
            }
        } else {
            offRouteSince = nil
        }

        let alongs = trip.stopovers.map { s in s.stop.coordinate.map { line.project(frame.xy($0)).along } ?? 0 }
        nextIndex = alongs.indices.first { alongs[$0] > me.along + 40 }
        progress = line.length > 0 ? min(1, me.along / line.length) : nil

        // At the end of the line.
        if nextIndex == nil && stopped > 120 {
            reset()
            return
        }
        if Date().timeIntervalSince(lastRefresh) > 120 { refresh() }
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
                if let fresh, self.trip?.id == id { self.trip = fresh }
            }
        }
    }
}
