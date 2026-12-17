import SwiftUI

/// Takes the acceleration panel's place on a train, tram, bus or ferry.
struct TransitCard: View {
    @EnvironmentObject private var transit: TransitFinder
    @State private var showDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if transit.state == .found, let trip = transit.trip {
                found(trip)
            } else if let guess = transit.guess {
                HStack(spacing: 8) {
                    Image(systemName: guess.symbol).foregroundStyle(.secondary)
                    Text("Probably \(guess.title) → \(guess.direction)")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 4)
                    // You know which train you're on: say so instead of waiting.
                    Button("No") { transit.rejectGuess() }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("No, not \(guess.title)")
                    Button("Yes") { transit.confirmGuess() }
                        .buttonStyle(.borderedProminent)
                        .tint(.speedoRed)
                        .accessibilityLabel("Yes, I'm on \(guess.title)")
                }
                .controlSize(.small)
                .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(.separator)))
        )
        .contentShape(Rectangle())
        .onTapGesture { if transit.trip != nil { showDetail = true } }
        .sheet(isPresented: $showDetail) {
            TransitDetailView().environmentObject(transit)
        }
    }

    @ViewBuilder private func found(_ trip: TransitTrip) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label("\(trip.title) → \(trip.direction)", systemImage: trip.symbol)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        if let p = transit.progress {
            TripBar(progress: p, marker: transit.destinationProgress)
        }
        HStack {
            if let dest = transit.destinationStop {
                Image(systemName: "flag.fill").foregroundStyle(Color.speedoRed)
                Text(dest.stop.name + (dest.timeText.map { " · \($0)" } ?? "")
                     + (transit.stopsToGo.map { $0 == 1 ? " · next stop" : " · \($0) stops" } ?? ""))
            } else if let next = transit.next {
                Text("Next: \(next.stop.name)" + (next.timeText.map { " · \($0)" } ?? "")
                     + (next.platform.map { " · Pl. \($0)" } ?? ""))
            } else if transit.progress != nil {
                Text("Last stop")
            } else {
                Text("Finding your place on the route…")
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// Every stop on the route, with live times, delays and platforms.
struct TransitDetailView: View {
    @EnvironmentObject private var transit: TransitFinder
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false

    var body: some View {
        NavigationStack {
            List {
                if let trip = transit.trip {
                    Section {
                        ForEach(Array(trip.stopovers.enumerated()), id: \.offset) { i, s in
                            let passed = (transit.nextIndex ?? trip.stopovers.count) > i
                            let mine = transit.destination == i
                            Button {
                                transit.setDestination(i)
                            } label: {
                                row(s, passed: passed, next: transit.nextIndex == i, mine: mine)
                            }
                            .disabled(passed)
                            .accessibilityHint(passed ? "" : mine ? "Your stop. Tap to clear."
                                               : "Tap to get a reminder before this stop")
                        }
                    } header: {
                        Label("\(trip.title) → \(trip.direction)", systemImage: trip.symbol)
                    } footer: {
                        Text(transit.destination == nil
                             ? "Tap the stop where you're getting off for a reminder as you approach it."
                             : "You'll get a notification (and a spoken reminder if spoken alerts are on) as you approach your stop. Tap it again to clear.")
                    }
                    Section {
                        Button("Pick a different one…") { picking = true }
                        Button("Not this one", role: .destructive) {
                            transit.reject()
                            dismiss()
                        }
                    } footer: {
                        Text("Matched by comparing your GPS with where each vehicle nearby should be, from live timetables. "
                             + (trip.agency.map { "Operator: \($0). " } ?? "")
                             + (transit.dbLive ? "Live times and platforms: Deutsche Bahn. " : "")
                             + "Data: Transitous (transitous.org), from operators' open data. Times are live where the operator publishes them; delays in minutes. "
                             + "Times marked ~ are Lancetta's estimate from where the train really is, when it's later (or earlier) than the live data says.")
                    }
                }
            }
            .sheet(isPresented: $picking, onDismiss: { if transit.trip == nil { dismiss() } }) {
                TransitPickerView().environmentObject(transit)
            }
            .navigationTitle("Your trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func row(_ s: Stopover, passed: Bool, next: Bool, mine: Bool) -> some View {
        HStack {
            Image(systemName: mine ? "flag.fill" : next ? "circle.circle.fill" : passed ? "circle.fill" : "circle")
                .font(.caption)
                .foregroundStyle(mine || next ? Color.speedoRed : .secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.stop.name)
                    .fontWeight(next || mine ? .semibold : .regular)
                    .strikethrough(s.cancelled)
                if let p = s.platform {
                    Text("Platform \(p)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let t = s.timeText {
                Text(t)
                    .monospacedDigit()
                    .foregroundStyle((s.delay ?? 0) >= 300 ? Color.orange : .secondary)
            }
        }
        .foregroundStyle(passed ? Color.secondary : Color.primary)
        .contentShape(Rectangle())
    }
}

/// Progress along the trip, with a flag where you get off.
struct TripBar: View {
    let progress: Double
    let marker: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2)).frame(height: 4)
                Capsule().fill(Color.speedoRed).frame(width: w * min(1, max(0, progress)), height: 4)
                if let m = marker {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.speedoRed)
                        .offset(x: w * min(1, max(0, m)) - 2, y: -7)
                    Capsule().fill(Color.primary).frame(width: 2, height: 10)
                        .offset(x: w * min(1, max(0, m)) - 1)
                }
            }
            .frame(height: geo.size.height)
        }
        .frame(height: marker == nil ? 6 : 18)
        .accessibilityElement()
        .accessibilityLabel("Trip progress")
        .accessibilityValue("\(Int(progress * 100)) percent")
    }
}

