import Foundation

extension CLLocation {
    convenience init(latitude: Double, longitude: Double) {
        self.init(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude), timestamp: Date())
    }
    func distance(from o: CLLocation) -> Double {
        let r = 6_371_000.0, la = coordinate.latitude * .pi / 180, lb = o.coordinate.latitude * .pi / 180
        let dla = lb - la, dlo = (o.coordinate.longitude - coordinate.longitude) * .pi / 180
        let h = sin(dla/2)*sin(dla/2) + cos(la)*cos(lb)*sin(dlo/2)*sin(dlo/2)
        return 2 * r * asin(min(1, h.squareRoot()))
    }
}

var fails = 0
func check(_ c: Bool, _ msg: String) { print((c ? "PASS " : "FAIL ") + msg); if !c { fails += 1 } }

let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("rectest-\(UUID())")
let store = TripStore(directory: dir)
let rec = TripRecorder(store: store)

// Leg 1: walk 5 min, stand 2 min, train (guess 1 min then S1), a 20 s "driving" flicker, walk 3 min.
var t0 = Date(timeIntervalSince1970: 1_800_000_000)
var lat = 48.78, lon = 9.18
var t = t0
func feed(_ secs: Int, _ travel: String, _ label: String?, speed: Double) {
    for _ in 0..<secs {
        t = t.addingTimeInterval(1)
        lat += speed / 111_000
        rec.add(CLLocation(coordinate: .init(latitude: lat, longitude: lon), timestamp: t), speed: speed, travel: travel, label: label)
    }
}
rec.begin(at: t0)
feed(300, "walking", nil, speed: 1.4)
feed(120, "idle", nil, speed: 0)
feed(60, "train", nil, speed: 15)
feed(300, "train", "S1 → Herrenberg", speed: 20)
feed(20, "driving", nil, speed: 20)
feed(300, "train", "S1 → Herrenberg", speed: 20)
feed(180, "walking", nil, speed: 1.3)
let leg1 = rec.end(at: t)!
print(leg1.spans.map { "\($0.travel)[\($0.label ?? "-")] \(Int($0.duration))s" })
check(leg1.modes == ["walking", "train", "walking"], "spans walking/train/walking")
check(leg1.spans[1].label == "S1 → Herrenberg", "train span named, including the guess minute")
let expected: Double = 420.0 + 900.0 + 12400.0 + 234.0
check(abs(leg1.distance - expected) < 300, "distance \(Int(leg1.distance)) m")
check(store.points(for: leg1.id).count > 100, "points saved \(store.points(for: leg1.id).count)")

// Tiny leg is discarded.
rec.begin(at: t); feed(20, "walking", nil, speed: 1); check(rec.end(at: t) == nil, "20 s leg discarded")

// Leg 2 after a 25 min gap, leg 3 after another.
t = t.addingTimeInterval(1500); lon += 0.01
rec.begin(at: t); feed(400, "bus", "M10 → Warschauer Str.", speed: 8); let leg2 = rec.end(at: t)!
t = t.addingTimeInterval(600)
rec.begin(at: t); feed(200, "walking", nil, speed: 1.4); let leg3 = rec.end(at: t)!

let trip = store.combine([leg2.id, leg1.id])!
check(store.legs(of: trip).map(\.id) == [leg1.id, leg2.id], "trip in time order")
let gaps = store.gaps(in: store.legs(of: trip))
check(gaps.count == 1 && abs(gaps[0].duration - 1524) < 2, "gap 25 min + the discarded 20 s leg (\(Int(gaps[0].duration)) s, \(Int(gaps[0].distance ?? -1)) m)")
check(store.looseLegs.map(\.id) == [leg3.id], "only leg 3 loose")
print("name:", trip.name)

let big = store.combine([trip.id, leg3.id], name: "Home")!
check(store.trips.count == 1 && store.legs(of: big).count == 3, "trip + leg → one trip of 3")
store.remove(leg2.id, fromTrip: big.id)
check(store.legs(of: store.trips[0]).count == 2 && store.leg(leg2.id)?.tripId == nil, "leg 2 split off")

// Persistence.
let again = TripStore(directory: dir)
check(again.legs.count == 3 && again.trips.count == 1 && again.trips[0].name == "Home", "reloads from disk")
check(again.points(for: leg1.id).count == store.points(for: leg1.id).count, "points reload")

again.ungroup(again.trips[0].id)
check(again.trips.isEmpty && again.looseLegs.count == 3, "ungroup")
again.deleteLeg(leg3.id)
check(again.legs.count == 2, "delete leg")

// Crash recovery: recording for 3 minutes, then the app dies (no end()).
let store2 = TripStore(directory: dir)
let rec2 = TripRecorder(store: store2)
t = t.addingTimeInterval(3600)
rec2.begin(at: t)
for _ in 0..<180 { t = t.addingTimeInterval(1); lat += 1.4 / 111_000; rec2.add(CLLocation(coordinate: .init(latitude: lat, longitude: lon), timestamp: t), speed: 1.4, travel: "walking", label: nil) }
check(FileManager.default.fileExists(atPath: store2.activeURL.path), "in-progress leg on disk")
let store3 = TripStore(directory: dir)
_ = TripRecorder(store: store3)
check(store3.legs.count == 3, "recovered after relaunch (\(store3.legs.count) legs)")

// tidy edge cases
let only = TripRecorder.tidy([ModeSpan(travel: "idle", label: nil, start: 0, end: 100)])
check(only.count == 1, "all-idle leg keeps one span")
let flick = TripRecorder.tidy([ModeSpan(travel: "walking", label: nil, start: 0, end: 30), ModeSpan(travel: "train", label: "S1", start: 30, end: 600)])
check(flick.count == 1 && flick[0].travel == "train" && flick[0].start == 0, "short first span folds forward")
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
