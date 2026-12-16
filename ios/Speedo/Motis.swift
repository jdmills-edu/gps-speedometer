import CoreLocation
import Foundation

/// MOTIS (github.com/motis-project/motis): open-source routing over the open timetable
/// data (GTFS and GTFS-RT) that transit operators publish. One API covers every mode in
/// those feeds: rail, S-Bahn, metro, tram, bus, ferry, cable car.
///
/// Transitous (transitous.org) runs it for free with feeds from much of the world, which
/// is what `base` points at for development. Its usage policy rules out commercial use,
/// so before release, run your own MOTIS with the feeds whose licences allow it and
/// change `base`. Positions sent are rounded to 0.01° (about 1 km).
enum Motis {
    static var base = URL(string: "https://api.transitous.org")!
    static let userAgent = "Lancetta/1.0 (iOS; transit identification)"

    struct Place {
        let name: String
        let stopId: String?
        let coordinate: CLLocationCoordinate2D
    }

    /// One vehicle's run between two stops (from /map/trips).
    struct Segment {
        let tripIds: [String]
        let name: String          // "S3", "M10", "RE7", "245"
        let mode: String          // MOTIS mode: SUBURBAN, TRAM, BUS, REGIONAL_RAIL, …
        let from: Place
        let to: Place
        let departure: Date       // live where known
        let arrival: Date
        let realTime: Bool
        let shape: [CLLocationCoordinate2D]
    }

    struct StopTime {
        let tripId: String
        let name: String
        let headsign: String
        let time: Date
    }

    // MARK: Requests

    /// Every vehicle running near a position between `from` and `to`. The box is centred on
    /// the position rounded to 0.01°, and reaches about 1.3 km each way beyond it.
    static func vehicles(near c: CLLocationCoordinate2D, from: Date, to: Date) async throws -> [Segment] {
        let la = (c.latitude * 100).rounded() / 100, lo = (c.longitude * 100).rounded() / 100
        let res = try await json("/api/v6/map/trips", [
            .init(name: "min", value: String(format: "%.3f,%.3f", la + 0.012, lo - 0.018)),
            .init(name: "max", value: String(format: "%.3f,%.3f", la - 0.012, lo + 0.018)),
            .init(name: "startTime", value: iso.string(from: from)),
            .init(name: "endTime", value: iso.string(from: to)),
            .init(name: "zoom", value: "15"),
            .init(name: "precision", value: "5"),
        ])
        return (res as? [[String: Any]] ?? []).compactMap { s in
            let trips = s["trips"] as? [[String: Any]] ?? []
            guard let first = trips.first,
                  let from = place(s["from"]), let to = place(s["to"]),
                  let dep = date(s["departure"]), let arr = date(s["arrival"]) else { return nil }
            return Segment(tripIds: trips.compactMap { $0["tripId"] as? String },
                           name: (first["displayName"] as? String) ?? (first["routeShortName"] as? String) ?? "",
                           mode: (s["mode"] as? String) ?? "OTHER",
                           from: from, to: to, departure: dep, arrival: arr,
                           realTime: s["realTime"] as? Bool ?? false,
                           shape: decode((s["polyline"] as? String) ?? "", precision: 5))
        }
    }

