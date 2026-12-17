import Combine
import CoreLocation
import Foundation

// Trip recorder. Every Start → Stop is a *leg*: the GPS track plus *spans*, one per way of
// travelling (walking, then the S1 to Herrenberg, then walking), split automatically as
// the mode changes. Legs can be combined by hand into a *trip*; the time between them is a
// gap, drawn dashed. Everything stays on the phone (Application Support/Recordings).
//
// No SwiftUI here, so the logic runs in the Linux harness (scripts/transit-sim).

struct TrackPoint: Codable, Equatable {
    var t: Double      // seconds since 1970
    var lat: Double
    var lon: Double
    var v: Float       // speed, m/s
    /// Not from GPS: an estimate (Estimates.swift). Timetable points lie on the vehicle's
    /// route; motion points are placed along the line between the fixes either side.
    var e: EstimateSource? = nil

    var date: Date { Date(timeIntervalSince1970: t) }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

/// Every fix iOS delivered while recording: how many, how many had no speed, and how
/// accurate they were (counts for within 20, 50, 100 and 300 m, and worse).
struct FixQuality: Codable, Equatable {
    static let limits: [Double] = [20, 50, 100, 300]
    var fixes = 0
    var noSpeed = 0
    var accuracy = [0, 0, 0, 0, 0]

    /// Fixes worse than 50 m: "Weak fix" on screen, and not recorded.
    var weak: Int { accuracy[2...].reduce(0, +) }
    /// Share of fixes within 50 m, 0…1 (nil without fixes).
    var goodShare: Double? { fixes > 0 ? Double(fixes - weak) / Double(fixes) : nil }

    mutating func add(accuracy a: Double, hasSpeed: Bool) {
        guard a >= 0 else { return }
        fixes += 1
        if !hasSpeed { noSpeed += 1 }
        accuracy[Self.limits.firstIndex { a < $0 } ?? Self.limits.count] += 1
    }
}

/// One way of travelling within a leg. `travel` is a Travel raw value ("walking", "train"…).
struct ModeSpan: Codable, Equatable {
    var travel: String
    var label: String?   // "S1 → Herrenberg", "LH 1234 · MUC → FRA"
    var start: Double
    var end: Double
    /// Set by hand in the timeline: never second-guessed afterwards.
    var edited: Bool?

    var duration: Double { end - start }
}

/// A leg without its points (the list shows these; points load when opened).
struct LegSummary: Codable, Identifiable, Equatable {
    var id: UUID
    var start: Date
    var end: Date
    var distance: Double     // m
    var maxSpeed: Double     // m/s
    var spans: [ModeSpan]
    var tripId: UUID?
    var first: TrackPoint?
    var last: TrackPoint?
    /// 1: spans and top speed checked against the track (legs from build 15 and earlier
    /// are checked when first opened).
    var revision: Int?
    /// Time and distance covered by estimates rather than GPS (nil or 0: none).
    var estimatedSeconds: Double? = nil
    var estimatedDistance: Double? = nil
    /// Which estimates were used, timetable first.
    var estimateSources: [EstimateSource]? = nil
    /// What GPS delivered during the leg, every fix counted (weak ones aren't recorded).
    var fixQuality: FixQuality? = nil

    var duration: Double { end.timeIntervalSince(start) }
    var hasEstimates: Bool { (estimatedSeconds ?? 0) >= 1 }

    /// Ways of travelling in order, repeats collapsed: ["walking", "train", "walking"].
    var modes: [String] {
        spans.map(\.travel).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
    }

    /// The first vehicle or flight named, if any.
    var mainLabel: String? { spans.compactMap(\.label).first }
}

struct Trip: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var legIds: [UUID]
}

/// Between two legs of a trip.
struct TripGap: Equatable {
    var from: Date
    var to: Date
    var distance: Double? // straight line, m
    var duration: Double { to.timeIntervalSince(from) }
}

// MARK: - Store

final class TripStore: ObservableObject {
    @Published private(set) var legs: [LegSummary] = []   // newest first
    @Published private(set) var trips: [Trip] = []        // newest first

