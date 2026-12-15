import Combine
import CoreLocation
import Foundation

// "Looks like you're on AA 1234": works out which aircraft you're on from public ADS-B data.
//
// Every airliner broadcasts its position, altitude, speed and track (ADS-B). Volunteer
// receivers pool those broadcasts; adsb.lol serves them free under the ODbL. In the air,
// with a connection (the plane's Wi-Fi), the app asks for aircraft within about 55 km of
// a position rounded to about 11 km, then compares each one with the phone's own GPS fix
// on the phone: position (moved forward to the fix's time), GPS altitude, ground speed and
// track. At cruise, airliners are kept about 9 km apart sideways or 300 m vertically,
// so the aircraft you're on stands out. It must win twice in a row before it's shown.
//
// Then, all free: airline and flight number from the callsign (bundled OpenFlights table),
// aircraft type and registration from the feed, origin and destination from adsb.lol's
// route database (crowd-sourced, sometimes wrong), a photo from Planespotters.net, and
// progress and arrival time from the bundled airports and your own speed.

struct Airport: Equatable {
    let icao: String
    let iata: String
    let name: String
    let city: String
    let latitude: Double
    let longitude: Double
    let timeZone: TimeZone?

    var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
}

struct FlightInfo: Equatable {
    struct Photo: Equatable {
        let thumbnail: URL
        let link: URL
        let photographer: String
    }

    let hex: String              // ICAO 24-bit address, e.g. "a1b2c3"
    let callsign: String         // "AAL1234"
    let airline: String?         // "American Airlines"
    let flightNumber: String     // "AA 1234", or the callsign when it isn't an airline's
    let registration: String?    // "N412AN"
    let aircraft: String?        // "Airbus A321neo"
    var origin: Airport?
    var destination: Airport?
    var routeChecked = false     // adsb.lol marked the route plausible for this position
    var photo: Photo?

    var route: String? {
        guard let o = origin, let d = destination else { return nil }
        return "\(o.iata) → \(d.iata)"
    }

    var adsbURL: URL? { URL(string: "https://adsb.lol/?icao=\(hex)") }
}

struct FlightProgress: Equatable {
    let fraction: Double         // 0...1 of the great-circle distance origin → destination
    let remaining: Double        // m to the destination
    let arrival: Date?           // at the current ground speed; nil when slow

    /// "1 h 12 min"
    var remainingTimeText: String? {
        guard let arrival else { return nil }
        let mins = max(0, Int((arrival.timeIntervalSinceNow / 60).rounded()))
        return mins >= 60 ? "\(mins / 60) h \(mins % 60) min" : "\(mins) min"
    }

    /// "14:35" in the destination's time zone.
    func arrivalText(in zone: TimeZone?) -> String? {
        guard let arrival else { return nil }
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        if let zone { f.timeZone = zone }
        return f.string(from: arrival)
    }
}

// MARK: - Bundled tables

enum FlightTables {
    /// ICAO airline code → (IATA code, name). From OpenFlights (ODbL).
    static let airlines: [String: (iata: String, name: String)] = {
        guard let rows = load("Airlines") else { return [:] }
        var out: [String: (iata: String, name: String)] = [:]
        for (icao, v) in rows {
            guard let a = v as? [Any], a.count >= 2,
                  let iata = a[0] as? String, let name = a[1] as? String else { continue }
            out[icao] = (iata, name)
        }
        return out
    }()

    /// ICAO airport code → airport. From the airportsdata package (MIT).
    static let airports: [String: Airport] = {
        guard let rows = load("Airports") else { return [:] }
        var out: [String: Airport] = [:]
        for (icao, v) in rows {
            guard let a = v as? [Any], a.count >= 6,
                  let iata = a[0] as? String, let name = a[1] as? String, let city = a[2] as? String,
                  let lat = (a[3] as? NSNumber)?.doubleValue, let lon = (a[4] as? NSNumber)?.doubleValue
            else { continue }
            out[icao] = Airport(icao: icao, iata: iata, name: name, city: city, latitude: lat,
                                longitude: lon, timeZone: (a[5] as? String).flatMap(TimeZone.init(identifier:)))
        }
        return out
    }()

