import AVFoundation
import Combine
import CoreLocation
import Foundation

// "Ahead": notable places coming up along your direction of travel.
//
// Two modes:
//   ground – Wikipedia articles with coordinates near a point a little ahead of you
//            (needs a data connection; looks up to about 8 km ahead).
//   flight – a built-in atlas of major geography (Atlas.json: mountain ranges, deserts,
//            lakes, seas, rivers, islands, big cities), so it works in airplane mode.
//            How far it looks depends on altitude: about 250 km at cruising height.
// Auto picks flight above about 380 km/h (faster than any train), or above 2,500 m
// while doing more than about 160 km/h.
//
// For each place it works out, relative to your GPS course (not the compass, which is
// useless in a car, train or plane):
//   along  – how far ahead the closest point of approach is,
//   offset – how far to the left or right of your line it lies.
// The most notable ones coming up are shown, and each is announced once.

enum TravelMode: String { case ground, flight }

enum ModeSetting: String, CaseIterable, Identifiable {
    case auto, ground, flight
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Automatic"
        case .ground: return "Ground (Wikipedia)"
        case .flight: return "Flight (offline atlas)"
        }
    }
}

/// Which way the landmark arrows are measured from.
enum ArrowMode: String, CaseIterable, Identifiable {
    /// The phone's compass, with a notch for the direction of travel.
    case compass
    /// Assume you face the way you're travelling (no compass).
    case forward
    /// Assume you face against the direction of travel (sitting backwards on a train).
    case backward
    var id: String { rawValue }
    var label: String {
        switch self {
        case .compass: return "Compass (automatic)"
        case .forward: return "Facing forward"
        case .backward: return "Facing backwards"
        }
    }
}

struct Landmark: Identifiable, Hashable {
    enum Source { case wikipedia, atlas }

    let id: Int             // Wikipedia page id, or a negative atlas index
    let title: String
    let summary: String?    // "Cathedral in Ely, England", "Mountain range"
    let latitude: Double    // for atlas areas and rivers: the nearest sampled point
    let longitude: Double
    let kind: String?       // Wikipedia coordinate type, or the atlas kind
    let importance: Double  // roughly 7 (minor) to 16 (world famous)
    let wikidata: String?
    let source: Source

    var url: URL? {
        switch source {
        case .wikipedia:
            return URL(string: "https://\(Wikipedia.language).wikipedia.org/?curid=\(id)")
        case .atlas:
            if let q = wikidata, !q.isEmpty {
                return URL(string: "https://www.wikidata.org/wiki/Special:GoToLinkedPage/enwiki/\(q)")
            }
            var c = URLComponents(string: "https://en.wikipedia.org/wiki/Special:Search")!
            c.queryItems = [URLQueryItem(name: "search", value: title)]
            return c.url
        }
    }
}

struct AheadItem: Identifiable, Equatable {
    enum Side { case ahead, left, right, below }

    let landmark: Landmark
    let distance: Double     // m, straight line from you now (ground distance in flight)
    let bearing: Double      // degrees from your direction of travel, −180...180, + = right
    let along: Double        // m ahead to the closest point of approach (negative: passed)
    let offset: Double       // m from your line at that point, + = right
    let eta: TimeInterval?   // until the closest point, at the current speed
    let below: Bool          // flight: you're over it, or nearly
    let score: Double
    /// Your direction of travel (degrees true) that `bearing` is measured from.
    var course: Double = 0

    /// Compass bearing to it from you, degrees true.
    var trueBearing: Double { (course + bearing + 360).truncatingRemainder(dividingBy: 360) }

    var id: Int { landmark.id }

    var side: Side {
        if below { return .below }
        if along > 0 && abs(offset) < 150 { return .ahead }
        return offset > 0 ? .right : .left
    }

    var sideWord: String {
        switch side {
        case .ahead: return "ahead"
        case .left: return "left"
        case .right: return "right"
        case .below: return "below"
        }
    }

    /// "1.2 km right · 40 s", or "below · now", for the app list and the Live Activity.
    func detail(unit: SpeedUnit) -> String {
        if below { return "below · now" }
        var parts = ["\(Self.distanceText(distance, unit: unit)) \(sideWord)"]
        if let t = Self.etaText(eta, along: along) { parts.append(t) }
        return parts.joined(separator: " · ")
    }