    let directory: URL
    private var pointsCache: [UUID: [TrackPoint]] = [:]

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Recordings", isDirectory: true)
        self.directory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        load()
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private func pointsURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).points.json") }
    var activeURL: URL { directory.appendingPathComponent("active.json") }

    private struct Index: Codable {
        var legs: [LegSummary]
        var trips: [Trip]
    }

    private func load() {
        if let data = try? Data(contentsOf: indexURL),
           let index = try? JSONDecoder().decode(Index.self, from: data) {
            legs = index.legs
            trips = index.trips
        }
        sort()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Index(legs: legs, trips: trips)) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func sort() {
        legs.sort { $0.start > $1.start }
        trips.sort { (start(of: $0) ?? .distantPast) > (start(of: $1) ?? .distantPast) }
    }

    // MARK: Legs

    func add(_ leg: LegSummary, points: [TrackPoint]) {
        if let data = try? JSONEncoder().encode(points) {
            try? data.write(to: pointsURL(leg.id), options: .atomic)
        }
        pointsCache[leg.id] = points
        legs.removeAll { $0.id == leg.id }
        legs.append(leg)
        sort()
        save()
    }

    func points(for id: UUID) -> [TrackPoint] {
        if let p = pointsCache[id] { return p }
        guard let data = try? Data(contentsOf: pointsURL(id)),
              let p = try? JSONDecoder().decode([TrackPoint].self, from: data) else { return [] }
        pointsCache[id] = p
        return p
    }

    func leg(_ id: UUID) -> LegSummary? { legs.first { $0.id == id } }

    /// Corrects how one span of a leg was travelled (from the timeline). The vehicle's name
    /// goes with the old mode; neighbours that now match are joined.
    func setTravel(leg id: UUID, span index: Int, to travel: String) {
        guard let li = legs.firstIndex(where: { $0.id == id }), legs[li].spans.indices.contains(index) else { return }
        var spans = legs[li].spans
        if spans[index].travel != travel {
            // A different mode is a different vehicle: "Bus 42" isn't the tram's name.
            spans[index].label = nil
            spans[index].travel = travel
        }
        spans[index].edited = true
        legs[li].spans = TripRecorder.join(spans)
        save()
    }

    /// Legs recorded before the checks existed: fold walking-pace "bus" and "cycling" spans
    /// back into the walk, and drop one-fix GPS speed spikes from the top speed. Once.
    func repairIfNeeded(_ id: UUID) {
        guard let li = legs.firstIndex(where: { $0.id == id }), (legs[li].revision ?? 0) < 1 else { return }
        let pts = points(for: id)
        guard pts.count >= 2 else { return }
        legs[li].spans = TripRecorder.join(TripRecorder.sanity(legs[li].spans, points: pts))
        legs[li].maxSpeed = min(legs[li].maxSpeed, TripRecorder.robustMax(pts))
        legs[li].revision = 1
        save()
    }

    /// Legs not in any trip.
    var looseLegs: [LegSummary] { legs.filter { $0.tripId == nil } }

    func deleteLeg(_ id: UUID) {
        legs.removeAll { $0.id == id }
        pointsCache[id] = nil
        try? FileManager.default.removeItem(at: pointsURL(id))
        for i in trips.indices { trips[i].legIds.removeAll { $0 == id } }
        trips.removeAll { $0.legIds.isEmpty }
        save()
    }

    // MARK: Trips

    func legs(of trip: Trip) -> [LegSummary] {
        trip.legIds.compactMap(leg).sorted { $0.start < $1.start }
    }

    func start(of trip: Trip) -> Date? { legs(of: trip).first?.start }

    /// Combines legs (and the legs of any trips among `ids`) into one trip, in time order.
    /// A leg belongs to one trip at most: trips it leaves that end up empty are removed.
    @discardableResult
    func combine(_ ids: Set<UUID>, name: String? = nil) -> Trip? {
        var legIds = Set<UUID>()
        for id in ids {
            if let t = trips.first(where: { $0.id == id }) { legIds.formUnion(t.legIds) }
            if leg(id) != nil { legIds.insert(id) }
        }
        guard !legIds.isEmpty else { return nil }
        let ordered = legIds.compactMap(leg).sorted { $0.start < $1.start }
        let tripName = name.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            ?? Self.defaultName(for: ordered)
        let trip = Trip(id: UUID(), name: tripName, legIds: ordered.map(\.id))
        for i in trips.indices { trips[i].legIds.removeAll { legIds.contains($0) } }
        trips.removeAll { $0.legIds.isEmpty }
        trips.append(trip)
        for i in legs.indices where legIds.contains(legs[i].id) { legs[i].tripId = trip.id }
        sort()
        save()
        return trip
    }

    /// Takes a leg back out of its trip (the trip goes if it was the last one).
    func remove(_ legId: UUID, fromTrip tripId: UUID) {
        guard let ti = trips.firstIndex(where: { $0.id == tripId }) else { return }
        trips[ti].legIds.removeAll { $0 == legId }
        if trips[ti].legIds.isEmpty { trips.remove(at: ti) }
        if let li = legs.firstIndex(where: { $0.id == legId }) { legs[li].tripId = nil }
        save()
    }

    /// Splits a trip back into loose legs (keeps the recordings).
    func ungroup(_ tripId: UUID) {
        trips.removeAll { $0.id == tripId }
        for i in legs.indices where legs[i].tripId == tripId { legs[i].tripId = nil }
        save()
    }

    func rename(_ tripId: UUID, to name: String) {
        guard let i = trips.firstIndex(where: { $0.id == tripId }),
              !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        trips[i].name = name
        save()
    }

    /// The gaps between consecutive legs.
    func gaps(in legs: [LegSummary]) -> [TripGap] {
        guard legs.count > 1 else { return [] }
        return zip(legs, legs.dropFirst()).map { a, b in
            var d: Double?
            if let p = a.last, let q = b.first {
                d = CLLocation(latitude: p.lat, longitude: p.lon).distance(from: CLLocation(latitude: q.lat, longitude: q.lon))
            }
            return TripGap(from: a.end, to: b.start, distance: d)
        }
    }

    static func defaultName(for legs: [LegSummary]) -> String {
        guard let first = legs.first else { return "Trip" }
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM"
        let labels = legs.compactMap(\.mainLabel)
        return labels.isEmpty ? "Trip on \(f.string(from: first.start))" : "\(f.string(from: first.start)): \(labels.joined(separator: ", "))"
    }
}

