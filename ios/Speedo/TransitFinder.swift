import CoreLocation
import Foundation

// "Looks like RE 1 → Magdeburg Hbf": works out which train, tram or bus you're on in Germany.
//
// Trains don't broadcast their position the way aircraft do, so this matches on the
// timetable instead, using live Deutsche Bahn data (all of Germany: ICE/IC, regional,
// S-Bahn, U-Bahn, tram, bus) through db.transport.rest:
//
//   1. You stop near a station (within ~500 m, for at least 8 s), then pull away.
//   2. The departures from that station around the moment you left are fetched, with
//      live delays; those within 2 minutes of your departure are candidates.
//   3. Each candidate's route must head the way you're going (its next stop lies ahead
//      on your course), and road and tram services drop out once you exceed 100 km/h.
//   4. At your next stop, the candidate whose next stop is that station is confirmed.
//      From then on, each stop is checked against the route; a stop that isn't on it,
//      or 5 minutes stopped, ends the trip.
//
// Only the rounded position (about 1 km) is sent to find stations; the nearest one is
// picked on the phone. The data source sits behind `DBRest`, so it can move to a
// self-hosted db-rest or the official DB API before release.

struct TransitStop: Equatable {
    let id: String
    let name: String
    let latitude: Double?
    let longitude: Double?

    var location: CLLocation? {
        guard let latitude, let longitude else { return nil }
        return CLLocation(latitude: latitude, longitude: longitude)
    }

    func matches(_ other: TransitStop) -> Bool {
        if id == other.id || name == other.name { return true }
        if let a = location, let b = other.location { return a.distance(from: b) < 600 }
        return false
    }
}

struct Stopover: Equatable {
    let stop: TransitStop
    let arrival: Date?            // live (planned + delay) where known
    let departure: Date?
    let delay: Int?               // seconds, arrival's or else departure's
    let platform: String?
    let cancelled: Bool

    var time: Date? { arrival ?? departure }
}

struct TransitTrip: Equatable {
    let id: String
    let line: String              // "RE 1", "S 7", "Bus 100"
    let product: String           // nationalExpress, national, regionalExpress, regional, suburban, subway, tram, bus, ferry
    let direction: String         // "Magdeburg Hbf"
    let stopovers: [Stopover]

    var symbol: String {
        switch product {
        case "suburban": return "lightrail.fill"
        case "subway": return "tram.fill.tunnel"
        case "tram": return "tram.fill"
        case "bus": return "bus.fill"
        case "ferry": return "ferry.fill"
        default: return "train.side.front.car"
        }
    }

    /// Trams, buses and ferries can't do 100 km/h; trains and S-Bahn can.
    var isRoadOrTram: Bool { ["bus", "tram", "ferry", "taxi"].contains(product) }

    func index(of stop: TransitStop) -> Int? { stopovers.firstIndex { $0.stop.matches(stop) } }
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

// MARK: - db.transport.rest

/// Deutsche Bahn data via https://v6.db.transport.rest (open source: derhuerst/db-rest).
/// Fine for development and personal testing; before release, point `base` at a
/// self-hosted db-rest so a community server isn't carrying every user.
enum DBRest {
    static var base = URL(string: "https://v6.db.transport.rest")!