    static func distanceText(_ meters: Double, unit: SpeedUnit) -> String {
        let v = max(0.1, meters / unit.metersPerDistanceUnit)
        return String(format: v < 10 ? "%.1f %@" : "%.0f %@", v, unit.distanceLabel)
    }

    /// Rounded so the Live Activity isn't pushed a new string every second.
    static func etaText(_ eta: TimeInterval?, along: Double) -> String? {
        if along <= 0 { return "now" }
        guard let eta else { return nil }
        if eta < 15 { return "now" }
        if eta < 90 { return "\(Int((eta / 10).rounded()) * 10) s" }
        if eta < 3600 { return "\(Int((eta / 60).rounded())) min" }
        return nil
    }
}

// MARK: - Wikipedia (ground)

enum Wikipedia {
    /// Titles and the spoken phrases are English, so the English Wikipedia is used.
    static let language = "en"

    /// Wikimedia asks API clients to identify themselves:
    /// https://meta.wikimedia.org/wiki/User-Agent_policy
    /// Before release, add a contact (website or email) in the brackets.
    static let userAgent = "Lancetta/1.0 (iOS; landmarks ahead)"

    private struct Response: Decodable {
        struct Query: Decodable { let pages: [Page]? }
        struct Page: Decodable {
            let pageid: Int?
            let title: String
            let description: String?
            let length: Int?
            let coordinates: [Coordinate]?
        }
        struct Coordinate: Decodable {
            let lat: Double
            let lon: Double
            let type: String?
        }
        let query: Query?
    }

    /// Places whose coordinates make poor "look out of the window" markers: a region's
    /// coordinates are just its middle.
    private static let skippedKinds: Set<String> = ["country", "state", "adm1st", "adm2nd", "adm3rd"]

    /// Up to 50 articles with coordinates within `radius` metres (Wikipedia's maximum is
    /// 10 km). The position is rounded to about 1 km before it leaves the phone.
    static func nearby(latitude: Double, longitude: Double, radius: Int) async throws -> [Landmark] {
        let lat = (latitude * 100).rounded() / 100
        let lon = (longitude * 100).rounded() / 100
        var c = URLComponents(string: "https://\(language).wikipedia.org/w/api.php")!
        c.queryItems = [
            .init(name: "action", value: "query"),
            .init(name: "format", value: "json"),
            .init(name: "formatversion", value: "2"),
            .init(name: "generator", value: "geosearch"),
            .init(name: "ggscoord", value: "\(lat)|\(lon)"),
            .init(name: "ggsradius", value: String(min(10_000, radius))),
            .init(name: "ggslimit", value: "50"),
            .init(name: "prop", value: "coordinates|description|info"),
            .init(name: "coprop", value: "type"),
            .init(name: "coprimary", value: "primary"),
            .init(name: "colimit", value: "max"),
        ]
        var request = URLRequest(url: c.url!, timeoutInterval: 15)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let pages = try JSONDecoder().decode(Response.self, from: data).query?.pages ?? []
        return pages.compactMap { p in
            guard let id = p.pageid, let co = p.coordinates?.first,
                  !p.title.hasPrefix("List of"),
                  !skippedKinds.contains(co.type ?? "") else { return nil }
            var importance = log(Double(p.length ?? 0) + 1)
            if ["landmark", "mountain", "railwaystation", "river", "waterbody", "isle", "glacier"]
                .contains(co.type ?? "") { importance += 0.5 }
            return Landmark(id: id, title: p.title, summary: p.description,
                            latitude: co.lat, longitude: co.lon, kind: co.type,
                            importance: importance, wikidata: nil, source: .wikipedia)
        }
    }
}

// MARK: - Atlas (flight)

/// Major geography bundled with the app (built by scripts/build-atlas.py from Natural
/// Earth and GeoNames), so flight mode works without a connection.
final class Atlas {
    struct Feature {
        let id: Int
        let name: String
        let kind: String
        let subtitle: String
        let importance: Double
        let wikidata: String
        let points: [(lat: Double, lon: Double)]
        let minLat, maxLat, minLon, maxLon: Double