// MARK: - Recorder

/// Builds the current leg from fixes. SpeedTracker calls begin on Start, add on every fix,
/// end on Stop. The leg in progress is written to disk every minute, so a crash or a
/// force-quit keeps it (recovered on the next launch).
final class TripRecorder {
    let store: TripStore
    /// Shortest leg worth keeping.
    var minDuration: Double = 60
    var minDistance: Double = 100

    private(set) var isRecording = false
    private(set) var points: [TrackPoint] = []
    private(set) var spans: [ModeSpan] = []
    private var id = UUID()
    private var start = Date()
    private var distance = 0.0
    private var maxSpeed = 0.0
    private var prevSpeed: (t: Double, v: Double)?
    private var lastFlush = Date.distantPast
    // Estimates.
    private var estSeconds = 0.0
    private var estDistance = 0.0
    private var estSources: [EstimateSource] = []
    private var fixQuality = FixQuality()
    private var lastEstimate: Double?
    /// Motion estimates have no position: held here (with the distance covered so far)
    /// until the next point with one places them.
    private var pending: [(point: TrackPoint, distance: Double)] = []
    private var pendingDistance = 0.0
    /// The next real fix follows estimates: the jump from the last point isn't distance
    /// travelled (the estimates already counted it).
    private var afterEstimate = false

    private struct Active: Codable {
        var id: UUID
        var start: Date
        var points: [TrackPoint]
        var spans: [ModeSpan]
        var distance: Double
        var maxSpeed: Double
        var estSeconds: Double?
        var estDistance: Double?
        var estSources: [EstimateSource]?
        var fixQuality: FixQuality?
    }

    init(store: TripStore) {
        self.store = store
        recover()
    }

    func begin(at t: Date = Date()) {
        if isRecording { end(at: t) }
        isRecording = true
        id = UUID()
        start = t
        points = []
        spans = []
        distance = 0
        maxSpeed = 0
        prevSpeed = nil
        lastFlush = t
        estSeconds = 0
        estDistance = 0
        estSources = []
        fixQuality = FixQuality()
        lastEstimate = nil
        pending = []
        pendingDistance = 0
        afterEstimate = false
    }

