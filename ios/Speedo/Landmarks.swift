import AVFoundation
import CoreLocation
import Foundation

// "Ahead": notable places coming up along your direction of travel, from Wikipedia.
//
// Every so often the app asks Wikipedia for articles with coordinates near a point a
// little ahead of you, then for each one works out, relative to your GPS course (not the
// compass, which is useless in a car or train):
//   along  – how far ahead the closest point of approach is,
//   offset – how far to the left or right of your line it lies.
// The two or three most notable ones coming up are shown, and each is announced once,
// shortly before you pass it.

struct Landmark: Identifiable, Hashable {
    let id: Int             // Wikipedia page id
    let title: String
    let summary: String?    // Wikipedia's short description, e.g. "Cathedral in Ely, England"
    let latitude: Double
    let longitude: Double
    let kind: String?       // Wikipedia coordinate type: landmark, mountain, city, railwaystation…
    let size: Int           // article length in bytes: a rough measure of how notable it is

    var url: URL? { URL(string: "https://\(Wikipedia.language).wikipedia.org/?curid=\(id)") }
}

struct AheadItem: Identifiable, Equatable {
    enum Side { case ahead, left, right }

    let landmark: Landmark
    let distance: Double     // m, straight line from you now
    let bearing: Double      // degrees from your direction of travel, −180...180, + = right
    let along: Double        // m ahead to the closest point of approach (negative: just passed)
    let offset: Double       // m from your line at that point, + = right
    let eta: TimeInterval?   // until the closest point, at the current speed
    let score: Double

    var id: Int { landmark.id }

    var side: Side {
        if along > 0 && abs(offset) < 150 { return .ahead }
        return offset > 0 ? .right : .left
    }

    var sideWord: String {
        switch side {
        case .ahead: return "ahead"
        case .left: return "left"
        case .right: return "right"
        }
    }

    /// "1.2 km right · 40 s", for the app list and the Live Activity.
    func detail(unit: SpeedUnit) -> String {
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

// MARK: - Wikipedia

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
            return Landmark(id: id, title: p.title, summary: p.description,
                            latitude: co.lat, longitude: co.lon, kind: co.type, size: p.length ?? 0)
        }
    }
}

// MARK: - Tracker

/// Keeps the "Ahead" list up to date from the fixes SpeedTracker feeds it.
final class LandmarkTracker: ObservableObject {
    enum Status: Equatable { case idle, waitingForMovement, searching, ready, failed }

    @Published private(set) var items: [AheadItem] = []
    @Published private(set) var status = Status.idle

    /// Show landmarks at all (needs a network connection).
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "landmarks")
            if !enabled { clear() }
        }
    }

    /// Speak each landmark once, shortly before passing it.
    @Published var speak: Bool {
        didSet {
            UserDefaults.standard.set(speak, forKey: "speakLandmarks")
            if !speak { announcer.stop() }
        }
    }

    var next: AheadItem? { items.first }

    private var cache: [Int: Landmark] = [:]
    private var lastFetchCenter: CLLocation?
    private var lastFetchTime = Date.distantPast
    private var fetching = false
    private var retryAfter = Date.distantPast
    private var lastFix: (location: CLLocation, course: Double, speed: Double)?
    private let announcer = Announcer()

    init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: "landmarks") as? Bool ?? true
        speak = d.object(forKey: "speakLandmarks") as? Bool ?? true
    }

    func clear() {
        items = []
        status = .idle
        lastFix = nil
        announcer.stop()
    }

    /// Called with every fix while Pro is on. `course` is nil when not moving.
    func update(location: CLLocation, course: Double?, speed: Double) {
        guard enabled else { return }
        // Below ~10 km/h the course wanders too much to say what's left or right.
        guard let course, speed >= 2.8 else {
            if items.isEmpty && status != .failed { status = .waitingForMovement }
            return
        }
        lastFix = (location, course, speed)
        fetchIfNeeded(location: location, course: course, speed: speed)
        recompute()
    }

    /// How far ahead to look: about 5 minutes of travel, between 1.5 and 8 km.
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

    private func recompute() {
        guard let fix = lastFix else { return }
        let range = Self.lookahead(fix.speed)
        let shown = Set(items.map(\.id))
        let lat0 = fix.location.coordinate.latitude, lon0 = fix.location.coordinate.longitude
        let metresPerDegree = 111_195.0
        let cosLat = cos(lat0 * .pi / 180)

        var candidates: [AheadItem] = []
        for l in cache.values {
            // Flat-earth offsets are plenty accurate over a few kilometres.
            let north = (l.latitude - lat0) * metresPerDegree
            let east = (l.longitude - lon0) * metresPerDegree * cosLat
            let distance = hypot(north, east)
            let bearingTo = atan2(east, north) * 180 / .pi
            let rel = Self.normalize(bearingTo - fix.course)
            let along = distance * cos(rel * .pi / 180)
            let offset = distance * sin(rel * .pi / 180)

            // Mountains can be seen from much further off than a church can.
            let far = l.kind == "mountain"
            let maxOffset = far ? 12_000 : min(3_000, range * 0.6)
            guard along > -150, along < (far ? max(range, 10_000) : range), abs(offset) < maxOffset else { continue }

            var score = log(Double(l.size) + 1)
            if ["landmark", "mountain", "railwaystation", "river", "waterbody", "isle", "glacier"].contains(l.kind ?? "") {
                score += 0.5
            }
            score -= abs(offset) / (far ? 6_000 : 1_000) * 0.8
            score -= max(along, 0) / range * 0.7
            if shown.contains(l.id) { score += 0.6 } // keep the list steady
            let eta = along > 0 ? along / fix.speed : 0
            candidates.append(AheadItem(landmark: l, distance: distance, bearing: rel, along: along,
                                        offset: offset, eta: eta, score: score))
        }

        let top = candidates.sorted { $0.score > $1.score }.prefix(3).sorted { $0.along < $1.along }
        items = Array(top)
        if !fetching || !items.isEmpty { status = .ready }
        if speak { announcer.consider(items) }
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

/// Says each landmark once, about 45 seconds before the closest point, ducking music
/// or a podcast while it speaks. Works in the background (UIBackgroundModes: audio).
private final class Announcer: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var spoken = Set<Int>()

    override init() {
        super.init()
        synth.delegate = self
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
    }

    func consider(_ items: [AheadItem]) {
        guard !synth.isSpeaking else { return }
        for item in items where !spoken.contains(item.id) {
            let soon = item.along <= 0 || (item.eta ?? .infinity) <= 45
            let near = abs(item.offset) <= (item.landmark.kind == "mountain" ? 12_000 : 3_000)
            guard soon, near else { continue }
            spoken.insert(item.id)
            say(phrase(for: item))
            return // one at a time; the next waits for the following fix
        }
    }

    private func phrase(for item: AheadItem) -> String {
        let place: String
        switch item.side {
        case .ahead: place = "Ahead"
        case .left: place = item.along <= 0 ? "On your left now" : "Coming up on your left"
        case .right: place = item.along <= 0 ? "On your right now" : "Coming up on your right"
        }
        var text = "\(place): \(item.landmark.title)."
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