        /// Areas store their middle first, then points around the outline.
        var isArea: Bool { points.count >= 4 && kind != "river" }
    }

    private struct Raw: Decodable {
        let n: String, k: String, s: String, i: Double, w: String
        let p: [[Double]]
    }

    static let shared = Atlas()
    private(set) var features: [Feature] = []

    private init() {
        guard let url = Bundle.main.url(forResource: "Atlas", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([Raw].self, from: data) else { return }
        features = raw.enumerated().compactMap { (i, r) -> Feature? in
            let pts: [(lat: Double, lon: Double)] = r.p.compactMap { $0.count == 2 ? (lat: $0[0], lon: $0[1]) : nil }
            guard !pts.isEmpty else { return nil }
            return Feature(id: -(i + 1), name: r.n, kind: r.k, subtitle: r.s, importance: r.i,
                           wikidata: r.w, points: pts,
                           minLat: pts.map { $0.lat }.min()!, maxLat: pts.map { $0.lat }.max()!,
                           minLon: pts.map { $0.lon }.min()!, maxLon: pts.map { $0.lon }.max()!)
        }
    }

    /// Ray casting on the sampled outline: good enough to say "you're over the desert".
    static func contains(_ f: Feature, lat: Double, lon: Double) -> Bool {
        guard f.isArea else { return false }
        let ring = Array(f.points.dropFirst())
        var inside = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let a = ring[i], b = ring[j]
            if (a.lat > lat) != (b.lat > lat),
               lon < (b.lon - a.lon) * (lat - a.lat) / (b.lat - a.lat) + a.lon {
                inside.toggle()
            }
            j = i
        }
        return inside
    }
}

// MARK: - Tracker

/// Keeps the "Ahead" list up to date from the fixes SpeedTracker feeds it.
final class LandmarkTracker: ObservableObject {
    enum Status: Equatable { case idle, waitingForMovement, searching, ready, failed }

    @Published private(set) var items: [AheadItem] = []
    @Published private(set) var status = Status.idle
    @Published private(set) var mode = TravelMode.ground