    /// One fix. `travel` is the Travel raw value now; `label` the vehicle or flight, if known.
    func add(_ c: CLLocation, speed: Double, travel: String, label: String?) {
        guard isRecording else { return }
        fixQuality.add(accuracy: c.horizontalAccuracy, hasSpeed: c.speed >= 0)
        guard c.horizontalAccuracy >= 0, c.horizontalAccuracy < 50 else { return }
        let t = c.timestamp.timeIntervalSince1970
        let p = TrackPoint(t: t, lat: c.coordinate.latitude, lon: c.coordinate.longitude, v: Float(speed))
        lastEstimate = nil
        extendSpans(t: t, travel: travel, label: label)

        // Top speed needs two fixes in a row: one-fix GPS spikes (78 m/s on a walk) don't count.
        if let p = prevSpeed, t - p.t <= 5 { maxSpeed = max(maxSpeed, min(speed, p.v)) }
        prevSpeed = (t, speed)
        if !pending.isEmpty { place(pendingTo: p) }
        // Thin the track: a point every 2 s when moving 5 m, at least every 15 s.
        if let q = points.last {
            let moved = CLLocation(latitude: q.lat, longitude: q.lon).distance(from: c)
            guard (t - q.t >= 2 && moved >= 5) || t - q.t >= 15 else { return }
            if (speed > 0.5 || moved > 20) && !afterEstimate { distance += moved }
        }
        afterEstimate = false
        points.append(p)
        if c.timestamp.timeIntervalSince(lastFlush) >= 60 { flush(); lastFlush = c.timestamp }
    }

    /// A second of estimated speed while GPS has none. `coordinate`: where the timetable puts
    /// the vehicle on its route; nil for a motion estimate.
    func addEstimate(at date: Date, coordinate: CLLocationCoordinate2D?, speed: Double, source: EstimateSource,
                     travel: String, label: String?) {
        guard isRecording else { return }
        let t = date.timeIntervalSince1970
        guard points.last.map({ t > $0.t }) ?? true else { return }
        var step = 0.0
        if let last = lastEstimate {
            let dt = min(5, t - last)
            estSeconds += dt
            step = speed * dt
            estDistance += step
            distance += step
            pendingDistance += step
        }
        lastEstimate = t
        if !estSources.contains(source) { estSources.append(source); estSources.sort { $0 == .timetable && $1 != .timetable } }
        extendSpans(t: t, travel: travel, label: label)
        afterEstimate = true
        // A point every 5 s.
        let lastT = max(points.last?.t ?? -.infinity, pending.last?.point.t ?? -.infinity)
        guard t - lastT >= 5 else { return }
        if let c = coordinate {
            let p = TrackPoint(t: t, lat: c.latitude, lon: c.longitude, v: Float(speed), e: source)
            if !pending.isEmpty { place(pendingTo: p) }
            points.append(p)
        } else {
            pending.append((TrackPoint(t: t, lat: 0, lon: 0, v: Float(speed), e: source), pendingDistance))
        }
    }

    /// Puts held motion points on the straight line from the last point to `next`, spaced by
    /// the distance the estimate covered (no further than `next`).
    private func place(pendingTo next: TrackPoint?) {
        defer { pending = []; pendingDistance = 0 }
        guard let a = points.last else { return }
        var bearing: (dLat: Double, dLon: Double)?
        let total: Double
        if let b = next {
            total = max(pendingDistance, 1)
            bearing = (b.lat - a.lat, b.lon - a.lon)
        } else {
            // No point after (the leg ended in the tunnel): carry on the way you were going.
            guard points.count >= 2 else {
                points += pending.map { var p = $0.point; p.lat = a.lat; p.lon = a.lon; return p }
                return
            }
            let q = points[points.count - 2]
            let d = max(1, CLLocation(latitude: q.lat, longitude: q.lon).distance(from: CLLocation(latitude: a.lat, longitude: a.lon)))
            total = 1
            bearing = ((a.lat - q.lat) / d, (a.lon - q.lon) / d) // per metre
        }
        for item in pending {
            var p = item.point
            let f = next == nil ? item.distance : min(1, item.distance / total)
            p.lat = a.lat + (bearing?.dLat ?? 0) * f
            p.lon = a.lon + (bearing?.dLon ?? 0) * f
            points.append(p)
        }
    }

    private func extendSpans(t: Double, travel: String, label: String?) {
        // Spans: a new one when the way of travelling (or the vehicle) changes. Standing
        // still ("idle") belongs to whatever you were doing.
        if let last = spans.last {
            let n = spans.count - 1
            if travel == "idle" || (travel == last.travel && (label == nil || label == last.label)) {
                spans[n].end = t
            } else if travel == last.travel && last.label == nil {
                // The vehicle was named partway through: the whole span is that vehicle.
                spans[n].label = label
                spans[n].end = t
            } else {
                spans[n].end = t
                spans.append(ModeSpan(travel: travel, label: label, start: t, end: t))
            }
        } else {
            spans.append(ModeSpan(travel: travel, label: label, start: t, end: t))
        }
    }

