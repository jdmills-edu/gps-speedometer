import Combine
import MapKit
import SwiftUI
import UniformTypeIdentifiers

extension Travel {
    /// Route colour on the replay map.
    var color: Color {
        switch self {
        case .walking: return Color(red: 0.20, green: 0.70, blue: 0.35)
        case .cycling: return Color(red: 0.10, green: 0.65, blue: 0.70)
        case .driving: return Color(red: 0.20, green: 0.45, blue: 0.95)
        case .train: return Color.speedoRed
        case .metro: return Color(red: 0.55, green: 0.30, blue: 0.85)
        case .tram: return Color(red: 0.95, green: 0.55, blue: 0.10)
        case .bus: return Color(red: 0.85, green: 0.70, blue: 0.05)
        case .ferry: return Color(red: 0.05, green: 0.55, blue: 0.75)
        case .flight: return Color(red: 0.35, green: 0.65, blue: 0.95)
        case .idle: return .gray
        }
    }

    init(raw: String) { self = Travel(rawValue: raw) ?? .driving }

    /// What a span can be corrected to.
    static let choices: [Travel] = [.walking, .cycling, .driving, .bus, .tram, .metro, .train, .ferry, .flight]
}

private enum Fmt {
    static func duration(_ s: Double) -> String {
        let m = Int((s / 60).rounded())
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }

    static func distance(_ m: Double, _ unit: SpeedUnit) -> String {
        let v = m / unit.metersPerDistanceUnit
        return (v < 10 ? String(format: "%.1f", v) : String(Int(v.rounded()))) + " " + unit.distanceLabel
    }

    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
    static func day(_ d: Date) -> String { d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) }
}

/// The ways of travelling in a leg, as small coloured symbols.
private struct ModeIcons: View {
    let modes: [String]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(modes.prefix(6).enumerated()), id: \.offset) { i, m in
                if i > 0 { Image(systemName: "chevron.compact.right").font(.caption2).foregroundStyle(.tertiary) }
                Image(systemName: Travel(raw: m).symbol)
                    .font(.caption)
                    .foregroundStyle(Travel(raw: m).color)
            }
        }
    }
}

// MARK: - List

