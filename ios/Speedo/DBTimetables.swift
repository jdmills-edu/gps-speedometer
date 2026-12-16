import Foundation
#if canImport(FoundationXML)
import FoundationXML        // Linux (the test harness)
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Deutsche Bahn's own live data for trains in Germany (the "Timetables" API on the DB API
/// Marketplace, developers.deutschebahn.com): per station, the planned times and platforms
/// and every change: delays, platform changes, cancellations. It's what the departure
/// boards show, and usually minutes ahead of the open feeds for regional trains.
///
/// Needs a free DB API Marketplace application subscribed to Timetables: its Client ID
/// and API key go in the build settings DB_CLIENT_ID and DB_API_KEY (ios/Config/Secrets.xcconfig,
/// not committed). Without them this does nothing.
///
/// A train is matched by its number (Transitous's tripShortName, "019453" for the MEX13
/// 19453) at each station; stations are found by name.
enum DBTimetables {
    static let base = "https://apis.deutschebahn.com/db-api-marketplace/apis/timetables/v1"

    static var clientId: String? = setting("DBClientId")
    static var apiKey: String? = setting("DBApiKey")
    static var enabled: Bool { clientId != nil && apiKey != nil }

    private static func setting(_ key: String) -> String? {
        guard let v = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !v.isEmpty, !v.hasPrefix("$(") else { return nil }
        return v
    }

    /// One train at one station, as DB has it now.
    struct Times: Equatable {
        var plannedArrival: Date?
        var plannedDeparture: Date?
        var arrival: Date?          // changed time if any, else planned
        var departure: Date?
        var platform: String?       // changed platform if any, else planned
        var cancelled: Bool
    }

    // MARK: Lookup

    /// DB's times for train `number` at the station called `stationName` (Transitous's
    /// name: "Schwäbisch Gmünd, Bahnhof"), around `time`.
    static func times(train number: String, at stationName: String, around time: Date) async -> Times? {
        guard enabled else { return nil }
        let n = String(number.drop { $0 == "0" })
        // Names repeat (Lorch in Württemberg and on the Rhine): the right station is the one
        // whose plan has this train. The plan comes by hour: this one, then either side.
        var found: (eva: String, stop: Stop)?
        search: for eva in await cache.evas(for: stationName) {
            for h in [0.0, -3600, 3600] {
                if let s = await cache.plan(eva: eva, hour: time.addingTimeInterval(h)).first(where: { $0.number == n }) {
                    found = (eva, s)
                    break search
                }
            }
        }
        guard let (eva, stop) = found else { return nil }
        await cache.remember(eva, for: stationName)
        var s = stop
        if let change = await cache.changes(eva: eva)[s.id] { s.apply(change) }
        return s.times
    }

    // MARK: Station names

    /// Transitous calls stations "Schwäbisch Gmünd, Bahnhof" and "Aalen, Hauptbahnhof";
    /// DB "Schwäbisch Gmünd" and "Aalen Hbf". Candidates to search for, best first.
    static func searchNames(_ name: String) -> [String] {
        var out: [String] = []
        func add(_ s: String) {
            let t = s.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, !out.contains(t) { out.append(t) }
        }
        let parts = name.components(separatedBy: ", ")
        if parts.count >= 2 {
            let place = parts[0], what = parts[1...].joined(separator: " ")
            switch what.lowercased() {
            case "hauptbahnhof", "hbf": add("\(place) Hbf")
            case "bahnhof", "bf", "bhf": add(place)
            default: add("\(place) \(what)")
            }
            add(place)
        }
        add(name.replacingOccurrences(of: "Hauptbahnhof", with: "Hbf").replacingOccurrences(of: ", ", with: " "))
        add(name)
        // "Stuttgart Hauptbahnhof (oben)": without the bracket too.
        if let i = name.firstIndex(of: "(") { out += searchNames(String(name[..<i])).filter { !out.contains($0) } }
        return out
    }

    // MARK: Requests and parsing

    struct Stop {
        var id: String
        var number: String?
        var plannedArrival: Date?
        var plannedDeparture: Date?
        var changedArrival: Date?
        var changedDeparture: Date?
        var plannedPlatform: String?
        var changedPlatform: String?
        var cancelled = false

        mutating func apply(_ c: Stop) {
            changedArrival = c.changedArrival ?? changedArrival
            changedDeparture = c.changedDeparture ?? changedDeparture
            changedPlatform = c.changedPlatform ?? changedPlatform
            cancelled = cancelled || c.cancelled
        }

        var times: Times {
            Times(plannedArrival: plannedArrival, plannedDeparture: plannedDeparture,
                  arrival: changedArrival ?? plannedArrival, departure: changedDeparture ?? plannedDeparture,
                  platform: changedPlatform ?? plannedPlatform, cancelled: cancelled)
        }
    }