    /// Show landmarks at all.
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "landmarks")
            if !enabled { clear() }
        }
    }

    /// Set from the compass: the phone faces against the direction of travel (sitting
    /// backwards on a train). Only used with `arrowMode == .compass`.
    var compassBackwards = false

    /// Where the arrows point from: the compass, or a fixed forward/backward assumption
    /// for when the compass is unreliable (steel carriages) or unwanted.
    @Published var arrowMode: ArrowMode {
        didSet { UserDefaults.standard.set(arrowMode.rawValue, forKey: "arrowMode") }
    }

    /// You face against the direction of travel, so spoken left and right swap.
    var facingBackwards: Bool {
        switch arrowMode {
        case .compass: return compassBackwards
        case .forward: return false
        case .backward: return true
        }
    }

    /// Speak each landmark once.
    @Published var speak: Bool {
        didSet {
            UserDefaults.standard.set(speak, forKey: "speakLandmarks")
            if !speak { announcer.stop() }
        }
    }

    /// Automatic, or pinned to ground or flight.
    @Published var modeSetting: ModeSetting {
        didSet {
            UserDefaults.standard.set(modeSetting.rawValue, forKey: "landmarkMode")
            items = []
            if let fix = lastFix { setMode(for: fix.speed, altitude: fix.altitude) }
            recompute()
        }
    }

    var next: AheadItem? { items.first }

    private var cache: [Int: Landmark] = [:]
    private var lastFetchCenter: CLLocation?
    private var lastFetchTime = Date.distantPast
    private var fetching = false
    private var retryAfter = Date.distantPast
    private var lastFix: (location: CLLocation, course: Double, speed: Double, altitude: Double?)?
    private var unit = SpeedUnit.mph
    private let announcer = Announcer()

    init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: "landmarks") as? Bool ?? true
        speak = d.object(forKey: "speakLandmarks") as? Bool ?? true
        modeSetting = ModeSetting(rawValue: d.string(forKey: "landmarkMode") ?? "") ?? .auto
        arrowMode = ArrowMode(rawValue: d.string(forKey: "arrowMode") ?? "") ?? .compass
    }

    /// Say something now (the stop reminder), with the same voice and ducking.
    func announce(_ text: String) {
        announcer.sayNow(text)
    }

    func clear() {
        items = []
        status = .idle
        lastFix = nil
        announcer.stop()
    }

    /// Called with every fix while Pro is on. `course` is nil when not moving.
    func update(location: CLLocation, course: Double?, speed: Double, unit: SpeedUnit) {
        guard enabled else { return }
        self.unit = unit
        // Below ~10 km/h the course wanders too much to say what's left or right.
        guard let course, speed >= 2.8 else {
            if items.isEmpty && status != .failed { status = .waitingForMovement }
            return
        }
        let altitude: Double? = location.verticalAccuracy > 0 && location.verticalAccuracy < 200
            ? location.altitude : nil
        lastFix = (location, course, speed, altitude)
        setMode(for: speed, altitude: altitude)
        if mode == .ground { fetchIfNeeded(location: location, course: course, speed: speed) }
        recompute()
    }

    private func setMode(for speed: Double, altitude: Double?) {
        let newMode: TravelMode
        switch modeSetting {
        case .ground: newMode = .ground
        case .flight: newMode = .flight
        case .auto:
            let alt = altitude ?? 0
            if mode == .flight {
                // Stay in flight until slowed to taxiing speed.
                newMode = speed < 25 ? .ground : .flight
            } else {
                newMode = speed > 105 || (alt > 2_500 && speed > 45) ? .flight : .ground
            }
        }
        if newMode != mode {
            mode = newMode
            items = []
        }
    }

    // MARK: Ground

    /// How far ahead to look on the ground: about 5 minutes of travel, 1.5 to 8 km.
    private static func lookahead(_ speed: Double) -> Double { min(8_000, max(1_500, speed * 300)) }

    private func fetchIfNeeded(location: CLLocation, course: Double, speed: Double) {
        let now = Date()
        guard !fetching, now >= retryAfter, now.timeIntervalSince(lastFetchTime) >= 30 else { return }
        // Centre the search ahead of you so the 10 km radius covers what's coming, not what's behind.
        let center = Self.project(location, bearing: course, distance: min(6_000, Self.lookahead(speed) * 0.6))
        if let last = lastFetchCenter, center.distance(from: last) < 3_000,
           now.timeIntervalSince(lastFetchTime) < 300 { return }

        fetching = true
        if items.isEmpty { status = .searching }
        lastFetchTime = now
        lastFetchCenter = center
        Task {
            do {
                let found = try await Wikipedia.nearby(latitude: center.coordinate.latitude,
                                                       longitude: center.coordinate.longitude,
                                                       radius: 10_000)
                await MainActor.run { self.merge(found) }
            } catch {
                await MainActor.run {
                    self.fetching = false
                    self.retryAfter = Date().addingTimeInterval(60)
                    self.lastFetchCenter = nil
                    if self.items.isEmpty { self.status = .failed }
                }
            }
        }
    }

    private func merge(_ found: [Landmark]) {
        fetching = false
        for l in found { cache[l.id] = l }
        if let here = lastFix?.location {
            cache = cache.filter {
                here.distance(from: CLLocation(latitude: $0.value.latitude, longitude: $0.value.longitude)) < 25_000
            }
        }
        recompute()
    }

    private func groundCandidates(_ fix: (location: CLLocation, course: Double, speed: Double, altitude: Double?),
                                  shown: Set<Int>) -> [AheadItem] {
        let range = Self.lookahead(fix.speed)
        let here = fix.location.coordinate
        return cache.values.compactMap { (l: Landmark) -> AheadItem? in
            let g = Self.geometry(from: here, to: (l.latitude, l.longitude), course: fix.course)
            // Mountains can be seen from much further off than a church can.
            let far = l.kind == "mountain"
            let maxOffset = far ? 12_000 : min(3_000, range * 0.6)
            guard g.along > -150, g.along < (far ? max(range, 10_000) : range),
                  abs(g.offset) < maxOffset else { return nil }
            var score = l.importance
            score -= abs(g.offset) / (far ? 6_000 : 1_000) * 0.8
            score -= max(g.along, 0) / range * 0.7
            if shown.contains(l.id) { score += 0.6 } // keep the list steady
            return AheadItem(landmark: l, distance: g.distance, bearing: g.bearing, along: g.along,
                             offset: g.offset, eta: g.along > 0 ? g.along / fix.speed : 0,
                             below: false, score: score, course: fix.course)
        }
    }

    // MARK: Flight

    /// How far you can usefully see from the window: 70% of the distance to the horizon,
    /// 40 to 250 km (about 250 km at 10,000 m).
    private static func flightRange(_ altitude: Double?) -> Double {
        let h = max(altitude ?? 10_000, 0)
        return min(250_000, max(40_000, 3_570 * sqrt(h) * 0.7))
    }

    private func flightCandidates(_ fix: (location: CLLocation, course: Double, speed: Double, altitude: Double?),
                                  shown: Set<Int>) -> [AheadItem] {
        let range = Self.flightRange(fix.altitude)
        let here = fix.location.coordinate
        let dLat = range / 111_195
        let dLon = range / (111_195 * max(0.1, cos(here.latitude * .pi / 180)))
        let belowRadius = max(8_000, fix.altitude ?? 8_000)
        var out: [AheadItem] = []

        for f in Atlas.shared.features {
            // Cheap box test first: there are thousands of features.
            guard f.maxLat >= here.latitude - dLat, f.minLat <= here.latitude + dLat,
                  f.maxLon >= here.longitude - dLon, f.minLon <= here.longitude + dLon else { continue }

            // Nearest sampled point: an area's outline or a river's course, not its middle.
            var best: (lat: Double, lon: Double) = f.points[0]
            var bestG = Self.geometry(from: here, to: best, course: fix.course)
            for p in f.points.dropFirst() {
                let g = Self.geometry(from: here, to: p, course: fix.course)
                if g.distance < bestG.distance { best = p; bestG = g }
            }
            let over = Atlas.contains(f, lat: here.latitude, lon: here.longitude)
            let below = over || bestG.distance < belowRadius

            // Big things can be seen further off: a city of 150,000 about half the range.
            let maxDistance = range * min(1, max(0.25, (f.importance - 7) / 7))
            guard below || bestG.distance <= maxDistance else { continue }
            // Nothing far behind you: the window view is mostly sideways and forward.
            guard below || (abs(bestG.bearing) <= 150 && bestG.along > -range * 0.3) else { continue }

            var score = f.importance - (below ? 0 : bestG.distance / range * 4)
            if abs(bestG.bearing) > 100 && !below { score -= 1 }
            if bestG.along < 0 && !below { score -= 0.5 * -bestG.along / (range * 0.3) }
            if shown.contains(f.id) { score += 0.6 }

            let l = Landmark(id: f.id, title: f.name, summary: f.subtitle, latitude: best.lat,
                             longitude: best.lon, kind: f.kind, importance: f.importance,
                             wikidata: f.wikidata, source: .atlas)
            out.append(AheadItem(landmark: l, distance: below ? 0 : bestG.distance, bearing: bestG.bearing,
                                 along: below ? 0 : bestG.along, offset: bestG.offset,
                                 eta: bestG.along > 0 && !below ? bestG.along / fix.speed : 0,
                                 below: below, score: score, course: fix.course))
        }
        return out
    }

    // MARK: Shared

    private func recompute() {
        guard let fix = lastFix else { return }
        let shown = Set(items.map(\.id))
        let candidates = mode == .flight ? flightCandidates(fix, shown: shown) : groundCandidates(fix, shown: shown)
        let top = candidates.sorted { $0.score > $1.score }.prefix(3).sorted { $0.along < $1.along }
        items = Array(top)
        if mode == .flight || !fetching || !items.isEmpty { status = .ready }
        if speak { announcer.consider(items, flight: mode == .flight, unit: unit, backwards: facingBackwards) }
    }

    private static func geometry(from here: CLLocationCoordinate2D, to p: (lat: Double, lon: Double), course: Double)
        -> (distance: Double, bearing: Double, along: Double, offset: Double) {
        // Flat-earth offsets: plenty accurate over a few kilometres, within a few percent at 250 km.
        let north = (p.lat - here.latitude) * 111_195
        var dLon = p.lon - here.longitude
        if dLon > 180 { dLon -= 360 }
        if dLon < -180 { dLon += 360 }
        let east = dLon * 111_195 * cos(here.latitude * .pi / 180)
        let distance = hypot(north, east)
        let rel = normalize(atan2(east, north) * 180 / .pi - course)
        return (distance, rel, distance * cos(rel * .pi / 180), distance * sin(rel * .pi / 180))
    }

    private static func normalize(_ degrees: Double) -> Double {
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    private static func project(_ from: CLLocation, bearing: Double, distance: Double) -> CLLocation {
        let r = 6_371_000.0
        let δ = distance / r, θ = bearing * .pi / 180
        let φ1 = from.coordinate.latitude * .pi / 180, λ1 = from.coordinate.longitude * .pi / 180
        let φ2 = asin(sin(φ1) * cos(δ) + cos(φ1) * sin(δ) * cos(θ))
        let λ2 = λ1 + atan2(sin(θ) * sin(δ) * cos(φ1), cos(δ) - sin(φ1) * sin(φ2))
        return CLLocation(latitude: φ2 * 180 / .pi, longitude: λ2 * 180 / .pi)
    }
}