    private static func load(_ name: String) -> [String: Any]? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Common ICAO type designators, for feeds that don't send a description.
    static let types: [String: String] = [
        "A19N": "Airbus A319neo", "A20N": "Airbus A320neo", "A21N": "Airbus A321neo",
        "A318": "Airbus A318", "A319": "Airbus A319", "A320": "Airbus A320", "A321": "Airbus A321",
        "A332": "Airbus A330-200", "A333": "Airbus A330-300", "A338": "Airbus A330-800neo",
        "A339": "Airbus A330-900neo", "A343": "Airbus A340-300", "A346": "Airbus A340-600",
        "A359": "Airbus A350-900", "A35K": "Airbus A350-1000", "A388": "Airbus A380",
        "BCS1": "Airbus A220-100", "BCS3": "Airbus A220-300",
        "B712": "Boeing 717", "B733": "Boeing 737-300", "B737": "Boeing 737-700",
        "B738": "Boeing 737-800", "B739": "Boeing 737-900", "B37M": "Boeing 737 MAX 7",
        "B38M": "Boeing 737 MAX 8", "B39M": "Boeing 737 MAX 9", "B3XM": "Boeing 737 MAX 10",
        "B744": "Boeing 747-400", "B748": "Boeing 747-8", "B752": "Boeing 757-200",
        "B753": "Boeing 757-300", "B762": "Boeing 767-200", "B763": "Boeing 767-300",
        "B764": "Boeing 767-400", "B772": "Boeing 777-200", "B77L": "Boeing 777-200LR",
        "B773": "Boeing 777-300", "B77W": "Boeing 777-300ER", "B778": "Boeing 777-8",
        "B779": "Boeing 777-9", "B788": "Boeing 787-8", "B789": "Boeing 787-9",
        "B78X": "Boeing 787-10", "E170": "Embraer E170", "E175": "Embraer E175",
        "E75L": "Embraer E175", "E75S": "Embraer E175", "E190": "Embraer E190",
        "E195": "Embraer E195", "E290": "Embraer E190-E2", "E295": "Embraer E195-E2",
        "CRJ2": "Bombardier CRJ200", "CRJ7": "Bombardier CRJ700", "CRJ9": "Bombardier CRJ900",
        "CRJX": "Bombardier CRJ1000", "DH8D": "De Havilland Dash 8-400", "AT72": "ATR 72",
        "AT76": "ATR 72-600", "AT75": "ATR 72-500", "AT45": "ATR 42-500", "AT46": "ATR 42-600",
        "MD11": "McDonnell Douglas MD-11", "C919": "COMAC C919",
    ]
}

// MARK: - Network

private enum ADSB {
    static let userAgent = Wikipedia.userAgent

    struct PointResponse: Decodable {
        let ac: [Aircraft]?
        let now: Double?     // ms since 1970
    }

    struct Aircraft: Decodable {
        let hex: String
        let flight: String?
        let r: String?
        let t: String?
        let desc: String?
        let lat: Double?
        let lon: Double?
        let gs: Double?          // knots
        let track: Double?       // degrees
        let alt_geom: Double?    // feet, GNSS (WGS84) altitude
        let alt_baro: Double?    // feet; "ground" decodes to nil
        let seen_pos: Double?    // seconds since the position was received

        enum CodingKeys: String, CodingKey {
            case hex, flight, r, t, desc, lat, lon, gs, track, alt_geom, alt_baro, seen_pos
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            hex = try c.decode(String.self, forKey: .hex)
            flight = try? c.decodeIfPresent(String.self, forKey: .flight)
            r = try? c.decodeIfPresent(String.self, forKey: .r)
            t = try? c.decodeIfPresent(String.self, forKey: .t)
            desc = try? c.decodeIfPresent(String.self, forKey: .desc)
            lat = try? c.decodeIfPresent(Double.self, forKey: .lat)
            lon = try? c.decodeIfPresent(Double.self, forKey: .lon)
            gs = try? c.decodeIfPresent(Double.self, forKey: .gs)
            track = try? c.decodeIfPresent(Double.self, forKey: .track)
            alt_geom = try? c.decodeIfPresent(Double.self, forKey: .alt_geom)
            alt_baro = try? c.decodeIfPresent(Double.self, forKey: .alt_baro) // "ground" → nil
            seen_pos = try? c.decodeIfPresent(Double.self, forKey: .seen_pos)
        }
    }

    struct Route: Decodable {
        let airport_codes: String?   // "KDFW-KLAX" (or more legs)
        let plausible: Bool?