/// "Pick your train": every vehicle whose route passes near you in the last and next 20
/// minutes, best fit first. Tapping one follows it at once, for when the matcher can't
/// (a late train, a gap in the live data) or got it wrong.
struct TransitPickerView: View {
    @EnvironmentObject private var transit: TransitFinder
    @Environment(\.dismiss) private var dismiss
    @State private var picks: [TransitFinder.Pick]?
    @State private var failed = false
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                if let picks, !picks.isEmpty {
                    Section {
                        ForEach(picks) { p in
                            Button {
                                transit.choose(p.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: p.symbol).frame(width: 24).foregroundStyle(Color.speedoRed)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.name).font(.headline)
                                        Text("\(p.from) → \(p.to)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        Text(Self.when(p))
                                            .font(.caption2).foregroundStyle(.tertiary)
                                    }
                                    Spacer()
                                    if !p.noGPS && p.score >= 0.3 {
                                        Text("Likely").font(.caption.weight(.semibold)).foregroundStyle(Color.speedoRed)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } footer: {
                        if picks.first?.noGPS == true {
                            Text("No GPS down here, so these are the trains and buses leaving near where Lancetta last had a fix, the underground lines first. Tap yours and Lancetta follows its timetable: speed, stops and your stop reminder carry on without GPS, and station Wi-Fi puts it back on time.")
                        } else {
                            Text("Vehicles whose route passes near you, best fit first. Tap yours and Lancetta follows it, with its stops and your stop reminder. The list shows the stops either side of where each one is now.")
                        }
                    }
                }
                if transit.onRails {
                    Section {
                        Button("I'm not on a train") {
                            transit.notOnTrain()
                            dismiss()
                        }
                    } footer: {
                        Text("Driving beside the railway? Lancetta stops treating the tracks as yours for 30 minutes.")
                    }
                }
                if picks?.isEmpty ?? true {
                    if loading {
                        HStack { ProgressView(); Text("Looking for vehicles near you…").foregroundStyle(.secondary) }
                    } else if failed {
                        Text("Couldn't reach the timetable service. Check your connection and try again.")
                            .foregroundStyle(.secondary)
                    } else if picks != nil {
                        Text("Nothing running near you right now. Try again in a minute.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Waiting for a GPS fix… Going underground? Start Lancetta before you go down, so it knows which station you're at.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Pick your train")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(loading)
                        .accessibilityLabel("Refresh")
                }
            }
            .task { await load() }
        }
    }

    private static func when(_ p: TransitFinder.Pick) -> String {
        let min = Int(abs(p.timeOff) / 60)
        if p.noGPS {
            return abs(p.timeOff) < 60 ? "Leaving now" : p.timeOff > 0 ? "Leaves in \(min) min" : "Left \(min) min ago"
        }
        return abs(p.timeOff) < 60 ? "Running past here now"
            : p.timeOff > 0 ? "Due here in \(min) min" : "Was here \(min) min ago"
    }

    private func load() async {
        guard transit.lastFix != nil else { return }
        loading = true
        failed = false
        let result = await transit.nearby()
        loading = false
        if let result { picks = result } else { failed = true }
    }
}

/// Under the g-meter while moving and nothing's matched: one tap to say which vehicle
/// you're on.
struct PickTransitButton: View {
    @EnvironmentObject private var transit: TransitFinder
    /// No GPS for a while: likely underground, where only picking by hand finds the train.
    var noGPS = false
    @State private var picking = false

    var body: some View {
        VStack(spacing: 2) {
            button
            if let why = transit.lastDrop {
                Text(why).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private var button: some View {
        Button { picking = true } label: {
            Label(noGPS ? "No GPS · Underground? Pick your train"
                  : transit.onRails ? "On a train · Pick which one" : "On a train, tram or bus? Pick it",
                  systemImage: noGPS ? "tram.tunnel.fill" : transit.onRails ? "train.side.front.car" : "tram.fill")
                .font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(.speedoRed)
        .controlSize(.small)
        .sheet(isPresented: $picking) {
            TransitPickerView().environmentObject(transit)
        }
    }
}