/// Recorded legs and the trips made from them. Select several (Edit) to combine them.
struct TripsView: View {
    @EnvironmentObject private var store: TripStore
    @EnvironmentObject private var t: SpeedTracker
    @Environment(\.dismiss) private var dismiss
    @AppStorage("recordTrips") private var recordTrips = true
    @State private var selection = Set<UUID>()
    @State private var editMode = EditMode.inactive
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List(selection: $selection) {
                Section {
                    Toggle("Record trips", isOn: $recordTrips)
                        .tint(.speedoRed)
                } footer: {
                    Text("Each Start to Stop is saved as a leg, split by how you travelled. Select legs (Edit) to combine them into one trip. Recordings stay on this iPhone.")
                }
                if !store.trips.isEmpty {
                    Section("Trips") {
                        ForEach(store.trips) { trip in
                            NavigationLink(value: Route.trip(trip.id)) { tripRow(trip) }
                                .tag(trip.id)
                                .swipeActions {
                                    Button("Ungroup") { store.ungroup(trip.id) }.tint(.orange)
                                }
                        }
                    }
                }
                Section(store.trips.isEmpty ? "Recordings" : "Other recordings") {
                    if store.looseLegs.isEmpty && store.trips.isEmpty {
                        Text(t.isRunning && recordTrips ? "Recording… it appears here when you tap Stop."
                             : "Nothing recorded yet. Tap Start and travel.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.looseLegs) { leg in
                        NavigationLink(value: Route.leg(leg.id)) { legRow(leg) }
                            .tag(leg.id)
                            .swipeActions {
                                Button("Delete", role: .destructive) { store.deleteLeg(leg.id) }
                            }
                    }
                }
            }
            .navigationTitle("Trips")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .trip(let id): TripDetailView(tripId: id, legIds: store.trips.first { $0.id == id }?.legIds ?? [])
                case .leg(let id): TripDetailView(tripId: nil, legIds: [id])
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { EditButton() }
                if editMode.isEditing {
                    ToolbarItem(placement: .bottomBar) {
                        Button {
                            newName = TripStore.defaultName(for: selectedLegs)
                            naming = true
                        } label: {
                            Label("Combine \(selectedLegs.count) into a trip", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        }
                        .disabled(selectedLegs.count < 2)
                    }
                }
            }
            .alert("Name this trip", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Combine") {
                    store.combine(selection, name: newName)
                    selection = []
                    editMode = .inactive
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The legs are joined in time order; the time between them shows as a gap.")
            }
            // Inside the NavigationStack: it gives its content an edit mode of its own, so a binding
            // set outside it never saw EditButton, and the Combine bar never appeared.
            .environment(\.editMode, $editMode)
        }
    }

    private enum Route: Hashable { case trip(UUID), leg(UUID) }

    /// The selected legs, counting the legs of selected trips.
    private var selectedLegs: [LegSummary] {
        var ids = Set<UUID>()
        for id in selection {
            if let trip = store.trips.first(where: { $0.id == id }) { ids.formUnion(trip.legIds) }
            if store.leg(id) != nil { ids.insert(id) }
        }
        return ids.compactMap(store.leg).sorted { $0.start < $1.start }
    }

    private func tripRow(_ trip: Trip) -> some View {
        let legs = store.legs(of: trip)
        return VStack(alignment: .leading, spacing: 3) {
            Text(trip.name).font(.headline).lineLimit(1)
            HStack {
                ModeIcons(modes: legs.flatMap(\.modes))
                Spacer()
                Text("\(legs.count) legs · " + Fmt.distance(legs.map(\.distance).reduce(0, +), t.unit))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let a = legs.first, let b = legs.last {
                Text("\(Fmt.day(a.start)) · \(Fmt.time(a.start))–\(Fmt.time(b.end))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func legRow(_ leg: LegSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("\(Fmt.day(leg.start)) · \(Fmt.time(leg.start))–\(Fmt.time(leg.end))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(Fmt.distance(leg.distance, t.unit)).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                ModeIcons(modes: leg.modes)
                if let label = leg.mainLabel {
                    Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(Fmt.duration(leg.duration)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Detail and replay

/// One frame of the replay: where you were and how.
private struct Frame {
    var vt: Double          // replay clock: real time within legs, gaps squeezed out
    var date: Date
    var coordinate: CLLocationCoordinate2D
    var speed: Double
    var travel: Travel
    var label: String?
}

/// The JSON export (TripExport), written only when the share sheet asks for it.
struct TripJSONFile: Transferable {
    let store: TripStore
    let legIds: [UUID]
    let name: String?

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        return "Lancetta \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { f in
            guard let url = f.store.exportFile(legIds: f.legIds, name: f.name, app: appVersion) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return SentTransferredFile(url)
        }
    }
}

/// What the share picture depends on: remade when any of it changes.
private struct PictureKey: Equatable {
    let legs: [LegSummary]
    let name: String?
    let unit: SpeedUnit
}

/// A leg or a trip on the map, coloured by mode, with gaps dashed, and a replay.
struct TripDetailView: View {
    let tripId: UUID?
    let legIds: [UUID]
    @EnvironmentObject private var store: TripStore
    @EnvironmentObject private var t: SpeedTracker
    @Environment(\.dismiss) private var dismiss

    @State private var camera = MapCameraPosition.automatic
    @State private var frames: [Frame] = []
    @State private var gapMarks: [Double] = []      // replay clock at each gap
    @State private var segments: [(travel: Travel, coords: [CLLocationCoordinate2D])] = []
    @State private var gapLines: [[CLLocationCoordinate2D]] = []
    @State private var vt = 0.0
    @State private var playing = false
    @State private var rate = 60.0
    @State private var renaming = false
    @State private var newName = ""
    @State private var video: TripTimeline?
    @State private var picture: TripPicture?
    private let tick = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()

    private var trip: Trip? { tripId.flatMap { id in store.trips.first { $0.id == id } } }
    private var legs: [LegSummary] {
        if let trip { return store.legs(of: trip) }
        return legIds.compactMap(store.leg).sorted { $0.start < $1.start }
    }

    var body: some View {
        List {
            Section {
                map
                    .frame(height: 320)
                    .listRowInsets(EdgeInsets())
                if !frames.isEmpty { replay }
            }
            Section { stats }
            Section {
                timeline
            } header: {
                Text("Timeline")
            } footer: {
                Text("Wrong mode? Tap a line to correct it.")
            }
            if let trip {
                Section {
                    Button("Rename") { newName = trip.name; renaming = true }
                    Button("Ungroup into legs", role: .destructive) {
                        store.ungroup(trip.id)
                        dismiss()
                    }
                }
            } else if let leg = legs.first {
                Section {
                    Button("Delete recording", role: .destructive) {
                        store.deleteLeg(leg.id)
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(trip?.name ?? legs.first.map { Fmt.day($0.start) } ?? "Recording")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ShareLink(item: TripJSONFile(store: store, legIds: legs.map(\.id), name: trip?.name),
                              preview: SharePreview("\(trip?.name ?? "Recording").json", image: Image(systemName: "doc.text"))) {
                        Label("Export JSON", systemImage: "curlybraces")
                    }
                    if let picture {
                        // The PNG file alone, like the video: no text is added to the message.
                        Button {
                            if let url = try? picture.file() {
                                FileShare.present(url: url, type: .png, preview: picture.image)
                            }
                        } label: {
                            Label("Share picture", systemImage: "photo")
                        }
                    } else {
                        Label("Preparing picture…", systemImage: "photo")
                    }
                    Button {
                        video = TripTimeline(legs: legs, points: store.points(for:))
                    } label: {
                        Label("Make a video", systemImage: "film")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Export")
                .disabled(legs.isEmpty)
            }
        }
        .onAppear {
            for leg in legs { store.repairIfNeeded(leg.id) }
            build()
        }
        .onChange(of: legs) { build() }
        .task(id: PictureKey(legs: legs, name: trip?.name, unit: t.unit)) {
            picture = nil
            picture = try? await TripPicture.make(store: store, legIds: legs.map(\.id), name: trip?.name,
                                                  title: trip?.name ?? legs.first.map { Fmt.day($0.start) } ?? "Recording",
                                                  unit: t.unit)
        }
        .onReceive(tick) { _ in
            guard playing, let end = frames.last?.vt else { return }
            vt = min(end, vt + rate / 30)
            if vt >= end { playing = false }
        }
        .sheet(isPresented: Binding(get: { video != nil }, set: { if !$0 { video = nil } })) {
            if let video {
                TripVideoSheet(timeline: video,
                               title: trip?.name ?? legs.first.map { Fmt.day($0.start) } ?? "Recording",
                               unit: t.unit,
                               summary: store.export(legIds: legs.map(\.id), name: trip?.name, app: TripJSONFile.appVersion))
            }
        }
        .alert("Rename trip", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { if let id = tripId { store.rename(id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Map

    private var map: some View {
        Map(position: $camera) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                MapPolyline(coordinates: seg.coords)
                    .stroke(seg.travel.color, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            ForEach(Array(gapLines.enumerated()), id: \.offset) { _, line in
                MapPolyline(coordinates: line)
                    .stroke(.gray, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [4, 7]))
            }
            if let a = frames.first {
                Annotation("Start", coordinate: a.coordinate) { pin("flag.fill", .green) }
            }
            if let b = frames.last {
                Annotation("End", coordinate: b.coordinate) { pin("flag.checkered", .primary) }
            }
            if let f = current, vt > 0 {
                Annotation("", coordinate: f.coordinate) {
                    Image(systemName: f.travel.symbol)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(7)
                        .background(f.travel.color, in: Circle())
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                        .shadow(radius: 2)
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
    }

    private func pin(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol)
            .font(.caption.weight(.bold))
            .foregroundStyle(color)
            .padding(5)
            .background(.regularMaterial, in: Circle())
    }

    /// Runs of the track in one mode, each its own coloured line.
    private func makeSegments(_ frames: [Frame], _ gapMarks: [Double]) -> [(travel: Travel, coords: [CLLocationCoordinate2D])] {
        var out: [(travel: Travel, coords: [CLLocationCoordinate2D])] = []
        for (i, f) in frames.enumerated() {
            let newLeg = gapMarks.contains { abs($0 - f.vt) < 0.001 } || i == 0
            if !newLeg, var last = out.last, last.travel == f.travel {
                last.coords.append(f.coordinate)
                out[out.count - 1] = last
            } else {
                // Start the new run where the last one ended, so the line is unbroken
                // (except across a gap, which is drawn dashed).
                let joint = (!newLeg ? out.last?.coords.last : nil)
                out.append((f.travel, (joint.map { [$0] } ?? []) + [f.coordinate]))
            }
        }
        return out
    }

    /// Straight dashed lines across the gaps between legs.
    private func makeGapLines() -> [[CLLocationCoordinate2D]] {
        store.gaps(in: legs).indices.compactMap { i in
            guard let a = legs[i].last, let b = legs[i + 1].first else { return nil }
            return [a.coordinate, b.coordinate]
        }
    }

    // MARK: Replay

    private var current: Frame? {
        guard !frames.isEmpty else { return nil }
        var lo = 0, hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if frames[mid].vt <= vt { lo = mid } else { hi = mid - 1 }
        }
        var f = frames[lo]
        if lo + 1 < frames.count, !gapMarks.contains(where: { abs($0 - frames[lo + 1].vt) < 0.001 }) {
            let g = frames[lo + 1]
            let u = g.vt > f.vt ? (vt - f.vt) / (g.vt - f.vt) : 0
            f.coordinate = CLLocationCoordinate2D(latitude: f.coordinate.latitude + (g.coordinate.latitude - f.coordinate.latitude) * u,
                                                  longitude: f.coordinate.longitude + (g.coordinate.longitude - f.coordinate.longitude) * u)
            f.date = f.date.addingTimeInterval((g.date.timeIntervalSince(f.date)) * u)
        }
        return f
    }

    private var replay: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let f = current {
                HStack(spacing: 8) {
                    Image(systemName: f.travel.symbol).foregroundStyle(f.travel.color)
                    Text(f.label ?? f.travel.label ?? "").lineLimit(1)
                    Spacer()
                    Text(t.unit.format(f.speed) + " " + t.unit.rawValue).monospacedDigit()
                    Text(Fmt.time(f.date)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
            ZStack(alignment: .leading) {
                Slider(value: $vt, in: 0...max(1, frames.last?.vt ?? 1))
                    .tint(current?.travel.color ?? .speedoRed)
                // Gaps between legs, marked on the scrubber.
                GeometryReader { geo in
                    ForEach(gapMarks, id: \.self) { m in
                        Rectangle().fill(.gray)
                            .frame(width: 2, height: 12)
                            .offset(x: geo.size.width * m / max(1, frames.last?.vt ?? 1) - 1, y: geo.size.height / 2 - 6)
                    }
                }
                .allowsHitTesting(false)
            }
            HStack {
                Button {
                    if vt >= (frames.last?.vt ?? 0) { vt = 0 }
                    playing.toggle()
                } label: {
                    Label(playing ? "Pause" : "Replay", systemImage: playing ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.speedoRed)
                Spacer()
                Picker("Speed", selection: $rate) {
                    Text("10×").tag(10.0)
                    Text("60×").tag(60.0)
                    Text("300×").tag(300.0)
                    Text("1000×").tag(1000.0)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
            }
        }
        .padding(.vertical, 4)
    }

    /// Frames from every leg's points, the replay clock running through legs and
    /// skipping gaps (marked).
    private func build() {
        var out: [Frame] = []
        var marks: [Double] = []
        var offset = 0.0
        for (i, leg) in legs.enumerated() {
            let pts = store.points(for: leg.id)
            guard let first = pts.first else { continue }
            if i > 0, let last = out.last {
                offset = last.vt + 1
                marks.append(offset)
            }
            for p in pts {
                let span = leg.spans.last { $0.start <= p.t } ?? leg.spans.first
                out.append(Frame(vt: offset + (p.t - first.t), date: p.date, coordinate: p.coordinate,
                                 speed: Double(p.v), travel: Travel(raw: span?.travel ?? "driving"), label: span?.label))
            }
        }
        frames = out
        gapMarks = marks
        segments = makeSegments(out, marks)
        gapLines = makeGapLines()
        vt = min(vt, out.last?.vt ?? 0)
    }

    // MARK: Stats and timeline

    private var stats: some View {
        let distance = legs.map(\.distance).reduce(0, +)
        let moving = legs.map(\.duration).reduce(0, +)
        let total = (legs.last?.end).flatMap { e in legs.first.map { e.timeIntervalSince($0.start) } } ?? 0
        let top = legs.map(\.maxSpeed).max() ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                stat("Distance", Fmt.distance(distance, t.unit))
                stat("Recorded", Fmt.duration(moving))
                if legs.count > 1 { stat("Door to door", Fmt.duration(total)) }
                stat("Top speed", t.unit.format(top) + " " + t.unit.rawValue)
            }
            // Time in each mode, as one bar.
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(Array(modeShares.enumerated()), id: \.offset) { _, share in
                        Rectangle().fill(share.travel.color)
                            .frame(width: max(2, geo.size.width * share.fraction - 1))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            HStack(spacing: 10) {
                ForEach(Array(modeShares.enumerated()), id: \.offset) { _, share in
                    Label(Fmt.duration(share.seconds), systemImage: share.travel.symbol)
                        .font(.caption)
                        .foregroundStyle(share.travel.color)
                }
            }
        }
    }

    private var modeShares: [(travel: Travel, seconds: Double, fraction: Double)] {
        var secs: [Travel: Double] = [:]
        for leg in legs { for s in leg.spans { secs[Travel(raw: s.travel), default: 0] += s.duration } }
        let total = max(1, secs.values.reduce(0, +))
        return secs.sorted { $0.value > $1.value }.map { ($0.key, $0.value, $0.value / total) }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var timeline: some View {
        let gaps = store.gaps(in: legs)
        ForEach(Array(legs.enumerated()), id: \.element.id) { i, leg in
            if i > 0, gaps.indices.contains(i - 1) {
                let g = gaps[i - 1]
                Label {
                    Text("Gap · \(Fmt.duration(g.duration))" + (g.distance.map { " · " + Fmt.distance($0, t.unit) } ?? "")
                         + " · not recorded")
                } icon: {
                    Image(systemName: "ellipsis").foregroundStyle(.gray)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            ForEach(Array(leg.spans.enumerated()), id: \.offset) { si, span in
                Menu {
                    Section("How were you travelling?") {
                        ForEach(Travel.choices, id: \.self) { mode in
                            Button {
                                store.setTravel(leg: leg.id, span: si, to: mode.rawValue)
                            } label: {
                                if mode.rawValue == span.travel {
                                    Label(mode.label ?? mode.rawValue, systemImage: "checkmark")
                                } else {
                                    Label(mode.label ?? mode.rawValue, systemImage: mode.symbol)
                                }
                            }
                        }
                    }
                    if let trip, legs.count > 1, si == 0 {
                        Button("Take this leg out of the trip", role: .destructive) { store.remove(leg.id, fromTrip: trip.id) }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: Travel(raw: span.travel).symbol)
                            .foregroundStyle(Travel(raw: span.travel).color)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(span.label ?? Travel(raw: span.travel).label ?? span.travel.capitalized)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("\(Fmt.time(Date(timeIntervalSince1970: span.start)))–\(Fmt.time(Date(timeIntervalSince1970: span.end))) · \(Fmt.duration(span.duration))"
                                 + (span.edited == true ? " · corrected" : ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Change how you were travelling")
            }
        }
    }
}