    private static func json(_ path: String, _ query: [URLQueryItem]) async throws -> Any {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        // appendingPathComponent would escape the trip id's characters twice; build the path by hand.
        c.percentEncodedPath = base.path + path
        c.queryItems = query
        var r = URLRequest(url: c.url!, timeoutInterval: 15)
        r.setValue(Wikipedia.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// Stations and stops near a position rounded to 0.01° (about 1 km); the caller
    /// picks the nearest to the real position.
    static func stops(near lat: Double, _ lon: Double) async throws -> [TransitStop] {
        let la = (lat * 100).rounded() / 100, lo = (lon * 100).rounded() / 100
        let res = try await json("/locations/nearby", [
            .init(name: "latitude", value: "\(la)"), .init(name: "longitude", value: "\(lo)"),
            .init(name: "results", value: "40"), .init(name: "distance", value: "2000"),
            .init(name: "stops", value: "true"), .init(name: "poi", value: "false"),
            .init(name: "linesOfStops", value: "false"),
        ])
        return (res as? [[String: Any]] ?? []).compactMap(stop)
    }

    struct Departure {
        let tripId: String
        let when: Date?
        let line: String
        let product: String
        let cancelled: Bool
    }

    static func departures(stopId: String, when: Date, minutes: Int) async throws -> [Departure] {
        let res = try await json("/stops/\(encode(stopId))/departures", [
            .init(name: "when", value: iso.string(from: when)),
            .init(name: "duration", value: "\(minutes)"),
            .init(name: "results", value: "60"),
            .init(name: "remarks", value: "false"),
        ])
        // v6 wraps the list ({"departures": [...]}); older versions return it bare.
        let list = (res as? [String: Any])?["departures"] as? [[String: Any]] ?? res as? [[String: Any]] ?? []
        return list.compactMap { d in
            guard let tripId = d["tripId"] as? String else { return nil }
            let line = d["line"] as? [String: Any]
            return Departure(tripId: tripId,
                             when: date(d["when"]) ?? date(d["plannedWhen"]),
                             line: (line?["name"] as? String) ?? "",
                             product: (line?["product"] as? String) ?? "",
                             cancelled: d["cancelled"] as? Bool ?? false)
        }
    }

    static func trip(id: String) async throws -> TransitTrip? {
        let res = try await json("/trips/\(encode(id))", [
            .init(name: "stopovers", value: "true"),
            .init(name: "remarks", value: "false"),
            .init(name: "polyline", value: "false"),
        ])
        guard let t = (res as? [String: Any])?["trip"] as? [String: Any] ?? res as? [String: Any] else { return nil }
        let line = t["line"] as? [String: Any]
        let stopovers: [Stopover] = (t["stopovers"] as? [[String: Any]] ?? []).compactMap { s in
            guard let st = (s["stop"] as? [String: Any]).flatMap(stop) else { return nil }
            return Stopover(stop: st,
                            arrival: date(s["arrival"]) ?? date(s["plannedArrival"]),
                            departure: date(s["departure"]) ?? date(s["plannedDeparture"]),
                            delay: (s["arrivalDelay"] as? Int) ?? (s["departureDelay"] as? Int),
                            platform: (s["arrivalPlatform"] as? String) ?? (s["departurePlatform"] as? String),
                            cancelled: s["cancelled"] as? Bool ?? false)
        }
        let destination = (t["destination"] as? [String: Any])?["name"] as? String
        return TransitTrip(id: (t["id"] as? String) ?? id,
                           line: (line?["name"] as? String) ?? "",
                           product: (line?["product"] as? String) ?? "",
                           direction: (t["direction"] as? String) ?? destination ?? stopovers.last?.stop.name ?? "",
                           stopovers: stopovers)
    }

    private static func stop(_ d: [String: Any]) -> TransitStop? {
        guard let id = d["id"] as? String, let name = d["name"] as? String else { return nil }
        let loc = d["location"] as? [String: Any]
        return TransitStop(id: id, name: name,
                           latitude: (loc?["latitude"] as? NSNumber)?.doubleValue,
                           longitude: (loc?["longitude"] as? NSNumber)?.doubleValue)
    }

    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return iso.date(from: s) ?? isoFractional.date(from: s)
    }
}

// MARK: - Finder

final class TransitFinder: ObservableObject {
    enum State: Equatable {
        case off        // not on an identified service
        case checking   // candidates from the last station; confirming at the next stop
        case found
    }