        enum CodingKeys: String, CodingKey { case airport_codes, plausible }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            airport_codes = try? c.decodeIfPresent(String.self, forKey: .airport_codes)
            if let b = try? c.decodeIfPresent(Bool.self, forKey: .plausible) {
                plausible = b
            } else if let i = try? c.decodeIfPresent(Int.self, forKey: .plausible) {
                plausible = i != 0
            } else {
                plausible = nil
            }
        }
    }

    struct Photos: Decodable {
        struct Photo: Decodable {
            struct Image: Decodable { let src: String }
            let thumbnail_large: Image?
            let thumbnail: Image?
            let link: String
            let photographer: String
        }
        let photos: [Photo]?
    }

    static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return r
    }

    static func get<T: Decodable>(_ type: T.Type, _ request: URLRequest) async throws -> T {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Aircraft within `radiusNM` nautical miles of a point (rounded to 0.1° before it's sent).
    static func nearby(lat: Double, lon: Double, radiusNM: Int) async throws -> PointResponse {
        let la = (lat * 10).rounded() / 10, lo = (lon * 10).rounded() / 10
        let url = URL(string: "https://api.adsb.lol/v2/point/\(la)/\(lo)/\(radiusNM)")!
        return try await get(PointResponse.self, request(url))
    }

    static func route(callsign: String, lat: Double, lon: Double) async throws -> Route? {
        var r = request(URL(string: "https://api.adsb.lol/api/0/routeset")!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let plane: [String: Any] = ["callsign": callsign,
                                    "lat": (lat * 10).rounded() / 10, "lng": (lon * 10).rounded() / 10]
        r.httpBody = try JSONSerialization.data(withJSONObject: ["planes": [plane]])
        return try await get([Route].self, r).first
    }

    static func photo(hex: String) async -> FlightInfo.Photo? {
        guard let url = URL(string: "https://api.planespotters.net/pub/photos/hex/\(hex)"),
              let res = try? await get(Photos.self, request(url)),
              let p = res.photos?.first,
              let src = (p.thumbnail_large ?? p.thumbnail)?.src,
              let thumb = URL(string: src), let link = URL(string: p.link) else { return nil }
        return FlightInfo.Photo(thumbnail: thumb, link: link, photographer: p.photographer)
    }
}

// MARK: - Finder

final class FlightFinder: ObservableObject {
    enum State: Equatable {
        case off         // not flying
        case searching   // flying, looking
        case offline     // flying, no connection
        case notFound    // flying, online, no clear match
        case found
    }

    @Published private(set) var state = State.off
    @Published private(set) var flight: FlightInfo?
    @Published private(set) var progress: FlightProgress?

    private var airborne = false
    private var candidate: String?
    private var hits = 0
    private var misses = 0
    private var rejected = Set<String>()
    private var lastPoll = Date.distantPast
    private var polling = false

    func reset() {
        airborne = false
        state = .off
        flight = nil
        progress = nil
        candidate = nil
        hits = 0
        misses = 0
        rejected = []
        lastPoll = .distantPast
    }

    /// "Not my flight": forget it and don't pick that aircraft again this trip.
    func reject() {
        if let hex = flight?.hex { rejected.insert(hex) }
        flight = nil
        progress = nil
        candidate = nil
        hits = 0
        state = .searching
        lastPoll = .distantPast
    }

    /// Called with every good fix while Pro is on. `forceFlight`: landmarks pinned to flight mode.
    func update(location: CLLocation, speed: Double, course: Double?, forceFlight: Bool) {
        let altitude = location.verticalAccuracy > 0 ? location.ellipsoidalAltitude : nil
        // Same rule as landmarks' automatic flight mode, with its own memory.
        if airborne {
            if speed < 25 && !forceFlight { reset(); return }
        } else {
            guard forceFlight || speed > 105 || ((altitude ?? 0) > 2_500 && speed > 45) else { return }
            airborne = true
            state = .searching
        }

        if let f = flight { progress = Self.progress(of: f, from: location, speed: speed) }

        // Match only while clearly flying: on the ground, parked aircraft all look alike.
        let interval: TimeInterval = state == .found ? 300 : 45
        guard speed > 50, !polling, Date().timeIntervalSince(lastPoll) >= interval else { return }
        poll(location: location, speed: speed, course: course, altitude: altitude)
    }

    private func poll(location: CLLocation, speed: Double, course: Double?, altitude: Double?) {
        polling = true
        lastPoll = Date()
        Task {
            do {
                let res = try await ADSB.nearby(lat: location.coordinate.latitude,
                                                lon: location.coordinate.longitude, radiusNM: 30)
                let match = Self.bestMatch(res, location: location, speed: speed, course: course,
                                           altitude: altitude, rejected: rejected)
                await MainActor.run { self.handle(match, location: location, speed: speed) }
            } catch {
                await MainActor.run {
                    self.polling = false
                    if self.state != .found { self.state = .offline }
                }
            }
        }
    }

    private func handle(_ match: ADSB.Aircraft?, location: CLLocation, speed: Double) {
        polling = false
        guard let ac = match else {
            if state == .found {
                misses += 1
                if misses >= 3 { flight = nil; progress = nil; state = .notFound; candidate = nil; hits = 0 }
            } else {
                state = .notFound
            }
            return
        }
        if state == .found, ac.hex == flight?.hex { misses = 0; return }

        if ac.hex == candidate { hits += 1 } else { candidate = ac.hex; hits = 1 }
        guard hits >= 2 else {
            if state != .found { state = .searching }
            lastPoll = Date().addingTimeInterval(-30) // confirm sooner: next poll in ~15 s
            return
        }
        found(ac, location: location, speed: speed)
    }

    private func found(_ ac: ADSB.Aircraft, location: CLLocation, speed: Double) {
        let callsign = (ac.flight ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        var airline: String?
        var number = callsign.isEmpty ? (ac.r ?? ac.hex.uppercased()) : callsign
        if callsign.range(of: #"^[A-Z]{3}\d[0-9A-Z]*$"#, options: .regularExpression) != nil {
            let code = String(callsign.prefix(3))
            let digits = String(callsign.dropFirst(3)).replacingOccurrences(of: #"^0+(?=\d)"#, with: "", options: .regularExpression)
            if let a = FlightTables.airlines[code] {
                airline = a.name
                number = "\(a.iata.isEmpty ? code : a.iata) \(digits)"
            }
        }
        let type = ac.t.flatMap { FlightTables.types[$0] } ?? ac.desc.map { $0.capitalized } ?? ac.t
        let info = FlightInfo(hex: ac.hex.lowercased(), callsign: callsign, airline: airline,
                              flightNumber: number, registration: ac.r, aircraft: type)
        flight = info
        state = .found
        misses = 0
        progress = nil

        let lat = location.coordinate.latitude, lon = location.coordinate.longitude
        Task {
            var info = info
            if !callsign.isEmpty, let route = try? await ADSB.route(callsign: callsign, lat: lat, lon: lon),
               let codes = route.airport_codes?.split(separator: "-").map(String.init), codes.count >= 2 {
                info.origin = FlightTables.airports[codes.first!]
                info.destination = FlightTables.airports[codes.last!]
                info.routeChecked = route.plausible ?? false
            }
            info.photo = await ADSB.photo(hex: info.hex)
            let done = info
            await MainActor.run {
                guard self.flight?.hex == done.hex else { return }
                self.flight = done
                self.progress = Self.progress(of: done, from: location, speed: speed)
            }
        }
    }

    // MARK: Matching

    /// Lowest combined error wins, if it's good enough and clearly better than the next.
    private static func bestMatch(_ res: ADSB.PointResponse, location: CLLocation, speed: Double,
                                  course: Double?, altitude: Double?, rejected: Set<String>) -> ADSB.Aircraft? {
        let fixTime = location.timestamp.timeIntervalSince1970
        let feedNow = (res.now ?? Date().timeIntervalSince1970 * 1000) / 1000
        var scored: [(score: Double, ac: ADSB.Aircraft)] = []

        for ac in res.ac ?? [] {
            guard let lat = ac.lat, let lon = ac.lon, !rejected.contains(ac.hex.lowercased()) else { continue }
            // Move the aircraft forward (or back) to the time of the phone's fix.
            let positionTime = feedNow - (ac.seen_pos ?? 0)
            let dt = max(-30, min(90, fixTime - positionTime))
            let gs = (ac.gs ?? 0) * 0.514444
            var p = CLLocation(latitude: lat, longitude: lon)
            if let track = ac.track, gs > 0 { p = project(p, bearing: track, distance: gs * dt) }

            var score = pow(location.distance(from: p) / 1_500, 2)
            if let ft = ac.alt_geom, let alt = altitude { score += pow((ft * 0.3048 - alt) / 150, 2) }
            if ac.gs != nil { score += pow((gs - speed) / 10, 2) }
            if let track = ac.track, let course {
                var d = abs(track - course).truncatingRemainder(dividingBy: 360)
                if d > 180 { d = 360 - d }
                score += pow(d / 12, 2)
            }
            scored.append((score, ac))
        }
        scored.sort { $0.score < $1.score }
        guard let best = scored.first, best.score < 6 else { return nil }
        if scored.count > 1, scored[1].score < best.score * 3 + 2 { return nil } // too close to call
        return best.ac
    }

    private static func progress(of f: FlightInfo, from here: CLLocation, speed: Double) -> FlightProgress? {
        guard let o = f.origin, let d = f.destination else { return nil }
        let flown = here.distance(from: o.location)
        let remaining = here.distance(from: d.location)
        let total = flown + remaining
        guard total > 0 else { return nil }
        return FlightProgress(fraction: flown / total, remaining: remaining,
                              arrival: speed > 50 ? Date().addingTimeInterval(remaining / speed) : nil)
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
