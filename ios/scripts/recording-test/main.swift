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

// A walk with a GPS spike, a "bus" guess and a "cycling" swing, all at walking pace,
// then a real drive. Spans fold back into the walk; the drive stays; top speed ignores the spike.
let store4 = TripStore(directory: dir.appendingPathComponent("walk"))
let rec4 = TripRecorder(store: store4)
func feed4(_ secs: Int, _ travel: String, speed: Double, spikeAt: Int? = nil) {
    for i in 0..<secs {
        t = t.addingTimeInterval(1)
        let v = i == spikeAt ? 78 : speed
        lat += speed / 111_000
        rec4.add(CLLocation(coordinate: .init(latitude: lat, longitude: lon), timestamp: t), speed: v, travel: travel, label: nil)
    }
}
t = t.addingTimeInterval(7200)
rec4.begin(at: t)
feed4(600, "walking", speed: 1.4, spikeAt: 300)
feed4(360, "bus", speed: 1.3)
feed4(600, "walking", speed: 1.4)
feed4(180, "cycling", speed: 1.5)
feed4(600, "walking", speed: 1.4)
feed4(360, "driving", speed: 12)
feed4(180, "walking", speed: 1.4)
let walkLeg = rec4.end(at: t)!
check(walkLeg.modes == ["walking", "driving", "walking"], "walking-pace bus and bike become walking (\(walkLeg.modes))")
check(walkLeg.maxSpeed < 13, "one-fix 78 m/s spike ignored (max \(walkLeg.maxSpeed))")

// Correct by hand: the drive was really a bus. Neighbours join when they match.
store4.setTravel(leg: walkLeg.id, span: 1, to: "bus")
check(store4.leg(walkLeg.id)!.modes == ["walking", "bus", "walking"] && store4.leg(walkLeg.id)!.spans[1].edited == true, "correct a span")
store4.setTravel(leg: walkLeg.id, span: 1, to: "walking")
check(store4.leg(walkLeg.id)!.spans.count == 1, "correcting to walking joins the walk")

// Old leg (no revision): repaired once when opened.
var old = walkLeg
old.id = UUID(); old.revision = nil; old.maxSpeed = 78
old.spans = [ModeSpan(travel: "walking", label: nil, start: walkLeg.spans[0].start, end: walkLeg.spans[0].start + 600),
             ModeSpan(travel: "bus", label: nil, start: walkLeg.spans[0].start + 600, end: walkLeg.spans[0].start + 960),
             ModeSpan(travel: "walking", label: nil, start: walkLeg.spans[0].start + 960, end: walkLeg.end.timeIntervalSince1970)]
store4.add(old, points: store4.points(for: walkLeg.id))
store4.repairIfNeeded(old.id)
check(store4.leg(old.id)!.modes == ["walking"] && store4.leg(old.id)!.maxSpeed < 13 && store4.leg(old.id)!.revision == 1, "old leg repaired on open")
// A named bus at walking pace (stuck in traffic) is left alone.
let named = TripRecorder.sanity([ModeSpan(travel: "walking", label: nil, start: 0, end: 100), ModeSpan(travel: "bus", label: "42", start: 100, end: 400)],
                                points: (0..<400).map { TrackPoint(t: Double($0), lat: 0, lon: 0, v: 1) })
check(named[1].travel == "bus", "named vehicle kept")

let store5 = TripStore(directory: dir.appendingPathComponent("relabel"))
var busLeg = walkLeg
busLeg.id = UUID()
busLeg.spans = [ModeSpan(travel: "bus", label: "Bus 42", start: walkLeg.spans[0].start, end: walkLeg.end.timeIntervalSince1970)]
store5.add(busLeg, points: [])
store5.setTravel(leg: busLeg.id, span: 0, to: "tram")
check(store5.leg(busLeg.id)!.spans[0].label == nil, "bus name dropped when corrected to tram")