    static func get(_ path: String) async -> Data? {
        guard let clientId, let apiKey, let url = URL(string: base + path) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue(clientId, forHTTPHeaderField: "DB-Client-Id")
        r.setValue(apiKey, forHTTPHeaderField: "DB-Api-Key")
        r.setValue("application/xml", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    static func pathEscape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }

    /// "2412161529" (yyMMddHHmm, German time).
    static func date(_ s: String?) -> Date? {
        guard let s, s.count >= 10 else { return nil }
        return stamp.date(from: String(s.prefix(10)))
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        f.dateFormat = "yyMMddHHmm"
        return f
    }()

    private static let dayHour: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        f.dateFormat = "yyMMdd/HH"
        return f
    }()

    static func planPath(eva: String, hour: Date) -> String { "/plan/\(eva)/\(dayHour.string(from: hour))" }

    /// <timetable><s id=…><tl n="19453" c="MEX"/><ar pt=… pp=… ct=… cp=… cs=…/><dp …/></s>…
    static func parseStops(_ data: Data) -> [Stop] {
        let p = TimetableParser()
        let x = XMLParser(data: data)
        x.delegate = p
        x.parse()
        return p.stops
    }

    /// <stations><station name="Aalen Hbf" eva="8000002" …/>…
    static func parseStations(_ data: Data) -> [(name: String, eva: String)] {
        let p = StationParser()
        let x = XMLParser(data: data)
        x.delegate = p
        x.parse()
        return p.stations
    }

    private final class TimetableParser: NSObject, XMLParserDelegate {
        var stops: [Stop] = []
        private var current: Stop?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch name {
            case "s":
                current = Stop(id: a["id"] ?? "")
            case "tl":
                current?.number = a["n"]
            case "ar", "dp":
                guard current != nil else { return }
                let pt = DBTimetables.date(a["pt"]), ct = DBTimetables.date(a["ct"])
                if name == "ar" {
                    current!.plannedArrival = pt ?? current!.plannedArrival
                    current!.changedArrival = ct ?? current!.changedArrival
                } else {
                    current!.plannedDeparture = pt ?? current!.plannedDeparture
                    current!.changedDeparture = ct ?? current!.changedDeparture
                }
                if let pp = a["pp"], !pp.isEmpty { current!.plannedPlatform = pp }
                if let cp = a["cp"], !cp.isEmpty { current!.changedPlatform = cp }
                if a["cs"] == "c" { current!.cancelled = true }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "s", let c = current {
                stops.append(c)
                current = nil
            }
        }
    }

    private final class StationParser: NSObject, XMLParserDelegate {
        var stations: [(name: String, eva: String)] = []
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            if name == "station", let n = a["name"], let e = a["eva"] { stations.append((n, e)) }
        }
    }

    // MARK: Cache

    /// Stations for the whole session, plans per hour for 30 minutes, changes per station
    /// for 45 s (the API allows 60 calls a minute on the free plan).
    actor Cache {
        private var evas: [String: [String]] = [:]
        private var confirmed: [String: String] = [:]
        private var plans: [String: (at: Date, stops: [Stop])] = [:]
        private var changes: [String: (at: Date, stops: [String: Stop])] = [:]

        /// Stations that could be this one, likeliest first (at most 5): an exact name
        /// match, then what DB's search returns.
        func evas(for name: String) async -> [String] {
            if let hit = confirmed[name] { return [hit] }
            if let hit = evas[name] { return hit }
            var found: [String] = []
            let norm = { (s: String) in s.lowercased().filter { !$0.isWhitespace && $0 != "," } }
            for q in DBTimetables.searchNames(name) {
                guard let data = await DBTimetables.get("/station/\(DBTimetables.pathEscape(q))") else { continue }
                let list = DBTimetables.parseStations(data)
                let exact = list.filter { norm($0.name) == norm(q) }.map(\.eva)
                for e in exact + list.map(\.eva) where !found.contains(e) { found.append(e) }
                if !exact.isEmpty || found.count >= 5 { break }
            }
            found = Array(found.prefix(5))
            evas[name] = found
            return found
        }

        func remember(_ eva: String, for name: String) { confirmed[name] = eva }

        func plan(eva: String, hour: Date) async -> [Stop] {
            let path = DBTimetables.planPath(eva: eva, hour: hour)
            if let hit = plans[path], Date().timeIntervalSince(hit.at) < 1800 { return hit.stops }
            guard let data = await DBTimetables.get(path) else { return plans[path]?.stops ?? [] }
            let stops = DBTimetables.parseStops(data)
            plans[path] = (Date(), stops)
            return stops
        }

        func changes(eva: String) async -> [String: Stop] {
            if let hit = changes[eva], Date().timeIntervalSince(hit.at) < 45 { return hit.stops }
            guard let data = await DBTimetables.get("/fchg/\(eva)") else { return changes[eva]?.stops ?? [:] }
            let list = DBTimetables.parseStops(data)
            let map = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            changes[eva] = (Date(), map)
            return map
        }
    }

    static let cache = Cache()
}