    /// Stop: keep the leg if it's long enough; returns it.
    @discardableResult
    func end(at t: Date = Date()) -> LegSummary? {
        guard isRecording else { return nil }
        isRecording = false
        try? FileManager.default.removeItem(at: store.activeURL)
        if !pending.isEmpty { place(pendingTo: nil) }
        return finish(active(), end: points.last?.date ?? t)
    }

    private func finish(_ a: Active, end: Date) -> LegSummary? {
        guard a.points.count >= 2,
              end.timeIntervalSince(a.start) >= minDuration || a.distance >= minDistance else { return nil }
        let estimated = (a.estSeconds ?? 0) >= 1
        let leg = LegSummary(id: a.id, start: a.points.first?.date ?? a.start, end: end,
                             distance: a.distance, maxSpeed: a.maxSpeed,
                             spans: Self.join(Self.sanity(Self.tidy(a.spans), points: a.points)), tripId: nil,
                             first: a.points.first, last: a.points.last, revision: 1,
                             estimatedSeconds: estimated ? a.estSeconds : nil,
                             estimatedDistance: estimated ? a.estDistance : nil,
                             estimateSources: estimated ? a.estSources : nil,
                             fixQuality: (a.fixQuality?.fixes ?? 0) > 0 ? a.fixQuality : nil)
        store.add(leg, points: a.points)
        return leg
    }

    private func active() -> Active {
        Active(id: id, start: start, points: points, spans: spans, distance: distance, maxSpeed: maxSpeed,
               estSeconds: estSeconds, estDistance: estDistance, estSources: estSources, fixQuality: fixQuality)
    }

    private func flush() {
        let a = active()
        if let data = try? JSONEncoder().encode(a) { try? data.write(to: store.activeURL, options: .atomic) }
    }

    /// A leg left behind by a crash or force-quit becomes a normal leg.
    private func recover() {
        guard let data = try? Data(contentsOf: store.activeURL),
              let a = try? JSONDecoder().decode(Active.self, from: data) else { return }
        try? FileManager.default.removeItem(at: store.activeURL)
        _ = finish(a, end: a.points.last?.date ?? a.start)
    }

    /// Smooths flicker: standing still and spans under 45 s are folded into a neighbour (the
    /// one before, or the one after for the first), then neighbours that match are joined.
    static func tidy(_ input: [ModeSpan]) -> [ModeSpan] {
        var s = input
        // Standing still joins what came before it (or after, at the start of a leg).
        if s.contains(where: { $0.travel != "idle" }) {
            var i = 0
            while i < s.count {
                guard s[i].travel == "idle" else { i += 1; continue }
                if i > 0 { s[i - 1].end = s[i].end } else { s[1].start = s[0].start }
                s.remove(at: i)
            }
        }
        var changed = true
        while changed && s.count > 1 {
            changed = false
            if let i = s.indices.filter({ s[$0].duration < 45 }).min(by: { s[$0].duration < s[$1].duration }) {
                if i > 0 {
                    s[i - 1].end = s[i].end
                } else {
                    s[1].start = s[0].start
                }
                s.remove(at: i)
                changed = true
            }
        }
        return join(s)
    }

    /// Joins neighbours travelled the same way (and on the same vehicle, if named).
    static func join(_ s: [ModeSpan]) -> [ModeSpan] {
        var out: [ModeSpan] = []
        for span in s {
            if var last = out.last, last.travel == span.travel, last.label == span.label || span.label == nil || last.label == nil {
                last.end = span.end
                last.label = last.label ?? span.label
                if span.edited == true { last.edited = true }
                out[out.count - 1] = last
            } else {
                out.append(span)
            }
        }
        return out
    }

    /// Checks spans against the track. A span next to a walk that says bike, car or an
    /// unconfirmed bus/train, but whose speed stayed at walking pace (80% of fixes under
    /// 2.5 m/s, 9 km/h), was a walk: the motion chip calls a swinging bag "cycling", and a
    /// bus passing the stop you're walking by can look like yours. Named vehicles and spans
    /// set by hand stay as they are.
    static func sanity(_ spans: [ModeSpan], points: [TrackPoint]) -> [ModeSpan] {
        var s = spans
        for i in s.indices {
            let span = s[i]
            guard span.edited != true, span.label == nil, span.travel != "walking", span.travel != "flight",
                  span.travel != "idle" else { continue }
            let nextToWalk = (i > 0 && s[i - 1].travel == "walking") || (i + 1 < s.count && s[i + 1].travel == "walking")
            guard nextToWalk else { continue }
            let v = points.filter { $0.t >= span.start && $0.t <= span.end }.map { Double($0.v) }.sorted()
            guard v.count >= 3 else { continue }
            let p80 = v[min(v.count - 1, Int(Double(v.count) * 0.8))]
            if p80 < 2.5 { s[i].travel = "walking" }
        }
        return s
    }