// Export: a two-leg trip to JSON and back.
let store6 = TripStore(directory: dir.appendingPathComponent("export"))
let rec6 = TripRecorder(store: store6)
func feed6(_ secs: Int, _ travel: String, _ label: String?, speed: Double) {
    for _ in 0..<secs {
        t = t.addingTimeInterval(1); lat += speed / 111_000
        rec6.add(CLLocation(coordinate: .init(latitude: lat, longitude: lon), timestamp: t), speed: speed, travel: travel, label: label)
    }
}
t = t.addingTimeInterval(3600)
rec6.begin(at: t); feed6(300, "walking", nil, speed: 1.4); feed6(600, "train", "MEX13 → Stuttgart", speed: 25)
let e1 = rec6.end(at: t)!
t = t.addingTimeInterval(1200)
rec6.begin(at: t); feed6(400, "walking", nil, speed: 1.3)
let e2 = rec6.end(at: t)!
let combined = store6.combine([e1.id, e2.id], name: "Home: MEX13")!
store6.setTravel(leg: e2.id, span: 0, to: "walking")
let x = store6.export(legIds: combined.legIds, name: combined.name, app: "Lancetta 1.0 (26)", timeZone: TimeZone(identifier: "Europe/Berlin")!)!
let data = try! TripExport.encoder().encode(x)
let back = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
check(back["format"] as? String == "lancetta.trip" && back["version"] as? Int == 1 && back["kind"] as? String == "trip", "export header")
let legsJ = back["legs"] as! [[String: Any]]
check(legsJ.count == 2 && (back["gaps"] as! [[String: Any]]).count == 1, "two legs, one gap")
let segs = legsJ[0]["segments"] as! [[String: Any]]
check(segs.map { $0["mode"] as! String } == ["walking", "train"] && segs[1]["vehicle"] as? String == "MEX13 → Stuttgart", "segments with vehicle")
check((legsJ[1]["segments"] as! [[String: Any]])[0]["corrected"] as? Bool == true, "corrected flag")
let pts = legsJ[0]["points"] as! [[String: Any]]
check(pts.count == store6.points(for: e1.id).count && (pts.last!["mode"] as? String) == "train", "points tagged with mode (\(pts.count))")
check((back["modes"] as! [[String: Any]])[0]["mode"] as? String == "walking", "modes, most time first (walking 700 s > train 600 s)")
check((back["start"] as! String).hasSuffix("Z") && back["time_zone"] as? String == "Europe/Berlin", "ISO dates, time zone")
let file = store6.exportFile(legIds: combined.legIds, name: combined.name, app: "x")!
check(file.lastPathComponent.hasPrefix("Lancetta ") && file.lastPathComponent.hasSuffix(" Home- MEX13.json") && FileManager.default.fileExists(atPath: file.path), "file \(file.lastPathComponent)")
let roundTrip = try? { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return try d.decode(TripExport.self, from: data) }()
check(roundTrip?.legs[0].points.count == pts.count, "decodes as TripExport")

// Animation timeline over the exported trip: 2 legs, walk + train, then walk.
let tl = TripTimeline(legs: store6.legs(of: combined), points: store6.points(for:))
check(tl.samples.count == store6.points(for: e1.id).count + store6.points(for: e2.id).count, "timeline has every point")
let gapAt = tl.samples.firstIndex { $0.leg == 1 }!
check(tl.samples[gapAt].vt - tl.samples[gapAt - 1].vt == 1, "gap skipped on the replay clock")
let mid = tl.moment(at: tl.samples[10].vt + 0.5)!
check(mid.index == 10 && mid.lat > tl.samples[10].lat && mid.lat < tl.samples[11].lat, "moment interpolates")
check(abs(tl.samples.last!.distance - (e1.distance + e2.distance)) < 200, "distance so far ~ legs' distance (\(Int(tl.samples.last!.distance)) vs \(Int(e1.distance + e2.distance)))")
let clk = tl.clock(videoSeconds: 20)
check(clk(0) == 0 && abs(clk(20) - tl.duration) < 1, "clock spans the trip")
var prevV = -1.0, mono = true
for i in 0...200 { let v = clk(Double(i) / 10); if v < prevV { mono = false }; prevV = v }
check(mono, "clock never runs backwards")
// The 5-min walk at the start of a 23-min replay still gets >= 8% of the video.
let walkEnd = tl.samples.first { $0.mode == "train" }!.vt
let firstTrainVideo = (0...2000).map { Double($0) / 100 }.first { clk($0) >= walkEnd }!
check(firstTrainVideo >= 0.08 * 20 - 0.05, "short modes get screen time (train starts at \(firstTrainVideo) s of 20)")