    @Published private(set) var state = State.off
    @Published private(set) var trip: TransitTrip?
    /// Index into trip.stopovers of the next stop.
    @Published private(set) var nextIndex: Int?
    /// While checking: the best guess, for "Probably RE 1…".
    @Published private(set) var guess: TransitTrip?

    var next: Stopover? {
        guard let trip, let i = nextIndex, trip.stopovers.indices.contains(i) else { return nil }
        return trip.stopovers[i]
    }

    private struct Candidate {
        var trip: TransitTrip
        var index: Int          // stopover index of the station you left
    }

    private var candidates: [Candidate] = []
    private var stoppedSince: Date?
    private var stopStation: TransitStop?
    private var stationLookupDone = false
    private var lastIndex: Int?
    private var lastRefresh = Date.distantPast
    private var rejected = Set<String>()
    private var busy = false
    private var stopCache: [String: [TransitStop]] = [:]

    /// db.transport.rest has Deutsche Bahn's data: Germany and a little beyond its borders.
    static func covers(_ l: CLLocation) -> Bool {
        let c = l.coordinate
        return (47.0...55.3).contains(c.latitude) && (5.5...15.5).contains(c.longitude)
    }

    func reset() {
        state = .off
        trip = nil
        guess = nil
        nextIndex = nil
        lastIndex = nil
        candidates = []
        stoppedSince = nil
        stopStation = nil
        stationLookupDone = false
    }

    /// "Not my train": forget it and don't pick it again.
    func reject() {
        if let id = trip?.id ?? guess?.id { rejected.insert(id) }
        trip = nil
        guess = nil
        nextIndex = nil
        candidates = []
        state = .off
    }

    /// Called with every good fix on the ground while Pro is on.
    func update(location: CLLocation, speed: Double, course: Double?) {
        guard Self.covers(location) else {
            if state != .off { reset() }
            return
        }
        let now = location.timestamp

        if speed < 1 {
            if stoppedSince == nil {
                stoppedSince = now
                stopStation = nil
                stationLookupDone = false
            }
            let stopped = now.timeIntervalSince(stoppedSince!)
            if !stationLookupDone && stopped >= 8 {
                stationLookupDone = true
                lookUpStation(near: location)
            }
            // Five minutes standing still: you've got off (or it's terminated).
            if state != .off && stopped > 300 { reset() }
        } else if speed > 4 {
            if let since = stoppedSince {
                stoppedSince = nil
                if let station = stopStation, now.timeIntervalSince(since) >= 8 {
                    departed(from: station, at: now.addingTimeInterval(-4), course: course)
                }
            }
            // Over 100 km/h: not a bus or a tram.
            if speed > 28 {
                candidates.removeAll { $0.trip.isRoadOrTram }
                if state == .checking { settleCandidates() }
            }
            if state == .found, Date().timeIntervalSince(lastRefresh) > 120 { refresh() }
        }
    }

    // MARK: Stops

    private func lookUpStation(near location: CLLocation) {
        let key = "\((location.coordinate.latitude * 100).rounded()),\((location.coordinate.longitude * 100).rounded())"
        if let cached = stopCache[key] {
            pick(from: cached, near: location)
            return
        }
        Task {
            guard let stops = try? await DBRest.stops(near: location.coordinate.latitude, location.coordinate.longitude)
            else { return }
            await MainActor.run {
                self.stopCache[key] = stops
                self.pick(from: stops, near: location)
            }
        }
    }

    private func pick(from stops: [TransitStop], near location: CLLocation) {
        let nearest = stops
            .compactMap { s in s.location.map { (stop: s, d: $0.distance(from: location)) } }
            .min { $0.d < $1.d }
        // Big stations' coordinates can be a few hundred metres from the platforms.
        guard let n = nearest, n.d < 500, stoppedSince != nil else { return }
        stopStation = n.stop
        arrived(at: n.stop)
    }