    /// Top speed from a saved track, where two points in a row (20 s apart at most) must
    /// agree: the lower of each pair.
    static func robustMax(_ p: [TrackPoint]) -> Double {
        guard p.count >= 2 else { return Double(p.first?.v ?? 0) }
        var m = 0.0
        // Estimated points never set the top speed.
        for (a, b) in zip(p, p.dropFirst()) where b.t - a.t <= 20 && a.e == nil && b.e == nil { m = max(m, Double(min(a.v, b.v))) }
        return m
    }
}

// MARK: - Export

/// A leg or trip as one JSON file ("lancetta.trip", version 1): a summary, time in each
/// mode, the gaps between legs, and per leg its mode segments and every recorded point
/// tagged with its mode. Times are ISO 8601 in UTC (plus the phone's time zone, to show
/// them locally); distances in metres, speeds in m/s, coordinates WGS 84.
struct TripExport: Codable {
    struct ModeTime: Codable { var mode: String; var seconds: Double }
    struct Segment: Codable {
        var mode: String
        var vehicle: String?
        var start: Date
        var end: Date
        var corrected: Bool
    }
    struct Point: Codable {
        var t: Date
        var lat: Double
        var lon: Double
        var speed_mps: Double
        var mode: String
        /// "timetable" or "motion" when the point is an estimate, not GPS; absent for GPS.
        var estimated: String? = nil
    }
    struct Gap: Codable {
        var from: Date
        var to: Date
        var seconds: Double
        var straight_line_m: Double?
    }
    struct Leg: Codable {
        var id: UUID
        var start: Date
        var end: Date
        var distance_m: Double
        var max_speed_mps: Double
        var segments: [Segment]
        var points: [Point]
        /// Time and distance from estimates (absent when GPS covered it all), and which.
        var estimated_s: Double? = nil
        var estimated_m: Double? = nil
        var estimate_sources: [String]? = nil
        /// Every fix iOS delivered (weak ones aren't in `points`): absent for older legs.
        var gps: GPSQuality? = nil
    }

    struct GPSQuality: Codable {
        var fixes: Int
        var without_speed: Int
        /// Fix counts by accuracy: "<20m", "<50m", "<100m", "<300m", ">=300m".
        var accuracy: [String: Int]
    }