// Estimates: a train into a tunnel. 2 min of GPS, 60 s timetable estimates on the route,
// 60 s motion estimates with no position, then GPS again 2.4 km further on.
let store7 = TripStore(directory: dir.appendingPathComponent("estimates"))
let rec7 = TripRecorder(store: store7)
t = t.addingTimeInterval(3600)
let lat7 = lat
rec7.begin(at: t)
func gps7(_ secs: Int, speed: Double) {
    for _ in 0..<secs {
        t = t.addingTimeInterval(1); lat += speed / 111_000
        rec7.add(CLLocation(coordinate: .init(latitude: lat, longitude: lon), timestamp: t), speed: speed, travel: "train", label: "S1 → Herrenberg")
    }
}
gps7(120, speed: 20)
let beforeTunnel = lat
for _ in 0..<60 {
    t = t.addingTimeInterval(1); lat += 20 / 111_000
    rec7.addEstimate(at: t, coordinate: .init(latitude: lat, longitude: lon), speed: 20, source: .timetable, travel: "train", label: "S1 → Herrenberg")
}
let afterTimetable = lat
for _ in 0..<60 {
    t = t.addingTimeInterval(1); lat += 20 / 111_000
    rec7.addEstimate(at: t, coordinate: nil, speed: 35, source: .motion, travel: "train", label: "S1 → Herrenberg") // a wrong 35 m/s
}
gps7(120, speed: 20)
let tun = rec7.end(at: t)!
let p7 = store7.points(for: tun.id)
check(tun.hasEstimates && abs((tun.estimatedSeconds ?? 0) - 119) < 2, "leg counts 2 min estimated (\(tun.estimatedSeconds ?? -1) s)")
let expectEst: Double = 59.0 * 20.0 + 60.0 * 35.0
check(abs((tun.estimatedDistance ?? 0) - expectEst) < 50, "estimated distance from estimated speeds (\(Int(tun.estimatedDistance ?? -1)) m)")
check(tun.estimateSources == [.timetable, .motion], "both sources, timetable first")
check(tun.maxSpeed < 21, "estimated 35 m/s never sets the top speed (\(tun.maxSpeed))")
check(TripRecorder.robustMax(p7) < 21, "robustMax skips estimated points")
let tt7 = p7.filter { $0.e == .timetable }, mo7 = p7.filter { $0.e == .motion }
check(tt7.count >= 10 && mo7.count >= 10, "estimated points kept (\(tt7.count) timetable, \(mo7.count) motion)")
check(tt7.allSatisfy { $0.lat > beforeTunnel && $0.lat <= afterTimetable + 1e-9 }, "timetable points where the timetable put them")
let firstAfter = p7.first { $0.e == nil && $0.t > mo7.last!.t }!
check(zip(mo7, mo7.dropFirst()).allSatisfy { $0.lat < $1.lat } && mo7.last!.lat <= firstAfter.lat + 1e-9 && mo7.first!.lat >= tt7.last!.lat,
      "motion points placed in order between the fixes either side")
check(p7.first { $0.e == nil && $0.t > mo7.last!.t } != nil && p7.last!.e == nil, "GPS points after the tunnel")
let gpsDist = (lat - lat7) * 111_000
let expectDist: Double = gpsDist - 2400.0 + 59.0 * 20.0 + 60.0 * 35.0
check(abs(tun.distance - expectDist) < 120, "distance: GPS parts + estimates, the jump back to GPS not counted twice (\(Int(tun.distance)))")
let x7 = store7.export(legIds: [tun.id], name: nil, app: "x")!
let j7 = try! JSONSerialization.jsonObject(with: TripExport.encoder().encode(x7)) as! [String: Any]
let l7 = (j7["legs"] as! [[String: Any]])[0]
check((l7["points"] as! [[String: Any]]).filter { $0["estimated"] as? String == "motion" }.count == mo7.count
      && (l7["points"] as! [[String: Any]]).first!["estimated"] == nil, "export tags estimated points, GPS points untagged")
check(j7["estimated_s"] as? Double != nil && l7["estimate_sources"] as? [String] == ["timetable", "motion"], "export totals")
check(back["estimated_s"] == nil, "no estimate fields when there were none")
let tl7 = TripTimeline(legs: [tun], points: store7.points(for:))
check(tl7.samples.contains { $0.estimate == .motion } && tl7.samples.first!.estimate == nil, "timeline carries the estimate flag")
// Leg ends in the tunnel: motion points carry on the way the train was going.
rec7.begin(at: t)
gps7(60, speed: 20)
let endLat = lat
for _ in 0..<30 { t = t.addingTimeInterval(1); rec7.addEstimate(at: t, coordinate: nil, speed: 20, source: .motion, travel: "train", label: nil) }
let cut = rec7.end(at: t)!
let pc = store7.points(for: cut.id).filter { $0.e == .motion }
let carried: Double = (pc.last?.lat ?? 0) - endLat
check(pc.count >= 5 && pc.allSatisfy { $0.lat > endLat } && abs(carried * 111_000 - 580) < 100,
      "ends in a tunnel: carried on along the last course")

// Fix quality: every fix is counted, weak ones too (they're not recorded as points).
rec7.begin(at: t)
gps7(60, speed: 20)
for _ in 0..<30 {
    t = t.addingTimeInterval(1); lat += 20 / 111_000
    rec7.add(CLLocation(coordinate: .init(latitude: lat, longitude: lon), timestamp: t, accuracy: 150, speed: -1),
             speed: 0, travel: "train", label: nil)
}
gps7(30, speed: 20)
let fq = rec7.end(at: t)!
let q = fq.fixQuality
check(q?.fixes == 120 && q?.weak == 30 && q?.noSpeed == 30 && q?.accuracy == [90, 0, 0, 30, 0],
      "fix quality counts every fix (\(String(describing: q)))")
check(store7.points(for: fq.id).count < 90, "weak fixes aren't recorded as points")
let fqJSON = try! JSONSerialization.jsonObject(with: TripExport.encoder().encode(store7.export(legIds: [fq.id], name: nil, app: "test")!)) as! [String: Any]
let gpsOut = ((fqJSON["legs"] as! [[String: Any]])[0]["gps"] as? [String: Any])
check(gpsOut?["fixes"] as? Int == 120 && (gpsOut?["accuracy"] as? [String: Int])?["<300m"] == 30, "export carries gps fix quality")

print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