    private func arrived(at station: TransitStop) {
        switch state {
        case .found:
            guard let trip else { return }
            let from = (lastIndex ?? -1) + 1
            if let j = trip.stopovers.indices.dropFirst(max(0, from)).first(where: { trip.stopovers[$0].stop.matches(station) }) {
                lastIndex = j
                nextIndex = j + 1 < trip.stopovers.count ? j + 1 : nil
                refresh()
            } else {
                reset() // a stop that isn't on this route: you've changed
            }
        case .checking:
            // Keep the candidates whose next (not cancelled) stop is this station.
            candidates = candidates.compactMap { c in
                let rest = c.trip.stopovers.indices.dropFirst(c.index + 1).filter { !c.trip.stopovers[$0].cancelled }
                guard let j = rest.first, c.trip.stopovers[j].stop.matches(station) else { return nil }
                return Candidate(trip: c.trip, index: j)
            }
            if candidates.count == 1 {
                confirm(candidates[0])
            } else if candidates.isEmpty {
                state = .off
                guess = nil
            }
        case .off:
            break
        }
    }

    private func departed(from station: TransitStop, at time: Date, course: Double?) {
        guard state == .off, !busy else { return }
        busy = true
        let rejected = self.rejected
        Task {
            defer { Task { @MainActor in self.busy = false } }
            guard let deps = try? await DBRest.departures(stopId: station.id,
                                                          when: time.addingTimeInterval(-300), minutes: 10)
            else { return }
            let near = deps
                .filter { !$0.cancelled && !rejected.contains($0.tripId) }
                .filter { d in d.when.map { abs($0.timeIntervalSince(time)) <= 120 } ?? false }
                .sorted { abs($0.when!.timeIntervalSince(time)) < abs($1.when!.timeIntervalSince(time)) }
                .prefix(4)
            var found: [Candidate] = []
            for d in near {
                guard let trip = try? await DBRest.trip(id: d.tripId), let i = trip.index(of: station),
                      i + 1 < trip.stopovers.count else { continue }
                // Its next stop should be ahead of you: within 75° of your course.
                if let course, let from = station.location, let to = trip.stopovers[i + 1].stop.location {
                    let bearing = Self.bearing(from: from, to: to)
                    var diff = abs(bearing - course).truncatingRemainder(dividingBy: 360)
                    if diff > 180 { diff = 360 - diff }
                    if diff > 75 { continue }
                }
                found.append(Candidate(trip: trip, index: i))
            }
            await MainActor.run {
                guard self.state == .off, !found.isEmpty else { return }
                self.candidates = found
                self.lastIndex = nil
                self.state = .checking
                self.settleCandidates()
            }
        }
    }

    private func settleCandidates() {
        guess = candidates.first?.trip
        if candidates.isEmpty {
            state = .off
        }
    }

    private func confirm(_ c: Candidate) {
        trip = c.trip
        guess = nil
        lastIndex = c.index
        nextIndex = c.index + 1 < c.trip.stopovers.count ? c.index + 1 : nil
        candidates = []
        state = .found
        refresh()
    }

    /// Fresh delays and platforms.
    private func refresh() {
        guard let id = trip?.id, !busy else { return }
        lastRefresh = Date()
        busy = true
        Task {
            let fresh = try? await DBRest.trip(id: id)
            await MainActor.run {
                self.busy = false
                if let fresh, self.trip?.id == id, fresh.stopovers.count == self.trip?.stopovers.count {
                    self.trip = fresh
                }
            }
        }
    }

    private static func bearing(from a: CLLocation, to b: CLLocation) -> Double {
        let φ1 = a.coordinate.latitude * .pi / 180, φ2 = b.coordinate.latitude * .pi / 180
        let Δλ = (b.coordinate.longitude - a.coordinate.longitude) * .pi / 180
        let y = sin(Δλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(Δλ)
        let θ = atan2(y, x) * 180 / .pi
        return θ < 0 ? θ + 360 : θ
    }
}