    var format = "lancetta.trip"
    var version = 1
    var exported: Date
    var app: String
    var time_zone: String
    var kind: String            // "trip" (combined legs) or "leg"
    var name: String
    var start: Date
    var end: Date
    var distance_m: Double
    var recorded_s: Double      // sum of the legs
    var door_to_door_s: Double  // first start to last end, gaps included
    var max_speed_mps: Double
    var modes: [ModeTime]       // most time first
    var gaps: [Gap]
    var legs: [Leg]
    /// Sum of the legs' estimated time and distance; absent when there were none.
    var estimated_s: Double? = nil
    var estimated_m: Double? = nil

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension TripStore {
    /// The export of these legs (in time order); `name` for a trip, else a leg's date.
    func export(legIds: [UUID], name: String?, app: String, timeZone: TimeZone = .current, now: Date = Date()) -> TripExport? {
        let legs = legIds.compactMap(leg).sorted { $0.start < $1.start }
        guard let first = legs.first, let last = legs.last else { return nil }
        func r(_ x: Double, _ places: Double) -> Double { (x * places).rounded() / places }
        var secs: [String: Double] = [:]
        let outLegs: [TripExport.Leg] = legs.map { leg in
            for s in leg.spans { secs[s.travel, default: 0] += s.duration }
            let spans = leg.spans
            let pts = points(for: leg.id).map { p -> TripExport.Point in
                let mode = (spans.last { $0.start <= p.t } ?? spans.first)?.travel ?? "unknown"
                return .init(t: p.date, lat: r(p.lat, 1e6), lon: r(p.lon, 1e6), speed_mps: r(Double(p.v), 100), mode: mode,
                             estimated: p.e?.rawValue)
            }
            return .init(id: leg.id, start: leg.start, end: leg.end, distance_m: r(leg.distance, 10),
                         max_speed_mps: r(leg.maxSpeed, 100),
                         segments: spans.map { .init(mode: $0.travel, vehicle: $0.label,
                                                     start: Date(timeIntervalSince1970: $0.start),
                                                     end: Date(timeIntervalSince1970: $0.end),
                                                     corrected: $0.edited == true) },
                         points: pts,
                         estimated_s: leg.hasEstimates ? r(leg.estimatedSeconds ?? 0, 1) : nil,
                         estimated_m: leg.hasEstimates ? r(leg.estimatedDistance ?? 0, 10) : nil,
                         estimate_sources: leg.hasEstimates ? leg.estimateSources?.map(\.rawValue) : nil,
                         gps: leg.fixQuality.map { q in
                             let names = FixQuality.limits.map { "<\(Int($0))m" } + [">=\(Int(FixQuality.limits.last!))m"]
                             return .init(fixes: q.fixes, without_speed: q.noSpeed,
                                          accuracy: Dictionary(uniqueKeysWithValues: zip(names, q.accuracy)))
                         })
        }
        let gaps = self.gaps(in: legs).map {
            TripExport.Gap(from: $0.from, to: $0.to, seconds: r($0.duration, 1), straight_line_m: $0.distance.map { r($0, 1) })
        }
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM yyyy"
        f.timeZone = timeZone
        let estS = legs.filter(\.hasEstimates).map { $0.estimatedSeconds ?? 0 }.reduce(0, +)
        let estM = legs.filter(\.hasEstimates).map { $0.estimatedDistance ?? 0 }.reduce(0, +)
        return TripExport(exported: now, app: app, time_zone: timeZone.identifier,
                          kind: legs.count > 1 || name != nil ? "trip" : "leg",
                          name: name ?? f.string(from: first.start),
                          start: first.start, end: last.end,
                          distance_m: r(legs.map(\.distance).reduce(0, +), 10),
                          recorded_s: r(legs.map(\.duration).reduce(0, +), 1),
                          door_to_door_s: r(last.end.timeIntervalSince(first.start), 1),
                          max_speed_mps: r(legs.map(\.maxSpeed).max() ?? 0, 100),
                          modes: secs.sorted { $0.value > $1.value }.map { .init(mode: $0.key, seconds: r($0.value, 1)) },
                          gaps: gaps, legs: outLegs,
                          estimated_s: estS >= 1 ? r(estS, 1) : nil,
                          estimated_m: estS >= 1 ? r(estM, 10) : nil)
    }

    /// Writes the export to a temporary file named after the trip, for sharing.
    func exportFile(legIds: [UUID], name: String?, app: String) -> URL? {
        guard let x = export(legIds: legIds, name: name, app: app),
              let data = try? TripExport.encoder().encode(x) else { return nil }
        let df = DateFormatter()
        df.dateFormat = name == nil ? "yyyy-MM-dd HH.mm" : "yyyy-MM-dd"
        let safe = (name ?? "").components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        let base = "Lancetta \(df.string(from: x.start))" + (safe.isEmpty ? "" : " \(safe)")
        // tmp/Lancetta/json/, emptied first so only the latest export is kept (ShareFiles in
        // TripVideo.swift owns tmp/Lancetta and clears it at launch).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Lancetta/json", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        let file = dir.appendingPathComponent(base + ".json")
        guard (try? data.write(to: file, options: .atomic)) != nil else { return nil }
        return file
    }
}

// MARK: - Animation timeline

/// The trip as the video plays it: every point on one clock that runs through the legs and
/// skips the gaps (as the in-app replay does), with distance so far, so any moment of the
/// video maps to a place, a speed, a mode and a time of day.
struct TripTimeline {
    struct Sample {
        var vt: Double            // seconds on the replay clock
        var date: Date
        var lat: Double
        var lon: Double
        var speed: Double         // m/s
        var mode: String
        var label: String?
        var distance: Double      // m so far, gaps not counted
        var leg: Int
        var estimate: EstimateSource? = nil
    }

    /// What's on screen at one moment.
    struct Moment {
        var index: Int            // last sample at or before
        var lat: Double
        var lon: Double
        var speed: Double
        var mode: String
        var label: String?
        var date: Date
        var distance: Double
        var leg: Int
        var estimate: EstimateSource? = nil
    }