// MARK: - Spoken alerts

/// Says each landmark once, ducking music or a podcast while it speaks. Works in the
/// background (UIBackgroundModes: audio). On the ground: about 45 s before the closest
/// point. In flight: up to 2 minutes before, with the distance, at most one a minute.
private final class Announcer: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var spoken = Set<Int>()
    private var lastSpoke = Date.distantPast

    override init() {
        super.init()
        synth.delegate = self
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
    }

    func sayNow(_ text: String) {
        synth.stopSpeaking(at: .immediate)
        lastSpoke = Date()
        say(text)
    }

    /// `backwards`: you face against the direction of travel, so left and right swap.
    func consider(_ items: [AheadItem], flight: Bool, unit: SpeedUnit, backwards: Bool = false) {
        guard !synth.isSpeaking, Date().timeIntervalSince(lastSpoke) >= (flight ? 60 : 8) else { return }
        for item in items where !spoken.contains(item.id) {
            let eta = item.eta ?? .infinity
            let ok: Bool
            if flight {
                ok = item.below || (item.along >= 0 && eta <= 120)
            } else {
                let soon = item.along <= 0 || eta <= 45
                let near = abs(item.offset) <= (item.landmark.kind == "mountain" ? 12_000 : 3_000)
                ok = soon && near
            }
            guard ok else { continue }
            spoken.insert(item.id)
            lastSpoke = Date()
            say(phrase(for: item, flight: flight, unit: unit, backwards: backwards))
            return // one at a time
        }
    }

    private func phrase(for item: AheadItem, flight: Bool, unit: SpeedUnit, backwards: Bool) -> String {
        let name = item.landmark.title
        var text: String
        switch item.side {
        case .below:
            text = "Below you: \(name)."
        case .ahead:
            text = backwards ? "Coming up behind you: \(name)." : "Ahead: \(name)."
        case .left, .right:
            let side = (item.side == .left) != backwards ? "left" : "right"
            if flight {
                let miles = unit == .mph
                let v = Int((item.distance / (miles ? 1_609.344 : 1_000)).rounded())
                text = "On your \(side), about \(v) \(miles ? "miles" : "kilometres") away: \(name)."
            } else {
                text = (item.along <= 0 ? "On your \(side) now: " : "Coming up on your \(side): ") + "\(name)."
            }
        }
        if let s = item.landmark.summary, s.count <= 60 { text += " \(s)." }
        return text
    }

    private func say(_ text: String) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt,
                                 options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
        let u = AVSpeechUtterance(string: text)
        // The phrases are English: use the phone's English accent if it has one (en-GB, en-AU…).
        let code = AVSpeechSynthesisVoice.currentLanguageCode()
        u.voice = AVSpeechSynthesisVoice(language: code.hasPrefix("en") ? code : "en-US")
        u.prefersAssistiveTechnologySettings = true
        synth.speak(u)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