    /// A whole trip: every stop with live times, and its shape.
    static func trip(id: String) async throws -> TransitTrip? {
        let res = try await json("/api/v6/trip", [.init(name: "tripId", value: id)])
        let legs = (res as? [String: Any])?["legs"] as? [[String: Any]] ?? []
        guard let leg = legs.first(where: { $0["tripId"] as? String != nil }) ?? legs.first else { return nil }
        var stopovers: [Stopover] = []
        var shape: [CLLocationCoordinate2D] = []
        for l in legs where l["mode"] as? String != "WALK" {
            var stops: [[String: Any]] = []
            if let f = l["from"] as? [String: Any] { stops.append(f) }
            stops += (l["intermediateStops"] as? [[String: Any]]) ?? []
            if let t = l["to"] as? [String: Any] { stops.append(t) }
            for s in stops {
                // Stay-seated legs repeat the stop where they join.
                if let p = place(s), stopovers.last?.stop.name != p.name {
                    stopovers.append(stopover(s, p))
                }
            }
            if let g = l["legGeometry"] as? [String: Any], let pts = g["points"] as? String {
                shape += decode(pts, precision: (g["precision"] as? Int) ?? 6)
            }
        }
        guard stopovers.count >= 2 else { return nil }
        let name = (leg["displayName"] as? String) ?? (leg["routeShortName"] as? String)
            ?? (leg["tripShortName"] as? String) ?? ""
        let headsign = (leg["headsign"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return TransitTrip(id: (leg["tripId"] as? String) ?? id,
                           line: name,
                           mode: (leg["mode"] as? String) ?? "OTHER",
                           direction: headsign ?? stopovers.last!.stop.name,
                           agency: leg["agencyName"] as? String,
                           stopovers: stopovers,
                           shape: shape,
                           number: (leg["tripShortName"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Departures and arrivals at a stop around a time.
    static func stopTimes(stopId: String, around t: Date) async throws -> [StopTime] {
        let res = try await json("/api/v6/stoptimes", [
            .init(name: "stopId", value: stopId),
            .init(name: "time", value: iso.string(from: t.addingTimeInterval(-180))),
            .init(name: "window", value: "360"),
            .init(name: "n", value: "40"),
            .init(name: "both", value: "true"),
        ])
        let list = (res as? [String: Any])?["stopTimes"] as? [[String: Any]] ?? []
        return list.compactMap { s in
            guard let id = s["tripId"] as? String, let p = s["place"] as? [String: Any],
                  let time = date(p["arrival"]) ?? date(p["departure"]) else { return nil }
            return StopTime(tripId: id,
                            name: (s["displayName"] as? String) ?? (s["routeShortName"] as? String) ?? "",
                            headsign: (s["headsign"] as? String) ?? "",
                            time: time)
        }
    }

    // MARK: Parsing

    private static func json(_ path: String, _ query: [URLQueryItem]) async throws -> Any {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.path = path
        // Encoded by hand: trip ids hold '#', '+', ';', '&' and the like, some of which
        // URLComponents would leave as they are.
        c.percentEncodedQuery = query.map { item in
            "\(item.name)=\((item.value ?? "").addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? "")"
        }.joined(separator: "&")
        var r = URLRequest(url: c.url!, timeoutInterval: 20)
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONSerialization.jsonObject(with: data)
    }

    private static let queryAllowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~,:")

    private static func place(_ v: Any?) -> Place? {
        guard let d = v as? [String: Any], let name = d["name"] as? String,
              let lat = (d["lat"] as? NSNumber)?.doubleValue, let lon = (d["lon"] as? NSNumber)?.doubleValue
        else { return nil }
        return Place(name: name, stopId: d["stopId"] as? String,
                     coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
    }

    private static func stopover(_ d: [String: Any], _ p: Place) -> Stopover {
        let arr = date(d["arrival"]), dep = date(d["departure"])
        let delay: Int?
        if let a = arr, let s = date(d["scheduledArrival"]) {
            delay = Int(a.timeIntervalSince(s))
        } else if let a = dep, let s = date(d["scheduledDeparture"]) {
            delay = Int(a.timeIntervalSince(s))
        } else {
            delay = nil
        }
        let track = (d["track"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Stopover(stop: TransitStop(id: p.stopId ?? p.name, name: p.name,
                                          latitude: p.coordinate.latitude, longitude: p.coordinate.longitude),
                        arrival: arr, departure: dep, delay: delay, platform: track,
                        cancelled: d["cancelled"] as? Bool ?? false)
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

    /// Google's encoded polyline format.
    static func decode(_ s: String, precision: Int) -> [CLLocationCoordinate2D] {
        let bytes = Array(s.utf8)
        let f = pow(10.0, Double(precision))
        var i = 0, lat = 0, lon = 0
        var out: [CLLocationCoordinate2D] = []
        func next() -> Int? {
            var result = 0, shift = 0
            while i < bytes.count {
                let b = Int(bytes[i]) - 63
                i += 1
                result |= (b & 0x1f) << shift
                shift += 5
                if b < 0x20 { return (result & 1) != 0 ? ~(result >> 1) : result >> 1 }
            }
            return nil
        }
        while i < bytes.count {
            guard let dLat = next(), let dLon = next() else { break }
            lat += dLat
            lon += dLon
            out.append(CLLocationCoordinate2D(latitude: Double(lat) / f, longitude: Double(lon) / f))
        }
        return out
    }
}