    let samples: [Sample]
    var duration: Double { samples.last?.vt ?? 0 }

    init(legs: [LegSummary], points: (UUID) -> [TrackPoint]) {
        var out: [Sample] = []
        var offset = 0.0
        var dist = 0.0
        for (li, leg) in legs.sorted(by: { $0.start < $1.start }).enumerated() {
            let pts = points(leg.id)
            guard let first = pts.first else { continue }
            if let last = out.last { offset = last.vt + 1 }
            var prev: TrackPoint?
            for p in pts {
                if let q = prev {
                    dist += Self.metres(q.lat, q.lon, p.lat, p.lon)
                }
                prev = p
                let span = leg.spans.last { $0.start <= p.t } ?? leg.spans.first
                out.append(Sample(vt: offset + (p.t - first.t), date: p.date, lat: p.lat, lon: p.lon,
                                  speed: Double(p.v), mode: span?.travel ?? "driving", label: span?.label,
                                  distance: dist, leg: li, estimate: p.e))
            }
        }
        samples = out
    }

    /// The moment at `vt` on the replay clock, interpolated between points within a leg.
    func moment(at vt: Double) -> Moment? {
        guard let first = samples.first else { return nil }
        guard vt > first.vt else { return Self.moment(0, first) }
        // Binary search: the last sample at or before vt.
        var lo = 0, hi = samples.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if samples[mid].vt <= vt { lo = mid } else { hi = mid - 1 }
        }
        let a = samples[lo]
        guard lo + 1 < samples.count, samples[lo + 1].leg == a.leg else { return Self.moment(lo, a) }
        let b = samples[lo + 1]
        let u = b.vt > a.vt ? (vt - a.vt) / (b.vt - a.vt) : 0
        return Moment(index: lo, lat: a.lat + (b.lat - a.lat) * u, lon: a.lon + (b.lon - a.lon) * u,
                      speed: a.speed + (b.speed - a.speed) * u, mode: a.mode, label: a.label,
                      date: a.date.addingTimeInterval((b.vt - a.vt) * u),
                      distance: a.distance + (b.distance - a.distance) * u, leg: a.leg,
                      estimate: a.estimate ?? b.estimate)
    }

    private static func moment(_ i: Int, _ s: Sample) -> Moment {
        Moment(index: i, lat: s.lat, lon: s.lon, speed: s.speed, mode: s.mode, label: s.label,
               date: s.date, distance: s.distance, leg: s.leg, estimate: s.estimate)
    }

    /// Replay clock for video time: the trip squeezed into `seconds`, but slower through
    /// stretches with things happening (mode changes), so a 2 h walk with a 6 min train
    /// doesn't pass the train in a blink: each mode segment gets at least `minShare`.
    func clock(videoSeconds seconds: Double, minShare: Double = 0.08) -> (Double) -> Double {
        // Mode runs on the replay clock.
        var runs: [(from: Double, to: Double)] = []
        for (i, s) in samples.enumerated() {
            if i == 0 || s.mode != samples[i - 1].mode || s.leg != samples[i - 1].leg {
                runs.append((s.vt, s.vt))
            } else {
                runs[runs.count - 1].to = s.vt
            }
        }
        let total = max(1, duration)
        // Each run's share of the video: its share of the trip, at least minShare, renormalised.
        var shares = runs.map { max(($0.to - $0.from) / total, minShare) }
        let sum = shares.reduce(0, +)
        shares = shares.map { $0 / sum }
        var starts: [Double] = []
        var acc = 0.0
        for s in shares { starts.append(acc); acc += s }
        return { t in
            let f = max(0, min(1, t / seconds))
            guard let i = starts.lastIndex(where: { $0 <= f }), !runs.isEmpty else { return 0 }
            let u = shares[i] > 0 ? (f - starts[i]) / shares[i] : 0
            let r = runs[i]
            // Between runs (a gap) the clock jumps: that's the skip.
            return r.from + (r.to - r.from) * min(1, u)
        }
    }

    static func metres(_ la1: Double, _ lo1: Double, _ la2: Double, _ lo2: Double) -> Double {
        let r = 6_371_000.0, p1 = la1 * .pi / 180, p2 = la2 * .pi / 180
        let dp = p2 - p1, dl = (lo2 - lo1) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(min(1, h.squareRoot()))
    }
}
